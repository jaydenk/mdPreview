import Foundation
import Synchronization
import Testing

@testable import MDPreviewApp
@testable import MDPreviewCore

/// Counts the requests a stand-in engine serves, by code text.
private final class Calls: Sendable {
    private let counts = Mutex<[String: Int]>([:])
    func record(_ code: String) { counts.withLock { $0[code, default: 0] += 1 } }
    func count(_ code: String) -> Int { counts.withLock { $0[code, default: 0] } }
    var total: Int { counts.withLock { $0.values.reduce(0, +) } }
}

/// A highlighter whose engine answers every code block with one plain token holding the code,
/// except code starting with "fail", which it cannot do.
private func standInHighlighter(_ calls: Calls) -> Highlighter {
    Highlighter(makePerformer: {
        { request in
            calls.record(request.code)
            if request.code.hasPrefix("fail") { return nil }
            return [HighlightToken(kind: "keyword", text: request.code)]
        }
    })
}

/// A gate a stand-in engine blocks on until the test opens it. A semaphore, because the worker
/// thread waits synchronously.
final class EngineGate: Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    func open() { semaphore.signal() }
    func wait() { semaphore.wait() }
}

/// Polls until `condition` holds, for up to 20 seconds, for state nothing announces (the
/// highlighter's availability changes on its own thread).
@MainActor func eventually(_ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(20)
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

/// Collects the outcomes a request reports and lets a test wait for a number of them.
@MainActor private final class Outcomes {
    private(set) var all: [(key: CodeKey, outcome: HighlightCache.Outcome)] = []
    private(set) var allOnMain = true
    private let conditions = Conditions()

    var callback: @MainActor (CodeKey, HighlightCache.Outcome) -> Void {
        { [self] key, outcome in
            allOnMain = allOnMain && Thread.isMainThread
            all.append((key, outcome))
            conditions.changed()
        }
    }

    var count: Int { all.count }
    func count(_ outcome: HighlightCache.Outcome) -> Int { all.count { $0.outcome == outcome } }
    func outcome(_ text: String) -> [HighlightCache.Outcome] { all.filter { $0.key.text == text }.map(\.outcome) }

    /// True once `target` outcomes have been reported, false if they have not within the timeout.
    func wait(for target: Int) async -> Bool {
        await conditions.wait { self.count >= target }
    }
}

@MainActor
@Suite struct HighlightCacheTests {
    private func key(_ text: String) -> CodeKey { CodeKey(language: "swift", text: text) }

    @Test func tokensAreAbsentThenPresentAfterARequest() async {
        let calls = Calls()
        let cache = HighlightCache(highlighter: standInHighlighter(calls))
        let outcomes = Outcomes()
        #expect(cache.tokens(for: key("let a = 1")) == nil)

        cache.request([key("let a = 1")], onOutcome: outcomes.callback)
        #expect(await outcomes.wait(for: 1))
        #expect(outcomes.outcome("let a = 1") == [.highlighted])
        #expect(cache.tokens(for: key("let a = 1")) == [HighlightToken(kind: "keyword", text: "let a = 1")])
        #expect(cache.tokens(for: CodeKey(language: "python", text: "let a = 1")) == nil)
    }

    @Test func aBlockTheHighlighterCannotDoIsNotRequestedTwice() async {
        let calls = Calls()
        let cache = HighlightCache(highlighter: standInHighlighter(calls))
        let outcomes = Outcomes()

        cache.request([key("fail one"), key("good")], onOutcome: outcomes.callback)
        #expect(await outcomes.wait(for: 2))
        #expect(outcomes.outcome("fail one") == [.failed])
        #expect(cache.tokens(for: key("fail one")) == nil)

        // Known to fail: reported at once, not asked again.
        cache.request([key("fail one"), key("good two")], onOutcome: outcomes.callback)
        #expect(outcomes.outcome("fail one") == [.failed, .failed])
        #expect(await outcomes.wait(for: 4))
        #expect(calls.count("fail one") == 1)
        #expect(calls.count("good") == 1)
        #expect(calls.count("good two") == 1)
    }

    @Test func aKnownBlockIsNotRequestedAgainAndIsReportedAtOnce() async {
        let calls = Calls()
        let cache = HighlightCache(highlighter: standInHighlighter(calls))
        let outcomes = Outcomes()
        // A key named twice in one request is reported once.
        cache.request([key("a"), key("a")], onOutcome: outcomes.callback)
        #expect(await outcomes.wait(for: 1))
        cache.request([key("a"), key("b")], onOutcome: outcomes.callback)
        #expect(outcomes.outcome("a") == [.highlighted, .highlighted])
        #expect(await outcomes.wait(for: 3))
        #expect(calls.count("a") == 1)
        #expect(outcomes.count == 3)
    }

    /// A block costs the bytes of its language and its code: 8, 8 and 10 here.
    @Test func goingOverTheBudgetDropsTheOldest() async {
        let calls = Calls()
        let cache = HighlightCache(highlighter: standInHighlighter(calls), budget: 25)
        let outcomes = Outcomes()
        cache.request([key("one"), key("two"), key("three")], onOutcome: outcomes.callback)
        #expect(await outcomes.wait(for: 3))
        #expect(cache.tokens(for: key("one")) == nil)
        #expect(cache.tokens(for: key("two")) != nil)
        #expect(cache.tokens(for: key("three")) != nil)
    }

    /// So a document's own blocks can never push each other out: what is left after dropping (three
    /// quarters of the budget) still holds the largest document highlighted.
    @Test func theBudgetHoldsTheLargestDocumentHighlighted() {
        #expect(HighlightCache.defaultBudget / 4 * 3 >= HighlightCache.maximumDocumentBytes)
    }

    @Test func outcomesArriveOnTheMainActorOncePerKeyPerRequest() async {
        let calls = Calls()
        let cache = HighlightCache(highlighter: standInHighlighter(calls))
        let first = Outcomes()
        let second = Outcomes()
        cache.request([key("x"), key("fail y"), key("z")], onOutcome: first.callback)
        // A second request for a block already queued is told when it arrives too.
        cache.request([key("z")], onOutcome: second.callback)
        #expect(await first.wait(for: 3))
        #expect(await second.wait(for: 1))
        #expect(first.count(.highlighted) == 2)
        #expect(first.outcome("fail y") == [.failed])
        #expect(second.outcome("z") == [.highlighted])
        #expect(first.allOnMain && second.allOnMain)
        #expect(calls.count("z") == 1)
        #expect(cache.pendingCallbackCount == 0)
    }

    @Test func theDocumentLimitDefaultsToTwoMebibytes() {
        let cache = HighlightCache(highlighter: standInHighlighter(Calls()))
        #expect(HighlightCache.maximumDocumentBytes == 2 * 1024 * 1024)
        #expect(cache.documentByteLimit == HighlightCache.maximumDocumentBytes)
        #expect(HighlightCache(highlighter: standInHighlighter(Calls()), documentByteLimit: 10).documentByteLimit == 10)
    }

    @Test func aBlockDroppedWhileTheHighlighterWasUnavailableIsReportedAndTriedAgainLater() async {
        let calls = Calls()
        let gate = EngineGate()
        let highlighter = Highlighter(makePerformer: {
            { request in
                calls.record(request.code)
                if request.code == "slow" { gate.wait() }
                return [HighlightToken(kind: "keyword", text: request.code)]
            }
        })
        let cache = HighlightCache(highlighter: highlighter, timeout: .milliseconds(200))
        let first = Outcomes()

        // "slow" overruns its deadline: it is remembered as failed and the highlighter becomes
        // unavailable until the engine finishes it. The queued "later" is dropped as unavailable.
        cache.request([key("slow"), key("later")], onOutcome: first.callback)
        #expect(await first.wait(for: 2))
        #expect(first.outcome("slow") == [.failed])
        #expect(first.outcome("later") == [.unavailable])
        #expect(!highlighter.isAvailable)
        #expect(cache.pendingCallbackCount == 0)

        // Asked for while unavailable: refused at once, so the asker knows to ask again.
        let early = Outcomes()
        cache.request([key("later")], onOutcome: early.callback)
        #expect(early.outcome("later") == [.unavailable])

        gate.open()
        #expect(await eventually { highlighter.isAvailable })
        let late = Outcomes()
        cache.request([key("later"), key("slow")], onOutcome: late.callback)
        #expect(await late.wait(for: 2))
        #expect(late.outcome("later") == [.highlighted])
        #expect(late.outcome("slow") == [.failed])
        #expect(cache.tokens(for: key("later")) != nil)
        #expect(cache.tokens(for: key("slow")) == nil)
        #expect(calls.count("slow") == 1)
        #expect(calls.count("later") == 1)
        #expect(cache.pendingCallbackCount == 0)
    }
}
