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
            if scheme == "http" || scheme == "https" {
                // Refused only when badly formed (`LinkTarget.classify`), not as a kind of link.
                return .notice("Not opened: badly formed \(scheme) address")
            }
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

extension LinkTarget {
    /// The local file a target names, for looking at what is on disk; nil for any other target.
    var localURL: URL? {
        switch self {
        case .markdownFile(let url, _), .otherFile(let url): url
        case .anchor, .web, .mail, .refused: nil
        }
    }
}
