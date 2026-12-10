import Testing
@testable import MDPreviewTerminal

@Suite("Style")
struct StyleTests {
    private let bold = Style(isBold: true)
    private let red = Style(foreground: .red)

    private func line(_ spans: (String, Style)...) -> StyledLine {
        StyledLine(spans: spans.map { Span(text: $0.0, style: $0.1) })
    }

    private func count(_ needle: String, in haystack: String) -> Int {
        haystack.components(separatedBy: needle).count - 1
    }

    // MARK: StyledLine

    @Test func widthAndPlainTextSpanAllSpans() {
        let styled = line(("a", .plain), ("界", bold), ("b", red))
        #expect(styled.displayWidth == 4)
        #expect(styled.plainText == "a界b")
    }

    @Test func truncatedKeepsWholeCharactersAndStyles() {
        let styled = line(("ab", bold), ("cd", red))
        let cut = styled.truncated(to: 3)
        #expect(cut == line(("ab", bold), ("c", red)))
        #expect(cut.displayWidth == 3)
    }

    @Test func truncatedDropsWideCharacterThatWouldStraddleTheLimit() {
        let styled = line(("a", .plain), ("界b", bold))
        let cut = styled.truncated(to: 2)
        #expect(cut.plainText == "a")
        #expect(cut.displayWidth == 1)
    }

    @Test func truncatedKeepsWideCharacterThatFitsExactly() {
        #expect(line(("a界b", .plain)).truncated(to: 3).plainText == "a界")
    }

    @Test func truncatedToZeroIsEmpty() {
        let cut = line(("abc", bold)).truncated(to: 0)
        #expect(cut.spans.isEmpty)
        #expect(cut.displayWidth == 0)
    }

    @Test func truncatedToMoreThanWidthIsUnchanged() {
        let styled = line(("ab", bold), ("界", red))
        #expect(styled.truncated(to: 10) == styled)
    }

    @Test func droppingFirstCellsKeepsStyles() {
        let styled = line(("ab", bold), ("cd", red))
        #expect(styled.droppingFirst(3) == line(("d", red)))
    }

    @Test func droppingHalfOfWideCharacterPadsWithSpace() {
        let styled = line(("界", bold), ("ab", red))
        let dropped = styled.droppingFirst(1)
        #expect(dropped.plainText == " ab")
        #expect(dropped.displayWidth == styled.displayWidth - 1)
        #expect(dropped == line((" ", bold), ("ab", red)))
    }

    @Test func droppingZeroIsUnchanged() {
        let styled = line(("ab", bold))
        #expect(styled.droppingFirst(0) == styled)
    }

    @Test func droppingEverythingIsEmpty() {
        #expect(line(("ab", bold)).droppingFirst(5).spans.isEmpty)
    }

    // MARK: ANSIEncoder

    private let encoder = ANSIEncoder(usesColour: true, usesHyperlinks: true)

    @Test func plainTextHasOnlyFinalReset() {
        #expect(encoder.encode(line(("hello", .plain))) == "hello\u{1B}[0m")
    }

    @Test func emptyLineIsJustReset() {
        #expect(encoder.encode(StyledLine(spans: [])) == "\u{1B}[0m")
    }

    @Test func boldRedEmitsBothCodes() {
        let output = encoder.encode(line(("x", Style(foreground: .red, isBold: true))))
        #expect(output == "\u{1B}[1;31mx\u{1B}[0m")
    }

    @Test func everyAttributeHasItsCode() {
        let style = Style(isBold: true, isDim: true, isItalic: true, isUnderlined: true,
                          isStruckThrough: true, isReversed: true)
        #expect(encoder.encode(line(("x", style))) == "\u{1B}[1;2;3;4;7;9mx\u{1B}[0m")
    }

    @Test func normalColoursUseThirtiesAndBrightColoursUseNineties() {
        let normal: [Colour] = [.black, .red, .green, .yellow, .blue, .magenta, .cyan, .white]
        let bright: [Colour] = [.brightBlack, .brightRed, .brightGreen, .brightYellow,
                                .brightBlue, .brightMagenta, .brightCyan, .brightWhite]
        for (index, colour) in normal.enumerated() {
            #expect(encoder.encode(line(("x", Style(foreground: colour)))) == "\u{1B}[\(30 + index)mx\u{1B}[0m")
        }
        for (index, colour) in bright.enumerated() {
            #expect(encoder.encode(line(("x", Style(foreground: colour)))) == "\u{1B}[\(90 + index)mx\u{1B}[0m")
        }
    }

