import Foundation
import Synchronization

/// Runs `body` on a thread of its own and returns its result, or nil if it has
/// not finished within `seconds`.
///
/// For calls that could block in a system call, such as opening or reading a
/// FIFO. Swift Testing's time limit cannot interrupt a blocked system call, so
/// without this a regression would hang the test run instead of failing it. A
/// thread left blocked does not stop the test process from exiting.
func resultWithin<T: Sendable>(seconds: Double, _ body: @escaping @Sendable () -> T) -> T? {
    let slot = ResultSlot<T>()
    let finished = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        let value = body()
        slot.value.withLock { $0 = value }
        finished.signal()
    }
    guard finished.wait(timeout: .now() + seconds) == .success else { return nil }
    return slot.value.withLock { $0 }
}

/// Where the worker thread leaves its result. `Mutex` is not copyable, so it
/// lives in a class that both threads can hold.
private final class ResultSlot<T: Sendable>: Sendable {
    let value = Mutex<T?>(nil)
}
