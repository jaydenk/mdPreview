import Darwin
import Foundation

/// Handing the document to another program: the reader's editor (`e`), the mdPreview app (`A`)
/// and Finder (`F`), each acting only on the document's own file; and, for a followed link, `open`
/// with a web or mail address, or Finder revealing a local file. A path taken from the document's
/// content is only ever revealed, never opened. The commands are built here, purely; `run` starts
/// one and waits for it.
enum HandOff {
    static let appBundleID = "io.github.jaydenk.mdPreview"

    /// open(1): `-b` opens the file with the application of that bundle identifier, `-R` reveals
    /// the file in Finder instead of opening it.
    static let openTool = "/usr/bin/open"

    /// For tests only (they set it so that no test starts the mdPreview app, Finder or a browser):
    /// when set and not empty, `run` does not start an `open` command but appends it (`open` and
    /// its arguments) to this file as one JSON array of strings a line, and returns 1, as a failed
    /// `open` would, when it cannot write there. The file is opened with `O_NOFOLLOW`. Other
    /// programs (the editor) are run as usual.
    static let openLogVariable = "MDPREVIEW_OPEN_LOG"

    /// Editors that open a file at a line given as `+LINE` before it. Matched by the command's base
    /// name, so a stand-in or a path still counts; any other editor is given the file alone.
    static let editorsTakingLine: Set<String> = [
        "vi", "vim", "nvim", "nano", "emacs", "emacsclient", "micro", "mg", "joe", "ne", "kak",
    ]

    /// The command that edits `file` at `line` with `VISUAL`, else `EDITOR` (an empty or blank
    /// value counts as unset); nil when neither is set.
    ///
    /// The value is a command line the reader chose, and is read the way git reads it: by
    /// `/bin/sh`, as the start of the script `<value> "$@"`, so `code -w`, a quoted path with
    /// spaces or `~` work as they do in a shell. Nothing from the document goes into that script:
    /// the file's absolute path (and `+LINE`) follow as separate arguments, which the script
    /// passes on as `"$@"`, whole. An absolute path starts with `/`, so a file name starting with
    /// `-` or `+` never reads as an option, and spaces, quotes, `$` and newlines stay inside the
    /// one argument.
    static func editorCommand(environment: [String: String], file: URL, line: Int) -> [String]? {
        let isSet = { (value: String?) in value.map { !$0.allSatisfy(\.isWhitespace) } ?? false }
        let value: String
        if let visual = environment["VISUAL"], isSet(visual) {
            value = visual
        } else if let editor = environment["EDITOR"], isSet(editor) {
            value = editor
        } else {
            return nil
        }
        var command = ["/bin/sh", "-c", value + " \"$@\"", value]
        if editorsTakingLine.contains(commandName(of: value)) { command.append("+\(max(line, 1))") }
        command.append(path(of: file))
        return command
    }

    /// `open -b io.github.jaydenk.mdPreview <file>`.
    static func openInAppCommand(file: URL) -> [String] {
        [openTool, "-b", appBundleID, path(of: file)]
    }

    /// `open -R -- <file>`: selects the file in a Finder window, and opens nothing. For `F` (the
    /// document's own file) and for a followed link to a local file. `--` ends the options before
    /// the path (open(1) accepts it), though an absolute path cannot start with `-` anyway.
    static func revealCommand(file: URL) -> [String] {
        [openTool, "-R", "--", path(of: file)]
    }

    /// `open <address>`, for a followed web or mail link. `address` must be the cleaned address
    /// `LinkResolver.hyperlinkAddress` gives (`http`, `https` or `mailto`, so it cannot start with
    /// `-`), never the destination as written; LaunchServices gives it to the browser or the mail app.
    static func openAddressCommand(_ address: String) -> [String] {
        [openTool, address]
    }

    /// The file's absolute path.
    static func path(of file: URL) -> String {
        file.absoluteURL.path
    }

