import Foundation
@testable import MDPreviewCore

/// Collects watcher events and lets a test wait for the next one with a timeout. Each event is
/// stamped with the time it was recorded, which is on the watcher's queue when `record` is the
/// watcher's `onEvent`, so a test can time an event without its own clock, read after an `await`,
/// adding however long it took to resume.
final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var buffered: [(event: FileWatcher.Event, at: ContinuousClock.Instant)] = []
    private var waiter: (token: Int, continuation: CheckedContinuation<(event: FileWatcher.Event, at: ContinuousClock.Instant)?, Never>)?
    private var nextToken = 0

    func record(_ event: FileWatcher.Event) {
        let entry = (event: event, at: ContinuousClock.now)
        let continuation: CheckedContinuation<(event: FileWatcher.Event, at: ContinuousClock.Instant)?, Never>? = lock.withLock {
            if let waiting = waiter {
                waiter = nil
                return waiting.continuation
            }
            buffered.append(entry)
            return nil
        }
        continuation?.resume(returning: entry)
    }

    /// The next event and when it was recorded, or nil if none arrives within `timeout`.
    func nextStamped(timeout: Duration) async -> (event: FileWatcher.Event, at: ContinuousClock.Instant)? {
        await withCheckedContinuation { continuation in
            let token: Int? = lock.withLock {
                if !buffered.isEmpty {
                    continuation.resume(returning: buffered.removeFirst())
                    return nil
                }
                nextToken += 1
                waiter = (nextToken, continuation)
                return nextToken
            }
            guard let token else { return }
            DispatchQueue.global().asyncAfter(deadline: .now() + .nanoseconds(Int(timeout.components.attoseconds / 1_000_000_000) + Int(timeout.components.seconds) * 1_000_000_000)) {
                let expired: CheckedContinuation<(event: FileWatcher.Event, at: ContinuousClock.Instant)?, Never>? = self.lock.withLock {
                    guard let waiting = self.waiter, waiting.token == token else { return nil }
                    self.waiter = nil
                    return waiting.continuation
                }
                expired?.resume(returning: nil)
            }
        }
    }

    /// The next event, or nil if none arrives within `timeout`.
    func next(timeout: Duration) async -> FileWatcher.Event? {
        await nextStamped(timeout: timeout)?.event
    }

    /// The next event, waiting up to five seconds.
    func event() async -> FileWatcher.Event? { await next(timeout: .seconds(5)) }

    /// True if no event arrives within `duration` (waits exactly that long).
    func isQuiet(for duration: Duration = .milliseconds(500)) async -> Bool {
        await next(timeout: duration) == nil
    }
}
