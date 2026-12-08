import Testing
@testable import MDPreviewTerminal

/// A small deterministic generator so the random-input test is reproducible.
private struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Parses "1B 5B 41" into bytes.
private func hex(_ text: String) -> [UInt8] {
    text.split(separator: " ").map { UInt8($0, radix: 16)! }
}

private func decode(_ text: String) -> [Key] {
    var decoder = KeyDecoder()
    return decoder.feed(hex(text))
}

@Suite("KeyDecoder")
struct KeyDecoderTests {
    @Test("Single keys", arguments: [
        ("09", Key.tab),
        ("1B 5B 5A", .backTab),
        ("0D", .enter),
        ("0A", .enter),
        ("7F", .backspace),
        ("08", .backspace),
        ("20", .character(" ")),
        ("61", .character("a")),
        ("7E", .character("~")),
        ("1B 5B 41", .up),
        ("1B 5B 42", .down),
        ("1B 5B 43", .right),
        ("1B 5B 44", .left),
        ("1B 4F 41", .up),
        ("1B 4F 42", .down),
        ("1B 4F 43", .right),
        ("1B 4F 44", .left),
        ("1B 5B 35 7E", .pageUp),
        ("1B 5B 36 7E", .pageDown),
        ("1B 5B 48", .home),
        ("1B 5B 31 7E", .home),
        ("1B 4F 48", .home),
        ("1B 5B 46", .end),
        ("1B 5B 34 7E", .end),
        ("1B 4F 46", .end),
        ("03", .control("c")),
        ("1A", .control("z")),
        ("0C", .control("l")),
        ("01", .control("a")),
        ("C3 A9", .character("é")),
        ("E2 82 AC", .character("€")),
        ("F0 9F 98 80", .character("😀")),
    ])
    func singleKey(bytes: String, expected: Key) {
        #expect(decode(bytes) == [expected])
    }

    @Test("C0 bytes with no meaning produce nothing", arguments: ["00", "1C", "1D", "1E", "1F"])
    func unmappedControls(bytes: String) {
        #expect(decode(bytes).isEmpty)
    }

    @Test func mouseDownIsZeroBased() {
        #expect(decode("1B 5B 3C 30 3B 31 30 3B 35 4D") == [.mouseDown(column: 9, row: 4)])
        #expect(decode("1B 5B 3C 30 3B 31 3B 31 4D") == [.mouseDown(column: 0, row: 0)])
    }

    @Test func mouseReleaseProducesNothing() {
        #expect(decode("1B 5B 3C 30 3B 31 30 3B 35 6D").isEmpty)
    }

    @Test func mouseWheel() {
        #expect(decode("1B 5B 3C 36 34 3B 31 30 3B 35 4D") == [.scrollUp])
        #expect(decode("1B 5B 3C 36 35 3B 31 30 3B 35 4D") == [.scrollDown])
    }

    @Test func mouseModifierBitsAreIgnored() {
        // 4 = shift, 8 = meta, 16 = control: "4;3;2M" is a shifted left click.
        #expect(decode("1B 5B 3C 34 3B 33 3B 32 4D") == [.mouseDown(column: 2, row: 1)])
        #expect(decode("1B 5B 3C 32 34 3B 33 3B 32 4D") == [.mouseDown(column: 2, row: 1)])
        // 68 = wheel up with shift.
        #expect(decode("1B 5B 3C 36 38 3B 31 3B 31 4D") == [.scrollUp])
    }

    @Test func otherMouseReportsProduceNothing() {
        #expect(decode("1B 5B 3C 31 3B 31 3B 31 4D").isEmpty)  // middle button
        #expect(decode("1B 5B 3C 32 3B 31 3B 31 4D").isEmpty)  // right button
        #expect(decode("1B 5B 3C 33 32 3B 31 3B 31 4D").isEmpty)  // left drag (motion)
        #expect(decode("1B 5B 3C 33 35 3B 31 3B 31 4D").isEmpty)  // motion, no button
    }

    @Test func malformedMouseReportsProduceNothing() {
        #expect(decode("1B 5B 3C 30 3B 31 4D").isEmpty)  // two fields
        #expect(decode("1B 5B 3C 30 3B 30 3B 30 4D").isEmpty)  // 1-based, so zero is invalid
        #expect(decode("1B 5B 3C 30 3B 3B 31 4D").isEmpty)  // empty field
        #expect(decode("1B 5B 3C 30 3B 31 3B 31 3B 31 4D").isEmpty)  // four fields
    }

    @Test func mouseReportDoesNotSwallowFollowingKeys() {
        #expect(decode("1B 5B 3C 30 3B 31 3B 31 4D 61") == [.mouseDown(column: 0, row: 0), .character("a")])
    }

    @Test func sequenceSplitAcrossFeeds() {
        var decoder = KeyDecoder()
        #expect(decoder.feed(hex("1B")).isEmpty)
        #expect(decoder.feed(hex("5B 41")) == [.up])
        #expect(decoder.flush().isEmpty)
    }

