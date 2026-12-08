import Foundation

/// What a clicked link means. The app acts on this and nothing else, so
/// anything that is not listed here is refused.
public enum LinkTarget: Sendable, Equatable {
    /// "#x" in this document, percent-decoded.
    case anchor(String)
    /// http or https.
    case web(URL)
    /// mailto.
    case mail(URL)
    /// A local file with a Markdown extension.
    case markdownFile(URL, anchor: String?)
    /// Any other local file: revealed in Finder, never opened.
    case otherFile(URL)
    /// Any other scheme; the associated value is the lowercased scheme.
    case refused(String)

    public static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn", "mdwn"]

    /// What `rawHref` means in the document at `document`: relative paths are resolved against
    /// the document's folder.
    public static func classify(_ rawHref: String, relativeTo document: URL) -> LinkTarget {
        classify(rawHref, inFolder: document.deletingLastPathComponent())
    }

    /// What `rawHref` means with relative paths resolved against `folder`, for text that has no
    /// file of its own (standard input). An anchor still classifies as `.anchor`; the caller
    /// decides whether it has anywhere to point.
    public static func classify(_ rawHref: String, inFolder folder: URL) -> LinkTarget {
        let href = cleaned(rawHref)
        if href.isEmpty { return .refused("") }
        if href.hasPrefix("#") {
            return .anchor(decoded(String(href.dropFirst())))
        }

        if let scheme = scheme(of: href) {
            switch scheme {
            case "http", "https":
                guard let url = URL(string: href) else { return .refused(scheme) }
                return .web(url)
            case "mailto":
                guard let url = URL(string: href) else { return .refused(scheme) }
                return .mail(url)
            case "file":
                guard let url = URL(string: href), url.isFileURL else { return .refused(scheme) }
                if let host = url.host, !host.isEmpty, host.lowercased() != "localhost" {
                    return .refused(scheme)
                }
                let path = url.path
                guard !path.isEmpty else { return .refused(scheme) }
                // `file:notes.md` is relative: to the folder, as a plain path would be, and never
                // to the process's current directory.
                let absolute = path.hasPrefix("/") ? path : URL(fileURLWithPath: path, relativeTo: folder).path
                return localFile(path: absolute, fragment: url.fragment.map(decoded))
            default:
                return .refused(scheme)
            }
        }

        // No scheme: a path relative to the document's folder, or absolute.
        var rest = Substring(href)
        var fragment: String?
        if let hash = rest.firstIndex(of: "#") {
            fragment = decoded(String(rest[rest.index(after: hash)...]))
            rest = rest[..<hash]
        }
        if let query = rest.firstIndex(of: "?") {
            rest = rest[..<query]
        }
        let path = decoded(String(rest))
        if path.isEmpty {
            // "?x" or "#" with nothing before it still points at this document.
            return fragment.map(LinkTarget.anchor) ?? .refused("")
        }
        let url = URL(fileURLWithPath: path, relativeTo: folder)
        return localFile(path: url.path, fragment: fragment)
    }

    /// The scheme of an absolute URL string, lowercased, or nil for a relative reference.
    private static func scheme(of href: String) -> String? {
        guard let colon = href.firstIndex(of: ":") else { return nil }
        let candidate = href[..<colon]
        guard let first = candidate.first, first.isASCII, first.isLetter else { return nil }
        let allowed = candidate.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == ".") }
        return allowed ? candidate.lowercased() : nil
    }

    private static func localFile(path: String, fragment: String?) -> LinkTarget {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        if markdownExtensions.contains(url.pathExtension.lowercased()) {
            return .markdownFile(url, anchor: fragment)
        }
        return .otherFile(url)
    }

    /// As a browser's URL parser does: drop ASCII control characters (tab, CR,
    /// LF and the rest of C0) wherever they appear, then trim outer spaces.
    private static func cleaned(_ href: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: href.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F })
        return String(scalars).trimmingCharacters(in: CharacterSet(charactersIn: " "))
    }

    private static func decoded(_ text: String) -> String {
        text.removingPercentEncoding ?? text
    }
}
