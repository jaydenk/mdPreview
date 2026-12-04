import Foundation
import Synchronization
import Testing
@testable import MDPreviewCore

/// The synchronous engine that runs on the highlighter's worker thread.
@Suite struct HighlightEngineTests {
    static let samples: [(language: String, code: String)] = [
        ("bash", "#!/bin/bash\nset -e\nif [ -f \"$1\" ]; then echo \"found\"; fi\n"),
        ("swift", "import Foundation\nlet x = \"hi\"\nfunc greet() -> Int { return 42 }\n"),
        ("python", "import os\ndef f(x):\n    return \"a\" + str(x)\n"),
        ("typescript", "const a: number = 1;\ninterface P { n: string }\nexport function f(): void {}\n"),
        ("csharp", "using System;\nclass A { static void Main() { var s = \"x\"; } }\n// done\n"),
        ("go", "package main\nimport \"fmt\"\nfunc main() { fmt.Println(\"hi\") }\n"),
        ("yaml", "name: demo\nitems:\n  - one: 1\n"),
        ("json", "{\n  \"a\": [1, 2, true],\n  \"b\": null\n}\n"),
        ("css", "body {\n  color: #fff;\n  margin: 0 auto;\n}\n"),
        ("powershell", "$x = Get-Item -Path 'a'\nif ($x) { Write-Host \"hi\" }\n# done\n"),
        ("dockerfile", "FROM swift:latest\nRUN echo hi\nCOPY . /app\n"),
    ]

    private func joined(_ tokens: [HighlightToken]) -> String {
        tokens.map(\.text).joined()
    }

    @Test(arguments: samples)
    func samplesTokeniseAndRoundTrip(sample: (language: String, code: String)) throws {
        let tokens = try #require(HighlightEngine().highlight(sample.code, language: sample.language))
        #expect(tokens.contains { $0.kind != nil })
        #expect(joined(tokens) == sample.code)
    }

    @Test func swiftLetAndString() throws {
        let tokens = try #require(HighlightEngine().highlight("let x = \"hi\"", language: "swift"))
        #expect(tokens.contains(HighlightToken(kind: "keyword", text: "let")))
        #expect(tokens.contains(HighlightToken(kind: "string", text: "\"hi\"")))
    }

    @Test(arguments: [
        ("sh", "bash"), ("shell", "bash"), ("zsh", "bash"),
        ("ts", "typescript"), ("tsx", "typescript"),
        ("js", "javascript"), ("jsx", "javascript"),
        ("c#", "csharp"), ("cs", "csharp"),
        ("py", "python"), ("yml", "yaml"),
        ("ps1", "powershell"), ("pwsh", "powershell"),
        ("svelte", "xml"), ("html", "xml"), ("vue", "xml"),
        ("Swift", "swift"), ("SWIFT", "swift"),
    ])
    func tagMapping(tag: String, expected: String) {
        #expect(Highlighter.canonicalLanguage(for: tag) == expected)
    }

    @Test(arguments: ["text", "plain", "", "nosuchlang", "plaintext"])
    func unmappedTags(tag: String) {
        #expect(Highlighter.canonicalLanguage(for: tag) == nil)
    }

    @Test func unknownLanguageReturnsNil() {
        #expect(HighlightEngine().highlight("let x = 1", language: "nosuchlang") == nil)
        #expect(HighlightEngine().highlight("", language: "nosuchlang") == nil)
    }

    @Test func overLimitReturnsNil() {
        let big = String(repeating: "a", count: Highlighter.maximumByteCount + 1)
        #expect(HighlightEngine().highlight(big, language: "swift") == nil)
    }

    @Test func atLimitIsAccepted() {
        let line = "let a = 1\n"
        let code = String(repeating: line, count: Highlighter.maximumByteCount / line.utf8.count)
        #expect(code.utf8.count <= Highlighter.maximumByteCount)
        #expect(HighlightEngine().highlight(code, language: "swift") != nil)
    }

    @Test func emptyCodeReturnsEmptyList() {
        #expect(HighlightEngine().highlight("", language: "swift") == [])
    }

    @Test(arguments: ["swift", "javascript", "bash", "python"])
    func hostileCodeReachesJavaScriptAsAValue(language: String) throws {
        let code = "</script> `tick` ${1 + 1} \\ \" ' \u{0} end\n"
        let tokens = try #require(HighlightEngine().highlight(code, language: language))
        #expect(joined(tokens) == code)
    }