    /// The base name of the program a command line starts with: its first word (a quoted first
    /// word keeps its spaces), after the last `/`.
    static func commandName(of value: String) -> String {
        var rest = value.drop { $0 == " " || $0 == "\t" }
        let word: Substring
        if let quote = rest.first, quote == "\"" || quote == "'" {
            rest = rest.dropFirst()
            word = rest.prefix { $0 != quote }
        } else {
            word = rest.prefix { $0 != " " && $0 != "\t" && $0 != "\n" }
        }
        return String(word.split(separator: "/").last ?? "")
    }

    // MARK: - Running

    /// Starts `arguments` (a program's path, then its arguments) and waits for it to end. Returns
    /// its exit status, 128 + n when signal n ended it, or -1 when it could not be started.
    ///
    /// The program gets this process's environment, every signal at its default action and none
    /// blocked, and only standard input, output and error: for `open`, `/dev/null` (it needs no
    /// terminal, and its error message must not land on the viewer's screen); for anything else
    /// (the editor), the controlling terminal. It runs in this process's group, the terminal's
    /// foreground group, so it can use the terminal, and Ctrl-Z in it stops the viewer with it.
    ///
    /// It waits on the calling thread, so nothing else in the viewer runs meanwhile: no key is
    /// read and no signal's source runs until it has ended. See `spawnAndWait` for what happens
    /// to a termination signal.
    static func run(_ arguments: [String]) -> Int32 {
        guard let program = arguments.first else { return -1 }
        let isOpen = program == openTool
        let arrivedSignal = { SignalSources.arrivedTerminationSignal }
        if isOpen, let log = ProcessInfo.processInfo.environment[openLogVariable], !log.isEmpty {
            guard arrivedSignal() == nil else { return -1 }
            return record(arguments, in: log) ? 0 : 1
        }
        // `open` is short-lived and has no terminal: nothing is passed on to it.
        return spawnAndWait(arguments, streams: isOpen ? "/dev/null" : "/dev/tty",
                            passesOnTermination: !isOpen, arrivedSignal: arrivedSignal)
    }

    /// The signals `spawnAndWait` passes on to the child. `SIGINT` and `SIGQUIT` are not among
    /// them: while the editor runs they are ignored (`Terminal.whileChildRuns`) and go to it
    /// straight from the terminal.
    private static let passedOnSignals = [SIGTERM, SIGHUP]

