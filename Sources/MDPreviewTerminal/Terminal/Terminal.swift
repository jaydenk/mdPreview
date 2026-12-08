import Darwin
import Dispatch
import Foundation

/// The controlling terminal: raw mode, the alternate screen, keys, frames, resize, suspend, and
/// putting everything back on every exit path.
///
/// Sequences are xterm's (ctlseqs): `CSI ? 1049 h/l` alternate screen, `CSI ? 25 h/l` cursor,
/// `CSI ? 7 h/l` auto-wrap, `CSI ? 1000 h/l` and `CSI ? 1006 h/l` mouse reporting in SGR form,
/// `CSI H` cursor home, `CSI K` erase to end of line, `CSI 2 J` erase the whole screen (as in
/// terminfo `clear`), `CSI 0 m` reset attributes and `CSI ? 2004 h/l` bracketed paste (terminfo
/// `BE`/`BD`), so pasted text arrives marked and is never run as keys; terminals without it
/// ignore the mode.
/// `CSI ? 2026 h/l` is not in ctlseqs: it is the synchronised-output extension (begin and end
/// synchronised update), which terminfo describes with the `Sync` capability; terminals without
/// it ignore the unknown private mode. The window title sequences are `TerminalTitle`'s.
///
/// One per process: the restore record used by the crash handler is process-wide.
@MainActor
final class Terminal {
    nonisolated static let enterSequence = "\u{1B}[?1049h\u{1B}[?25l\u{1B}[?7l\u{1B}[?2004h"
    /// Also the bytes the crash handler writes (prepared in `init`, before it is installed),
    /// followed there by the title's restore when the title is set.
    nonisolated static let leaveSequence =
        "\u{1B}[?2004l\u{1B}[?1000l\u{1B}[?1006l\u{1B}[0m\u{1B}[?7h\u{1B}[?25h\u{1B}[?1049l"
    nonisolated static let mouseOnSequence = "\u{1B}[?1000h\u{1B}[?1006h"
    nonisolated static let mouseOffSequence = "\u{1B}[?1000l\u{1B}[?1006l"

    /// The status for a terminal that went away (a closed pane), as if by `SIGHUP`.
    private static let hangUpStatus: Int32 = 128 + SIGHUP

    private let descriptor: Int32
    private let rawSettings: termios
    private let signals = SignalSources()
    /// Whether the caller wants the terminal (between `enter` and `leave`).
    private var entered = false
    /// Whether the terminal has actually been taken: raw mode set and the enter sequences written.
    /// Nothing is drawn and no key is read unless it is.
    private var taken = false
    private var mouseReporting = false
    /// Set by `repaint`: the next frame starts by clearing the whole screen.
    private var clearsNextFrame = false
    private var decoder = KeyDecoder()
    private var flushGeneration = 0
    private var readSource: DispatchSourceRead?
    /// True while the read source is suspended because the terminal is not taken.
    private var readsPaused = false
    /// What sets the window title on taking the terminal (`TerminalTitle.set`), or nil when the
    /// title is not set. The restore (`TerminalTitle.pop`) is in the leave bytes, so every leave,
    /// crash included, puts the old title back.
    private var titleSetSequence: String?
    /// Whether the old title is saved on the terminal's title stack (`TerminalTitle.push`) and
    /// not yet restored. Taking the terminal again without leaving it (after a stop from outside,
    /// or the second take that follows SIGCONT after `suspend`) must not save it again: the one
    /// restore would then bring back the viewer's own title.
    private var titleSaved = false
    private var onKey: (@MainActor (Key) -> Void)?
    private var onResize: (@MainActor () -> Void)?

    /// Called on the main actor when the process is about to end from inside the terminal: a
    /// termination signal (`SIGTERM`, `SIGHUP`, `SIGINT`, `SIGQUIT`) or the terminal going away.
    /// It runs before the terminal is restored and the process exits, so it must be quick and
    /// must not use the terminal. It is not called on a crash: the crash handler only restores
    /// the terminal.
    var onTerminate: (@MainActor () -> Void)?

    /// Whether `--color=auto` uses colour here, by `ColourPolicy`: the environment
    /// (`NO_COLOR`, `CLICOLOR_FORCE`, `CLICOLOR`, `TERM`) for output that is a terminal.
    let supportsColour: Bool

    /// How long a lone ESC waits for the rest of a sequence before it is the Escape key.
    var escapeDelay = KeyDecoder.escapeDelay

    /// How long a paste whose end marker has not arrived waits for more input before it is
    /// abandoned. Longer than `escapeDelay`, so a paste that reaches the terminal in pieces
    /// (through tmux or ssh) is not cut short and its remainder read as keys.
    static let unterminatedPasteDelay = Duration.seconds(1)

