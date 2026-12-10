import Testing
import MDPreviewCore

@Suite struct ControlCharactersTests {
    @Test func everyControlAndBidirectionalCharacterIsIncluded() {
        let ranges: [ClosedRange<UInt32>] = [
            0x00...0x1F, 0x7F...0x9F, 0x2028...0x2029, 0x202A...0x202E, 0x2066...0x2069, 0x200E...0x200F, 0x061C...0x061C,
        ]
        for range in ranges {
            for value in range {
                #expect(ControlCharacters.contains(Unicode.Scalar(value)!), "U+\(String(value, radix: 16))")
            }
        }
    }

    @Test(arguments: ["a", " ", "~", "\u{A0}", "é", "界", "😀", "\u{200B}", "\u{200D}", "\u{2027}", "\u{202F}", "\u{2065}", "\u{206A}"])
    func ordinaryCharactersAreNot(_ text: String) {
        #expect(!ControlCharacters.contains(text.unicodeScalars.first!))
    }

    /// Text for the app's own chrome (a sidebar row, a print title): the characters out, those that
    /// separate words (a tab, a line separator) becoming a space; everything else as it was.
    @Test(arguments: [
        ("plain", "plain"), ("tab\there", "tab here"), ("bell\u{07}ring", "bellring"), ("rtl\u{202E}gpj", "rtlgpj"),
        ("line\u{2028}break", "line break"), ("new\nline", "new line"), ("é 界 😀", "é 界 😀"), ("\u{07}\u{1B}", ""),
    ])
    func neutralisedTakesTheCharactersOut(_ text: String, _ expected: String) {
        #expect(ControlCharacters.neutralised(text) == expected)
    }
}