    @Test func everySplitPointGivesTheSameKeys() {
        let input = hex("1B 5B 41 C3 A9 1B 5B 3C 30 3B 32 3B 33 4D 1B 4F 48 F0 9F 98 80 1B 5B 35 7E")
        let expected = decode("1B 5B 41 C3 A9 1B 5B 3C 30 3B 32 3B 33 4D 1B 4F 48 F0 9F 98 80 1B 5B 35 7E")
        #expect(expected == [.up, .character("é"), .mouseDown(column: 1, row: 2), .home, .character("😀"), .pageUp])
        for split in 0...input.count {
            var decoder = KeyDecoder()
            let keys = decoder.feed(Array(input[..<split])) + decoder.feed(Array(input[split...]))
            #expect(keys == expected, "split at \(split)")
        }
    }

    @Test func utf8SplitAcrossFeeds() {
        var decoder = KeyDecoder()
        #expect(decoder.feed(hex("F0 9F")).isEmpty)
        #expect(decoder.feed(hex("98")).isEmpty)
        #expect(decoder.feed(hex("80")) == [.character("😀")])
    }

    @Test func loneEscapeNeedsFlush() {
        var decoder = KeyDecoder()
        #expect(decoder.feed(hex("1B")).isEmpty)
        #expect(decoder.flush() == [.escape])
        #expect(decoder.flush().isEmpty)
        #expect(decoder.feed(hex("61")) == [.character("a")])
    }

    @Test func escapeThenArrow() {
        #expect(decode("1B 1B 5B 41") == [.escape, .up])
    }

    @Test func escapeFollowedByUnknownByteGivesEscapeThenKey() {
        #expect(decode("1B 78") == [.escape, .character("x")])  // Alt-x
        #expect(decode("1B 0D") == [.escape, .enter])
        #expect(decode("1B C3 A9") == [.escape, .character("é")])
    }

    @Test func flushDropsHalfReceivedSequences() {
        var decoder = KeyDecoder()
        #expect(decoder.feed(hex("1B 5B 31")).isEmpty)
        #expect(decoder.flush().isEmpty)
        #expect(decoder.feed(hex("61")) == [.character("a")])
        #expect(decoder.feed(hex("E2 82")).isEmpty)
        #expect(decoder.flush().isEmpty)
        #expect(decoder.feed(hex("62")) == [.character("b")])
    }

    @Test func unknownCSISequencesAreConsumedWhole() {
        #expect(decode("1B 5B 32 30 31 7E").isEmpty)  // bracketed paste end, with no start
        #expect(decode("1B 5B 31 3B 35 41").isEmpty)  // Ctrl-Up
        #expect(decode("1B 5B 32 7E 61") == [.character("a")])  // Insert, then a
    }

    @Test func unknownSS3SequencesAreConsumed() {
        #expect(decode("1B 4F 50 61") == [.character("a")])  // F1, then a
    }

    @Test func ss3FollowedByAControlByteKeepsTheControl() {
        var decoder = KeyDecoder()
        #expect(decoder.feed([0x1B, 0x4F, 0x03]) == [.escape, .character("O"), .control("c")])
    }

    @Test func ss3CutShortByAnotherByteGivesEscapeAndO() {
        #expect(decode("1B 4F 1B 5B 41") == [.escape, .character("O"), .up])  // a new sequence
        #expect(decode("1B 4F 20") == [.escape, .character("O"), .character(" ")])  // Alt-O, then Space
        #expect(decode("1B 4F C3 A9") == [.escape, .character("O"), .character("é")])
    }

    @Test func rxvtHomeAndEndAreDecoded() {
        var decoder = KeyDecoder()
        #expect(decoder.feed(Array("\u{1B}[7~\u{1B}[8~".utf8)) == [.home, .end])
    }

    @Test func overlongCSIIsAbandoned() {
        let digits = String(repeating: "31 ", count: 70)
        #expect(decode("1B 5B \(digits)41").isEmpty)
        #expect(decode("1B 5B \(digits)41 61") == [.character("a")])
        // Still abandoned when the bytes arrive in pieces.
        var decoder = KeyDecoder()
        #expect(decoder.feed(hex("1B 5B")).isEmpty)
        #expect(decoder.feed(hex(digits)).isEmpty)
        #expect(decoder.feed(hex("41 62")) == [.character("b")])
    }

    @Test func csiJustUnderTheLimitStillDecodes() {
        let digits = String(repeating: "30 ", count: 62)
        #expect(decode("1B 5B \(digits)7E").isEmpty)  // Complete but unknown.
        #expect(decode("1B 5B \(digits)7E 61") == [.character("a")])
    }

    @Test func escapeInsideCSIStartsANewSequence() {
        #expect(decode("1B 5B 31 1B 5B 41") == [.up])
    }

    @Test func controlByteInsideCSIAbandonsItAndIsHandled() {
        #expect(decode("1B 5B 31 03") == [.control("c")])
    }

