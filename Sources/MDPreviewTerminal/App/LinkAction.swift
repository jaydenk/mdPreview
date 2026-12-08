import Darwin
import Foundation
import MDPreviewCore

/// What a link's local target is on disk, looked at without opening it.
enum LocalKind: Sendable, Equatable {
    case missing
    /// Cannot be looked at (a folder on the way is not searchable, for one).
    case unreadable
    /// A regular file, or a symbolic link that resolves to one.
    case regularFile
    /// A folder (a package included), a device, a FIFO or a socket, or a symbolic link to one.
    case other

    /// What is at `url`: `lstat`, so a symbolic link is seen as one, and then, for a link only,
    /// `stat` for what it resolves to. A link that resolves to nothing is missing. This is only the
    /// check before reading; `DocumentLoader.load` checks the opened file again.
    static func of(_ url: URL) -> LocalKind {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return kind(forErrno: errno) }
        if (info.st_mode & S_IFMT) == S_IFLNK {
            guard stat(url.path, &info) == 0 else { return kind(forErrno: errno) }
        }
        return (info.st_mode & S_IFMT) == S_IFREG ? .regularFile : .other
    }

    private static func kind(forErrno code: Int32) -> LocalKind {
        code == ENOENT || code == ENOTDIR || code == ELOOP ? .missing : .unreadable
    }
}

/// What following a link comes to, decided from what the link means (`LinkResolver.target`) and
/// what is on disk at its local target. Pure: the controller does what it says.
enum LinkAction: Sendable, Equatable {
    /// Scroll to the heading with this anchor in the document shown.
    case showHeading(anchor: String)
    /// A link to the document already shown, with no anchor: nothing to do.
    case nothing
    /// Read this regular Markdown file as text and show it in place, at the anchor when given.
    case openInPlace(URL, anchor: String?)
    /// Select this file or folder in Finder (`open -R`); nothing is opened or run.
    case reveal(URL)
    /// `open` this cleaned web or mail address (`LinkResolver.hyperlinkAddress`).
    case openAddress(String)
    /// Run nothing; say this.
    case notice(String)

    /// The action for `destination` (as written), which `LinkResolver.target` made `target` of,
    /// given `kind`, what is on disk at its local target (for a Markdown or other local file), and
    /// `currentFile`, the file shown (nil for standard input):
    /// - within the document: its heading;
    /// - `http`, `https`, `mailto`: their cleaned address, never the destination as written;
    /// - a Markdown file that is a regular file (or a symbolic link to one): shown in place;
    /// - a Markdown name on anything else, or any other local file or folder: revealed;
    /// - missing or unreadable, any other scheme (a `file:` URL naming another computer
    ///   included), or a local link from standard input (no folder to resolve it in): a notice.
    static func decide(destination: String, target: LinkTarget?, kind: LocalKind?, currentFile: URL?) -> LinkAction {
        guard let target else {
            return .notice(LinkResolver.isSafe(destination)
                           ? "Cannot follow local links from standard input" : "Not opened: the link has control characters")
        }
        switch target {
        case .anchor(let name):
            return .showHeading(anchor: name)
        case .web, .mail:
            guard let address = LinkResolver.hyperlinkAddress(destination) else {
                return .notice("Not opened: the address cannot be used")
            }
            return .openAddress(address)
        case .markdownFile(let url, let anchor):
            if let currentFile, currentFile.absoluteURL.standardizedFileURL.path == url.standardizedFileURL.path {
                return anchor.map { .showHeading(anchor: $0) } ?? .nothing
            }
            switch kind ?? .missing {
            case .regularFile: return .openInPlace(url, anchor: anchor)
            case .other: return .reveal(url)
            case .missing, .unreadable: return missingNotice(kind, url)
            }
        case .otherFile(let url):
            switch kind ?? .missing {
            case .regularFile, .other: return .reveal(url)
            case .missing, .unreadable: return missingNotice(kind, url)
            }
        case .refused(let scheme):
            return .notice(scheme.isEmpty ? "Not opened: empty link" : "Not opened: \(scheme) links")
        }
    }

