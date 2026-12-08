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

    /// Whether the terminal is marked as needing restoring.
    static var isActive: Bool {
        (restoreRecord?.pointee.active ?? 0) != 0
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
    /// only the record. `SIGTTOU` is blocked around both the `write` and the `tcsetattr`: from a
    /// background process group `tcsetattr` (and, with `stty tostop`, `write`) would otherwise
    /// stop the process instead of letting it finish; with the signal blocked the calls go ahead
    /// (termios(4), "Terminal Access Control"). This is the only place it is blocked.
    static func restoreIfActive() {
        guard let record = restoreRecord, record.pointee.active != 0 else { return }
        record.pointee.active = 0
        let descriptor = record.pointee.descriptor
        let bytes = record.pointee.leaveBytes
        let count = record.pointee.leaveCount
        var blocked = sigset_t()
        var previous = sigset_t()
        sigemptyset(&blocked)
        sigaddset(&blocked, SIGTTOU)
        _ = sigprocmask(SIG_BLOCK, &blocked, &previous)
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
    ///
    /// `run` has already set `SIG_IGN`, so that help, version and printed output (which never
    /// create a `Terminal`) survive a closed pipe; this replaces it for the viewer. Both are kept:
    /// `run`'s covers every mode from the first instruction, and this one keeps the viewer's child
    /// processes from inheriting an ignored `SIGPIPE`.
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

/// One bit (`1 << n`) for each termination signal n (`SIGTERM`, `SIGHUP`, `SIGINT`, `SIGQUIT`) the
/// handler has caught; read on the main thread to tell a termination signal from other
/// interruptions, and which. Statically initialised and without exclusivity checks, like
/// `restoreRecord`, so the handler that sets it makes no Swift runtime call.
@exclusivity(unchecked) nonisolated(unsafe) private var terminationSignalFlags: Int32 = 0

/// Catches a termination signal for its dispatch source and records that it arrived. Plain
/// integer operations only (`&<<` neither traps nor calls the runtime).
private func recordTerminationSignal(_ signal: Int32) {
    terminationSignalFlags |= 1 &<< signal
}

/// Set by `recordStopRequest` when `SIGTSTP` is caught; taken (read and cleared) on the main
/// thread by `SignalSources.takeStopRequest`. Statically initialised and without exclusivity
/// checks, like `terminationSignalFlag`.
@exclusivity(unchecked) nonisolated(unsafe) private var stopRequestFlag: Int32 = 0

/// Catches `SIGTSTP` for its dispatch source and records that a stop was asked for.
private func recordStopRequest(_ signal: Int32) {
    stopRequestFlag = 1
}

/// How `SignalSources.observe` replaces a signal's disposition before observing it.
enum SignalCatching {
    /// Leave the disposition alone (for signals that do not terminate by default).
    case none
    /// Catch with an empty handler and without `SA_RESTART`, so a blocking call on the thread
    /// that takes the signal returns `EINTR`.
    case interrupting
    /// As `.interrupting`, and record the arrival for `SignalSources.terminationSignalArrived`.
    case recordingTermination
    /// As `.interrupting`, and record the arrival for `SignalSources.takeStopRequest`.
    case recordingStop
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

    /// Whether a termination signal has arrived (it may not have reached its source yet).
    nonisolated static var terminationSignalArrived: Bool {
        terminationSignalFlags != 0
    }

    /// Whether the handler caught `signal`. A signal source also counts a delivery the handler
    /// never saw, such as one made while the signal was ignored (kqueue(2), `EVFILT_SIGNAL`), so a
    /// termination source acts only when this is true.
    nonisolated static func wasCaught(_ signal: Int32) -> Bool {
        terminationSignalFlags & (1 &<< signal) != 0
    }

    /// The first caught termination signal, in the order `SIGTERM`, `SIGHUP`, `SIGINT`, `SIGQUIT`;
    /// nil when none has arrived.
    nonisolated static var arrivedTerminationSignal: Int32? {
        [SIGTERM, SIGHUP, SIGINT, SIGQUIT].first { wasCaught($0) }
    }

    /// Forgets caught `signals` whose sources have not run yet.
    static func discardTerminationSignals(_ signals: [Int32]) {
        for signal in signals { terminationSignalFlags &= ~(1 &<< signal) }
    }

    /// Runs `body` with `signals` ignored, then puts back the dispositions they had. A child
    /// started meanwhile still gets them at their default when it is spawned with
    /// `POSIX_SPAWN_SETSIGDEF` (an ignored signal otherwise stays ignored across `exec`).
    static func withIgnored(_ signals: [Int32], _ body: () -> Void) {
        var previous = Array(repeating: sigaction(), count: signals.count)
        for (index, signal) in signals.enumerated() {
            var ignore = sigaction()
            ignore.__sigaction_u.__sa_handler = SIG_IGN
            sigemptyset(&ignore.sa_mask)
            _ = sigaction(signal, &ignore, &previous[index])
        }
        body()
        for (index, signal) in signals.enumerated() { _ = sigaction(signal, &previous[index], nil) }
    }

    /// Whether `SIGTSTP` has been caught since the last call; clears the record.
    ///
    /// A signal source counts every attempt to deliver its signal, also one made while the signal
    /// is at its default action (kqueue(2), `EVFILT_SIGNAL`), which for `SIGTSTP` has already
    /// stopped the process: `Terminal`'s own stop, or Ctrl-Z in a program it runs. Only a `SIGTSTP`
    /// that the handler caught asks for a stop, so the source acts only when this is true. The
    /// handler runs before the source's event: xnu delivers a signal sent to the process to the
    /// first thread that does not block it, the main thread, on whose queue the source runs.
    static func takeStopRequest() -> Bool {
        defer { stopRequestFlag = 0 }
        return stopRequestFlag != 0
    }

    /// Forgets a caught `SIGTSTP` whose source has not run yet.
    static func discardStopRequest() {
        stopRequestFlag = 0
    }

    /// Runs `body` with `signal` at its default action, then puts back the disposition it had.
    static func withDefaultAction(for signal: Int32, _ body: () -> Void) {
        var defaultAction = sigaction()
        defaultAction.__sigaction_u.__sa_handler = nil  // SIG_DFL, `(void (*)(int))0` in <sys/signal.h>.
        sigemptyset(&defaultAction.sa_mask)
        var previous = sigaction()
        _ = sigaction(signal, &defaultAction, &previous)
        body()
        _ = sigaction(signal, &previous, nil)
    }

    /// Calls `handler` on the main actor each time `signal` arrives, after replacing the signal's
    /// disposition as `catching` says (a signal that terminates by default must be caught).
    func observe(_ signal: Int32, catching: SignalCatching = .none, handler: @escaping @MainActor () -> Void) {
        if catching != .none {
            var action = sigaction()
            switch catching {
            case .recordingTermination: action.__sigaction_u.__sa_handler = recordTerminationSignal
            case .recordingStop: action.__sigaction_u.__sa_handler = recordStopRequest
            case .interrupting, .none: action.__sigaction_u.__sa_handler = catchSignalForDispatch
            }
            action.sa_flags = 0  // No SA_RESTART: see `Terminal.takeTerminal`.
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
