import Foundation

/// Where an image in a document comes from, and whether the page may load it.
enum ImageReference: Equatable, Sendable {
    /// A relative or absolute file path, percent-decoded. A file's name can hold `?` and `#`, but
    /// documents also carry a query or fragment meant for the site they are published on
    /// (`a.png?raw=true`, `a.png#gh-dark-mode-only`), so when there is one, `withoutSuffix` is the
    /// path before it: what to look for when there is no file at `path`.
    case local(path: String, withoutSuffix: String? = nil)
    /// An `https` URL.
    case remote(URL)
    /// Anything else: `http:` (the built app has no App Transport Security exception, so it could
    /// never load), `data:`, `javascript:`, `file:`, other schemes, scheme-relative, empty.
    case refused

    static func classify(_ source: String) -> ImageReference {
        let compact = URLScheme.compacted(source)
        if compact.isEmpty { return .refused }
        let trimmed = URLScheme.trimmed(source)
        if let scheme = URLScheme.leadingScheme(of: compact) {
            guard scheme == "https",
                let url = URL(string: trimmed),
                url.scheme?.lowercased() == "https",
                let host = url.host(percentEncoded: true), !host.isEmpty
            else { return .refused }
            return .remote(url)
        }
        // Scheme-relative: the page would resolve it against its own scheme.
        if compact.hasPrefix("//") { return .refused }
        // Cut before decoding: `%23` and `%3F` are always part of the name.
        let written = String(trimmed.prefix { $0 != "?" && $0 != "#" })
        let hasSuffix = !written.isEmpty && written != trimmed
        return .local(path: decoded(trimmed), withoutSuffix: hasSuffix ? decoded(written) : nil)
    }

    private static func decoded(_ path: String) -> String { path.removingPercentEncoding ?? path }

    /// The URL the page uses, or nil when nothing may be loaded (refused, or remote while not allowed).
    func pageURL(allowRemote: Bool) -> String? {
        switch self {
        case .local(let path, let withoutSuffix):
            let address = "mdpreview-app://doc/image/local?p=" + URLScheme.percentEncodeQueryValue(path)
            guard let withoutSuffix else { return address }
            return address + "&q=" + URLScheme.percentEncodeQueryValue(withoutSuffix)
        case .remote(let url):
            guard allowRemote else { return nil }
            return "mdpreview-app://doc/image/remote?u=" + URLScheme.percentEncodeQueryValue(url.absoluteString)
        case .refused:
            return nil
        }
    }
}
