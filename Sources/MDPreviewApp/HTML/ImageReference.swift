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

/// Scheme detection shared by image sources and link targets.
enum URLScheme {
    /// Removes ASCII whitespace and control characters everywhere. A browser's URL parser drops
    /// tab and newline anywhere and C0 controls and spaces at the ends, so a scheme it would see
    /// is always visible here too.
    static func compacted(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in s.unicodeScalars where scalar.value > 0x20 && scalar.value != 0x7F {
            out.append(scalar)
        }
        return String(out)
    }

    /// Removes C0 controls and spaces from both ends.
    static func trimmed(_ s: String) -> String {
        let scalars = s.unicodeScalars
        guard let first = scalars.firstIndex(where: { $0.value > 0x20 }),
            let last = scalars.lastIndex(where: { $0.value > 0x20 })
        else { return "" }
        return String(scalars[first...last])
    }

    /// The lower-cased scheme when `s` begins with one (`ALPHA *(ALPHA / DIGIT / "+" / "-" / ".") ":"`).
    static func leadingScheme(of s: String) -> String? {
        var scheme = ""
        for scalar in s.unicodeScalars {
            if scalar == ":" { return scheme.isEmpty ? nil : scheme.lowercased() }
            let isAlpha = (scalar >= "a" && scalar <= "z") || (scalar >= "A" && scalar <= "Z")
            let isOther = (scalar >= "0" && scalar <= "9") || scalar == "+" || scalar == "-" || scalar == "."
            guard isAlpha || (!scheme.isEmpty && isOther) else { return nil }
            scheme.unicodeScalars.append(scalar)
        }
        return nil
    }

    /// Percent-encodes every UTF-8 byte except the unreserved characters `A–Z a–z 0–9 - . _ ~`.
    static func percentEncodeQueryValue(_ s: String) -> String {
        let hex = Array("0123456789ABCDEF".unicodeScalars)
        var out = String.UnicodeScalarView()
        for byte in s.utf8 {
            let isUnreserved = (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
                || (byte >= 0x30 && byte <= 0x39) || byte == 0x2D || byte == 0x2E || byte == 0x5F || byte == 0x7E
            if isUnreserved {
                out.append(Unicode.Scalar(byte))
            } else {
                out.append("%")
                out.append(hex[Int(byte >> 4)])
                out.append(hex[Int(byte & 0x0F)])
            }
        }
        return String(out)
    }
}