    @Test func withoutColourTheColourCodeIsAbsentAndBoldRemains() {
        let plainEncoder = ANSIEncoder(usesColour: false, usesHyperlinks: true)
        let output = plainEncoder.encode(line(("x", Style(foreground: .brightRed, isBold: true))))
        #expect(output == "\u{1B}[1mx\u{1B}[0m")
    }

    @Test func colourOnlySpanWithoutColourIsPlain() {
        let plainEncoder = ANSIEncoder(usesColour: false, usesHyperlinks: false)
        #expect(plainEncoder.encode(line(("x", red))) == "x\u{1B}[0m")
    }

    @Test func linkEmitsOSC8WhenHyperlinksAreUsed() {
        let style = Style(link: "https://example.com/")
        let output = encoder.encode(line(("a", .plain), ("site", style), ("b", .plain)))
        #expect(output == "a\u{1B}]8;;https://example.com/\u{1B}\\site\u{1B}]8;;\u{1B}\\b\u{1B}[0m")
    }

    @Test func linkIsClosedAtEndOfLine() {
        let output = encoder.encode(line(("site", Style(link: "https://example.com/"))))
        #expect(output == "\u{1B}]8;;https://example.com/\u{1B}\\site\u{1B}]8;;\u{1B}\\\u{1B}[0m")
    }

    @Test func linkIsAbsentWhenHyperlinksAreNotUsed() {
        let noLinks = ANSIEncoder(usesColour: true, usesHyperlinks: false)
        let output = noLinks.encode(line(("site", Style(link: "https://example.com/"))))
        #expect(output == "site\u{1B}[0m")
        #expect(!output.contains("]8;"))
    }

    @Test(arguments: [
        "https://example.com/\u{1B}]0;pwned\u{07}",
        "https://example.com/\u{1B}\\",
        "https://example.com/\u{9C}",
        "https://example.com/a b",
        "",
    ])
    func unsafeLinkIsDroppedByEncoder(_ destination: String) {
        let output = encoder.encode(line(("site", Style(link: destination))))
        #expect(output == "site\u{1B}[0m")
    }

    @Test func adjacentEqualStylesEmitOneSetOfCodes() {
        let output = encoder.encode(line(("a", bold), ("b", bold), ("c", .plain)))
        #expect(output == "\u{1B}[1mab\u{1B}[0mc\u{1B}[0m")
        #expect(count("\u{1B}[1m", in: output) == 1)
    }

    @Test func adjacentSpansWithSameLinkOpenItOnce() {
        let style = Style(link: "https://example.com/")
        let output = encoder.encode(line(("a", style), ("b", style)))
        #expect(count("\u{1B}]8;;https://example.com/", in: output) == 1)
    }

    @Test func changingStyleResetsBeforeNewCodes() {
        let output = encoder.encode(line(("a", Style(isBold: true)), ("b", Style(isItalic: true))))
        #expect(output == "\u{1B}[1ma\u{1B}[0;3mb\u{1B}[0m")
    }

    @Test func truncatedToZeroDropsLeadingZeroWidthCharacter() {
        let styled = line(("\u{200B}abc", .plain))
        #expect(styled.truncated(to: 0) == StyledLine(spans: []))
        #expect(styled.truncated(to: -1) == StyledLine(spans: []))
    }

    @Test func encoderNeutralisesControlsLeftInSpanText() {
        let output = encoder.encode(line(("a\nb\u{1B}[2Jc\t\u{7F}\u{9B}d", .plain)))
        #expect(!output.unicodeScalars.contains("\n"))
        #expect(!output.unicodeScalars.contains("\t"))
        #expect(output == "a\u{FFFD}b\u{FFFD}[2Jc\u{FFFD}\u{FFFD}\u{FFFD}d\u{1B}[0m")
        // The only ESC left is the encoder's own final reset.
        #expect(count("\u{1B}", in: output) == 1)
    }

    // MARK: Palette

    /// Bright black is the background colour on Solarized-style schemes, so nothing may use it;
    /// what was bright black is dim, which follows the reader's own foreground colour.
    @Test func paletteUsesNoBrightBlack() {
        for style in Palette.allStyles {
            #expect(style.foreground != .brightBlack, "\(style)")
        }
        let dim = Style(isDim: true)
        #expect(Palette.rule == dim)
        #expect(Palette.quoteBar == dim)
        #expect(Palette.codeBar == dim)
        #expect(Palette.listMarker == dim)
        #expect(Palette.token(kind: "comment") == dim)
        #expect(Palette.token(kind: "meta") == dim)
        // `allStyles` reaches the token styles and every heading level too.
        #expect(Palette.allStyles.contains(Palette.token(kind: "keyword")))
        #expect(Palette.allStyles.contains(Palette.heading(level: 6)))
    }
}
