import Synchronization
import Testing

/// Admits a few web pages at a time, so a page's harness wait measures that page and not the whole
/// suite.
///
/// Swift Testing starts every test case of a parallel run at once, and every test that makes a page
/// (a `WebHarness`, or a document window through `WindowFixture`) does the costly part on the main
/// thread: the window, its layout and the web view, and WebKit's launch of a web content process
/// (`WebPageProxy::launchProcess`, which also lists every installed font). Ungated, some 200 test
/// cases queued that work at the start of the run: the main thread made pages at about nine a
/// second for 13 seconds, 118 were alive at once, and no page could report `ready` until the
/// queue had drained. A page made early in that queue missed `WebHarness.timeout` (10 seconds),
/// and the window tests came within a second or two of their own 20-second waits.
///
/// A test case holds a slot from start to finish (the `.webPages` trait), and every way the tests
/// make a page checks that it holds one (`requirePageSlot`), so a new suite that forgets the trait
/// is reported rather than quietly making the run flaky again.
final class PageSlots: Sendable {
    /// Enough to keep WebKit busy while one page waits for its process; few enough that a page
    /// never waits behind more than a handful of others.
    static let shared = PageSlots(capacity: 6)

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
        return try await PageSlots.$isHeld.withValue(true) { try await body() }
    }
}

/// Runs each test case of the suite or test holding one of `PageSlots.shared`'s slots.
struct WebPagesTrait: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    /// Each test case, not the suite or the test function as a whole: a parameterised test makes a
    /// page per case.
    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        testCase == nil ? nil : self
    }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void)
        async throws
    {
        try await PageSlots.shared.withSlot { try await function() }
    }
}

extension Trait where Self == WebPagesTrait {
    /// The suite's tests make web pages: each test case waits for a page slot.
    static var webPages: Self { WebPagesTrait() }
}

/// Reports a page made by a test case that holds no page slot.
func requirePageSlot(sourceLocation: SourceLocation = #_sourceLocation) {
    if !PageSlots.isHeld {
        Issue.record("A web page was made outside a page slot: add .webPages to the suite", sourceLocation: sourceLocation)
    }
}
