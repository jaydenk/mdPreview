import Darwin
import Foundation
import Testing

/// Checks on the test helper itself: it must not touch the developer's own files, and it must
/// never hang a test.
@Suite("PseudoTerminal")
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
        try pty.send("q")
        let quitAt = pty.outputSoFar.utf8.count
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

    @Test("Settings differences are reported field by field")
    func settingsDifferences() async throws {
        let pty = try PseudoTerminal(arguments: ["--terminal-check"], columns: 80, rows: 24)
        #expect(pty.settingsDifferencesFromInitial.isEmpty)
        _ = try await pty.waitForOutput(containing: "READY 80x24", timeout: timeout)
        let whileRaw = pty.settingsDifferencesFromInitial
        #expect(whileRaw.contains("c_lflag"))
        #expect(whileRaw.contains("c_iflag") && whileRaw.contains("c_oflag"))
        try pty.send("q")
        _ = try await pty.waitForExit(timeout: timeout)
        #expect(pty.settingsDifferencesFromInitial.isEmpty)
    }
}
