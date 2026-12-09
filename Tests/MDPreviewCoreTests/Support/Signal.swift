import Foundation

/// Something that happens once, which a test can wait for with a timeout.
final class Signal: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    private var waiter: CheckedContinuation<Bool, Never>?

    func fire() {
        let continuation: CheckedContinuation<Bool, Never>? = lock.withLock {
            fired = true
            defer { waiter = nil }
            return waiter
        }
        continuation?.resume(returning: true)
    }

    /// True once `fire()` has been called; false if it is not called within `timeout`.
    func wait(timeout: Duration = .seconds(5)) async -> Bool {
        await withCheckedContinuation { continuation in
            let already: Bool = lock.withLock {
                if fired { return true }
                waiter = continuation
                return false
            }
            if already {
                continuation.resume(returning: true)
                return
            }
            let (seconds, attoseconds) = timeout.components
            DispatchQueue.global().asyncAfter(deadline: .now() + .nanoseconds(Int(seconds) * 1_000_000_000 + Int(attoseconds / 1_000_000_000))) {
                let expired: CheckedContinuation<Bool, Never>? = self.lock.withLock {
                    defer { self.waiter = nil }
                    return self.waiter
                }
                expired?.resume(returning: false)
            }
        }
    }
}
