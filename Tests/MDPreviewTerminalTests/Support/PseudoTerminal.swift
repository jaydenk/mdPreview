import Darwin
import Foundation
import Testing

/// How a child process ended.
enum Termination: Equatable, CustomStringConvertible {
    case exited(Int32)
    case signalled(Int32)

    /// The status a shell would report: the exit code, or 128 plus the signal number.
    var shellStatus: Int32 {
        switch self {
        case .exited(let code): code
        case .signalled(let signal): 128 + signal
        }
    }

    var description: String {
        switch self {
        case .exited(let code): "exited with status \(code)"
        case .signalled(let signal): "killed by signal \(signal)"
        }
    }

    /// Decodes a `waitpid` status (the `WIFEXITED` family are C macros Swift cannot import).
    init?(waitStatus status: Int32) {
        switch status & 0x7F {
        case 0: self = .exited((status >> 8) & 0xFF)
        case 0x7F: return nil  // Stopped, not ended.
        default: self = .signalled(status & 0x7F)
        }
    }
}

enum PseudoTerminalError: Error, CustomStringConvertible {
    case executableMissing(String)
    case systemCall(String, Int32)
    case timedOut(String, output: String)
    case unsafeJob(String)

    /// How much of the output a timeout reports: enough for several whole frames of the viewer.
    private static let reportedOutputLength = 4000

    var description: String {
        switch self {
        case .executableMissing(let path):
            "the mdpreview executable was not found at \(path)"
        case .systemCall(let name, let code):
            "\(name) failed: \(String(cString: strerror(code)))"
        case .unsafeJob(let reason):
            "the announced job cannot be used: \(reason)"
        case .timedOut(let what, let output):
            // What was awaited is said at both ends, and the output is cut to its end: on CI a failure whose
            // line carried the whole output arrived without its start, so nothing said which wait had failed.
            "timed out waiting for \(what); the end of the output so far: "
                + "\(PseudoTerminal.visible(String(output.suffix(Self.reportedOutputLength)))) "
                + "[timed out waiting for \(what)]"
        }
    }
}

