import MDPreviewCore

/// Makes text from a document safe to write to the terminal.
///
/// This is the single place that guarantees nothing from a document reaches the terminal as a
/// control sequence: every C0 and C1 control (including ESC, BEL and the single-byte CSI, OSC and
/// ST introducers) is neutralised before any document text is printed.
enum Sanitiser {
    /// The longest link destination accepted, in UTF-8 bytes after percent-encoding.
    /// The de facto limit across terminals is about 2,000 bytes.
    static let maximumLinkLength = 2_000

    private static let replacement: Unicode.Scalar = "\u{FFFD}"

    /// Makes document text safe to print.
    ///
    /// - Controls other than tab and newline (C0, DEL and C1) become U+FFFD.
    /// - Tab becomes four spaces; newline is kept for callers to split on; carriage return is removed.
    /// - U+2028 and U+2029 become a space.
    /// - Bidirectional embedding, override and isolate controls, and the left-to-right and
    ///   right-to-left marks, are removed.
    ///
    /// Which characters count is `ControlCharacters.contains`, shared with the window title.
    static func clean(_ text: String) -> String {
        var output = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\t": output.append(contentsOf: "    ".unicodeScalars)
            case "\n": output.append(scalar)
            case "\r": continue
            case "\u{2028}", "\u{2029}": output.append(" ")
            case _ where ControlCharacters.contains(scalar):
                // C0, DEL and C1 (general category Cc) show as U+FFFD; bidirectional formatting
                // characters have no look of their own, so they are dropped.
                if scalar.properties.generalCategory == .control { output.append(replacement) }
            default: output.append(scalar)
            }
        }
        return String(output)
    }

    /// A destination safe to place inside an OSC 8 hyperlink, or nil.
    ///
    /// Rejects empty destinations, any whitespace, any control or bidirectional character
    /// (`ControlCharacters.contains`) and anything over `maximumLinkLength` bytes. Non-ASCII
    /// characters are percent-encoded, because OSC 8 allows only bytes 32 to 126 in the URI.
    /// The scheme is not judged: the terminal decides what it will open.
    static func cleanLinkDestination(_ destination: String) -> String? {
        guard !destination.isEmpty else { return nil }
        var output = ""
        for scalar in destination.unicodeScalars {
            if ControlCharacters.contains(scalar) || scalar.properties.isWhitespace {
                return nil
            }
            if scalar.isASCII {
                output.unicodeScalars.append(scalar)
            } else {
                for byte in String(scalar).utf8 {
                    output += "%" + hexDigits(byte)
                }
            }
            if output.utf8.count > maximumLinkLength { return nil }
        }
        return output
    }

    private static func hexDigits(_ byte: UInt8) -> String {
        let digits = Array("0123456789ABCDEF")
        return String([digits[Int(byte >> 4)], digits[Int(byte & 0x0F)]])
    }
}
