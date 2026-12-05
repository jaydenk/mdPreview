import Foundation

/// Where an image in a document comes from, and whether the page may load it.
enum ImageReference: Equatable, Sendable {
    /// A relative or absolute file path, percent-decoded.
    case local(path: String)
    /// An `http` or `https` URL.
    case remote(URL)
    /// Anything else: `data:`, `javascript:`, `file:`, other schemes, scheme-relative, empty.
    case refused

    static func classify(_ source: String) -> ImageReference {
        let compact = URLScheme.compacted(source)
        if compact.isEmpty { return .refused }
        let trimmed = URLScheme.trimmed(source)
        if let scheme = URLScheme.leadingScheme(of: compact) {
            guard scheme == "http" || scheme == "https",
                let url = URL(string: trimmed),
                let urlScheme = url.scheme?.lowercased(), urlScheme == "http" || urlScheme == "https",
                let host = url.host(percentEncoded: true), !host.isEmpty
            else { return .refused }
            return .remote(url)
        }
        // Scheme-relative: the page would resolve it against its own scheme.
        if compact.hasPrefix("//") { return .refused }
        return .local(path: trimmed.removingPercentEncoding ?? trimmed)
    }

    /// The URL the page uses, or nil when nothing may be loaded (refused, or remote while not allowed).
    func pageURL(allowRemote: Bool) -> String? {
        switch self {
        case .local(let path):
            return "mdpreview-app://doc/image/local?p=" + URLScheme.percentEncodeQueryValue(path)
        case .remote(let url):
            guard allowRemote else { return nil }
            return "mdpreview-app://doc/image/remote?u=" + URLScheme.percentEncodeQueryValue(url.absoluteString)
        case .refused:
            return nil
        }
    }
}
