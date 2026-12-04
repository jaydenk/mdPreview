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
