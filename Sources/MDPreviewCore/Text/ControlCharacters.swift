/// The one definition of the characters that must never reach a terminal, a window title, an
/// overlay or a log as they are: they could start a control sequence, or reorder the text shown.
public enum ControlCharacters {
    /// Whether `scalar` is a control or a bidirectional formatting character:
    /// - C0 controls (U+0000–U+001F), DEL (U+007F) and C1 controls (U+0080–U+009F);
    /// - the line and paragraph separators U+2028 and U+2029;
    /// - the embedding and override controls U+202A–U+202E and the isolates U+2066–U+2069;
    /// - the left-to-right and right-to-left marks U+200E and U+200F, and the Arabic letter mark U+061C.
    public static func contains(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00...0x1F, 0x7F...0x9F, 0x2028, 0x2029, 0x202A...0x202E, 0x2066...0x2069, 0x200E, 0x200F, 0x061C: true
        default: false
        }
    }

    /// `text` fit to show in the app's own chrome (a sidebar row, a print job's title): the
    /// characters above are taken out, and those that separate words (a tab, a line break, a line
    /// or paragraph separator) become a space so the words on either side stay apart. Nothing else
    /// changes; trimming and any placeholder for an empty result are the caller's.
    public static func neutralised(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if !contains(scalar) {
                scalars.append(scalar)
            } else if scalar.properties.isWhitespace {
                scalars.append(" ")
            }
        }
        return String(scalars)
    }
}
