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

/// Collects `onArrival` calls and lets a test wait for a number of them.
@MainActor private final class Arrivals {
    private(set) var count = 0
    private(set) var allOnMain = true
    private let conditions = Conditions()

    func arrived() {
        allOnMain = allOnMain && Thread.isMainThread
        count += 1
        conditions.changed()
    }

    /// True once `target` arrivals have been seen, false if they have not within the timeout.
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
        let arrivals = Arrivals()
        #expect(cache.tokens(for: key("let a = 1")) == nil)

        cache.request([key("let a = 1")]) { arrivals.arrived() }
        #expect(await arrivals.wait(for: 1))
        #expect(cache.tokens(for: key("let a = 1")) == [HighlightToken(kind: "keyword", text: "let a = 1")])
        #expect(cache.tokens(for: CodeKey(language: "python", text: "let a = 1")) == nil)
    }

    @Test func aBlockTheHighlighterCannotDoIsNotRequestedTwice() async {
        let calls = Calls()
        let cache = HighlightCache(highlighter: standInHighlighter(calls))
        let arrivals = Arrivals()

        // The good block after the failing one shows the failing one has been tried.
        cache.request([key("fail one"), key("good")]) { arrivals.arrived() }
        #expect(await arrivals.wait(for: 1))
        #expect(calls.count("fail one") == 1)
        #expect(cache.tokens(for: key("fail one")) == nil)

        cache.request([key("fail one"), key("good two")]) { arrivals.arrived() }
        #expect(await arrivals.wait(for: 2))
        #expect(calls.count("fail one") == 1)
        #expect(calls.count("good") == 1)
        #expect(calls.count("good two") == 1)
    }

    @Test func aKnownBlockIsNotRequestedAgain() async {
        let calls = Calls()
        let cache = HighlightCache(highlighter: standInHighlighter(calls))
        let arrivals = Arrivals()
        cache.request([key("a"), key("a")]) { arrivals.arrived() }
        #expect(await arrivals.wait(for: 1))
        cache.request([key("a"), key("b")]) { arrivals.arrived() }
        #expect(await arrivals.wait(for: 2))
        #expect(calls.count("a") == 1)
        #expect(arrivals.count == 2)
    }

    @Test func capacityEvictsTheOldest() async {
        let calls = Calls()
        let cache = HighlightCache(highlighter: standInHighlighter(calls), capacity: 2)
        let arrivals = Arrivals()
        cache.request([key("one"), key("two"), key("three")]) { arrivals.arrived() }
        #expect(await arrivals.wait(for: 3))
        #expect(cache.tokens(for: key("one")) == nil)
        #expect(cache.tokens(for: key("two")) != nil)
        #expect(cache.tokens(for: key("three")) != nil)
    }

    @Test func onArrivalRunsOnTheMainActorOncePerCompletedBlock() async {
        let calls = Calls()
        let cache = HighlightCache(highlighter: standInHighlighter(calls))
        let first = Arrivals()
        let second = Arrivals()
        cache.request([key("x"), key("fail y"), key("z")]) { first.arrived() }
        // A second request for a block already queued is told when it arrives too.
        cache.request([key("z")]) { second.arrived() }
        #expect(await first.wait(for: 2))
        #expect(await second.wait(for: 1))
        #expect(first.count == 2)
        #expect(second.count == 1)
        #expect(first.allOnMain && second.allOnMain)
        #expect(calls.count("z") == 1)
    }

    @Test func theDocumentLimitDefaultsToTwoMebibytes() {
        let cache = HighlightCache(highlighter: standInHighlighter(Calls()))
        #expect(HighlightCache.maximumDocumentBytes == 2 * 1024 * 1024)
        #expect(cache.documentByteLimit == HighlightCache.maximumDocumentBytes)
        #expect(HighlightCache(highlighter: standInHighlighter(Calls()), documentByteLimit: 10).documentByteLimit == 10)
    }

    @Test func aBlockDroppedWhileTheHighlighterWasUnavailableIsTriedAgainLater() async {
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
        let ignored = Arrivals()

        // "slow" overruns its deadline: it is remembered as failed and the highlighter becomes
        // unavailable until the engine finishes it.
        cache.request([key("slow"), key("later")]) { ignored.arrived() }
        #expect(await eventually { calls.count("slow") == 1 && !highlighter.isAvailable })
        let early = Arrivals()
        cache.request([key("later")]) { early.arrived() }
        // The queued "later" is dropped, callbacks and all, while the highlighter is unavailable.
        #expect(await eventually { cache.pendingCallbackCount == 0 })

        gate.open()
        #expect(await eventually { highlighter.isAvailable })
        let late = Arrivals()
        cache.request([key("later"), key("slow")]) { late.arrived() }
        #expect(await late.wait(for: 1))
        #expect(cache.tokens(for: key("later")) != nil)
        #expect(cache.tokens(for: key("slow")) == nil)
        #expect(calls.count("slow") == 1)
        #expect(calls.count("later") == 1)
        #expect(early.count == 0)
        #expect(ignored.count == 0)
        #expect(cache.pendingCallbackCount == 0)
    }
}
