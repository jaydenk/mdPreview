import Foundation
import Synchronization
import Testing

/// Admits a few tests that run `mdpreview` at a time (two per processor), so a test's waits measure that test's child
/// and not the whole suite.
///
/// Swift Testing starts every test case of a parallel run at once. Ungated, about 100 `mdpreview`
/// processes (and the job-control shells some tests start) were alive at the peak of a run here,
/// each starting up and loading highlight.js into JavaScriptCore at once. On GitHub's three-core
/// runner that queued every child behind the rest: viewers took over 10 seconds to draw, and a
/// code block missed the highlighter's 2-second deadline and stayed plain.
///
/// A test case holds a slot from start to finish (the `.childProcesses` trait), and every way the
/// tests start `mdpreview` checks that it holds one (`requireChildSlot`), so a new suite that
/// forgets the trait is reported rather than quietly making the run flaky again.
final class ChildSlots: Sendable {
    /// Two per processor (six on GitHub's three-core runner, twenty on a ten-core Mac). A child is
    /// busy mostly at its start (launch, and loading highlight.js) and then waits on the pty, so
    /// two per processor keeps the processors in use without queueing a child behind a crowd. It
    /// follows the processor count because the crowd that hurt was too many children per
    /// processor; at least four, so a small machine still overlaps the waits.
    static let shared = ChildSlots(capacity: max(4, 2 * ProcessInfo.processInfo.activeProcessorCount))

    /// Whether the current test case holds a slot.
    @TaskLocal static var isHeld = false

    private struct State {
        var free: Int
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let state: Mutex<State>

    init(capacity: Int) {
        state = Mutex(State(free: capacity))
    }

    /// Returns once a slot is free, in the order the slots were asked for.
    func acquire() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let admitted = state.withLock { state in
                guard state.free > 0 else {
                    state.waiting.append(continuation)
                    return false
                }
                state.free -= 1
                return true
            }
            if admitted { continuation.resume() }
        }
    }

    /// How many are waiting for a slot, for tests.
    var waitingCount: Int {
        state.withLock { $0.waiting.count }
    }

    /// Hands the slot to the longest waiter, or frees it.
    func release() {
        let next = state.withLock { state -> CheckedContinuation<Void, Never>? in
            guard !state.waiting.isEmpty else {
                state.free += 1
                return nil
            }
            return state.waiting.removeFirst()
        }
        next?.resume()
    }

    /// Runs `body` holding a slot.
    func withSlot<T>(_ body: () async throws -> T) async rethrows -> T {
        await acquire()
        defer { release() }
        return try await ChildSlots.$isHeld.withValue(true) { try await body() }
    }
}

/// Runs each test case of the suite or test holding one of `ChildSlots.shared`'s slots.
struct ChildProcessesTrait: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    /// Each test case, not the suite or the test function as a whole: a parameterised test starts
    /// a child per case.
    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        testCase == nil ? nil : self
    }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void)
        async throws
    {
        try await ChildSlots.shared.withSlot { try await function() }
    }
}

extension Trait where Self == ChildProcessesTrait {
    /// The suite's tests run `mdpreview`: each test case waits for a child slot.
    static var childProcesses: Self { ChildProcessesTrait() }
}

/// Reports `mdpreview` started by a test case that holds no child slot.
func requireChildSlot(sourceLocation: SourceLocation = #_sourceLocation) {
    if !ChildSlots.isHeld {
        Issue.record("mdpreview was started outside a child slot: add .childProcesses to the suite", sourceLocation: sourceLocation)
    }
}
