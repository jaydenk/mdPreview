import Testing
@testable import MDPreviewTerminal

@Suite("Sanitiser")
struct SanitiserTests {
    private static let replacement = "\u{FFFD}"

    // MARK: clean

    @Test func escapeBellBackspaceAndDeleteBecomeReplacementCharacters() {
        #expect(Sanitiser.clean("a\u{1B}b\u{07}c\u{08}d\u{7F}e") == "a\u{FFFD}b\u{FFFD}c\u{FFFD}d\u{FFFD}e")
    }

    @Test func everyOtherC0ControlBecomesReplacementCharacter() {
        for value in UInt32(0x00)...0x1F where value != 0x09 && value != 0x0A && value != 0x0D {
            let scalar = Unicode.Scalar(value)!
            #expect(Sanitiser.clean("x\(Character(scalar))y") == "x\(Self.replacement)y", "U+\(String(value, radix: 16))")
        }
    }

    @Test func everyC1ControlBecomesReplacementCharacter() {
        for value in UInt32(0x80)...0x9F {
            let scalar = Unicode.Scalar(value)!
            #expect(Sanitiser.clean("x\(Character(scalar))y") == "x\(Self.replacement)y", "U+\(String(value, radix: 16))")
        }
    }

    @Test func tabBecomesFourSpaces() {
        #expect(Sanitiser.clean("a\tb") == "a    b")
    }

    @Test func newlineIsKept() {
        #expect(Sanitiser.clean("a\nb") == "a\nb")
    }

    @Test func carriageReturnIsRemoved() {
        #expect(Sanitiser.clean("a\rb") == "ab")
        #expect(Sanitiser.clean("a\r\nb") == "a\nb")
    }

    @Test func lineAndParagraphSeparatorsBecomeSpaces() {
        #expect(Sanitiser.clean("a\u{2028}b\u{2029}c") == "a b c")
    }

    @Test func bidirectionalControlsAndMarksAreRemoved() {
        let controls: [UInt32] = [
            0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069, 0x200E, 0x200F, 0x061C,
        ]
        for value in controls {
            let scalar = Unicode.Scalar(value)!
            #expect(Sanitiser.clean("x\(Character(scalar))y") == "xy", "U+\(String(value, radix: 16))")
        }
    }

    @Test(arguments: ["Plain text, with punctuation!", "界 한 Ａ", "😀 🇦🇺 \u{2764}\u{FE0F} e\u{0301}", ""])
    func ordinaryTextIsUnchanged(_ text: String) {
        #expect(Sanitiser.clean(text) == text)
    }

    @Test func escapeSequencesAreNeutralised() {
        let cleaned = Sanitiser.clean("\u{1B}[2J\u{1B}]0;x\u{07}")
        #expect(!cleaned.unicodeScalars.contains("\u{1B}"))
        #expect(!cleaned.unicodeScalars.contains("\u{07}"))
        #expect(cleaned == "\u{FFFD}[2J\u{FFFD}]0;x\u{FFFD}")
    }

    @Test func singleByteControlSequenceIntroducersAreNeutralised() {
        let cleaned = Sanitiser.clean("\u{9B}2J\u{9D}0;x\u{9C}")
        #expect(cleaned == "\u{FFFD}2J\u{FFFD}0;x\u{FFFD}")
    }

    // MARK: cleanLinkDestination

    @Test func ordinaryDestinationIsUnchanged() {
        #expect(Sanitiser.cleanLinkDestination("https://example.com/a?b=c") == "https://example.com/a?b=c")
    }

    @Test func javascriptSchemeIsPassedThrough() {
        #expect(Sanitiser.cleanLinkDestination("javascript:alert(1)") == "javascript:alert(1)")
    }

    @Test(arguments: [
        "https://example.com/\u{1B}",
        "https://example.com/\u{1B}\\x",
        "https://example.com/\u{07}",
        "https://example.com/a b",
        "https://example.com/\t",
        "https://example.com/\n",
        "https://example.com/\r",
        "https://example.com/\u{7F}",
        "https://example.com/\u{9C}",
        "https://example.com/\u{9D}",
        "https://example.com/\u{85}",
        "https://example.com/\u{2028}",
        "https://example.com/\u{2029}",
        "https://example.com/\u{202E}",
        "https://example.com/\u{2066}",
        "https://example.com/\u{200F}",
        "",
    ])
    func unsafeDestinationIsRejected(_ destination: String) {
        #expect(Sanitiser.cleanLinkDestination(destination) == nil)
    }

    @Test func everyControlCharacterIsRejected() {
        let controls = Array(UInt32(0x00)...0x1F) + [0x7F] + Array(UInt32(0x80)...0x9F)
        for value in controls {
            let scalar = Unicode.Scalar(value)!
            #expect(Sanitiser.cleanLinkDestination("https://e.com/\(Character(scalar))") == nil, "U+\(String(value, radix: 16))")
        }
    }

    @Test func destinationLongerThanTwoThousandBytesIsRejected() {
        let prefix = "https://e.com/"
        let atLimit = prefix + String(repeating: "a", count: 2_000 - prefix.utf8.count)
        #expect(Sanitiser.cleanLinkDestination(atLimit) == atLimit)
        #expect(Sanitiser.cleanLinkDestination(atLimit + "a") == nil)
    }

    @Test func nonASCIICharactersArePercentEncoded() {
        #expect(Sanitiser.cleanLinkDestination("https://e.com/café") == "https://e.com/caf%C3%A9")
    }

    @Test func percentEncodedLengthCountsTowardsLimit() {
        let prefix = "https://e.com/"
        let destination = prefix + String(repeating: "é", count: (2_000 - prefix.utf8.count) / 2)
        #expect(destination.utf8.count <= 2_000)
        #expect(Sanitiser.cleanLinkDestination(destination) == nil)
    }
}
