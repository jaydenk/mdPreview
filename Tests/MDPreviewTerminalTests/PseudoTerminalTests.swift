import Darwin
import Foundation
import Testing

/// Checks on the test helper itself: it must not touch the developer's own files, and it must
/// never hang a test.
@Suite("PseudoTerminal", .childProcesses)
struct PseudoTerminalTests {
    private let timeout = Duration.seconds(10)

    @Test("Each child gets its own home, removed afterwards, and the shell keeps no history")
    func isolatedHome() async throws {
        let home = try await runShellAndReportHome()
        // The last reference may be the output reader finishing its final read on another queue,
        // so the release (and the removal) can land a moment after the helper function returns.
        let deadline = ContinuousClock.now + timeout
        while FileManager.default.fileExists(atPath: home.path) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!FileManager.default.fileExists(atPath: home.path), "the temporary home should be removed")
    }

    /// Runs the job-control shell, checks its HOME and HISTFILE, and returns the home it had.
    /// A separate function so the helper is released when it returns.
    private func runShellAndReportHome() async throws -> URL {
        let runnerHome = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
        let pty = try PseudoTerminal(
            arguments: ["--terminal-check"], columns: 80, rows: 24, underJobControlShell: true)
        _ = try await pty.waitForOutput(containing: "READY 80x24", timeout: timeout)
        // Note the offset before sending: under load the job can quit and bash print its prompt
        // before the next statement runs, and an offset taken after that would skip the prompt.
        let quitAt = pty.outputSoFar.utf8.count
        try pty.send("q")
        _ = try await pty.waitForOutput(containing: PseudoTerminal.shellPrompt, afterOffset: quitAt, timeout: timeout)
        try pty.send(#"echo "home=[$HOME] history=[$HISTFILE]"\#r"#)
        let output = try await pty.waitForOutput(containing: "home=[/", timeout: timeout)
        #expect(output.contains("home=[\(pty.homeDirectory.path)] history=[/dev/null]"))
        #expect(pty.homeDirectory.path != runnerHome)
        #expect(FileManager.default.fileExists(atPath: pty.homeDirectory.path))
        try pty.send("exit\r")
        _ = try await pty.waitForExit(timeout: timeout)
        return pty.homeDirectory
    }

    /// The reaper, started from the read source's cancel handler, removes the home only after it
    /// has reaped the killed child (or given up after ten seconds), so the home going is the sign.
    @Test("Releasing the helper while its child runs kills the child and removes its home")
    func releasedWhileRunning() async throws {
        let home = try await startCheckAndRelease()
        let deadline = ContinuousClock.now + .seconds(20)
        while FileManager.default.fileExists(atPath: home.path) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!FileManager.default.fileExists(atPath: home.path), "the temporary home should be removed")
    }

    /// Starts the diagnostic and returns its home; the helper is released on return.
    private func startCheckAndRelease() async throws -> URL {
        let pty = try PseudoTerminal(arguments: ["--terminal-check"], columns: 80, rows: 24)
        _ = try await pty.waitForOutput(containing: "READY 80x24", timeout: timeout)
        return pty.homeDirectory
    }

    @Test("send gives up after its deadline when nothing reads the input")
    func sendDeadline() async throws {
        let pty = try PseudoTerminal(arguments: ["--terminal-check"], columns: 80, rows: 24)
        _ = try await pty.waitForOutput(containing: "READY 80x24", timeout: timeout)
        pty.signal(SIGSTOP)
        try await pty.waitForStop(of: pty.processID, timeout: timeout)
        let started = ContinuousClock.now
        #expect(throws: PseudoTerminalError.self) {
            try pty.send(String(repeating: "x", count: 1 << 20), timeout: .milliseconds(300))
        }
        #expect(ContinuousClock.now - started < .seconds(5))
    }

    /// The first check needs the pty untouched. It used to be made straight after starting
    /// `mdpreview`, racing it: on CI's parallel run (2026-12-08) the child had already set raw mode
    /// by then and the check failed. (`READY` cannot come before raw mode: `--terminal-check` draws
    /// only after `Terminal.takeTerminal`'s `tcsetattr` has returned.) Now a shell holds the child
    /// in `head`, which reads a line in the pty's own canonical mode, and starts `mdpreview` only
    /// once the test has made the check and sent that line.
    @Test("Settings differences are reported field by field")
    func settingsDifferences() async throws {
        let pty = try PseudoTerminal(
            arguments: ["--terminal-check"], columns: 80, rows: 24,
            parent: ["/bin/sh", "-c", #"head -n 1 >/dev/null && exec "$@""#, "sh"])
        #expect(pty.settingsDifferencesFromInitial.isEmpty)
        try pty.send("start\r")
        _ = try await pty.waitForOutput(containing: "READY 80x24", timeout: timeout)
        let whileRaw = pty.settingsDifferencesFromInitial
        #expect(whileRaw.contains("c_lflag"))
        #expect(whileRaw.contains("c_iflag") && whileRaw.contains("c_oflag"))
        try pty.send("q")
        _ = try await pty.waitForExit(timeout: timeout)
        #expect(pty.settingsDifferencesFromInitial.isEmpty)
    }

    @Test(
        "Only a complete job line, at a line start or after the prompt, gives a job pid",
        arguments: [
            ("[1] 4321\r\n", "4321"),
            ("x\r\n[1] 4321\r\n", "4321"),
            ("\(PseudoTerminal.shellPrompt)[1] 4321\r\n", "4321"),
            ("bash-3.2$ \(PseudoTerminal.shellPrompt)[1] 4321\r\n", "4321"),
            ("bash-3.2$ [1] 4321\r\n", nil),
            ("[1] 43", nil),
            ("[1] 4321", nil),
            ("foo [1] 23\r\n", nil),
        ] as [(String, String?)])
    func jobAnnouncementParsing(text: String, expected: String?) {
        #expect(PseudoTerminal.announcedJob(in: text) == expected)
    }

    @Test("A stale stop notice before the echoed query does not count as the shell's answer")
    func jobsReplyIgnoresStaleNotice() {
        let prompt = PseudoTerminal.shellPrompt
        let stale = "\r\n[1]+  Stopped                 'mdpreview' '--terminal-check'\r\n\(prompt)"
        let echo = "jobs # mdpreview-query-1\r\n"
        let running = "[1]+  Running                 'mdpreview' '--terminal-check' &\r\n\(prompt)"
        let stopped = "[1]+  Stopped                 'mdpreview' '--terminal-check'\r\n\(prompt)"
        #expect(PseudoTerminal.jobsReplySaysStopped(in: stale + echo + running, marker: "mdpreview-query-1") == false)
        #expect(PseudoTerminal.jobsReplySaysStopped(in: stale + echo + stopped, marker: "mdpreview-query-1") == true)
        // Incomplete: no echo yet, or no prompt after the reply yet.
        #expect(PseudoTerminal.jobsReplySaysStopped(in: stale, marker: "mdpreview-query-1") == nil)
        #expect(PseudoTerminal.jobsReplySaysStopped(in: stale + echo + "[1]+  Stopped", marker: "mdpreview-query-1") == nil)
        // Another query's echo is not this one's.
        #expect(PseudoTerminal.jobsReplySaysStopped(in: stale + echo + stopped, marker: "mdpreview-query-2") == nil)
    }

    // MARK: - Signal-target guard

    /// IDs no helper may ever signal: `kill(-1, …)` signals every process the user owns, 0 the
    /// caller's own group, and the test process must never signal itself or its group.
    @Test(
        "The static rule refuses unsafe process and group IDs",
        arguments: [0, 1, -1, Int32.min, getpid(), getpgrp()] as [pid_t])
    func unsafeIDsAreRefused(id: pid_t) {
        #expect(PseudoTerminal.unsafeIDRefusal(for: id) != nil)
    }

    @Test("The guard allows only the helper's own live child, and refuses everything else")
    func refusalRules() async throws {
        let pty = try PseudoTerminal(arguments: ["--terminal-check"], columns: 80, rows: 24)
        let other = try PseudoTerminal(arguments: ["--terminal-check"], columns: 80, rows: 24)
        _ = try await pty.waitForOutput(containing: "READY 80x24", timeout: timeout)
        for id in [0, 1, -1, Int32.min, getpid(), getpgrp(), getppid()] as [pid_t] {
            #expect(pty.refusal(for: id) != nil, "\(id) should be refused")
        }
        // An ordinary, live process this helper did not obtain: another helper's child.
        #expect(pty.refusal(for: other.processID)?.contains("not obtained") == true)
        #expect(pty.refusal(for: pty.processID) == nil)

        try pty.send("q")
        _ = try await pty.waitForExit(timeout: timeout)
        #expect(pty.refusal(for: pty.processID)?.contains("reaped") == true)
    }

    @Test("A job that has ended is refused: it is no longer in the helper's session")
    func endedJobIsRefused() async throws {
        let pty = try PseudoTerminal(
            arguments: ["--terminal-check"], columns: 80, rows: 24, underJobControlShell: true)
        _ = try await pty.waitForOutput(containing: "READY 80x24", timeout: timeout)
        let job = pty.foregroundProcessGroup
        #expect(job != pty.processID)
        #expect(pty.refusal(for: job) == nil, "a running job of this helper may be signalled")
        try pty.send("q")
        try await pty.waitForProcessToEnd(job, timeout: timeout)
        #expect(pty.refusal(for: job)?.contains("session") == true)
        try pty.send("exit\r")
        _ = try await pty.waitForExit(timeout: timeout)
    }

    @Test("A refused ID never reaches the signal sender; a permitted one does")
    func refusedIDsAreNotSent() async throws {
        let pty = try PseudoTerminal(arguments: ["--terminal-check"], columns: 80, rows: 24)
        _ = try await pty.waitForOutput(containing: "READY 80x24", timeout: timeout)
        let sent = SentSignals()
        pty.signalSender = { id, signal in
            sent.append(id, signal)
            return 0
        }
        var refusals = 0
        for id in [0, 1, -1, Int32.min, getpid(), getpgrp(), getppid()] as [pid_t] {
            for asGroup in [false, true] {
                #expect(!pty.attemptSignal(SIGKILL, to: id, asGroup: asGroup) { _ in refusals += 1 })
            }
        }
        #expect(sent.all.isEmpty, "nothing should be sent for a refused ID: \(sent.all)")
        #expect(refusals == 14)

        #expect(pty.attemptSignal(SIGUSR2, to: pty.processID, asGroup: false) { _ in refusals += 1 })
        #expect(sent.all.map(\.id) == [pty.processID] && sent.all.map(\.signal) == [SIGUSR2])
        pty.signalSender = { kill($0, $1) }
        try pty.send("q")
        _ = try await pty.waitForExit(timeout: timeout)
    }

    @Test("A refusal records a test issue")
    func refusalRecordsAnIssue() async throws {
        let pty = try PseudoTerminal(arguments: ["--terminal-check"], columns: 80, rows: 24)
        _ = try await pty.waitForOutput(containing: "READY 80x24", timeout: timeout)
        withKnownIssue {
            _ = pty.sendSignal(0, toProcess: 1)  // Signal 0 harms nothing even if the guard broke.
        } matching: { issue in
            issue.comments.contains { $0.rawValue.hasPrefix(PseudoTerminal.refusalCommentPrefix) }
        }
        try pty.send("q")
        _ = try await pty.waitForExit(timeout: timeout)
    }
}

/// Signals handed to a test's replacement signal sender.
private final class SentSignals: @unchecked Sendable {
    private let lock = NSLock()
    private var signals: [(id: pid_t, signal: Int32)] = []

    func append(_ id: pid_t, _ signal: Int32) {
        lock.lock()
        signals.append((id, signal))
        lock.unlock()
    }

    var all: [(id: pid_t, signal: Int32)] {
        lock.lock()
        defer { lock.unlock() }
        return signals
    }
}
