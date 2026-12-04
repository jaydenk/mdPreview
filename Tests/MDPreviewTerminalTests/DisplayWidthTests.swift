import Testing
@testable import MDPreviewTerminal

@Suite("DisplayWidth")
struct DisplayWidthTests {
    @Test func asciiLetterIsOneCell() {
        #expect(Character("a").displayWidth == 1)
    }

    @Test func precomposedAccentIsOneCell() {
        #expect(Character("\u{E9}").displayWidth == 1)
    }

    @Test func decomposedAccentIsOneCell() {
        let character = Character("e\u{0301}")
        #expect(character.unicodeScalars.count == 2)
        #expect(character.displayWidth == 1)
    }

    @Test(arguments: ["界", "한", "\u{FF21}"])
    func wideCharactersAreTwoCells(_ text: String) {
        #expect(Character(text).displayWidth == 2)
    }

    /// Tangut, its components and supplement (U+17000–U+18AFF), the Kana Supplement and
    /// Extended-A (U+1B000–U+1B16F), and the vertical forms (U+FE10–U+FE19), each at both ends.
    @Test(arguments: [0x17000, 0x187F7, 0x18800, 0x18AFF, 0x1B000, 0x1B001, 0x1B11F, 0x1B16F, 0xFE10, 0xFE19] as [UInt32])
    func tangutKanaSupplementAndVerticalFormsAreTwoCells(_ value: UInt32) throws {
        let scalar = try #require(Unicode.Scalar(value))
        #expect(Character(scalar).displayWidth == 2, "U+\(String(value, radix: 16, uppercase: true))")
    }

    /// U+FE1A follows the vertical forms and is unassigned. (The code points just outside the
    /// other ranges, such as Khitan, Kana Extended-B and Nüshu, are wide in their own right.)
    @Test(arguments: [0xFE1A] as [UInt32])
    func codePointsJustOutsideThoseRangesAreNotTwoCells(_ value: UInt32) throws {
        let scalar = try #require(Unicode.Scalar(value))
        #expect(Character(scalar).displayWidth < 2, "U+\(String(value, radix: 16, uppercase: true))")
    }

    @Test func emojiIsTwoCells() {
        #expect(Character("😀").displayWidth == 2)
    }

    @Test func zeroWidthJoinedFamilyIsTwoCells() {
        let family = Character("\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}")
        #expect(family.displayWidth == 2)
    }

    @Test func heartWithEmojiVariationSelectorIsTwoCells() {
        #expect(Character("\u{2764}\u{FE0F}").displayWidth == 2)
    }

    @Test func heartWithoutVariationSelectorIsOneCell() {
        #expect(Character("\u{2764}").displayWidth == 1)
    }

    @Test func flagIsTwoCells() {
        #expect(Character("🇦🇺").displayWidth == 2)
    }

    @Test func skinToneModifierIsTwoCells() {
        #expect(Character("\u{1F44D}\u{1F3FD}").displayWidth == 2)
    }

    @Test func keycapIsTwoCells() {
        let keycap = Character("1\u{FE0F}\u{20E3}")
        #expect(keycap.unicodeScalars.count == 3)
        #expect(keycap.displayWidth == 2)
    }

    @Test func zeroWidthSpaceAloneIsZeroCells() {
        #expect(Character("\u{200B}").displayWidth == 0)
    }

    @Test func loneCombiningMarkIsZeroCells() {
        #expect(Character("\u{0301}").displayWidth == 0)
    }

    @Test func stringWidthSumsCharacters() {
        #expect("a界b".displayWidth == 4)
        #expect("".displayWidth == 0)
        #expect("a界b".dropFirst().displayWidth == 3)
    }
}
