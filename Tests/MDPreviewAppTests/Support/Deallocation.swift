import Foundation
import ObjectiveC

/// Fires when the object it is attached to is deallocated, so a test can wait for that event
/// itself instead of polling a weak reference.
final class Deallocation: @unchecked Sendable {
    private let lock = NSLock()
    private var happened = false
    private var waiter: CheckedContinuation<Bool, Never>?

    /// Starts watching `object`: an associated object of its own is released with it.
    init(of object: AnyObject) {
        objc_setAssociatedObject(object, &Self.key, Marker(self), .OBJC_ASSOCIATION_RETAIN)
    }

    nonisolated(unsafe) private static var key: UInt8 = 0

    /// Held only by the watched object; its `deinit` is the event.
    private final class Marker: NSObject {
        let deallocation: Deallocation
        init(_ deallocation: Deallocation) { self.deallocation = deallocation }
        deinit { deallocation.fire() }
    }

    private func fire() {
        let continuation: CheckedContinuation<Bool, Never>? = lock.withLock {
            happened = true
            defer { waiter = nil }
            return waiter
        }
        continuation?.resume(returning: true)
    }

    /// True once the object has been deallocated; false if it has not within `timeout`.
    func wait(timeout: Duration) async -> Bool {
        await withCheckedContinuation { continuation in
            let already: Bool = lock.withLock {
                if happened { return true }
                waiter = continuation
                return false
            }
            if already {
                continuation.resume(returning: true)
                return
            }
            let (seconds, attoseconds) = timeout.components
            let delay = DispatchTimeInterval.nanoseconds(Int(seconds) * 1_000_000_000 + Int(attoseconds / 1_000_000_000))
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
                let expired: CheckedContinuation<Bool, Never>? = self.lock.withLock {
                    defer { self.waiter = nil }
                    return self.waiter
                }
                expired?.resume(returning: false)
            }
        }
    }
}
