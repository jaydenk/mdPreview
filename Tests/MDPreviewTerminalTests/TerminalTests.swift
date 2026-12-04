import Darwin
import Testing
@testable import MDPreviewTerminal

private let escape = "\u{1B}"
private let alternateScreenOn = "\u{1B}[?1049h"
private let alternateScreenOff = "\u{1B}[?1049l"
private let cursorHidden = "\u{1B}[?25l"
private let cursorShown = "\u{1B}[?25h"
private let timeout = Duration.seconds(10)

/// True when every string occurs in `text` in the given order, each after the previous one.
private func occursInOrder(_ parts: [String], in text: String, from start: String.Index? = nil) -> Bool {
    var position = start ?? text.startIndex
    for part in parts {
        guard let range = text.range(of: part, range: position..<text.endIndex) else { return false }
        position = range.upperBound
    }
    return true
}

/// Starts `mdpreview --terminal-check` and waits for its first frame.
private func startCheck(
    columns: Int = 80, rows: Int = 24, environment: [String: String] = [:]
) async throws -> PseudoTerminal {
    let pty = try PseudoTerminal(
        arguments: ["--terminal-check"], columns: columns, rows: rows, environment: environment)
    _ = try await pty.waitForOutput(containing: "READY \(columns)x\(rows)", timeout: timeout)
    return pty
}

/// Waits for the leave sequences after the last frame and for the process to end as expected,
/// then checks the pty's settings were restored. The settings are checked only once the process
/// has ended: the leave sequences are written just before the settings are put back, so seeing
/// them does not yet mean the settings are back.
private func expectRestored(
    _ pty: PseudoTerminal, ending expected: Termination, sourceLocation: SourceLocation = #_sourceLocation
) async throws {
    _ = try await pty.waitForOutput(
        describedAs: "the leave sequences after the last frame", timeout: timeout
    ) { output in
        guard let lastFrame = output.range(of: "READY", options: .backwards) else { return false }
        return occursInOrder([cursorShown, alternateScreenOff], in: output, from: lastFrame.upperBound)
    }
    #expect(try await pty.waitForTermination(timeout: timeout) == expected, sourceLocation: sourceLocation)
    #expect(pty.isInCanonicalEchoMode, "the pty should be back in canonical echo mode", sourceLocation: sourceLocation)
    #expect(
        pty.settingsDifferencesFromInitial.isEmpty,
        "every termios field should be as it was before the child started", sourceLocation: sourceLocation)
}

@Suite("Terminal")
struct TerminalTests {
    // MARK: - Pure pieces