    private static func missingNotice(_ kind: LocalKind?, _ url: URL) -> LinkAction {
        .notice(kind == .unreadable ? "Cannot read \(url.lastPathComponent)" : "Not found: \(url.lastPathComponent)")
    }

    /// What to say when a Markdown file chosen to be shown in place then fails to load.
    static func notice(for error: LoadError, name: String) -> String {
        switch error {
        case .missing: "Not found: \(name)"
        case .tooLarge: "Not opened: \(name) is larger than 16 MiB"
        case .notAFile: "Not opened: \(name) is not a file"
        case .unreadable: "Cannot read \(name)"
        }
    }
}

/// Whether the place in a document reached by following a link may be remembered: only when no
/// symbolic link is involved anywhere in its path, so the positions file never records where one
/// points (a link `keys/../id.md` with `keys` linked into a private folder, or a `guide.md` that is
/// itself a link). Then it is remembered under its usual key, as a file named on the command line.
enum FollowedPath {
    /// The local path `destination` names, joined to `folder` as text, nothing normalised; nil
    /// for a destination that names no local path. Read as `LinkTarget.classify` reads it: control
    /// characters dropped, outer spaces trimmed, a fragment and query cut off a plain path and the
    /// rest percent-decoded; a `file:` URL naming no other computer gives its path.
    static func joined(_ destination: String, inFolder folder: String) -> String? {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: destination.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F })
        let href = String(scalars).trimmingCharacters(in: CharacterSet(charactersIn: " "))
        guard !href.isEmpty, !href.hasPrefix("#") else { return nil }
        let path: String
        if let scheme = scheme(of: href) {
            guard scheme == "file", let url = URL(string: href), url.isFileURL,
                  (url.host ?? "").isEmpty || url.host?.lowercased() == "localhost" else { return nil }
            path = url.path
        } else {
            let plain = href.prefix { $0 != "#" }.prefix { $0 != "?" }
            path = String(plain).removingPercentEncoding ?? String(plain)
        }
        guard !path.isEmpty else { return nil }
        return path.hasPrefix("/") ? path : folder + "/" + path
    }

    /// `joined`, with `.`, `..` and empty components normalised as text alone, without asking
    /// the file system what any component is.
    static func lexical(_ destination: String, inFolder folder: String) -> String? {
        joined(destination, inFolder: folder).map(normalised)
    }

    static func normalised(_ path: String) -> String {
        var components: [Substring] = []
        for component in path.split(separator: "/") {
            switch component {
            case ".": continue
            case "..": _ = components.popLast()
            default: components.append(component)
            }
        }
        return "/" + components.joined(separator: "/")
    }

    /// The path with every symbolic link in it resolved, by `realpath(3)`; nil when it does not
    /// resolve (a missing component, for one).
    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// True when following `destination` from a document in `folder`, which opened `opened`,
    /// involves no symbolic link: the path as the file system resolves it (every component)
    /// equals the path normalised as text, and the file shown resolves to that same path (it may
    /// be spelt through the command-line file's own folder, such as `/var` for `/private/var`).
    static func remembersPlace(_ destination: String, inFolder folder: String, opened: URL) -> Bool {
        guard let joined = joined(destination, inFolder: folder), let resolved = realPath(joined) else { return false }
        return resolved == normalised(joined) && realPath(opened.path) == resolved
    }

    /// The scheme of an absolute URL, lowercased, by `LinkTarget`'s rule; nil for a relative path.
    private static func scheme(of href: String) -> String? {
        guard let colon = href.firstIndex(of: ":") else { return nil }
        let candidate = href[..<colon]
        guard let first = candidate.first, first.isASCII, first.isLetter else { return nil }
        let allowed = candidate.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == ".") }
        return allowed ? candidate.lowercased() : nil
    }
}

extension LinkTarget {
    /// The local file a target names, for looking at what is on disk; nil for any other target.
    var localURL: URL? {
        switch self {
        case .markdownFile(let url, _), .otherFile(let url): url
        case .anchor, .web, .mail, .refused: nil
        }
    }
}
