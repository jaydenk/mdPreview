import Darwin
import Dispatch
import Foundation

/// The controlling terminal: raw mode, the alternate screen, keys, frames, resize, suspend, and
/// putting everything back on every exit path.
///
/// Sequences are xterm's (ctlseqs): `CSI ? 1049 h/l` alternate screen, `CSI ? 25 h/l` cursor,
/// `CSI ? 7 h/l` auto-wrap, `CSI ? 1000 h/l` and `CSI ? 1006 h/l` mouse reporting in SGR form,
/// `CSI H` cursor home, `CSI K` erase to end of line and `CSI 0 m` reset attributes.
/// `CSI ? 2026 h/l` is not in ctlseqs: it is the synchronised-output extension (begin and end
/// synchronised update), which terminfo describes with the `Sync` capability; terminals without
/// it ignore the unknown private mode.
///
/// One per process: the restore record used by the crash handler is process-wide.
@MainActor
final class Terminal {
    nonisolated static let enterSequence = "\u{1B}[?1049h\u{1B}[?25l\u{1B}[?7l"
    nonisolated static let leaveSequence = "\u{1B}[?1000l\u{1B}[?1006l\u{1B}[0m\u{1B}[?7h\u{1B}[?25h\u{1B}[?1049l"
    nonisolated static let mouseOnSequence = "\u{1B}[?1000h\u{1B}[?1006h"
    nonisolated static let mouseOffSequence = "\u{1B}[?1000l\u{1B}[?1006l"

    /// The status for a terminal that went away (a closed pane), as if by `SIGHUP`.
    private static let hangUpStatus: Int32 = 128 + SIGHUP

    private let descriptor: Int32
    private let rawSettings: termios
    private let signals = SignalSources()
    private var entered = false
    private var mouseReporting = false
    private var decoder = KeyDecoder()
    private var flushGeneration = 0
    private var readSource: DispatchSourceRead?
    /// True while the read source is suspended because the process is in the background.
    private var readsPaused = false
    private var onKey: (@MainActor (Key) -> Void)?
    private var onResize: (@MainActor () -> Void)?

    /// False when `NO_COLOR` is set to a non-empty value or `TERM` is `dumb`.
    let supportsColour: Bool

    /// Opens /dev/tty for input and output (so piped standard input still leaves the keyboard
    /// usable). Nil when there is no controlling terminal.
    init?() {
        let descriptor = open("/dev/tty", O_RDWR | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var original = termios()
        guard isatty(descriptor) != 0, tcgetattr(descriptor, &original) == 0 else {
            close(descriptor)
            return nil
        }
        self.descriptor = descriptor
        self.rawSettings = Self.raw(from: original)
        self.supportsColour = Self.supportsColour(environment: ProcessInfo.processInfo.environment)

        TerminalRestore.prepare(descriptor: descriptor, settings: original, leaveBytes: Array(Self.leaveSequence.utf8))
        TerminalRestore.installCrashHandlers()
        TerminalRestore.ignoreBrokenPipes()
        for signal in [SIGTERM, SIGHUP, SIGINT, SIGQUIT] {
            signals.observe(signal, catching: true) { [weak self] in
                self?.leave()
                exit(128 + signal)
            }
        }
    }

    /// The window size in cells; a zero dimension (some terminals report none) falls back to 80 × 24.
    var size: TerminalSize {
        var window = winsize()
        guard ioctl(descriptor, TIOCGWINSZ, &window) == 0 else { return TerminalSize(columns: 80, rows: 24) }
        return TerminalSize(
            columns: window.ws_col == 0 ? 80 : Int(window.ws_col),
            rows: window.ws_row == 0 ? 24 : Int(window.ws_row))
    }

    /// Raw mode, alternate screen, hidden cursor. Idempotent.
    ///
    /// From a background process group (started with `&`, or continued with `bg`) the terminal
    /// belongs to the shell, so nothing is changed or drawn and keys are not read; the terminal is
    /// taken when the process is brought to the foreground, which sends `SIGCONT`.
    func enter() {
        guard !entered else { return }
        entered = true
        takeTerminalIfForeground()
    }

    /// Undoes `enter`. Idempotent. `atexit` and the crash handler use the same restore
    /// (`TerminalRestore.restoreIfActive`), which this calls.
    func leave() {
        guard entered else { return }
        entered = false
        TerminalRestore.restoreIfActive()
    }

    func setMouseReporting(_ on: Bool) {
        mouseReporting = on
        if entered && isForeground { write(on ? Self.mouseOnSequence : Self.mouseOffSequence) }
    }

    /// Writes one whole frame inside a synchronised-output bracket.
    func draw(_ lines: [String]) {
        guard entered && isForeground else { return }
        write(Self.frame(lines, rows: size.rows))
    }

    /// Calls back on the main actor for each key, and for each size change.
    func start(onKey: @escaping @MainActor (Key) -> Void, onResize: @escaping @MainActor () -> Void) {
        guard readSource == nil else { return }
        self.onKey = onKey
        self.onResize = onResize

        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.readInput() }
        }
        readSource = source
        if entered && !isForeground {
            readsPaused = true  // Dispatch sources start suspended; resumed on reaching the foreground.
        } else {
            source.resume()
        }

