import Foundation

/// What a clicked link means. The app acts on this and nothing else, so
/// anything that is not listed here is refused.
public enum LinkTarget: Sendable, Equatable {
    /// "#x" in this document, percent-decoded.
    case anchor(String)
    /// http or https, written `scheme://host…` (see `webURL`); otherwise refused.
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
                guard let url = webURL(href, scheme: scheme) else { return .refused(scheme) }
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

    /// An `http` or `https` address, only in the form `scheme://host…` with a host as Foundation
    /// reads it and no backslash before the path. Anything else (`https:apple.com@evil.example/`,
    /// `https:/x`, `https:\\x`, `http:///x`, `https://evil.example\\@apple.com/`) is read with a
    /// host by a browser's parser (WHATWG URL, which treats a backslash as a slash in these schemes)
    /// but with none, or a different one, by Foundation, so what the app shows and what opens could
    /// differ: those are refused. So is a host written with `%`: Foundation keeps it encoded, and
    /// so does what the app and the terminal show, while a browser decodes it before reading the
    /// host (`apple.com%e3%80%82evil.example` holds U+3002, which it takes as a full stop, and goes
    /// to evil.example). The host is judged as written, after the authority's last `@` as a
    /// browser reads it, since Foundation itself percent-encodes a host written in Unicode.
    private static func webURL(_ href: String, scheme: String) -> URL? {
        let rest = href.dropFirst(scheme.count + 1)
        guard rest.hasPrefix("//") else { return nil }
        let authority = rest.dropFirst(2).prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        let writtenHost = authority.split(separator: "@", omittingEmptySubsequences: false).last ?? authority
        guard !authority.contains("\\"), !writtenHost.contains("%"), let url = URL(string: href),
              let host = url.host(percentEncoded: true), !host.isEmpty
        else { return nil }
        return url
    }

    /// The header fields a `mailto` address keeps: the ones that only fill in the message (RFC
    /// 6068). Any other field is dropped: some mail apps act on fields such as `attach`, attaching
    /// the local file it names to the message they open.
    public static let mailFields: Set<String> = ["to", "cc", "bcc", "subject", "body"]

    /// The one definition of what a `mailto` address keeps, for every place either tool opens,
    /// copies, shows or writes one: the address as written, rebuilt from an allowlist: the
    /// addressee part, then only the `mailFields` (names compared percent-decoded, in any letter
    /// case), in their order and as they were encoded. The fragment is dropped. Fields are split
    /// only on a literal `&`; a value is never looked inside. No `?` is left when no field is kept.
    /// Nil when a field's name cannot be percent-decoded, since a mail app might read it some other way.
    public static func mailAddress(_ address: String) -> String? {
        let withoutFragment = address.prefix { $0 != "#" }
        guard let question = withoutFragment.firstIndex(of: "?") else { return String(withoutFragment) }
        var kept: [Substring] = []
        for field in withoutFragment[withoutFragment.index(after: question)...].split(separator: "&") {
            guard let name = field.prefix(while: { $0 != "=" }).removingPercentEncoding else { return nil }
            if mailFields.contains(name.lowercased()) { kept.append(field) }
        }
        let base = String(withoutFragment[..<question])
        return kept.isEmpty ? base : base + "?" + kept.joined(separator: "&")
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