    @Test("Invalid UTF-8 produces nothing and does not stall", arguments: [
        ("80", []),  // stray continuation
        ("C0 80", []),  // overlong
        ("C1 BF", []),
        ("FF", []),
        ("F5 80 80 80", []),
        ("E0 80 80", []),  // overlong
        ("ED A0 80", []),  // surrogate
        ("C3 61", [Key.character("a")]),  // truncated, then a valid byte
        ("E2 82 61", [.character("a")]),
        ("F0 9F 98 61", [.character("a")]),
        ("C3 1B 5B 41", [.up]),  // truncated, then a sequence
        ("C2 80", []),  // C1 control character
    ])
    func invalidUTF8(bytes: String, expected: [Key]) {
        #expect(decode(bytes) == expected)
    }

    @Test func invalidUTF8DoesNotStallLaterInput() {
        var decoder = KeyDecoder()
        _ = decoder.feed(hex("FF F0 9F C3"))
        #expect(decoder.feed(hex("61 1B 5B 42")) == [.character("a"), .down])
    }

    @Test func randomBytesNeverTrap() {
        var generator = SplitMix64(state: 0xD1CE_F00D)
        var decoder = KeyDecoder()
        var bytes: [UInt8] = []
        for _ in 0..<10_000 { bytes.append(UInt8.random(in: 0...255, using: &generator)) }
        var index = 0
        while index < bytes.count {
            let length = Int.random(in: 1...37, using: &generator)
            let end = min(index + length, bytes.count)
            _ = decoder.feed(Array(bytes[index..<end]))
            if Int.random(in: 0..<10, using: &generator) == 0 { _ = decoder.flush() }
            index = end
        }
        // The decoder still works afterwards.
        _ = decoder.flush()
        #expect(decoder.feed(hex("61")) == [.character("a")])
    }

    @Test func randomEscapeHeavyBytesNeverTrap() {
        var generator = SplitMix64(state: 42)
        let alphabet: [UInt8] = [0x1B, 0x5B, 0x4F, 0x3C, 0x3B, 0x30, 0x31, 0x36, 0x34, 0x35, 0x4D, 0x6D, 0x7E, 0x41, 0xC3, 0xA9]
        var decoder = KeyDecoder()
        for _ in 0..<10_000 {
            let byte = alphabet.randomElement(using: &generator)!
            _ = decoder.feed([byte])
        }
        _ = decoder.flush()
        #expect(decoder.feed(hex("61")) == [.character("a")])
    }

    // MARK: Bracketed paste

    private static let pasteStart = Array("\u{1B}[200~".utf8)
    private static let pasteEnd = Array("\u{1B}[201~".utf8)

    @Test func aBracketedPasteIsOneKey() {
        var decoder = KeyDecoder()
        let keys = decoder.feed(Self.pasteStart + Array("  q\r\nc é".utf8) + Self.pasteEnd + Array("j".utf8))
        #expect(keys == [.paste("  q\r\nc é"), .character("j")])
    }

    @Test func aPasteSplitAtEveryPointIsStillOneKey() {
        let input = Array("a".utf8) + Self.pasteStart + Array("x 1\u{1B}[20y~".utf8) + Self.pasteEnd + Array("b".utf8)
        let expected: [Key] = [.character("a"), .paste("x 1\u{1B}[20y~"), .character("b")]
        for split in 0...input.count {
            var decoder = KeyDecoder()
            let keys = decoder.feed(Array(input[..<split])) + decoder.feed(Array(input[split...]))
            #expect(keys == expected, "split at \(split)")
        }
    }

    @Test func escapeSequencesInsideAPasteAreText() {
        var decoder = KeyDecoder()
        let inner = "\u{1B}[A\u{1B}[<0;5;3M\u{1B}[200~\u{1B}"
        #expect(decoder.feed(Self.pasteStart + Array(inner.utf8) + Self.pasteEnd) == [.paste(inner)])
    }

    @Test func anUnterminatedPasteIsAbandonedByFlush() {
        var decoder = KeyDecoder()
        #expect(decoder.feed(Self.pasteStart + Array(" q".utf8)).isEmpty)
        #expect(decoder.isInPaste)
        #expect(decoder.flush().isEmpty)
        #expect(!decoder.isInPaste)
        #expect(decoder.feed(Array("j".utf8)) == [.character("j")])
    }

    @Test func aPasteOverTheBoundKeepsTheFirst64KiBAndStillEndsAtItsMarker() {
        var decoder = KeyDecoder()
        let long = [UInt8](repeating: 0x61, count: KeyDecoder.maximumPasteBytes + 1_000)
        var keys = decoder.feed(Self.pasteStart)
        for start in stride(from: 0, to: long.count, by: 4_096) {
            keys += decoder.feed(Array(long[start..<min(start + 4_096, long.count)]))
        }
        keys += decoder.feed(Self.pasteEnd + Array("j".utf8))
        #expect(KeyDecoder.maximumPasteBytes == 65_536)
        #expect(keys == [.paste(String(repeating: "a", count: 65_536)), .character("j")])
    }

    @Test func escapeDelayIsFiftyMilliseconds() {
        #expect(KeyDecoder.escapeDelay == .milliseconds(50))
    }
}
