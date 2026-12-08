import Foundation
import MDPreviewCore
import Testing
@testable import MDPreviewTerminal

private func layOut(_ markdown: String, width: Int, highlights: [Int: [HighlightToken]]) -> LaidOutDocument {
    DocumentLayout.layOut(MarkdownParser.parse(Data(markdown.utf8)), options: LayoutOptions(width: width),
                          highlights: highlights)
}

/// Tokens that cut `text` every `size` scalars, alternating keyword and nil. Cuts can fall
/// inside a grapheme cluster.
private func chopped(_ text: String, every size: Int) -> [HighlightToken] {
    var tokens: [HighlightToken] = []
    var piece = String.UnicodeScalarView()
    for scalar in text.unicodeScalars {
        piece.append(scalar)
        if piece.count == size {
            tokens.append(HighlightToken(kind: tokens.count.isMultiple(of: 2) ? "keyword" : nil, text: String(piece)))
            piece = String.UnicodeScalarView()
        }
    }
    if !piece.isEmpty {
        tokens.append(HighlightToken(kind: tokens.count.isMultiple(of: 2) ? "keyword" : nil, text: String(piece)))
    }
    return tokens
}

@Suite("Highlight")
struct HighlightTests {
    // MARK: Palette

    @Test func paletteMapsKindsToTheTerminalsColours() {
        let expected: [(String, Style)] = [
            ("keyword", Style(foreground: .magenta)), ("string", Style(foreground: .green)),
            ("comment", Style(isDim: true)),
            ("number", Style(foreground: .yellow)), ("literal", Style(foreground: .yellow)),
            ("title", Style(foreground: .blue)), ("title.function", Style(foreground: .blue)),
            ("type", Style(foreground: .cyan)), ("built_in", Style(foreground: .cyan)),
            ("title.class", Style(foreground: .cyan)), ("attr", Style(foreground: .cyan)),
            ("attribute", Style(foreground: .cyan)), ("variable", Style(foreground: .cyan)),
            ("meta", Style(isDim: true)), ("deletion", Style(foreground: .red)),
            ("addition", Style(foreground: .green)),
        ]
        for (kind, style) in expected {
            #expect(Palette.token(kind: kind) == style, "\(kind)")
        }
        #expect(Palette.token(kind: nil) == .plain)
        #expect(Palette.token(kind: "no-such-kind") == .plain)
        #expect(Palette.token(kind: "no-such-kind.sub") == .plain)
    }

    @Test func dottedKindFallsBackToItsFirstComponent() {
        #expect(Palette.token(kind: "string.special") == Style(foreground: .green))
        #expect(Palette.token(kind: "keyword.control.flow") == Style(foreground: .magenta))
    }

    // MARK: Layout

    private static let sample = "```swift\nlet x = \"hi\" // note\nfunc go() {}\n```"
    private static let sampleText = "let x = \"hi\" // note\nfunc go() {}\n"