        signals.observe(SIGWINCH) { [weak self] in self?.onResize?() }
        // After any stop (our own suspend, or SIGSTOP from outside) the shell may have changed
        // the terminal, so put raw mode and the screen back and redraw. Continued in the
        // background (`bg`), leave the terminal to the shell until `fg`.
        signals.observe(SIGCONT) { [weak self] in
            guard let self else { return }
            if entered { takeTerminalIfForeground() }
            self.onResize?()
        }
    }

    /// Leave, stop the process as Ctrl-Z would, and re-enter on continue.
    func suspend() {
        let wasEntered = entered
        leave()
        // Ctrl-Z makes the terminal send SIGTSTP to the foreground process group, so do the same.
        // The process stops inside `kill` and carries on from here when continued. In an orphaned
        // process group (no job-control shell that could resume it) the kernel discards the
        // signal, as it would Ctrl-Z, and this returns at once.
        kill(0, SIGTSTP)
        if wasEntered { enter() }
        onResize?()
    }

    // MARK: - Pure pieces

    /// One frame: lines from the top-left corner, each followed by erase-to-end-of-line, clipped
    /// to `rows` so the last line never scrolls the screen.
    nonisolated static func frame(_ lines: [String], rows: Int) -> String {
        var frame = "\u{1B}[?2026h\u{1B}[H"
        for (index, line) in lines.prefix(max(0, rows)).enumerated() {
            if index > 0 { frame += "\r\n" }
            frame += line
            frame += "\u{1B}[K"
        }
        frame += "\u{1B}[?2026l"
        return frame
    }

    nonisolated static func supportsColour(environment: [String: String]) -> Bool {
        if let noColour = environment["NO_COLOR"], !noColour.isEmpty { return false }
        return environment["TERM"] != "dumb"
    }

    /// `cfmakeraw`, with reads returning as soon as one byte is available.
    private nonisolated static func raw(from original: termios) -> termios {
        var settings = original
        cfmakeraw(&settings)
        withUnsafeMutableBytes(of: &settings.c_cc) { characters in
            characters[Int(VMIN)] = 1
            characters[Int(VTIME)] = 0
        }
        return settings
    }

    // MARK: - Private

    /// Whether this process's group owns the terminal. Changing the settings or reading from a
    /// background group would stop the process with `SIGTTOU` or `SIGTTIN` (termios(4)).
    private var isForeground: Bool {
        tcgetpgrp(descriptor) == getpgrp()
    }

    /// In the foreground: raw mode, the enter sequences and reading keys. In the background: stop
    /// reading keys until the process is brought to the foreground.
    private func takeTerminalIfForeground() {
        if isForeground {
            applyTerminalState()
            if readsPaused {
                readsPaused = false
                readSource?.resume()
            }
        } else {
            pauseReads()
        }
    }

    private func pauseReads() {
        guard let readSource, !readsPaused else { return }
        readsPaused = true
        readSource.suspend()
    }

    /// Raw mode, then the enter sequences (and mouse reporting if it was on).
    private func applyTerminalState() {
        TerminalRestore.setActive(true)
        var settings = rawSettings
        _ = tcsetattr(descriptor, TCSANOW, &settings)
        write(Self.enterSequence + (mouseReporting ? Self.mouseOnSequence : ""))
    }

    private func readInput() {
        // Input typed for the shell can make the terminal readable while this process is in the
        // background, and this event can run before the SIGCONT handler has paused reading.
        // A read from the background would stop the process with SIGTTIN, so pause instead.
        guard isForeground else {
            pauseReads()
            return
        }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = read(descriptor, &buffer, buffer.count)
        if count > 0 {
            deliver(decoder.feed(Array(buffer[..<count])))
            scheduleFlush()
        } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
            // The terminal is gone (the pane or window was closed).
            leave()
            exit(Self.hangUpStatus)
        }
    }

    /// A lone ESC is only the Escape key if nothing follows within `KeyDecoder.escapeDelay`.
    private func scheduleFlush() {
        flushGeneration &+= 1
        let generation = flushGeneration
        let (seconds, attoseconds) = KeyDecoder.escapeDelay.components
        let delay = DispatchTimeInterval.nanoseconds(Int(seconds) * 1_000_000_000 + Int(attoseconds / 1_000_000_000))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.flushGeneration == generation else { return }
                // The rest of a sequence may already be waiting to be read (the main queue was
                // busy when it arrived); then the read source will deliver it and schedule a
                // new flush, so do not cut the sequence short now.
                var pending = pollfd(fd: self.descriptor, events: Int16(POLLIN), revents: 0)
                if poll(&pending, 1, 0) > 0 && pending.revents & Int16(POLLIN) != 0 { return }
                self.deliver(self.decoder.flush())
            }
        }
    }

    private func deliver(_ keys: [Key]) {
        for key in keys { onKey?(key) }
    }

    private func write(_ text: String) {
        var bytes = Array(text.utf8)[...]
        while !bytes.isEmpty {
            let written = bytes.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
            if written > 0 {
                bytes = bytes.dropFirst(written)
            } else if written < 0 && errno == EINTR {
                continue
            } else {
                return
            }
        }
    }
}