/// Runs the built `mdpreview` under a pseudo-terminal, as a person's terminal would.
///
/// The child is started through `/bin/sh` with `POSIX_SPAWN_SETSID`, so it leads a new session.
/// macOS gives a session leader a controlling terminal when it opens a terminal device, but
/// `posix_spawn` runs its file actions before it applies `POSIX_SPAWN_SETSID`, so a file action
/// cannot do it. Instead the shell, already the session leader, opens the pty's secondary side
/// itself and then `exec`s `mdpreview` in the same process: same pid, same session, and the pty as
/// its controlling terminal, so `/dev/tty` opens.
///
/// Output is collected by a dispatch read source on the primary side; waits are woken by those
/// reads and bounded by a timeout. The child is killed and reaped when this object is released.
final class PseudoTerminal: @unchecked Sendable {
    /// The mdpreview executable SwiftPM builds beside the test bundle. The test target depends on
    /// the `mdpreview` target, so it is built first. With Swift 6.4's build system both land in
    /// `.build/out/Products/Debug/` (`.build/debug` links there): `mdpreview` next to
    /// `MDPreviewTerminalTests.xctest`. The older build system also puts them side by side.
    static var executableURL: URL {
        Bundle(for: BundleMarker.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("mdpreview")
    }

    /// The environment every child starts from; the caller's `environment` is merged over it.
    /// `HOME` is a fresh temporary directory, never the developer's own, so nothing a child writes
    /// there (shell history, remembered positions) reaches their files. A child run with
    /// `--terminal-check` gets `MDPREVIEW_TERMINAL_CHECK=1`, without which the binary refuses that
    /// hidden option.
    static func baseEnvironment(home: URL, arguments: [String]) -> [String: String] {
        var environment = [
            "TERM": "xterm-256color",
            "HOME": home.path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        ]
        if arguments.contains("--terminal-check") { environment["MDPREVIEW_TERMINAL_CHECK"] = "1" }
        return environment
    }

    /// Creates an empty, private temporary directory to use as a child's `HOME`.
    static func makeTemporaryHome() throws -> URL {
        var template = Array((NSTemporaryDirectory() as NSString).appendingPathComponent("mdpreview-test-home.XXXXXX").utf8CString)
        guard let created = mkdtemp(&template) else { throw PseudoTerminalError.systemCall("mkdtemp", errno) }
        return URL(fileURLWithPath: String(cString: created), isDirectory: true)
    }

    /// The prompt of the job-control shell, so tests can tell when it is waiting for a command.
    static let shellPrompt = "mdpreview-test$ "

    /// The process that was spawned: `mdpreview`, or the shell when running under one.
    let processID: pid_t

    /// The child's `HOME`: a temporary directory created for it and removed with this object.
    let homeDirectory: URL

    /// The pty's settings before the child was started, to compare with after it ends.
    private let initialSettings: termios

    private let primary: Int32
    private let secondary: Int32
    private let outputQueue = DispatchQueue(label: "PseudoTerminal.output")
    private let readSource: DispatchSourceRead

    // Confined to `outputQueue`.
    private var output: [UInt8] = []
    /// For each read, the output's length after it and when it was made, oldest first.
    private var arrivals: [(end: Int, at: ContinuousClock.Instant)] = []
    /// Set when the read source was suspended at end of file. Written only on `outputQueue`,
    /// while that queue's block holds this object; read in `deinit`, which runs only after every
    /// such block has let go of it.
    private var readSuspended = false
    private var waiters: [Int: Waiter] = [:]
    private var nextWaiterID = 0

    private let processLock = NSLock()
    private var termination: Termination?  // Guarded by `processLock`.
    private var jobGroups: Set<pid_t> = []  // Guarded by `processLock`.
    /// Every process or group ID this helper may signal: its own child and the jobs it found
    /// itself (the pty's foreground group, or a complete "[1] <pid>" line). Guarded by `processLock`.
    private var signallable: Set<pid_t> = []
    /// Numbers each `jobs` query so its echo can be told apart. Guarded by `processLock`.
    private var queryCount = 0

    private struct Waiter {
        var predicate: @Sendable (String) -> Bool
        var continuation: CheckedContinuation<String, any Error>
    }

    /// Runs the built `mdpreview` with these arguments under a pty of this size.
    ///
    /// With `inBackground` (needs `underJobControlShell`), the command line ends in `&`.
    ///
    /// With `underJobControlShell`, the pty runs an interactive `/bin/bash` with job control
    /// instead, which is sent the command line: `mdpreview` then runs as a foreground job in its own
    /// process group, as from a person's shell, so Ctrl-Z can stop it (the kernel discards the
    /// stop signal in an orphaned process group, which is what a direct child of the test is).
    ///
    /// With `standardInput`, `mdpreview` reads that file as its standard input instead of the pty,
    /// as in `mdpreview - < file`; its output and the controlling terminal are still the pty.
    ///
    /// With `parent` (a program and its arguments), that program runs on the pty instead, given
    /// the `mdpreview` command line as its last arguments, and is expected to run it as a child in
    /// its own process group, as a script or `make` does without job control.
    init(
        arguments: [String], columns: Int, rows: Int, environment: [String: String] = [:],
        underJobControlShell: Bool = false, inBackground: Bool = false, standardInput: URL? = nil,
        parent: [String]? = nil
    ) throws {
        precondition(!inBackground || underJobControlShell, "a background job needs the job-control shell")
        precondition(standardInput == nil || !underJobControlShell, "standard input is redirected only without the shell")
        precondition(parent == nil || !underJobControlShell, "a parent runs only without the shell")
        requireChildSlot()
        let executable = Self.executableURL.path
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw PseudoTerminalError.executableMissing(executable)
        }

        let home = try Self.makeTemporaryHome()
        var primary: Int32 = -1
        var secondary: Int32 = -1
        var started = false
        defer {
            if !started {
                if primary >= 0 { close(primary) }
                if secondary >= 0 { close(secondary) }
                try? FileManager.default.removeItem(at: home)
            }
        }
        var size = winsize(ws_row: UInt16(rows), ws_col: UInt16(columns), ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&primary, &secondary, nil, nil, &size) == 0 else {
            throw PseudoTerminalError.systemCall("openpty", errno)
        }
        _ = fcntl(primary, F_SETFD, FD_CLOEXEC)
        _ = fcntl(secondary, F_SETFD, FD_CLOEXEC)
        _ = fcntl(primary, F_SETFL, fcntl(primary, F_GETFL) | O_NONBLOCK)
        var settings = termios()
        guard tcgetattr(primary, &settings) == 0 else { throw PseudoTerminalError.systemCall("tcgetattr", errno) }

        var nameBuffer = [CChar](repeating: 0, count: 128)
        guard ptsname_r(primary, &nameBuffer, nameBuffer.count) == 0 else {
            throw PseudoTerminalError.systemCall("ptsname_r", errno)
        }
        let secondaryPath = String(decoding: nameBuffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)

        var childEnvironment = Self.baseEnvironment(home: home, arguments: arguments).merging(environment) { _, new in new }
        let command: [String]
        if underJobControlShell {
            childEnvironment["BASH_SILENCE_DEPRECATION_WARNING"] = "1"
            childEnvironment["HISTFILE"] = "/dev/null"  // Belt and braces: HOME is temporary too.
            command = ["/bin/bash", "--norc", "--noprofile", "--noediting", "-i"]
        } else {
            command = (parent ?? []) + [executable] + arguments
        }
        // `exec` applies the redirections in this (session-leading) shell, then replaces it. Opening
        // the pty for standard output is then what makes it the controlling terminal.
        let shellArguments: [String]
        if let standardInput {
            let script = #"tty=$1; input=$2; shift 2; exec "$@" 0<"$input" 1<>"$tty" 2>&1"#
            shellArguments = ["/bin/sh", "-c", script, "sh", secondaryPath, standardInput.path]
        } else {
            let script = #"tty=$1; shift; exec "$@" 0<>"$tty" 1>&0 2>&0"#
            shellArguments = ["/bin/sh", "-c", script, "sh", secondaryPath]
        }
        let processID = try Self.spawn(shellArguments + command, environment: childEnvironment, standardError: nil)
        started = true
        LeftoverCleanup.register(processID: processID, home: home)

        self.processID = processID
        self.signallable = [processID]
        self.homeDirectory = home
        self.initialSettings = settings
        self.primary = primary
        // The secondary side stays open here so the pty, and its settings, outlive the child.
        self.secondary = secondary
        self.readSource = DispatchSource.makeReadSource(fileDescriptor: primary, queue: outputQueue)
        readSource.setEventHandler { [weak self] in self?.readAvailableOutput() }
        // The descriptors are closed by `Reaper`, started from the read source's cancel handler
        // once the child has been killed (see `deinit`).
        readSource.resume()

        if underJobControlShell {
            // bash does not take PS1 from the environment here, so set it first. It is written in two
            // quoted halves so the echoed command line never looks like the prompt itself.
            try send("PS1='mdpreview-''test$ '\r")
            try send(
                ([executable] + arguments).map(Self.shellQuoted).joined(separator: " ") + (inBackground ? " &" : "")
                    + "\r")
        }
    }

