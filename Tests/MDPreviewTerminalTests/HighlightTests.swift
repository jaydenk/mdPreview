import Foundation
import Synchronization
import Testing
@testable import MDPreviewCore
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

    @Test func cacheKeyIsTheLanguageTagAsWrittenPlusTheText() {
        let key = HighlightKey(language: "swift", text: "x")
        #expect(key == HighlightKey(language: "swift", text: "x"))
        #expect(key != HighlightKey(language: "Swift", text: "x"))
        #expect(key != HighlightKey(language: "swift", text: "y"))
        #expect(HighlightKey(language: "a", text: "bc") != HighlightKey(language: "ab", text: "c"))
    }

    // MARK: Store

    /// A deadline no block in these tests comes near, so they do not depend on how busy the
    /// machine is. The engine's own deadline is tested in the core's HighlighterTests.
    private static let noDeadline = Duration.seconds(3600)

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
        let store = HighlightStore(timeout: Self.noDeadline)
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
        let store = HighlightStore(timeout: Self.noDeadline)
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
        let store = HighlightStore(timeout: Self.noDeadline)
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

    /// The cache grows to hold the document shown, however many code blocks it has.
    @MainActor @Test func everyBlockOfALongDocumentIsKept() async {
        let engine = HeldEngine()
        let store = HighlightStore(highlighter: engine.highlighter, timeout: Self.noDeadline)
        let blocks = (0..<450).map { CodeBlock(language: "swift", text: "let value\($0) = \($0)\n") }
        let updates = Updates()
        store.request(blocks) { updates.count += 1 }
        #expect(await updates.wait(for: blocks.count))
        #expect(store.known(for: blocks).count == blocks.count)
    }

    /// The replacement is requested from inside the first update, so the first document's second
    /// block has not started: the request loop's own check stops it.
    ///
    /// What failed on CI's parallel run (2026-12-08): the second document never reported, within
    /// 10 s. The replacement cannot lose a race here (it is made on the main actor before the first
    /// request's loop can go on), but the real engine runs at utility priority with a 2-second
    /// wall-clock deadline, and on a loaded machine a block can miss it and come back plain, with
    /// nothing reported. These store tests are not about that deadline, so they use a stand-in
    /// engine, or the real one with a deadline no block comes near.
    @MainActor @Test func aNewRequestStopsReportingForThePreviousDocument() async {
        let engine = HeldEngine()
        let store = HighlightStore(highlighter: engine.highlighter, timeout: Self.noDeadline)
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
        #expect(engine.started == ["let a = 1\n", "let c = 3\n"])
    }

    /// The other order: the first document's second block is already in the engine when the new
    /// request comes, and its tokens arrive after it. The stand-in engine holds that block until
    /// the test lets it go, so the order is the test's, not the scheduler's.
    @MainActor @Test func aResultArrivingAfterANewRequestIsNeitherReportedNorKept() async {
        let engine = HeldEngine(holding: "let b = 2\n")
        defer { engine.release() }
        let store = HighlightStore(highlighter: engine.highlighter, timeout: Self.noDeadline)
        let first = [CodeBlock(language: "swift", text: "let a = 1\n"), CodeBlock(language: "swift", text: "let b = 2\n")]
        let second = [CodeBlock(language: "swift", text: "let c = 3\n")]
        let firstUpdates = Updates()
        let secondUpdates = Updates()
        store.request(first) { firstUpdates.count += 1 }
        #expect(await firstUpdates.wait(for: 1))
        await engine.waitUntilHeld()
        store.request(second) { secondUpdates.count += 1 }
        engine.release()
        #expect(await secondUpdates.wait(for: 1))
        #expect(firstUpdates.count == 1)
        #expect(store.known(for: [first[1]]).isEmpty)
        #expect(store.known(for: second).count == 1)
    }
}

/// A stand-in for highlight.js: each block comes back as one keyword token at once, except the
/// block it is told to hold, which waits in the engine until `release()`. Records the blocks it
/// was given, in order.
private final class HeldEngine: Sendable {
    private struct State {
        var started: [String] = []
        var isHeld = false
        var heldWaiter: CheckedContinuation<Void, Never>?
    }

    /// The state, in a class so the engine's thread and the test can both hold it.
    private final class Shared: Sendable {
        let state = Mutex(State())
        let gate = DispatchSemaphore(value: 0)
    }

    private let shared = Shared()
    let highlighter: Highlighter

    init(holding held: String? = nil) {
        let shared = self.shared
        highlighter = Highlighter(makePerformer: {
            { request in
                let waiter = shared.state.withLock { state -> CheckedContinuation<Void, Never>? in
                    state.started.append(request.code)
                    guard request.code == held else { return nil }
                    state.isHeld = true
                    defer { state.heldWaiter = nil }
                    return state.heldWaiter
                }
                if request.code == held {
                    waiter?.resume()
                    shared.gate.wait()
                }
                return [HighlightToken(kind: "keyword", text: request.code)]
            }
        })
    }

    /// The blocks the engine has been given, in order.
    var started: [String] { shared.state.withLock { $0.started } }

    /// Returns once the held block is in the engine.
    func waitUntilHeld() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let already = shared.state.withLock { state in
                if state.isHeld { return true }
                state.heldWaiter = continuation
                return false
            }
            if already { continuation.resume() }
        }
    }

    /// Lets the held block finish. Calling it again does nothing harmful.
    func release() {
        shared.gate.signal()
    }
}
