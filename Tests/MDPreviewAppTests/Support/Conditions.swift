import Foundation

/// Lets a test wait for a condition on main-actor state without polling: whatever changes that
/// state calls `changed()`, which re-checks every waiting condition.
@MainActor final class Conditions {
    private struct Waiter {
        let condition: () -> Bool
        let continuation: CheckedContinuation<Bool, Never>
    }

    private var waiters: [Int: Waiter] = [:]
    private var lastID = 0

    /// True as soon as `condition` holds; false if it still does not after `timeout`. The timeouts
    /// are generous because other builds may be running on the same machine.
    func wait(timeout: Duration = .seconds(20), until condition: @escaping () -> Bool) async -> Bool {
        if condition() { return true }
        lastID += 1
        let id = lastID
        return await withCheckedContinuation { continuation in
            waiters[id] = Waiter(condition: condition, continuation: continuation)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: timeout)
                self?.waiters.removeValue(forKey: id)?.continuation.resume(returning: false)
            }
        }
    }

    func changed() {
        for (id, waiter) in waiters where waiter.condition() {
            waiters.removeValue(forKey: id)
            waiter.continuation.resume(returning: true)
        }
    }
}