    /// Kills the child (and any job) and hands the rest to `Reaper`, without waiting.
    ///
    /// `deinit` can run on any thread, including this helper's own output queue when the reader
    /// held the last reference. It must not block: a killed session leader's exit drains its
    /// terminal output to the primary side, so waiting for it while nothing reads the primary can
    /// wait for ever (seen as a hung test run). The reaper keeps reading until the child is reaped.
    ///
    /// The reaper is started from the read source's cancel handler, which dispatch runs only once
    /// the source has stopped watching the primary side, so the descriptors are never closed (and
    /// their numbers reused) while a source may still be watching them. Everything it needs is
    /// captured by value. A source suspended at end of file must be resumed for the cancel handler
    /// to run (dispatch_source_create(3), "Cancellation").
    deinit {
        processLock.lock()
        let groups = jobGroups
        let ended = termination != nil
        processLock.unlock()
        // Silently skip refusals here: a job that has already ended is refused by design.
        for group in groups { _ = attemptSignal(SIGKILL, to: group, asGroup: true) { _ in } }
        if !ended { _ = attemptSignal(SIGKILL, to: processID, asGroup: false) { _ in } }
        let (reapedID, primary, secondary, home) = (ended ? nil : processID, self.primary, self.secondary, homeDirectory)
        readSource.setCancelHandler {
            Reaper.finish(processID: reapedID, primary: primary, secondary: secondary, home: home)
        }
        readSource.cancel()
        if readSuspended { readSource.resume() }
    }

    // MARK: - Input

    /// Types `bytes` into the pty. Throws if the pty has not accepted them all within `timeout`
    /// (nothing is reading the input), or if writing fails.
    func send(_ bytes: String, timeout: Duration = .seconds(5)) throws {
        let deadline = ContinuousClock.now + timeout
        var remaining = Array(bytes.utf8)[...]
        while !remaining.isEmpty {
            let written = remaining.withUnsafeBytes { write(primary, $0.baseAddress, $0.count) }
            if written > 0 {
                remaining = remaining.dropFirst(written)
            } else if written < 0 && errno == EAGAIN {
                let left = deadline - ContinuousClock.now
                guard left > .zero else {
                    throw PseudoTerminalError.timedOut(
                        "the pty to accept input (\(remaining.count) bytes left)", output: outputSoFar)
                }
                let (seconds, attoseconds) = left.components
                let milliseconds = Int32(clamping: seconds * 1000 + attoseconds / 1_000_000_000_000_000 + 1)
                var descriptor = pollfd(fd: primary, events: Int16(POLLOUT), revents: 0)
                _ = poll(&descriptor, 1, milliseconds)
            } else if written < 0 && errno != EINTR {
                throw PseudoTerminalError.systemCall("write", errno)
            }
        }
    }