    /// Opens /dev/tty for input and output (so piped standard input still leaves the keyboard
    /// usable). Nil when there is no controlling terminal.
    ///
    /// `titleSequences` (from `TerminalTitle.sequences`) set the window title while the terminal
    /// is taken and put it back when it is left; nil leaves the title alone.
    init?(titleSequences: (enter: String, leave: String)? = nil) {
        let descriptor = open("/dev/tty", O_RDWR | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var original = termios()
        guard isatty(descriptor) != 0, tcgetattr(descriptor, &original) == 0 else {
            close(descriptor)
            return nil
        }
        self.descriptor = descriptor
        self.rawSettings = Self.raw(from: original)
        self.supportsColour = ColourPolicy.usesColour(
            .auto, environment: ProcessInfo.processInfo.environment, outputIsTerminal: true)

        // `TerminalTitle.sequences` gives the save and the set together; they are written apart.
        self.titleSetSequence = titleSequences.map { sequences in
            sequences.enter.hasPrefix(TerminalTitle.push)
                ? String(sequences.enter.dropFirst(TerminalTitle.push.count)) : sequences.enter
        }

        let leave = Self.leaveSequence + (titleSequences?.leave ?? "")
        TerminalRestore.prepare(descriptor: descriptor, settings: original, leaveBytes: Array(leave.utf8))
        TerminalRestore.installCrashHandlers()
        TerminalRestore.ignoreBrokenPipes()
        // Taking the terminal from the background must stop the process with SIGTTOU, so make
        // sure it has its default action and is not blocked (a parent may have changed either).
        _ = signal(SIGTTOU, SIG_DFL)
        var ttou = sigset_t()
        sigemptyset(&ttou)
        sigaddset(&ttou, SIGTTOU)
        _ = pthread_sigmask(SIG_UNBLOCK, &ttou, nil)
        for signal in [SIGTERM, SIGHUP, SIGINT, SIGQUIT] {
            signals.observe(signal, catching: .recordingTermination) { [weak self] in
                // Not for a delivery the handler never caught (one made while it was ignored,
                // during `whileChildRuns`).
                guard SignalSources.wasCaught(signal) else { return }
                guard let self else { exit(128 + signal) }
                terminate(status: 128 + signal)
            }
        }
        // After any stop (our own suspend, or SIGSTOP from outside) the shell may have changed
        // the terminal, so take it again: raw mode, the screen, a redraw. Caught without
        // SA_RESTART so that SIGCONT also wakes a `tcsetattr` waiting in the background. Set up
        // here, not in `start`, because `enter` may stop the process (started with `&`) before
        // `start` is called.
        signals.observe(SIGCONT, catching: .interrupting) { [weak self] in
            guard let self, entered else { return }
            taken = false
            takeTerminal()
        }
        // A stop from outside (`kill -TSTP`) would otherwise stop the process with the alternate
        // screen up and the terminal raw. Caught, it stops the way Ctrl-Z does: leave, stop, take
        // the terminal again on continue. Ctrl-Z itself is a key here (raw mode turns off ISIG).
        signals.observe(SIGTSTP, catching: .recordingStop) { [weak self] in
            guard SignalSources.takeStopRequest(), let self else { return }
            suspend()
        }
    }

    /// dispatch_source_create(3), "Cancellation": a suspended source must be resumed before it can be
    /// released (libdispatch traps otherwise). The read source is suspended after `leave`, and before
    /// the terminal is first taken, so it is cancelled, then resumed, before it goes.
    isolated deinit {
        guard let readSource else { return }
        readSource.cancel()
        if readsPaused { readSource.resume() }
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
    /// As vim and less do, the viewer does not run in the background: from a background process
    /// group (started with `&`, or continued with `bg`) it stops with SIGTTOU until `fg`, which
    /// always sends SIGCONT to a stopped job; see `takeTerminal`.
    func enter() {
        guard !entered else { return }
        entered = true
        takeTerminal()
    }

    /// Undoes `enter`. Idempotent. `atexit` and the crash handler use the same restore
    /// (`TerminalRestore.restoreIfActive`), which this calls.
    func leave() {
        guard entered else { return }
        entered = false
        taken = false
        titleSaved = false  // The restore below pops it.
        pauseReads()
        TerminalRestore.restoreIfActive()
    }

    func setMouseReporting(_ on: Bool) {
        mouseReporting = on
        if ownsTerminal { write(on ? Self.mouseOnSequence : Self.mouseOffSequence) }
    }

    /// Writes one whole frame inside a synchronised-output bracket. Does nothing unless the
    /// terminal is taken and still in this process's hands; taking it calls the resize callback,
    /// which redraws at the current size.
    func draw(_ lines: [String]) {
        guard ownsTerminal else { return }
        write(Self.frame(lines, rows: size.rows, clearingFirst: clearsNextFrame))
        clearsNextFrame = false
    }

    /// Makes the next frame drawn clear the whole screen (`CSI 2 J`) before it writes every row,
    /// for a screen something else has written over (Ctrl-L). The clear goes inside that frame's
    /// synchronised-output bracket, so a terminal that supports it never shows the blank screen.
    func repaint() {
        clearsNextFrame = true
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
        if taken {
            source.resume()
        } else {
            readsPaused = true  // Dispatch sources start suspended; resumed when the terminal is taken.
        }

        // Only a taken terminal is drawn on; `takeTerminal` redraws at the size of the moment.
        signals.observe(SIGWINCH) { [weak self] in
            guard let self, taken else { return }
            self.onResize?()
        }
    }

    /// Leave, stop the process as Ctrl-Z would, and re-enter on continue.
    func suspend() {
        // Ctrl-Z makes the terminal send SIGTSTP to the foreground process group, so do the same,
        // with SIGTSTP at its default action so that it stops the process rather than being
        // caught. The process stops inside `kill` and carries on from here when continued. In an
        // orphaned process group (no job-control shell that could resume it) the kernel discards
        // the signal, as it would Ctrl-Z, and this returns at once.
        whileReleased { kill(0, SIGTSTP) }
    }

    /// Leaves the terminal, runs `body` with `SIGTSTP` at its default action, and takes the
    /// terminal again if it was entered. `suspend` stops the process in `body`; a program run in
    /// the terminal goes there too, so that Ctrl-Z in it stops this process with it, as a shell's
    /// job would, rather than leaving a caught `SIGTSTP` to stop the viewer once it has come back.
    /// A caught `SIGTSTP` whose source has not run is dropped before the terminal is taken again:
    /// the process has just been given back the terminal, which is what that stop would end with.
    func whileReleased(_ body: () -> Void) {
        let wasEntered = entered
        leave()
        SignalSources.withDefaultAction(for: SIGTSTP) {
            body()
            SignalSources.discardStopRequest()
        }
        if wasEntered { enter() }
    }

    /// `whileReleased` for a program run in the terminal (the editor): as well, `SIGINT` and
    /// `SIGQUIT` are ignored while it runs, as git does around an editor, so Ctrl-C or Ctrl-\
    /// typed to that program ends it and not the viewer. Their handlers are put back afterwards;
    /// the program, spawned with every signal at its default, still gets them. A delivery made
    /// while they were ignored is never recorded, and its source event does nothing
    /// (`SignalSources.wasCaught`). `SIGTERM` and `SIGHUP` stay caught: `HandOff.spawnAndWait`
    /// passes them on to the program, and the viewer ends once the program has.
    ///
    /// Nothing is run, and the terminal is not given up, when a termination signal has already
    /// arrived and its source has yet to run: the viewer is about to end.
    func whileChildRuns(_ body: () -> Void) {
        guard !SignalSources.terminationSignalArrived else { return }
        whileReleased {
            SignalSources.withIgnored([SIGINT, SIGQUIT], body)
        }
    }

    /// Writes a whole control sequence the caller has built (such as `Clipboard.osc52Sequence`),
    /// outside any frame. Does nothing unless the terminal is taken and still in this process's
    /// hands. The caller must never pass text from the document: only a sequence it has made safe.
    func writeControl(_ sequence: String) {
        if ownsTerminal { write(sequence) }
    }

    /// Shows `fileName` as the window title, for a new file shown in place. Sends only `OSC 2`:
    /// the title saved on entering stays on the terminal's stack, and the one restore in the leave
    /// bytes puts it back. Does nothing where the title is not set (`init`'s `titleSequences`).
    func setTitle(_ fileName: String) {
        guard titleSetSequence != nil else { return }
        titleSetSequence = TerminalTitle.set(fileName)
        if ownsTerminal { write(TerminalTitle.set(fileName)) }
    }

    // MARK: - Pure pieces

    /// One frame: lines from the top-left corner, each followed by erase-to-end-of-line, clipped
    /// to `rows` so the last line never scrolls the screen. With `clearingFirst`, the whole
    /// screen is erased before the first line.
    nonisolated static func frame(_ lines: [String], rows: Int, clearingFirst: Bool = false) -> String {
        var frame = "\u{1B}[?2026h" + (clearingFirst ? "\u{1B}[2J" : "") + "\u{1B}[H"
        for (index, line) in lines.prefix(max(0, rows)).enumerated() {
            if index > 0 { frame += "\r\n" }
            frame += line
            frame += "\u{1B}[K"
        }
        frame += "\u{1B}[?2026l"
        return frame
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

    /// Sets raw mode, writes the enter sequences (the title's too, and mouse reporting if it was
    /// on), resumes reading keys and redraws.
    ///
    /// The raw-mode `tcsetattr` does the waiting for the foreground (termios(4), "Terminal Access
    /// Control"): from a background process group, with SIGTTOU at its default action and not
    /// blocked, the kernel sends SIGTTOU to the group, which stops it the conventional way, and
    /// retries when it is continued; `fg` continues a stopped job and makes it the foreground. So:
    /// - It succeeds once the process is in the foreground.
    /// - SIGCONT is caught without SA_RESTART, so continuing wakes the call at once with `EINTR`
    ///   (the kernel would otherwise retry only on its next one-second tick); it is retried.
    /// - A termination signal also interrupts it (`EINTR`, also without SA_RESTART). Then it is not
    ///   retried, and no later attempt is made: returning lets the signal's source run, which
    ///   restores and exits. xnu delivers a
    ///   signal sent to the process to the first thread that does not block it, the main thread.
    /// - `EIO` means the process is in the background of an orphaned process group, where the
    ///   kernel will not stop it because nothing could ever bring it back, or that the terminal
    ///   was revoked. Either way the terminal is gone.
    private func takeTerminal() {
        guard entered, !taken else { return }
        // A termination signal whose source has not run yet (the event can be queued behind
        // this one): taking the terminal now could stop the process again before that source
        // gets to restore and exit.
        guard !SignalSources.terminationSignalArrived else { return }
        guard tcgetpgrp(descriptor) != -1 else { terminalGone() }
        let wasActive = TerminalRestore.isActive
        TerminalRestore.setActive(true)  // Before the change, so a crash part-way still restores.
        var settings = rawSettings
        while tcsetattr(descriptor, TCSANOW, &settings) != 0 {
            let error = errno
            if error == EINTR && !SignalSources.terminationSignalArrived { continue }
            if !wasActive { TerminalRestore.setActive(false) }
            if error == EINTR { return }
            terminalGone()
        }
        taken = true
        var title = ""
        if let titleSetSequence {
            title = (titleSaved ? "" : TerminalTitle.push) + titleSetSequence
            titleSaved = true
        }
        write(Self.enterSequence + title + (mouseReporting ? Self.mouseOnSequence : ""))
        if readsPaused {
            readsPaused = false
            readSource?.resume()
        }
        onResize?()
    }

    /// The terminal went away (the pane or window was closed, or it was revoked): end as for
    /// SIGHUP.
    private func terminalGone() -> Never {
        terminate(status: Self.hangUpStatus)
    }

    /// Tells the owner (`onTerminate`, at most once), restores the terminal and exits.
    private func terminate(status: Int32) -> Never {
        let callback = onTerminate
        onTerminate = nil
        callback?()
        leave()
        exit(status)
    }

    private func pauseReads() {
        guard let readSource, !readsPaused else { return }
        readsPaused = true
        readSource.suspend()
    }

    /// Whether the terminal is taken and this process's group is still its foreground group.
    /// After a stop from outside and `bg`, the terminal still counts as taken until the SIGCONT
    /// source runs, but belongs to the shell; events that run before then must neither draw
    /// nor read. A failed `tcgetpgrp` means the terminal is gone.
    private var ownsTerminal: Bool {
        guard taken else { return false }
        let group = tcgetpgrp(descriptor)
        guard group != -1 else { terminalGone() }
        return group == getpgrp()
    }

    private func readInput() {
        guard taken else {
            pauseReads()
            return
        }
        // Taken, but the terminal may since have been given to another process group (a stop
        // from outside, then `bg`): take it again, which stops this process until `fg`, rather
        // than read from the background.
        guard ownsTerminal else {
            taken = false
            pauseReads()
            takeTerminal()
            return
        }
        // There is a small window between that check and the `read`: a stop and `bg` landing in
        // it leave the read made from the background, which makes the kernel send SIGTTIN, whose
        // default action stops the process (termios(4), "Terminal Access Control"). That recovers
        // on `fg`: SIGCONT, caught without SA_RESTART, ends the read with EINTR (ignored below),
        // its source takes the terminal again, and the keys are read on the next read event.
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = read(descriptor, &buffer, buffer.count)
        if count > 0 {
            deliver(decoder.feed(Array(buffer[..<count])))
            scheduleFlush()
        } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
            terminalGone()
        }
    }

    /// A lone ESC is only the Escape key if nothing follows within `escapeDelay`; an unfinished
    /// paste is abandoned if nothing follows within `unterminatedPasteDelay`.
    private func scheduleFlush() {
        flushGeneration &+= 1
        let generation = flushGeneration
        let (seconds, attoseconds) = (decoder.isInPaste ? Self.unterminatedPasteDelay : escapeDelay).components
        let delay = DispatchTimeInterval.nanoseconds(Int(seconds) * 1_000_000_000 + Int(attoseconds / 1_000_000_000))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.flushGeneration == generation, self.ownsTerminal else { return }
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