    @Test func tokensColourSpansAndLeaveTextAndWrappingUnchanged() {
        let tokens = [
            HighlightToken(kind: "keyword", text: "let"), HighlightToken(kind: nil, text: " x = "),
            HighlightToken(kind: "string", text: "\"hi\""), HighlightToken(kind: nil, text: " "),
            HighlightToken(kind: "comment", text: "// note"), HighlightToken(kind: nil, text: "\n"),
            HighlightToken(kind: "keyword", text: "func"), HighlightToken(kind: nil, text: " go() {}\n"),
        ]
        for width in [8, 14, 40] {
            let plain = layOut(Self.sample, width: width)
            let coloured = layOut(Self.sample, width: width, highlights: [0: tokens])
            #expect(plain.lines.map(\.content.plainText) == coloured.lines.map(\.content.plainText))
            #expect(plain.lines.map(\.codeBlock) == coloured.lines.map(\.codeBlock))
            #expect(plain.codeBlocks == coloured.codeBlocks)
        }
        #expect(styledSnapshot(Self.sample, width: 40) == "[d]│ [/]let x = \"hi\" // note\n[d]│ [/]func go() {}")
        let styled = layOut(Self.sample, width: 40, highlights: [0: tokens]).lines.map { styledText($0.content) }
        #expect(styled == [
            "[d]│ [/][magenta]let[/] x = [green]\"hi\"[/] [d]// note[/]",
            "[d]│ [/][magenta]func[/] go() {}",
        ])
    }

    @Test func tokenSpanningNewlinesIsSplitAcrossLinesInItsStyle() {
        let markdown = "```\n/* a\nb */ x\n```"
        let tokens = [HighlightToken(kind: "comment", text: "/* a\nb */"), HighlightToken(kind: nil, text: " x\n")]
        let lines = layOut(markdown, width: 20, highlights: [0: tokens]).lines.map { styledText($0.content) }
        #expect(lines == ["[d]│ [/][d]/* a[/]", "[d]│ [/][d]b */[/] x"])
    }

    @Test func tokensThatDifferFromTheBlockTextAreIgnored() {
        let markdown = "```swift\nlet x\n```"
        let wrong = [HighlightToken(kind: "keyword", text: "let y\n")]
        let short = [HighlightToken(kind: "keyword", text: "let x")]
        for tokens in [wrong, short] {
            #expect(layOut(markdown, width: 20, highlights: [0: tokens]) == layOut(markdown, width: 20))
        }
    }

    @Test func tokensThatAreOnlyCanonicallyEquivalentToTheBlockTextAreIgnored() {
        // "e" and a combining acute accent in the block; a precomposed "é" in the tokens. Equal as
        // Strings, but not the same scalars, so the code would not be shown as written.
        let markdown = "```swift\nlet cafe\u{301}\n```"
        let tokens = [HighlightToken(kind: "keyword", text: "let caf\u{E9}\n")]
        #expect("let cafe\u{301}\n" == tokens[0].text)
        #expect(layOut(markdown, width: 20, highlights: [0: tokens]) == layOut(markdown, width: 20))
    }

    @Test func highlightsForOtherBlockIndicesDoNotApply() {
        let markdown = "```\na\n```\n\n```\nb\n```"
        let tokens = [HighlightToken(kind: "keyword", text: "b\n")]
        let lines = layOut(markdown, width: 20, highlights: [1: tokens]).lines.map { styledText($0.content) }
        #expect(lines.first == "[d]│ [/]a")
        #expect(lines.last == "[d]│ [/][magenta]b[/]")
    }

    @Test func tokenTextIsSanitised() {
        let tokens = [HighlightToken(kind: "string", text: "a\u{1B}[31m\tb\n")]
        let document = layOut("```\na\u{1B}[31m\tb\n```", width: 30, highlights: [0: tokens])
        let spans = document.lines.flatMap(\.content.spans)
        #expect(spans.allSatisfy { !$0.text.unicodeScalars.contains("\u{1B}") })
        #expect(document.lines.map(\.content.plainText) == ["│ a\u{FFFD}[31m    b"])
        #expect(spans.contains { $0.style == Style(foreground: .green) })
    }

    @Test func clusterTakesTheStyleOfTheTokenHoldingItsFirstScalar() {
        // "e" + combining acute, with the token boundary between them.
        let text = "e\u{301}x\n"
        let tokens = [HighlightToken(kind: "keyword", text: "e"), HighlightToken(kind: "string", text: "\u{301}x\n")]
        let document = layOut("```\n" + text + "```", width: 20, highlights: [0: tokens])
        let spans = document.lines[0].content.spans
        #expect(spans.map(\.text) == ["│ ", "e\u{301}", "x"])
        #expect(spans[1].style == Style(foreground: .magenta))
        #expect(spans[2].style == Style(foreground: .green))
    }

    @Test(arguments: fixtureNames, [1, 2, 3, 7, 10, 20, 40, 60, 100, 150])
    func highlightedFixturesKeepTheLayoutInvariants(name: String, width: Int) throws {
        let markdown = try fixture(name)
        let parsed = MarkdownParser.parse(Data(markdown.utf8))
        let plain = DocumentLayout.layOut(parsed, options: LayoutOptions(width: width))
        var highlights: [Int: [HighlightToken]] = [:]
        for (index, block) in plain.codeBlocks.enumerated() {
            highlights[index] = chopped(block.text, every: 3)
        }
        let coloured = DocumentLayout.layOut(parsed, options: LayoutOptions(width: width), highlights: highlights)
        #expect(coloured.lines.map(\.content.plainText) == plain.lines.map(\.content.plainText))
        #expect(coloured.lines.map(\.codeBlock) == plain.lines.map(\.codeBlock))
        for line in coloured.lines {
            #expect(line.content.displayWidth == line.content.plainText.displayWidth)
            for span in line.content.spans {
                #expect(!span.text.unicodeScalars.contains("\n"))
            }
        }
        if !plain.codeBlocks.isEmpty, width >= 20 {
            #expect(coloured.lines.contains { line in line.content.spans.contains { $0.style.foreground == .magenta } })
        }
    }

    // MARK: Cache

    @Test func cacheDropsTheOldestEntryPastItsLimit() {
        var cache = HighlightCache(limit: 3)
        for index in 0..<4 {
            cache.insert([HighlightToken(kind: nil, text: "\(index)")], language: "swift", text: "code \(index)")
        }
        #expect(cache.tokens(language: "swift", text: "code 0") == nil)
        #expect(cache.tokens(language: "swift", text: "code 1") != nil)
        #expect(cache.tokens(language: "swift", text: "code 3") != nil)
        #expect(cache.count == 3)
    }

    @Test func cacheKeyIsTheLanguageTagAsWrittenPlusTheText() {
        var cache = HighlightCache(limit: 10)
        cache.insert([], language: "swift", text: "x")
        #expect(cache.tokens(language: "swift", text: "x") != nil)
        #expect(cache.tokens(language: "Swift", text: "x") == nil)
        #expect(cache.tokens(language: "swift", text: "y") == nil)
        cache.insert([HighlightToken(kind: nil, text: "x")], language: "swift", text: "x")
        #expect(cache.count == 1)
    }

    // MARK: Store

    @MainActor
    private final class Updates {
        var count = 0
        func wait(for target: Int, timeout: Duration = .seconds(10)) async -> Bool {
            let deadline = ContinuousClock.now + timeout
            while count < target, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
            return count >= target
        }
    }

    @MainActor @Test func requestHighlightsABlockAndReportsIt() async {
        let store = HighlightStore()
        let block = CodeBlock(language: "swift", text: "let x = 1\n")
        #expect(store.known(for: [block]).isEmpty)
        let updates = Updates()
        store.request([block]) { updates.count += 1 }
        #expect(await updates.wait(for: 1))
        let tokens = store.known(for: [block])[0]
        #expect(tokens?.map(\.text).joined() == block.text)
        #expect(tokens?.contains { $0.kind == "keyword" } == true)
    }

    @MainActor @Test func sameLanguageAndTextIsKnownInALaterDocumentWithoutARequest() async {
        let store = HighlightStore()
        let block = CodeBlock(language: "swift", text: "let y = 2\n")
        let updates = Updates()
        store.request([block]) { updates.count += 1 }
        #expect(await updates.wait(for: 1))
        let other = CodeBlock(language: "swift", text: "other\n")
        let known = store.known(for: [other, block])
        #expect(Array(known.keys) == [1])
        #expect(store.known(for: [CodeBlock(language: "Swift", text: block.text)]).isEmpty)
    }

    @MainActor @Test func blocksWithoutAUsableLanguageNeverReport() async {
        let store = HighlightStore()
        let blocks = [
            CodeBlock(language: nil, text: "a\n"), CodeBlock(language: "", text: "b\n"),
            CodeBlock(language: "no-such-language", text: "c\n"),
            CodeBlock(language: "swift", text: "let z = 3\n"),
        ]
        let updates = Updates()
        store.request(blocks) { updates.count += 1 }
        #expect(await updates.wait(for: 1))
        // The swift block is last, so the others have been dealt with by now.
        #expect(updates.count == 1)
        #expect(Array(store.known(for: blocks).keys) == [3])
    }

    @MainActor @Test func aNewRequestStopsReportingForThePreviousDocument() async {
        let store = HighlightStore()
        let first = [CodeBlock(language: "swift", text: "let a = 1\n"), CodeBlock(language: "swift", text: "let b = 2\n")]
        let second = [CodeBlock(language: "swift", text: "let c = 3\n")]
        let firstUpdates = Updates()
        let secondUpdates = Updates()
        store.request(first) {
            firstUpdates.count += 1
            // Replace the document from inside the first update, before the second block runs.
            if firstUpdates.count == 1 {
                store.request(second) { secondUpdates.count += 1 }
            }
        }
        #expect(await secondUpdates.wait(for: 1))
        #expect(firstUpdates.count == 1)
        #expect(store.known(for: [first[1]]).isEmpty)
        #expect(store.known(for: second).count == 1)
    }
}
