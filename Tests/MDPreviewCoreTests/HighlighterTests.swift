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

    /// Counts the loads of highlight.js rather than timing calls. The test used to require the
    /// best of five calls under 100 ms: a busy machine could fail that, and an engine that reloaded
    /// highlight.js on every call (about 30 ms) could pass it.
    @Test func secondCallReusesEngine() throws {
        let engine = HighlightEngine()
        let code = (1...100).map { "let value\($0) = \"text \($0)\" + other(\($0))" }.joined(separator: "\n")
        _ = try #require(engine.highlight(code, language: "swift"))
        _ = try #require(engine.highlight(code, language: "swift"))
        _ = try #require(engine.highlight("print(1)\n", language: "python"))
        #expect(engine.loadCount == 1)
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
    ///
    /// Upper bounds by the test's clock (nil within 2 s; the next call within 0.5 s) used to stand
    /// for "at the deadline" and "at once"; a loaded machine could fail them. Instead, the
    /// highlighter still being unavailable when each call has returned shows that neither waited
    /// for the hostile script, which runs on for tens of seconds. The lower bound stays: load can
    /// only lengthen the wait, never bring the deadline forward.
    @Test func hostileInputReturnsNilAtTheDeadlineAndLaterCallsReturnNilAtOnce() async throws {
        let highlighter = Highlighter()
        // Load the engine first, so the hostile call is running, not queued, at its deadline.
        _ = try #require(await highlighter.highlight("let a = 1\n", language: "swift", timeout: Self.generous))
        #expect(highlighter.isAvailable)

        let hostile = String(repeating: "[a](", count: 2_000)
        let stuck = await timed { await highlighter.highlight(hostile, language: "markdown", timeout: .milliseconds(300)) }
        #expect(stuck.tokens == nil)
        #expect(stuck.seconds >= 0.25, "returned after \(stuck.seconds) s")
        #expect(!highlighter.isAvailable)

        // Queued behind the hostile script, this would wait the tens of seconds it runs for.
        #expect(await highlighter.highlight("let a = 1\n", language: "swift", timeout: Self.generous) == nil)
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

/// Deadlines that pass only when the test says. Each job's deadline is recorded
/// as it starts, with its timeout.
private final class ManualDeadlines: Sendable {
    private let entries = Mutex<[(timeout: Duration, action: @Sendable () -> Void)]>([])

    var scheduler: HighlightWorker.DeadlineScheduler {
        { [self] timeout, action in entries.withLock { $0.append((timeout, action)) } }
    }

    /// The timeouts of the jobs that have started, in order.
    var timeouts: [Duration] { entries.withLock { $0.map(\.timeout) } }

    /// Makes the deadline of the `index`th job to start pass now.
    func pass(_ index: Int) {
        let action = entries.withLock { $0[index].action }
        action()
    }
}

/// A highlighter whose engine echoes the code back as one plain token, except
/// that the code "block" waits until `gate` opens. Deadlines are real timers
/// unless `deadlines` is given.
private func standInHighlighter(gate: Gate, deadlines: ManualDeadlines? = nil) -> Highlighter {
    standInHighlighter(gate: gate, scheduler: deadlines?.scheduler ?? HighlightWorker.scheduleOnTimer)
}

private func standInHighlighter(gate: Gate, scheduler: @escaping HighlightWorker.DeadlineScheduler) -> Highlighter {
    Highlighter(
        makePerformer: {
            { request in
                if request.code == "block" { gate.wait() }
                return [HighlightToken(kind: nil, text: request.code)]
            }
        },
        scheduleDeadline: scheduler)
}

/// When each deadline the production timer was given was set and when it fired, both noted on
/// the threads that do it (the worker thread and Dispatch's timer queue), never on a test's thread
/// after an `await`.
private final class DeadlineLog: Sendable {
    struct Entry: Sendable {
        var timeout: Duration
        var scheduled: ContinuousClock.Instant
        var fired: ContinuousClock.Instant
    }

    private let entries = Mutex<[Entry]>([])

    /// `HighlightWorker.scheduleOnTimer`, noting each deadline as it is set and as it fires.
    var scheduler: HighlightWorker.DeadlineScheduler {
        { [self] timeout, action in
            let scheduled = ContinuousClock.now
            HighlightWorker.scheduleOnTimer(timeout) {
                let fired = ContinuousClock.now
                self.entries.withLock { $0.append(Entry(timeout: timeout, scheduled: scheduled, fired: fired)) }
                action()
            }
        }
    }

    var all: [Entry] { entries.withLock { $0 } }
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

/// Opens `gate` after the standard ten seconds, so a call that wrongly waits for it ends with the
/// engine's answer, which the test then sees, rather than hanging the run. A correct call has
/// its answer, nil, long before: the gate opening later changes nothing for it.
private func openLater(_ gate: Gate) -> Task<Void, Never> {
    Task.detached {
        do { try await Task.sleep(for: .seconds(10)) } catch { return }  // Cancelled: not needed.
        gate.open()
    }
}

@Suite struct HighlighterDeadlineTests {
    /// The production deadline timer, timed on its own threads: from the moment the worker sets a
    /// deadline to the moment Dispatch runs it, both noted where they happen, so a starved test
    /// thread cannot stretch the figure. The band comes from the product's promise, not from one
    /// machine's timings: a block that overruns is shown plain at "about" its timeout, so the timer
    /// must fire no earlier than its timeout and before twice it (late within one timeout). A
    /// timer set twice or ten times too long fails. An earlier 100 ms band, taken from this Mac's
    /// 1-32 ms, failed on a three-core CI runner; the measured lateness is printed on every run,
    /// passing or not, so CI logs show the real spread. The default it is given, two seconds, is
    /// pinned by `HighlighterTests.limitsAreAsSpecified`.
    @Test func theDeadlineTimerFiresWithinABandOfItsTimeout() async throws {
        let timeout = Duration.seconds(1)
        let gate = Gate()
        defer { gate.open() }
        let log = DeadlineLog()
        let highlighter = standInHighlighter(gate: gate, scheduler: log.scheduler)
        #expect(await highlighter.highlight("block", language: "swift", timeout: timeout) == nil)
        let entry = try #require(log.all.first)
        let late = entry.fired - entry.scheduled - entry.timeout
        print("highlighter deadline timer: \(timeout) timeout fired \(late) late")
        #expect(entry.timeout == timeout)
        #expect(late >= .zero && late < timeout, "fired \(late) after its timeout")
    }

    /// A call that names no timeout is given the default, two seconds, as its deadline.
    @Test func aCallWithoutATimeoutGetsTwoSeconds() async {
        let gate = Gate()
        let deadlines = ManualDeadlines()
        let highlighter = standInHighlighter(gate: gate, deadlines: deadlines)
        async let blocked = highlighter.highlight("block", language: "swift")
        #expect(await eventually(within: 10) { gate.hasStarted })
        #expect(deadlines.timeouts == [.seconds(2)])
        gate.open()
        #expect(await blocked == [HighlightToken(kind: nil, text: "block")])
    }

    /// The real deadline timer ends the stuck call. A refused call then returns nil while the gate
    /// is still shut: had it queued, it could only finish once the gate opened, with tokens.
    @Test func overrunMakesTheHighlighterUnavailableUntilTheCallFinishes() async {
        let gate = Gate()
        let highlighter = standInHighlighter(gate: gate)

        #expect(await highlighter.highlight("block", language: "swift", timeout: .seconds(1)) == nil)
        #expect(!highlighter.isAvailable)
        let safety = openLater(gate)
        #expect(await highlighter.highlight("a", language: "swift", timeout: HighlighterTests.generous) == nil)
        #expect(!highlighter.isAvailable)
        safety.cancel()

        // The stuck call finishes; its caller has had nil already and is not resumed again.
        gate.open()
        #expect(await eventually(within: 5) { highlighter.isAvailable })
        #expect(await highlighter.highlight("a", language: "swift", timeout: HighlighterTests.generous)
            == [HighlightToken(kind: nil, text: "a")])
    }

    /// The deadline passes only once the second call is known to be queued. With a real 1-second
    /// deadline a slow test could queue it after the overrun, where it is refused at once by a
    /// different path, and the test passed without proving its claim.
    @Test func callQueuedBehindAnOverrunReturnsNilAtTheOverrun() async {
        let gate = Gate()
        let deadlines = ManualDeadlines()
        let highlighter = standInHighlighter(gate: gate, deadlines: deadlines)
        defer { gate.open() }

        async let blocked = highlighter.highlight("block", language: "swift", timeout: .seconds(1))
        #expect(await eventually(within: 10) { gate.hasStarted })
        async let queued = highlighter.highlight("a", language: "swift", timeout: .seconds(30))
        #expect(await eventually(within: 10) { highlighter.queuedCount == 1 })

        let safety = openLater(gate)
        defer { safety.cancel() }
        deadlines.pass(0)
        #expect(await queued == nil)
        #expect(await blocked == nil)
        // It never started, so it never had a deadline of its own: the overrun ended it.
        #expect(deadlines.timeouts == [.seconds(1)])
    }

    /// A queued call's deadline is set only when it starts: while it waits, only the running call
    /// has one. (This used to wait 2.5 s, past the queued call's 1-second timeout.)
    @Test func deadlineCountsFromWhenTheCallStarts() async {
        let gate = Gate()
        let deadlines = ManualDeadlines()
        let highlighter = standInHighlighter(gate: gate, deadlines: deadlines)

        async let blocked = highlighter.highlight("block", language: "swift", timeout: .seconds(60))
        #expect(await eventually(within: 10) { gate.hasStarted })
        async let queued = highlighter.highlight("a", language: "swift", timeout: .seconds(1))
        #expect(await eventually(within: 10) { highlighter.queuedCount == 1 })
        #expect(deadlines.timeouts == [.seconds(60)])
        #expect(highlighter.isAvailable)

        gate.open()
        #expect(await blocked == [HighlightToken(kind: nil, text: "block")])
        #expect(await queued == [HighlightToken(kind: nil, text: "a")])
        #expect(deadlines.timeouts == [.seconds(60), .seconds(1)])
        #expect(highlighter.isAvailable)
    }
}
