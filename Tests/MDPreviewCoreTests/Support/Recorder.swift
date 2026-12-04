import Foundation
@testable import MDPreviewCore

/// Collects watcher events and lets a test wait for the next one with a timeout.
final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var buffered: [FileWatcher.Event] = []
    private var waiter: (token: Int, continuation: CheckedContinuation<FileWatcher.Event?, Never>)?
    private var nextToken = 0

    func record(_ event: FileWatcher.Event) {
        let continuation: CheckedContinuation<FileWatcher.Event?, Never>? = lock.withLock {
            if let waiting = waiter {
                waiter = nil
                return waiting.continuation
            }
            buffered.append(event)
            return nil
        }
        continuation?.resume(returning: event)
    }

    /// The next event, or nil if none arrives within `timeout`.
    func next(timeout: Duration) async -> FileWatcher.Event? {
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
                let expired: CheckedContinuation<FileWatcher.Event?, Never>? = self.lock.withLock {
                    guard let waiting = self.waiter, waiting.token == token else { return nil }
                    self.waiter = nil
                    return waiting.continuation
                }
                expired?.resume(returning: nil)
            }
        }
    }

    /// The next event, waiting up to five seconds.
    func event() async -> FileWatcher.Event? { await next(timeout: .seconds(5)) }

    /// True if no event arrives within `duration` (waits exactly that long).
    func isQuiet(for duration: Duration = .milliseconds(500)) async -> Bool {
        await next(timeout: duration) == nil
    }
}
