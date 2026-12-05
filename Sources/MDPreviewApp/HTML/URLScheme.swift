import Foundation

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
