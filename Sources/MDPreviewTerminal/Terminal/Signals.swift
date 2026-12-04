import Darwin
import Dispatch

/// Everything needed to put the terminal back, kept where a crash-signal handler and `atexit`
/// can reach it: allocated once by `TerminalRestore.prepare`, before any handler is installed,
/// and never moved, reallocated or freed. Every field is a plain value or a raw pointer, so
/// reading it involves no reference counting, allocation or locking.
private struct RestoreRecord {
    var descriptor: Int32
    /// Non-zero while the terminal is (or may be) in raw mode on the alternate screen.
    var active: Int32
    var settings: UnsafeMutablePointer<termios>
    var leaveBytes: UnsafeMutablePointer<UInt8>
    var leaveCount: Int
}

/// Set once by `TerminalRestore.prepare`, before the crash handlers and `atexit` hook exist.
/// After that first access its lazy-initialisation guard is complete, so a later read (from the
/// signal handler) is a plain load.
nonisolated(unsafe) private var restoreRecord: UnsafeMutablePointer<RestoreRecord>?

/// Restores the terminal on every exit path the process can take.
///
/// - Quit and `exit`: `atexit` runs `restoreIfActive`.
/// - Termination signals (`SIGTERM`, `SIGHUP`, `SIGINT`, `SIGQUIT`): dispatch signal sources run
///   on the main queue, where the handler may do anything; see `TerminationSignals`.
/// - Crash signals (`SIGSEGV`, `SIGBUS`, `SIGILL`, `SIGTRAP`, `SIGABRT`, `SIGFPE`): a `sigaction`
///   handler that makes only async-signal-safe calls (sigaction(2) lists them).
enum TerminalRestore {
    private static let leaveCapacity = 256

    /// Records the terminal to restore. Call before `installCrashHandlers`. Calling it again
    /// updates the same storage in place.
    static func prepare(descriptor: Int32, settings: termios, leaveBytes: [UInt8]) {
        precondition(leaveBytes.count <= leaveCapacity, "leave sequence too long")
        let record: UnsafeMutablePointer<RestoreRecord>
        if let existing = restoreRecord {
            record = existing
        } else {
            record = .allocate(capacity: 1)
            record.initialize(
                to: RestoreRecord(
                    descriptor: -1, active: 0, settings: .allocate(capacity: 1),
                    leaveBytes: .allocate(capacity: leaveCapacity), leaveCount: 0))
            record.pointee.settings.initialize(to: termios())
            restoreRecord = record
            atexit { TerminalRestore.restoreIfActive() }
        }
        record.pointee.active = 0
        record.pointee.descriptor = descriptor
        record.pointee.settings.pointee = settings
        leaveBytes.withUnsafeBufferPointer { bytes in
            record.pointee.leaveBytes.update(from: bytes.baseAddress!, count: bytes.count)
        }
        record.pointee.leaveCount = leaveBytes.count
    }

    /// Marks whether the terminal needs restoring. Set before changing the terminal, so a crash
    /// part-way through `enter` still restores it.
    static func setActive(_ active: Bool) {
        restoreRecord?.pointee.active = active ? 1 : 0
    }

    /// If the terminal is entered, writes the leave sequences and restores the saved settings.
    ///
    /// Async-signal-safe: it calls only `write` and `tcsetattr`, and touches only the record.
    static func restoreIfActive() {
        guard let record = restoreRecord, record.pointee.active != 0 else { return }
        record.pointee.active = 0
        let descriptor = record.pointee.descriptor
        let bytes = record.pointee.leaveBytes
        let count = record.pointee.leaveCount
        var offset = 0
        while offset < count {
            let written = write(descriptor, bytes + offset, count - offset)
            if written > 0 {
                offset += written
            } else if written < 0 && errno == EINTR {
                continue
            } else {
                break  // The terminal is gone; there is nothing left to restore it on.
            }
        }
        _ = tcsetattr(descriptor, TCSANOW, record.pointee.settings)
    }

    private static let crashSignals = [SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE]
    @MainActor private static var crashHandlersInstalled = false

    /// Installs the crash-signal handler, on an alternate stack so a stack overflow can still run
    /// it. Call on the main thread (the alternate stack is per thread), after `prepare`.
    @MainActor
    static func installCrashHandlers() {
        guard !crashHandlersInstalled else { return }
        crashHandlersInstalled = true

        var current = stack_t()
        if sigaltstack(nil, &current) == 0 && current.ss_flags & SS_DISABLE != 0 {
            let size = 64 * 1024  // Comfortably above SIGSTKSZ (128 KiB is never needed here).
            var stack = stack_t(
                ss_sp: UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16), ss_size: size, ss_flags: 0)
            _ = sigaltstack(&stack, nil)
        }

        for signal in crashSignals {
            var action = sigaction()
            action.__sigaction_u.__sa_handler = handleCrashSignal
            action.sa_flags = SA_ONSTACK
            sigemptyset(&action.sa_mask)
            _ = sigaction(signal, &action, nil)
        }
    }
}

/// The crash-signal handler: restore the terminal, restore the default action, re-raise.
///
/// Calls only `write` and `tcsetattr` (inside `restoreIfActive`), `signal` and `raise`, all
/// async-signal-safe. `SA_RESETHAND` is not used because sigaction(2) says it is silently ignored
/// for `SIGILL` and `SIGTRAP`, and a Swift trap is `SIGTRAP`. The re-raised signal is blocked
/// while this handler runs, so it is delivered with the default action as soon as it returns.
private func handleCrashSignal(_ signal: Int32) {
    TerminalRestore.restoreIfActive()
    _ = Darwin.signal(signal, SIG_DFL)
    _ = raise(signal)
}

/// Lets a dispatch source observe a signal that would otherwise terminate the process.
///
/// dispatch_source_create(3): a signal source does not change delivery, so a signal that
/// terminates by default must be ignored or caught. It is caught with this empty handler rather
/// than ignored, because `exec` resets caught signals to the default but keeps ignored ones
/// ignored, and child processes should not inherit an ignored `SIGINT` or `SIGTERM`.
private func catchSignalForDispatch(_ signal: Int32) {}

/// Dispatch signal sources on the main queue.
@MainActor
final class SignalSources {
    private var sources: [DispatchSourceSignal] = []

    /// Calls `handler` on the main actor each time `signal` arrives. With `catching`, the signal's
    /// default action is replaced first, which a signal that terminates by default needs.
    func observe(_ signal: Int32, catching: Bool = false, handler: @escaping @MainActor () -> Void) {
        if catching {
            var action = sigaction()
            action.__sigaction_u.__sa_handler = catchSignalForDispatch
            action.sa_flags = SA_RESTART
            sigemptyset(&action.sa_mask)
            _ = sigaction(signal, &action, nil)
        }
        let source = DispatchSource.makeSignalSource(signal: signal, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated { handler() }
        }
        source.resume()
        sources.append(source)
    }
}