    @Test func nestedScopeIsInnermost() throws {
        let code = "let s = \"a \\(b) c\"\n"
        let tokens = try #require(HighlightEngine().highlight(code, language: "swift"))
        #expect(joined(tokens) == code)
        #expect(tokens.contains(HighlightToken(kind: "subst", text: "\\(b)")))
        #expect(tokens.contains(HighlightToken(kind: "string", text: "\"a ")))
    }

    @Test func dockerfileSubLanguageRoundTrips() throws {
        let code = "RUN echo \"hi\" && ls\n"
        let tokens = try #require(HighlightEngine().highlight(code, language: "dockerfile"))
        #expect(joined(tokens) == code)
        #expect(tokens.allSatisfy { $0.kind?.hasPrefix("language:") != true })
    }

    @Test func secondCallReusesEngine() throws {
        let engine = HighlightEngine()
        let code = (1...100).map { "let value\($0) = \"text \($0)\" + other(\($0))" }.joined(separator: "\n")
        _ = try #require(engine.highlight(code, language: "swift"))
        var best = Duration.seconds(10)
        for _ in 0..<5 {
            let clock = ContinuousClock()
            var result: [HighlightToken]?
            let elapsed = clock.measure { result = engine.highlight(code, language: "swift") }
            #expect(result != nil)
            best = min(best, elapsed)
        }
        // About 10 ms idle in a debug build; the limit leaves ten times that.
        #expect(best < .milliseconds(100), "best of five took \(best)")
    }
}

// MARK: - The deadline API

private func seconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
}

/// Measures one call and returns its result and how long it took.
private func timed(
    _ body: () async -> [HighlightToken]?
) async -> (tokens: [HighlightToken]?, seconds: Double) {
    let clock = ContinuousClock()
    let start = clock.now
    let tokens = await body()
    return (tokens, seconds(clock.now - start))
}

@Suite struct HighlighterTests {
    @Test func limitsAreAsSpecified() {
        #expect(Highlighter.maximumByteCount == 100_000)
        #expect(Highlighter.defaultTimeout == .seconds(2))
    }

    /// Ordinary calls get a long timeout, so these tests check results rather than
    /// how fast a busy machine runs the worker thread.
    static let generous: Duration = .seconds(60)

    @Test(arguments: HighlightEngineTests.samples)
    func samplesTokeniseAndRoundTrip(sample: (language: String, code: String)) async throws {
        let highlighter = Highlighter()
        let tokens = try #require(await highlighter.highlight(sample.code, language: sample.language, timeout: Self.generous))
        #expect(tokens.contains { $0.kind != nil })
        #expect(tokens.map(\.text).joined() == sample.code)
    }

    @Test func unknownLanguageReturnsNil() async {
        #expect(await Highlighter().highlight("let x = 1", language: "nosuchlang") == nil)
    }

    @Test func overLimitReturnsNil() async {
        let big = String(repeating: "a", count: Highlighter.maximumByteCount + 1)
        #expect(await Highlighter().highlight(big, language: "swift") == nil)
    }

    @Test func concurrentCallsAllRoundTrip() async {
        let highlighter = Highlighter()
        let requests = Array(repeating: HighlightEngineTests.samples, count: 4).joined().enumerated().map {
            (index: $0.offset, language: $0.element.language, code: $0.element.code + "// \($0.offset)\n")
        }
        let results = await withTaskGroup(of: (Int, [HighlightToken]?).self) { group in
            for request in requests {
                group.addTask {
                    (request.index, await highlighter.highlight(request.code, language: request.language, timeout: Self.generous))
                }
            }
            var results: [Int: [HighlightToken]?] = [:]
            for await (index, tokens) in group { results[index] = tokens }
            return results
        }
        #expect(results.count == requests.count)
        for request in requests {
            let tokens = results[request.index] ?? nil
            #expect(tokens?.map(\.text).joined() == request.code, "\(request.language) #\(request.index)")
        }
    }

