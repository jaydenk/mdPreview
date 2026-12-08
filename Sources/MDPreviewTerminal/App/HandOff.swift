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

    /// `open -R <file>`: selects the file in a Finder window, and opens nothing.
    static func revealCommand(file: URL) -> [String] {
        [openTool, "-R", path(of: file)]
    }

    /// `open <address>`, for a followed web or mail link. `address` must be the cleaned address
    /// `LinkResolver.hyperlinkAddress` gives (`http`, `https` or `mailto`, so it cannot start with
    /// `-`), never the destination as written; LaunchServices gives it to the browser or the mail app.
    static func openAddressCommand(_ address: String) -> [String] {
        [openTool, address]
    }

    /// `open -R -- <file>`, for a followed link to a local file that is not shown in place: Finder
    /// selects it and nothing is opened or run. The path comes from the document, so `--` ends
    /// the options before it (open(1) accepts `--`), though an absolute path cannot start with `-`.
    static func revealLinkedFileCommand(file: URL) -> [String] {
        [openTool, "-R", "--", path(of: file)]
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
    /// read and no signal's source runs until it has ended.
    static func run(_ arguments: [String]) -> Int32 {
        guard let program = arguments.first else { return -1 }
        let isOpen = program == openTool
        if isOpen, let log = ProcessInfo.processInfo.environment[openLogVariable], !log.isEmpty {
            return record(arguments, in: log) ? 0 : 1
        }

        // Every setup call returns 0 or an error number; any failure means the program is not run.
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return -1 }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawn_file_actions_addopen(&actions, 0, isOpen ? "/dev/null" : "/dev/tty", O_RDWR, 0) == 0,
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

        // A caught signal (SIGCONT after a stop, SIGWINCH) interrupts the wait; it is resumed.
        // waitpid(2) without WUNTRACED reports only the end, not a stop.
        //
        // A termination signal for the viewer (`SIGTERM`, `SIGHUP`; `SIGINT` and `SIGQUIT` too
        // when they are not ignored) is passed on, once, to the whole process group: the program
        // and anything it started (the `sh` here and the editor it runs), the viewer included,
        // whose handler only records it again. The viewer goes on waiting, so it never exits with
        // the program still running and reading the terminal; once the program has ended, the
        // signal's source restores the terminal and exits. A signal landing between the check and
        // `waitpid` blocking is passed on only if another signal interrupts the wait.
        var status: Int32 = 0
        var passedOn = false
        while true {
            if !passedOn, let signal = SignalSources.arrivedTerminationSignal {
                passedOn = true
                _ = kill(0, signal)
            }
            if waitpid(child, &status, 0) != -1 { break }
            guard errno == EINTR else { return -1 }
        }
        // <sys/wait.h>: WIFEXITED is a low seven bits of 0, WEXITSTATUS the next eight bits;
        // otherwise WTERMSIG is those low seven bits.
        let signal = status & 0x7F
        return signal == 0 ? (status >> 8) & 0xFF : 128 + signal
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