    /// `run`'s spawn and wait, with the file the child's standard streams open (`streams`) and
    /// the record of caught termination signals (`arrivedSignal`, normally
    /// `SignalSources.arrivedTerminationSignal`) passed in, so tests can drive them.
    ///
    /// - When a termination signal has already arrived (caught, its source not run yet), nothing
    ///   is started and -1 is returned: the viewer is about to end, and a new child would only be
    ///   killed by that signal, or be left behind.
    /// - With `passesOnTermination`, a `SIGTERM` or `SIGHUP` for the viewer while the child runs
    ///   is sent on to the child, and to the child only (never to the process group, which may be
    ///   shared with `make`, a script, `sudo` or a pipeline). The viewer keeps waiting until the
    ///   child has ended, so it never exits with the child still using the terminal; then the
    ///   signal's source ends the viewer. The child is `sh`, which replaces itself with the
    ///   editor when the editor value is one simple command (as `/bin/sh` does for `sh -c`), so
    ///   the signal reaches the editor itself.
    static func spawnAndWait(
        _ arguments: [String], streams: String, passesOnTermination: Bool, arrivedSignal: () -> Int32?
    ) -> Int32 {
        guard let program = arguments.first, arrivedSignal() == nil else { return -1 }

        // Every setup call returns 0 or an error number; any failure means the program is not run.
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return -1 }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawn_file_actions_addopen(&actions, 0, streams, O_RDWR, 0) == 0,
              posix_spawn_file_actions_adddup2(&actions, 0, 1) == 0,
              posix_spawn_file_actions_adddup2(&actions, 0, 2) == 0 else { return -1 }

        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return -1 }
        defer { posix_spawnattr_destroy(&attributes) }
        // Only the three descriptors above are inherited; every signal is put back to its default
        // (the viewer ignores or catches several) and unblocked.
        var allSignals = sigset_t()
        sigfillset(&allSignals)
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        guard posix_spawnattr_setflags(
                &attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK)) == 0,
              posix_spawnattr_setsigdefault(&attributes, &allSignals) == 0,
              posix_spawnattr_setsigmask(&attributes, &noSignals) == 0 else { return -1 }

        let argv = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var child: pid_t = 0
        guard posix_spawn(&child, program, &actions, &attributes, argv, environ) == 0 else { return -1 }

        if passesOnTermination { waitForExit(of: child, passingOn: arrivedSignal) }

        // Reap the child, exactly once, here and nowhere else. After `waitForExit` it has ended,
        // so this returns at once; otherwise it is the whole wait. A caught signal (SIGCONT after
        // a stop, SIGWINCH) interrupts it; it is resumed. waitpid(2) without WUNTRACED reports
        // only the end, not a stop.
        var status: Int32 = 0
        while waitpid(child, &status, 0) == -1 {
            guard errno == EINTR else { return -1 }
        }
        // <sys/wait.h>: WIFEXITED is a low seven bits of 0, WEXITSTATUS the next eight bits;
        // otherwise WTERMSIG is those low seven bits.
        let signal = status & 0x7F
        return signal == 0 ? (status >> 8) & 0xFF : 128 + signal
    }

    /// Waits, without reaping it, until `child` has exited, sending it each `SIGTERM` or `SIGHUP`
    /// the viewer receives meanwhile.
    ///
    /// It uses a kqueue of its own (kqueue(2)), separate from the one behind the viewer's dispatch
    /// signal sources, which still get every signal as before:
    /// - `EVFILT_PROC` with `NOTE_EXIT` fires when the child exits; reaping is left to `waitpid`.
    /// - `EVFILT_SIGNAL` records every attempt to deliver the signal to the process, alongside the
    ///   viewer's handler, which still records it for the signal's source.
    /// Both are registered before the record is checked, so a signal that arrives after that
    /// check is waiting in the queue and wakes `kevent` at once: there is no moment in which it
    /// could be missed. If the kqueue cannot be set up, this returns and `waitpid` does the
    /// waiting, without passing anything on.
    private static func waitForExit(of child: pid_t, passingOn arrivedSignal: () -> Int32?) {
        let queue = kqueue()
        guard queue >= 0 else { return }
        defer { close(queue) }
        var changes = [kevent(ident: UInt(child), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD),
                              fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)]
        for signal in passedOnSignals {
            changes.append(kevent(ident: UInt(signal), filter: Int16(EVFILT_SIGNAL), flags: UInt16(EV_ADD),
                                  fflags: 0, data: 0, udata: nil))
        }
        // Fails (ESRCH) only when the child has already exited: nothing to wait for.
        guard kevent(queue, changes, Int32(changes.count), nil, 0, nil) == 0 else { return }

        // A signal that arrived before the kqueue saw it.
        if let signal = arrivedSignal(), passedOnSignals.contains(signal) { _ = kill(child, signal) }
        while true {
            var event = kevent()
            let count = kevent(queue, nil, 0, &event, 1, nil)
            if count < 0 {
                if errno == EINTR { continue }  // The handler ran; the event is still queued.
                return
            }
            if event.filter == Int16(EVFILT_PROC) { return }
            if event.filter == Int16(EVFILT_SIGNAL) { _ = kill(child, Int32(event.ident)) }
        }
    }

    /// Appends `arguments` to `path` as one line of JSON; false when it cannot.
    private static func record(_ arguments: [String], in path: String) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard var line = try? encoder.encode(arguments) else { return false }
        line.append(UInt8(ascii: "\n"))
        // Never through a symbolic link: the log is a file of the test's own.
        let descriptor = open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        return line.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) } == line.count
    }
}