    @Test("A frame is bracketed by synchronised output, starts at home and erases each line's end")
    func frameEncoding() {
        #expect(
            Terminal.frame(["one", "two"], rows: 24)
                == "\(escape)[?2026h\(escape)[Hone\(escape)[K\r\ntwo\(escape)[K\(escape)[?2026l")
    }

    @Test("A frame never writes more lines than the terminal has rows")
    func frameClipsToRows() {
        #expect(Terminal.frame(["a", "b", "c"], rows: 2) == "\(escape)[?2026h\(escape)[Ha\(escape)[K\r\nb\(escape)[K\(escape)[?2026l")
        #expect(Terminal.frame(["a"], rows: 0) == "\(escape)[?2026h\(escape)[H\(escape)[?2026l")
    }

    @Test(
        "Colour follows NO_COLOR and TERM",
        arguments: [
            ([String: String](), true),
            (["TERM": "xterm-256color"], true),
            (["TERM": "dumb"], false),
            (["TERM": "xterm-256color", "NO_COLOR": "1"], false),
            (["TERM": "xterm-256color", "NO_COLOR": ""], true),
        ])
    func colourSupport(environment: [String: String], expected: Bool) {
        #expect(Terminal.supportsColour(environment: environment) == expected)
    }

    @Test(
        "The diagnostic describes each key",
        arguments: [
            (Key.tab, "tab"), (.backTab, "backTab"), (.enter, "enter"), (.escape, "escape"),
            (.backspace, "backspace"), (.up, "up"), (.down, "down"), (.left, "left"), (.right, "right"),
            (.pageUp, "pageUp"), (.pageDown, "pageDown"), (.home, "home"), (.end, "end"),
            (.character("é"), "char é"), (.control("a"), "control a"),
            (.mouseDown(column: 3, row: 7), "mouse 3,7"), (.scrollUp, "scrollUp"), (.scrollDown, "scrollDown"),
        ])
    func keyDescriptions(key: Key, description: String) {
        #expect(TerminalCheck.description(of: key) == description)
    }

    // MARK: - The real binary under a pty

    @Test("Enters before the first frame and leaves in order on q")
    func enterAndLeave() async throws {
        let pty = try await startCheck()
        let first = pty.outputSoFar
        #expect(occursInOrder([alternateScreenOn, cursorHidden, "READY 80x24"], in: first))
        #expect(!pty.isInCanonicalEchoMode, "the pty should be in raw mode while running")

        try pty.send("q")
        try await expectRestored(pty, ending: .exited(0))
    }

    @Test("Keys are decoded and echoed")
    func keys() async throws {
        let pty = try await startCheck()
        try pty.send("\t\(escape)[Z\(escape)[Aé")
        let output = try await pty.waitForOutput(containing: "KEY char é", timeout: timeout)
        #expect(occursInOrder(["KEY tab", "KEY backTab", "KEY up", "KEY char é"], in: output))
        try pty.send("q")
        #expect(try await pty.waitForExit(timeout: timeout) == 0)
    }

    @Test("A lone ESC becomes the Escape key after the escape delay")
    func loneEscape() async throws {
        let pty = try await startCheck()
        try pty.send(escape)
        _ = try await pty.waitForOutput(containing: "KEY escape", timeout: timeout)
        try pty.send("q")
        #expect(try await pty.waitForExit(timeout: timeout) == 0)
    }

    @Test("A resize redraws at the new size")
    func resize() async throws {
        let pty = try await startCheck()
        pty.resize(columns: 100, rows: 30)
        _ = try await pty.waitForOutput(containing: "READY 100x30", timeout: timeout)
        try pty.send("q")
        #expect(try await pty.waitForExit(timeout: timeout) == 0)
    }

    @Test("Ctrl-C quits with status 0 and restores the terminal")
    func controlC() async throws {
        let pty = try await startCheck()
        try pty.send("\u{03}")
        try await expectRestored(pty, ending: .exited(0))
    }

    @Test(
        "Termination signals restore the terminal and exit with 128 plus the signal",
        arguments: [(SIGTERM, 143), (SIGHUP, 129), (SIGINT, 130), (SIGQUIT, 131)] as [(Int32, Int32)])
    func terminationSignal(signal: Int32, status: Int32) async throws {
        let pty = try await startCheck()
        pty.signal(signal)
        // `.exited`, not `.signalled`: the tool caught the signal and chose the status itself.
        try await expectRestored(pty, ending: .exited(status))
    }

    @Test("A crash restores the terminal, then the process dies from its signal")
    func crash() async throws {
        let pty = try await startCheck()
        try pty.send("!")
        // A Swift trap is a `brk` instruction on Apple silicon, which raises SIGTRAP.
        try await expectRestored(pty, ending: .signalled(SIGTRAP))
    }

    @Test("Ctrl-Z from a job-control shell leaves, stops, and re-enters on fg")
    func suspendUnderShell() async throws {
        let pty = try PseudoTerminal(
            arguments: ["--terminal-check"], columns: 80, rows: 24, underJobControlShell: true)
        _ = try await pty.waitForOutput(containing: "READY 80x24", timeout: timeout)
        let job = pty.foregroundProcessGroup
        #expect(job != pty.processID, "mdpreview should run as its own foreground job")

        try pty.send("\u{1A}")
        let stopped = try await pty.waitForOutput(
            describedAs: "the leave sequences after the frame", timeout: timeout
        ) { output in
            guard let frame = output.range(of: "READY 80x24") else { return false }
            return occursInOrder([cursorShown, alternateScreenOff], in: output, from: frame.upperBound)
        }
        try await pty.waitForStop(of: job, timeout: timeout)
        // No settings check here: bash puts back its own terminal modes when a job stops, so the
        // pty's state now says nothing about what mdpreview restored. The orphaned-group test and
        // the termination tests check the restore itself.

        // `fg` gives the job the terminal and sends it SIGCONT.
        try pty.send("fg\r")
        _ = try await pty.waitForOutput(
            describedAs: "a redraw after continuing", timeout: timeout
        ) { output in
            occursInOrder(
                [alternateScreenOn, "READY 80x24"], in: output,
                from: output.utf8.index(output.startIndex, offsetBy: stopped.utf8.count))
        }
        #expect(!pty.isInCanonicalEchoMode)

        try pty.send("q")
        let quitAt = pty.outputSoFar.utf8.count
        _ = try await pty.waitForOutput(containing: PseudoTerminal.shellPrompt, afterOffset: quitAt, timeout: timeout)
        #expect(pty.isInCanonicalEchoMode)
        try pty.send("exit\r")  // The shell exits with the job's status.
        #expect(try await pty.waitForExit(timeout: timeout) == 0)
    }

    @Test("Ctrl-Z with no job-control shell to resume it re-enters at once")
    func suspendWhenOrphaned() async throws {
        // A direct child of the test leads its own session, so its process group is orphaned and
        // the kernel discards the stop signal, exactly as it would for Ctrl-Z typed in such a group.
        let pty = try await startCheck()
        let before = pty.outputSoFar.utf8.count
        try pty.send("\u{1A}")
        let output = try await pty.waitForOutput(containing: "READY 80x24", afterOffset: before, timeout: timeout)
        let start = output.utf8.index(output.startIndex, offsetBy: before)
        #expect(occursInOrder([cursorShown, alternateScreenOff, alternateScreenOn, "READY 80x24"], in: output, from: start))
        try pty.send("q")
        #expect(try await pty.waitForExit(timeout: timeout) == 0)
    }

    @Test("SIGCONT after an outside stop re-enters and redraws")
    func continueAfterStop() async throws {
        let pty = try await startCheck()
        pty.signal(SIGSTOP)
        try await pty.waitForStop(of: pty.processID, timeout: timeout)
        let before = pty.outputSoFar.utf8.count
        pty.signal(SIGCONT)
        _ = try await pty.waitForOutput(containing: "READY 80x24", afterOffset: before, timeout: timeout)
        try pty.send("q")
        try await expectRestored(pty, ending: .exited(0))
    }

    @Test(
        "The diagnostic reports whether colour is used",
        arguments: [
            ([String: String](), "COLOUR on"),
            (["TERM": "dumb"], "COLOUR off"),
            (["NO_COLOR": "1"], "COLOUR off"),
        ])
    func colourReport(environment: [String: String], expected: String) async throws {
        let pty = try await startCheck(environment: environment)
        _ = try await pty.waitForOutput(containing: expected, timeout: timeout)
        try pty.send("q")
        #expect(try await pty.waitForExit(timeout: timeout) == 0)
    }

    @Test("With no controlling terminal it exits 70 with a message")
    func noTerminal() async throws {
        let (termination, standardError) = try await PseudoTerminal.runWithoutTerminal(
            arguments: ["--terminal-check"], timeout: timeout)
        #expect(termination == .exited(70))
        #expect(standardError == "mdpreview: no terminal available\n")
    }
}