    /// highlight.js backtracks badly on this input: 8 KiB of it takes tens of seconds.
    @Test func hostileInputReturnsNilAtTheDeadlineAndLaterCallsReturnNilAtOnce() async throws {
        let highlighter = Highlighter()
        // Load the engine first, so the hostile call is running, not queued, at its deadline.
        _ = try #require(await highlighter.highlight("let a = 1\n", language: "swift", timeout: Self.generous))
        #expect(highlighter.isAvailable)

        let hostile = String(repeating: "[a](", count: 2_000)
        let stuck = await timed { await highlighter.highlight(hostile, language: "markdown", timeout: .milliseconds(300)) }
        #expect(stuck.tokens == nil)
        #expect(stuck.seconds >= 0.25 && stuck.seconds < 2, "returned after \(stuck.seconds) s")
        #expect(!highlighter.isAvailable)

        let ordinary = await timed { await highlighter.highlight("let a = 1\n", language: "swift", timeout: .seconds(10)) }
        #expect(ordinary.tokens == nil)
        #expect(ordinary.seconds < 0.5, "returned after \(ordinary.seconds) s")
        #expect(!highlighter.isAvailable)
    }
}

// MARK: - Deadlines, with a stand-in engine

/// A one-shot gate a stand-in engine can wait on. A semaphore rather than an
/// async primitive, because the worker thread blocks synchronously.
private final class Gate: Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let started = Mutex(false)
    /// True once a call has reached the gate.
    var hasStarted: Bool { started.withLock { $0 } }
    func open() { semaphore.signal() }
    func wait() {
        started.withLock { $0 = true }
        semaphore.wait()
    }
}

/// A highlighter whose engine echoes the code back as one plain token, except
/// that the code "block" waits until `gate` opens.
private func standInHighlighter(gate: Gate) -> Highlighter {
    Highlighter(makePerformer: {
        { request in
            if request.code == "block" { gate.wait() }
            return [HighlightToken(kind: nil, text: request.code)]
        }
    })
}

/// Polls until `condition` holds, for up to `seconds`.
private func eventually(within seconds: Double, _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1_000))
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

@Suite struct HighlighterDeadlineTests {
    @Test func overrunMakesTheHighlighterUnavailableUntilTheCallFinishes() async {
        let gate = Gate()
        let highlighter = standInHighlighter(gate: gate)

        #expect(await highlighter.highlight("block", language: "swift", timeout: .seconds(1)) == nil)
        #expect(!highlighter.isAvailable)
        let refused = await timed { await highlighter.highlight("a", language: "swift", timeout: .seconds(10)) }
        #expect(refused.tokens == nil)
        #expect(refused.seconds < 0.5, "returned after \(refused.seconds) s")

        // The stuck call finishes; its caller has had nil already and is not resumed again.
        gate.open()
        #expect(await eventually(within: 5) { highlighter.isAvailable })
        #expect(await highlighter.highlight("a", language: "swift", timeout: HighlighterTests.generous)
            == [HighlightToken(kind: nil, text: "a")])
    }

    @Test func callQueuedBehindAnOverrunReturnsNilAtTheOverrun() async {
        let gate = Gate()
        let highlighter = standInHighlighter(gate: gate)
        defer { gate.open() }

        async let blocked = highlighter.highlight("block", language: "swift", timeout: .seconds(1))
        #expect(await eventually(within: 10) { gate.hasStarted })
        let queued = await timed { await highlighter.highlight("a", language: "swift", timeout: .seconds(30)) }

        #expect(queued.tokens == nil)
        #expect(queued.seconds < 5, "returned after \(queued.seconds) s")
        #expect(await blocked == nil)
    }

    @Test func deadlineCountsFromWhenTheCallStarts() async {
        let gate = Gate()
        let highlighter = standInHighlighter(gate: gate)

        async let blocked = highlighter.highlight("block", language: "swift", timeout: .seconds(60))
        #expect(await eventually(within: 10) { gate.hasStarted })
        async let queued = highlighter.highlight("a", language: "swift", timeout: .seconds(1))
        // Longer than the queued call's timeout, while it is still waiting its turn.
        try? await Task.sleep(for: .milliseconds(2_500))
        #expect(highlighter.isAvailable)

        gate.open()
        #expect(await blocked == [HighlightToken(kind: nil, text: "block")])
        #expect(await queued == [HighlightToken(kind: nil, text: "a")])
        #expect(highlighter.isAvailable)
    }
}
