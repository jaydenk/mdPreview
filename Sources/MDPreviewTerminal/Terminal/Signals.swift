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

/// Set once by `TerminalRestore.prepare`, before the crash handlers and `atexit` hook exist, and
/// never changed after; everything else is changed through `pointee`.
///
/// Reading it must involve no Swift runtime call, because the crash handler reads it:
/// - Its initial value is a constant (`nil`), so the compiler emits it as static data and there
///   is no lazy-initialisation `swift_once` on access (a global `let` with a computed value, or a
///   `var` with a non-constant one, would get one).
/// - `@exclusivity(unchecked)` turns off dynamic exclusivity checking for it. Without it every
///   access calls `swift_beginAccess`/`swift_endAccess`, and `swift_beginAccess` can `malloc`.
/// `TerminalTests.crashPathIsSignalSafe` disassembles the built binary to keep it that way.
@exclusivity(unchecked) nonisolated(unsafe) private var restoreRecord: UnsafeMutablePointer<RestoreRecord>? = nil

/// Restores the terminal on every exit path the process can take.
///
/// - Quit and `exit`: `atexit` runs `restoreIfActive`.
/// - Termination signals (`SIGTERM`, `SIGHUP`, `SIGINT`, `SIGQUIT`): dispatch signal sources run
///   on the main queue, where the handler may do anything; see `SignalSources` and `Terminal`.
/// - Crash signals (`SIGSEGV`, `SIGBUS`, `SIGILL`, `SIGTRAP`, `SIGABRT`, `SIGFPE`, `SIGSYS`,
///   `SIGEMT`): a `sigaction` handler that makes only async-signal-safe calls (sigaction(2) lists
///   them) and no Swift runtime calls.
enum TerminalRestore {
    private static let leaveCapacity = 256

    /// Records the terminal to restore. Call once per process (there is one restore record, so a
    /// second terminal would silently take over the first one's restore), before
    /// `installCrashHandlers`.
    static func prepare(descriptor: Int32, settings: termios, leaveBytes: [UInt8]) {
        precondition(restoreRecord == nil, "TerminalRestore.prepare may run only once per process")
        precondition(leaveBytes.count <= leaveCapacity, "leave sequence too long")
        let record = UnsafeMutablePointer<RestoreRecord>.allocate(capacity: 1)
        record.initialize(
            to: RestoreRecord(
                descriptor: descriptor, active: 0, settings: .allocate(capacity: 1),
                leaveBytes: .allocate(capacity: leaveCapacity), leaveCount: leaveBytes.count))
        record.pointee.settings.initialize(to: settings)
        leaveBytes.withUnsafeBufferPointer { bytes in
            record.pointee.leaveBytes.initialize(from: bytes.baseAddress!, count: bytes.count)
        }
        restoreRecord = record
        atexit { TerminalRestore.restoreIfActive() }
    }

    /// Marks whether the terminal needs restoring. Set before changing the terminal, so a crash
    /// part-way through `enter` still restores it.
    static func setActive(_ active: Bool) {
        restoreRecord?.pointee.active = active ? 1 : 0
    }