    /// Types `first`, waits `gap`, then types `second`. The gap is a sleep of the calling thread,
    /// timed by the kernel, not a task suspension: under a parallel suite a suspended task can
    /// resume much later than asked, which would turn a short gap into a long one.
    func send(_ first: String, thenAfter gap: Duration, _ second: String) throws {
        try send(first)
        let (seconds, attoseconds) = gap.components
        var interval = timespec(tv_sec: Int(seconds), tv_nsec: Int(attoseconds / 1_000_000_000))
        var remaining = timespec()
        while nanosleep(&interval, &remaining) == -1 && errno == EINTR { interval = remaining }
        try send(second)
    }

    func resize(columns: Int, rows: Int) {
        var size = winsize(ws_row: UInt16(rows), ws_col: UInt16(columns), ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(primary, TIOCSWINSZ, &size)
    }

    /// Sends a signal to the spawned process through the guard. If the process has already been
    /// reaped (or the guard refuses it for another reason), nothing is sent and a test issue is
    /// recorded.
    func signal(_ signal: Int32) {
        sendSignal(signal, toProcess: processID)
    }

    // MARK: - Signalling safely

    /// The function that delivers a signal, with `kill` semantics (a negative ID names a process
    /// group). Tests replace it to check the guard without signalling anything; set it before use.
    var signalSender: @Sendable (pid_t, Int32) -> Int32 = { kill($0, $1) }

    /// Why signalling `id` would be unsafe whatever its origin, or nil. `kill(-1, …)` signals
    /// every process the user owns and `kill(0, …)` the caller's own group, so anything 1 or below
    /// is refused, as are the test process and its group. The exit hook uses this rule alone.
    static func unsafeIDRefusal(for id: pid_t) -> String? {
        if id <= 1 { return "\(id) does not name one process or group" }
        if id == getpid() { return "\(id) is the test process" }
        if id == getpgrp() { return "\(id) is the test process's group" }
        return nil
    }

    /// Why this helper must not signal `id` (as a process, or as the group it leads), or nil if it
    /// may. All of these must hold:
    /// - the ID is safe (`unsafeIDRefusal`);
    /// - this helper obtained it itself: its own child, the pty's foreground job, or the pid from a
    ///   complete "[1] <pid>" line;
    /// - it is not the child after it has been reaped (the pid may then belong to anything);
    /// - it is still in the child's session (`getsid(id) == processID`), so a job that has ended
    ///   and whose ID was reused by an unrelated process is never signalled.
    func refusal(for id: pid_t) -> String? {
        if let unsafe = Self.unsafeIDRefusal(for: id) { return unsafe }
        processLock.lock()
        let known = signallable.contains(id)
        let reaped = id == processID && termination != nil
        processLock.unlock()
        if !known { return "\(id) was not obtained by this helper" }
        if reaped { return "\(id) is this helper's child and has been reaped" }
        if getsid(id) != processID { return "\(id) is no longer in this helper's session" }
        return nil
    }

    /// Sends `signal` to process `id`, or to the group it leads, through `signalSender`, if
    /// `refusal(for:)` allows it. Otherwise calls `onRefusal` with the reason and sends nothing.
    func attemptSignal(
        _ signal: Int32, to id: pid_t, asGroup: Bool, onRefusal: (String) -> Void
    ) -> Bool {
        if let refusal = refusal(for: id) {
            onRefusal(refusal)
            return false
        }
        // Wrapping negation: the guard has already refused `Int32.min` (whose negation overflows),
        // but this line must not trap even if the guard were wrong.
        return signalSender(asGroup ? 0 &- id : id, signal) == 0
    }

    /// The comment a refusal records as a test issue starts with this.
    static let refusalCommentPrefix = "refused to signal: "

    /// Sends `signal` to process `id` if the guard allows it; otherwise records a test issue,
    /// sends nothing and returns false.
    @discardableResult
    func sendSignal(_ signal: Int32, toProcess id: pid_t) -> Bool {
        attemptSignal(signal, to: id, asGroup: false) { Issue.record("\(Self.refusalCommentPrefix)\($0)") }
    }

    /// As `sendSignal(_:toProcess:)`, for the whole process group `id`.
    @discardableResult
    func sendSignal(_ signal: Int32, toGroup id: pid_t) -> Bool {
        attemptSignal(signal, to: id, asGroup: true) { Issue.record("\(Self.refusalCommentPrefix)\($0)") }
    }

    /// Lets this helper signal process `id`, which a `parent` reported (as its child), if it is
    /// safe and in the child's session. Returns whether it was accepted.
    @discardableResult
    func acceptSessionProcess(_ id: pid_t) -> Bool {
        guard Self.unsafeIDRefusal(for: id) == nil, getsid(id) == processID else { return false }
        processLock.lock()
        signallable.insert(id)
        processLock.unlock()
        return true
    }

    /// Records a job's process group, after checking it, so it may be signalled and is killed
    /// with everything else when this object is released.
    private func recordJob(_ group: pid_t) {
        guard Self.unsafeIDRefusal(for: group) == nil, group != processID else { return }
        processLock.lock()
        jobGroups.insert(group)
        signallable.insert(group)
        processLock.unlock()
    }

    // MARK: - State

    /// The pty's terminal settings, to check they were restored.
    var isInCanonicalEchoMode: Bool {
        var settings = termios()
        guard tcgetattr(primary, &settings) == 0 else { return false }
        let flags = tcflag_t(ICANON | ECHO)
        return settings.c_lflag & flags == flags
    }

    /// The names of the `termios` fields (flags, control characters, speeds) that differ from the
    /// pty's settings before the child started; empty when they were restored exactly.
    var settingsDifferencesFromInitial: [String] {
        var current = termios()
        guard tcgetattr(primary, &current) == 0 else { return ["tcgetattr failed"] }
        let initial = initialSettings
        var differences: [String] = []
        if current.c_iflag != initial.c_iflag { differences.append("c_iflag") }
        if current.c_oflag != initial.c_oflag { differences.append("c_oflag") }
        if current.c_cflag != initial.c_cflag { differences.append("c_cflag") }
        if current.c_lflag != initial.c_lflag { differences.append("c_lflag") }
        if current.c_ispeed != initial.c_ispeed { differences.append("c_ispeed") }
        if current.c_ospeed != initial.c_ospeed { differences.append("c_ospeed") }
        let currentCharacters = withUnsafeBytes(of: current.c_cc) { Array($0) }
        let initialCharacters = withUnsafeBytes(of: initial.c_cc) { Array($0) }
        for index in currentCharacters.indices where currentCharacters[index] != initialCharacters[index] {
            differences.append("c_cc[\(index)]")
        }
        return differences
    }

    /// The pty's foreground process group: under a job-control shell, the running job. It is
    /// remembered so the job may be signalled and is killed when this object is released.
    var foregroundProcessGroup: pid_t {
        let group = tcgetpgrp(primary)
        recordJob(group)
        return group
    }

    /// Asks the job-control shell `jobs` until its answer lists the current job as stopped, so the
    /// shell itself knows (bash's `kill %1` adds the SIGCONT a stopped job needs only if it does).
    ///
    /// Call it only after the shell has acted on the command whose effect is awaited (for `bg`,
    /// after the job has been seen stopped by SIGTTOU). Each query carries a unique marker,
    /// `jobs # mdpreview-query-<n>`, and only what follows the pty's echo of that line is read, up
    /// to the next prompt: the line discipline echoes the line when it is typed, so everything
    /// after the echo was written by bash after it had acted on the earlier command. A notice bash
    /// printed before that, such as a stale notice of an earlier stop, comes before the echo and
    /// cannot satisfy it. See `jobsReplySaysStopped(in:marker:)`.
    func waitUntilShellListsJobStopped(timeout: Duration) async throws {
        let deadline = ContinuousClock.now + timeout
        while true {
            let marker = "mdpreview-query-\(nextQueryNumber())"
            try send("jobs # \(marker)\r")
            let output = try await waitForOutput(
                describedAs: "the shell's answer to query \(marker)", timeout: deadline - ContinuousClock.now
            ) { Self.jobsReplySaysStopped(in: $0, marker: marker) != nil }
            if Self.jobsReplySaysStopped(in: output, marker: marker) == true { return }
            guard ContinuousClock.now < deadline else {
                throw PseudoTerminalError.timedOut("the shell to list the job as stopped", output: output)
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func nextQueryNumber() -> Int {
        processLock.withLock {
            queryCount += 1
            return queryCount
        }
    }

    /// Reads the shell's answer to the query tagged `marker` out of the pty output: the text after
    /// the echoed query line (`… # <marker>` and its line ending) up to the next prompt. Returns
    /// nil while that answer is not complete, true if it lists the job as stopped ("+  Stopped" and
    /// no "Running"), and false otherwise.
    static func jobsReplySaysStopped(in output: String, marker: String) -> Bool? {
        guard let echo = output.range(of: "# \(marker)\r\n") else { return nil }
        let afterEcho = output[echo.upperBound...]
        guard let prompt = afterEcho.range(of: shellPrompt) else { return nil }
        let reply = afterEcho[..<prompt.lowerBound]
        return reply.contains("+  Stopped") && !reply.contains("Running")
    }

    /// The digits of the first complete "[1] <pid>" line in `text`: at the start of a line, or
    /// right after this helper's own prompt (where bash prints it when the command was typed
    /// ahead, after whatever prompts came first on that line), and ended by the line ending.
    static func announcedJob(in text: String) -> String? {
        let pattern = #"(?m)(?:^|"# + NSRegularExpression.escapedPattern(for: shellPrompt) + #")\[1\] ([0-9]+)\r\n"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
            let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
            let digits = Range(match.range(at: 1), in: text)
        else { return nil }
        return String(text[digits])
    }

    /// Waits for bash's announcement of a background job, "[1] <pid>", and returns the pid
    /// (which leads the job's process group). Only a complete line counts, from its start (or the
    /// helper's prompt) to its end, so neither a number cut off mid-way by a split read nor
    /// "[1] <n>" inside other text can be taken for a pid.
    func waitForBackgroundJob(timeout: Duration) async throws -> pid_t {
        let output = try await waitForOutput(describedAs: "a complete job announcement line", timeout: timeout) {
            Self.announcedJob(in: $0) != nil
        }
        let job = try #require(Self.announcedJob(in: output).flatMap { pid_t($0) })
        if let refusal = Self.unsafeIDRefusal(for: job) {
            throw PseudoTerminalError.unsafeJob(refusal)
        }
        recordJob(job)
        return job
    }

    /// When this helper read the output's byte at `offset` (in UTF-8 bytes) from the pty: the
    /// moment the test process had it, however late the task waiting for it resumed. Nil if that
    /// byte has not arrived.
    func arrivalTime(ofByteAt offset: Int) -> ContinuousClock.Instant? {
        outputQueue.sync { arrivals.first { $0.end > offset }?.at }
    }

    /// Everything written to the pty so far.
    var outputSoFar: String {
        outputQueue.sync { String(decoding: output, as: UTF8.self) }
    }

    // MARK: - Waiting

    /// Waits until the output contains `text`; returns everything written to the pty so far.
    func waitForOutput(containing text: String, timeout: Duration) async throws -> String {
        try await waitForOutput(describedAs: "output containing \(Self.visible(text))", timeout: timeout) {
            $0.contains(text)
        }
    }

    /// Waits until `text` appears in the output after the first `offset` UTF-8 bytes.
    func waitForOutput(containing text: String, afterOffset offset: Int, timeout: Duration) async throws -> String {
        try await waitForOutput(
            describedAs: "output containing \(Self.visible(text)) after byte \(offset)", timeout: timeout
        ) { output in
            let utf8 = output.utf8
            let start = utf8.index(utf8.startIndex, offsetBy: min(offset, utf8.count))
            return output[start...].contains(text)
        }
    }

    /// Waits until the whole output so far satisfies `predicate`; returns it.
    func waitForOutput(
        describedAs description: String, timeout: Duration, where predicate: @escaping @Sendable (String) -> Bool
    ) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            outputQueue.async { [self] in
                let current = String(decoding: output, as: UTF8.self)
                if predicate(current) {
                    continuation.resume(returning: current)
                    return
                }
                let id = nextWaiterID
                nextWaiterID += 1
                waiters[id] = Waiter(predicate: predicate, continuation: continuation)
                outputQueue.asyncAfter(deadline: .now() + Self.interval(timeout)) { [weak self] in
                    guard let self, let waiter = waiters.removeValue(forKey: id) else { return }
                    let current = String(decoding: output, as: UTF8.self)
                    waiter.continuation.resume(throwing: PseudoTerminalError.timedOut(description, output: current))
                }
            }
        }
    }

    /// Waits for the spawned process to end and reaps it.
    func waitForTermination(timeout: Duration) async throws -> Termination {
        let deadline = ContinuousClock.now + timeout
        while true {
            if let termination = reapIfEnded() { return termination }
            guard ContinuousClock.now < deadline else {
                throw PseudoTerminalError.timedOut("the spawned process \(processID) to end", output: outputSoFar)
            }
            // waitpid has no timeout and kqueue cannot report a stop, so poll the state briefly.
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// The exit status, or 128 plus the signal number when a signal ended the process.
    func waitForExit(timeout: Duration) async throws -> Int32 {
        try await waitForTermination(timeout: timeout).shellStatus
    }

    /// Waits until the process is stopped (job-control stop), as the kernel reports it; with
    /// `signal`, stopped by that signal (`SIGTTOU` when it stopped for the terminal).
    func waitForStop(of process: pid_t, by signal: Int32? = nil, timeout: Duration) async throws {
        let deadline = ContinuousClock.now + timeout
        while !Self.isStopped(process, by: signal) {
            guard ContinuousClock.now < deadline else {
                let by = signal.map { " by signal \($0)" } ?? ""
                throw PseudoTerminalError.timedOut("process \(process) to stop\(by)", output: outputSoFar)
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Waits until a process that is not this helper's child (a shell's job) no longer runs.
    func waitForProcessToEnd(_ process: pid_t, timeout: Duration) async throws {
        let deadline = ContinuousClock.now + timeout
        while Self.isRunning(process) {
            guard ContinuousClock.now < deadline else {
                let state = Self.stopSignal(of: process).map { " (it is stopped, by signal \($0))" } ?? ""
                throw PseudoTerminalError.timedOut("process \(process) to end\(state)", output: outputSoFar)
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: - Running without a terminal

    /// Runs `mdpreview` in a new session with no controlling terminal; standard input and output
    /// are `/dev/null`. Returns how it ended and what it wrote to standard error. `environment`
    /// is merged over the base environment.
    static func runWithoutTerminal(
        arguments: [String], environment: [String: String] = [:], timeout: Duration
    ) async throws -> (termination: Termination, standardError: String) {
        requireChildSlot()
        let executable = executableURL.path
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw PseudoTerminalError.executableMissing(executable)
        }
        let home = try makeTemporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        var pipeEnds: [Int32] = [-1, -1]
        guard pipe(&pipeEnds) == 0 else { throw PseudoTerminalError.systemCall("pipe", errno) }
        _ = fcntl(pipeEnds[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(pipeEnds[1], F_SETFD, FD_CLOEXEC)
        defer { close(pipeEnds[0]) }
        let processID: pid_t
        do {
            let childEnvironment = baseEnvironment(home: home, arguments: arguments).merging(environment) { _, new in new }
            processID = try spawn([executable] + arguments, environment: childEnvironment, standardError: pipeEnds[1])
        } catch {
            close(pipeEnds[1])
            throw error
        }
        close(pipeEnds[1])

        let deadline = ContinuousClock.now + timeout
        var status: Int32 = 0
        while true {
            let result = waitpid(processID, &status, WNOHANG)
            if result == processID, let termination = Termination(waitStatus: status) {
                var errorOutput: [UInt8] = []
                var buffer = [UInt8](repeating: 0, count: 4096)
                while case let count = read(pipeEnds[0], &buffer, buffer.count), count > 0 {
                    errorOutput += buffer[..<count]
                }
                return (termination, String(decoding: errorOutput, as: UTF8.self))
            }
            if ContinuousClock.now >= deadline {
                if let refusal = unsafeIDRefusal(for: processID) {
                    Issue.record("\(refusalCommentPrefix)\(refusal)")
                } else {
                    kill(processID, SIGKILL)
                }
                while waitpid(processID, &status, 0) == -1 && errno == EINTR {}
                throw PseudoTerminalError.timedOut("mdpreview without a terminal to end", output: "")
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: - Helpers

    /// Makes escape sequences readable in failure messages.
    static func visible(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{1B}", with: "\\e").replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    private func readAvailableOutput() {
        var buffer = [UInt8](repeating: 0, count: 65536)
        var ended = false
        while true {
            let count = read(primary, &buffer, buffer.count)
            if count > 0 {
                output += buffer[..<count]
                arrivals.append((output.count, ContinuousClock.now))
                continue
            }
            if count < 0 && errno == EINTR { continue }
            // EAGAIN: drained for now. End of file or an error: the terminal was revoked (its
            // session leader exited), so nothing more can arrive; suspend the read source, which
            // would otherwise report the same condition again at once, for ever. It is cancelled
            // in `deinit`, whose cancel handler closes the descriptors.
            ended = !(count < 0 && errno == EAGAIN)
            break
        }
        if ended && !readSuspended {
            readSuspended = true
            readSource.suspend()
        }
        let current = String(decoding: output, as: UTF8.self)
        for (id, waiter) in waiters where waiter.predicate(current) {
            waiters.removeValue(forKey: id)
            waiter.continuation.resume(returning: current)
        }
    }

    private func reapIfEnded() -> Termination? {
        processLock.lock()
        defer { processLock.unlock() }
        if let termination { return termination }
        var status: Int32 = 0
        guard waitpid(processID, &status, WNOHANG) == processID,
            let ended = Termination(waitStatus: status)
        else { return nil }
        termination = ended
        LeftoverCleanup.unregister(processID: processID)
        return ended
    }

    /// True while the process exists and has not ended (a zombie counts as ended).
    private static func isRunning(_ process: pid_t) -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, process]
        guard sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0, size > 0 else { return false }
        return Int32(info.kp_proc.p_stat) != SZOMB
    }

    /// The signal that stopped the process, or nil if it is not stopped.
    private static func stopSignal(of process: pid_t) -> Int32? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, process]
        guard sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0, size > 0,
            Int32(info.kp_proc.p_stat) == SSTOP
        else { return nil }
        return Int32(info.kp_proc.p_xstat)
    }

    /// Whether the process is stopped (and, with `signal`, by that signal: for a stopped process
    /// `p_xstat` holds the signal that stopped it).
    private static func isStopped(_ process: pid_t, by signal: Int32? = nil) -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, process]
        guard sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0, size > 0 else { return false }
        guard Int32(info.kp_proc.p_stat) == SSTOP else { return false }
        return signal.map { Int32(info.kp_proc.p_xstat) == $0 } ?? true
    }

    private static func shellQuoted(_ word: String) -> String {
        "'" + word.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    private static func interval(_ duration: Duration) -> DispatchTimeInterval {
        let (seconds, attoseconds) = duration.components
        return .nanoseconds(Int(seconds) * 1_000_000_000 + Int(attoseconds / 1_000_000_000))
    }

    /// Spawns `arguments` in a new session with default signal handling and an empty signal mask.
    /// Standard input and output are `/dev/null`; standard error is `standardError` or `/dev/null`.
    /// Only those three descriptors are inherited (`POSIX_SPAWN_CLOEXEC_DEFAULT`), so concurrent
    /// tests never leak one pty into another's child.
    private static func spawn(
        _ arguments: [String], environment: [String: String], standardError: Int32?
    ) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDWR, 0)
        posix_spawn_file_actions_adddup2(&actions, 0, 1)
        if let standardError {
            posix_spawn_file_actions_adddup2(&actions, standardError, 2)
        } else {
            posix_spawn_file_actions_adddup2(&actions, 0, 2)
        }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(
            &attributes,
            Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        var allSignals = sigset_t()
        sigfillset(&allSignals)
        posix_spawnattr_setsigdefault(&attributes, &allSignals)
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)

        let argv = arguments.map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var processID: pid_t = 0
        let result = posix_spawn(&processID, arguments[0], &actions, &attributes, argv, envp)
        guard result == 0 else { throw PseudoTerminalError.systemCall("posix_spawn", result) }
        return processID
    }
}

private final class BundleMarker {}

/// The last reference to a `PseudoTerminal` can be its output reader finishing a read on another
/// queue, so when the final test ends the test process may exit before `deinit` runs. This
/// catches what `deinit` would have done: at exit it kills every child not yet reaped or released
/// and removes every temporary home not yet removed.
private enum LeftoverCleanup {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var processes: Set<pid_t> = []
    nonisolated(unsafe) private static var homes: Set<URL> = []
    nonisolated(unsafe) private static var installed = false

    static func register(processID: pid_t, home: URL) {
        lock.lock()
        defer { lock.unlock() }
        processes.insert(processID)
        homes.insert(home)
        if !installed {
            installed = true
            atexit { LeftoverCleanup.cleanUp() }
        }
    }

    /// Forgets the process: it has been reaped, so its pid may be reused.
    static func unregister(processID: pid_t) {
        lock.lock()
        defer { lock.unlock() }
        processes.remove(processID)
    }

    /// Forgets the home: it has been removed.
    static func unregister(home: URL) {
        lock.lock()
        defer { lock.unlock() }
        homes.remove(home)
    }

    private static func cleanUp() {
        lock.lock()
        defer { lock.unlock() }
        // Only children this helper spawned are registered; the guard is checked again anyway.
        for process in processes where PseudoTerminal.unsafeIDRefusal(for: process) == nil { kill(process, SIGKILL) }
        for home in homes { try? FileManager.default.removeItem(at: home) }
    }
}

/// Finishes what `PseudoTerminal.deinit` starts, on a thread of its own: keeps reading (and
/// discarding) the primary side until the killed child is reaped, so its exit can drain its
/// terminal output, then closes the pty and removes the temporary home. The child is unregistered
/// from `LeftoverCleanup` only once reaped: if waiting gives up after ten seconds, the exit hook
/// kills it again.
private enum Reaper {
    static func finish(processID: pid_t?, primary: Int32, secondary: Int32, home: URL) {
        let thread = Thread {
            if let processID {
                let deadline = ContinuousClock.now + .seconds(10)
                var buffer = [UInt8](repeating: 0, count: 65536)
                var status: Int32 = 0
                while ContinuousClock.now < deadline {
                    let reaped = waitpid(processID, &status, WNOHANG)
                    if reaped == processID || (reaped == -1 && errno == ECHILD) {
                        LeftoverCleanup.unregister(processID: processID)
                        break
                    }
                    var descriptor = pollfd(fd: primary, events: Int16(POLLIN), revents: 0)
                    let readable = poll(&descriptor, 1, 20) > 0
                    if !readable || read(primary, &buffer, buffer.count) <= 0 {
                        usleep(5_000)  // Nothing to drain (or end of file): just wait for the exit.
                    }
                }
            }
            close(primary)
            close(secondary)
            try? FileManager.default.removeItem(at: home)
            LeftoverCleanup.unregister(home: home)
        }
        thread.start()
    }
}