    /// If the terminal is entered, writes the leave sequences and restores the saved settings.
    ///
    /// Async-signal-safe, and free of Swift runtime calls: it calls only `write`, `__error` (what
    /// `errno` reads), `sigemptyset`, `sigaddset`, `sigprocmask` and `tcsetattr`, and touches
    /// only the record. `SIGTTOU` is blocked around `tcsetattr`: from a background process group
    /// (after Ctrl-Z then `bg`) `tcsetattr` would otherwise stop the process instead of letting it
    /// finish; with the signal blocked the call goes ahead (termios(4), "Terminal Access Control").
    static func restoreIfActive() {
        guard let record = restoreRecord, record.pointee.active != 0 else { return }
        record.pointee.active = 0
        let descriptor = record.pointee.descriptor
        let bytes = record.pointee.leaveBytes
        let count = record.pointee.leaveCount
        var offset = 0
        while offset < count {
            // Wrapping arithmetic: it cannot overflow here, and it keeps the debug build from
            // calling the standard library's overflow-trap routine on this path.
            let written = write(descriptor, bytes.advanced(by: offset), count &- offset)
            if written > 0 {
                offset &+= written
            } else if written < 0, let error = __error(), error.pointee == EINTR {  // `if let`: no unwrap trap.
                continue
            } else {
                break  // The terminal is gone; there is nothing left to restore it on.
            }
        }
        var blocked = sigset_t()
        var previous = sigset_t()
        sigemptyset(&blocked)
        sigaddset(&blocked, SIGTTOU)
        _ = sigprocmask(SIG_BLOCK, &blocked, &previous)
        _ = tcsetattr(descriptor, TCSANOW, record.pointee.settings)
        _ = sigprocmask(SIG_SETMASK, &previous, nil)
    }

    private static let crashSignals = [SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE, SIGSYS, SIGEMT]
    @MainActor private static var crashHandlersInstalled = false

    /// Installs the crash-signal handler for every crash signal, on an alternate stack so a stack
    /// overflow can still run it. Call on the main thread, after `prepare`. The alternate stack is
    /// per thread and is set up only for the main thread, where all the viewer's code runs; a stack
    /// overflow on another thread cannot run the handler and so cannot restore the terminal.
    @MainActor
    static func installCrashHandlers() {
        guard !crashHandlersInstalled else { return }
        crashHandlersInstalled = true

        var current = stack_t()
        if sigaltstack(nil, &current) == 0 && current.ss_flags & SS_DISABLE != 0 {
            let size = Int(SIGSTKSZ)  // 128 KiB in the macOS SDK.
            var stack = stack_t(
                ss_sp: UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16), ss_size: size, ss_flags: 0)
            _ = sigaltstack(&stack, nil)
        }

        for signal in crashSignals { installCrashHandler(for: signal) }
    }

    /// Installs the crash-signal handler for one signal. `--terminal-check` also uses it for
    /// `SIGUSR1`, to run the crash path without leaving a crash report.
    static func installCrashHandler(for signal: Int32) {
        var action = sigaction()
        action.__sigaction_u.__sa_handler = handleCrashSignal
        action.sa_flags = SA_ONSTACK
        sigemptyset(&action.sa_mask)
        _ = sigaction(signal, &action, nil)
    }

    /// Makes writing to a closed pipe return `EPIPE` instead of ending the process. The signal is
    /// caught by an empty handler rather than set to `SIG_IGN`, so programs this process starts
    /// (which `exec` resets to the default action) still get the usual `SIGPIPE` behaviour.
    static func ignoreBrokenPipes() {
        var action = sigaction()
        action.__sigaction_u.__sa_handler = catchSignalForDispatch
        action.sa_flags = SA_RESTART
        sigemptyset(&action.sa_mask)
        _ = sigaction(SIGPIPE, &action, nil)
    }
}

/// The crash-signal handler: restore the terminal, restore the default action, re-raise.
///
/// Besides `restoreIfActive` it calls only `signal` and `raise`, all async-signal-safe, and no Swift
/// runtime function. The default action is passed as `nil`, which is `SIG_DFL` (`(void (*)(int))0`
/// in <sys/signal.h>), so as not to call the Darwin overlay's `SIG_DFL` accessor here.
/// `SA_RESETHAND` is not used because sigaction(2) says it is silently ignored for `SIGILL` and
/// `SIGTRAP`, and a Swift trap is `SIGTRAP`. The re-raised signal is blocked while this handler
/// runs, so it is delivered with the default action as soon as it returns.
private func handleCrashSignal(_ signal: Int32) {
    TerminalRestore.restoreIfActive()
    _ = Darwin.signal(signal, nil)
    _ = raise(signal)
}

/// Lets a dispatch source observe a signal that would otherwise terminate the process, and keeps
/// `SIGPIPE` from ending it.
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
