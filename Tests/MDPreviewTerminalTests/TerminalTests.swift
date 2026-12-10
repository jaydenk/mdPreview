import Darwin
import Foundation
import Testing
@testable import MDPreviewTerminal

private let escape = "\u{1B}"
private let alternateScreenOn = "\u{1B}[?1049h"
private let alternateScreenOff = "\u{1B}[?1049l"
private let cursorHidden = "\u{1B}[?25l"
private let cursorShown = "\u{1B}[?25h"
private let bracketedPasteOn = "\u{1B}[?2004h"
private let bracketedPasteOff = "\u{1B}[?2004l"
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

@Suite("Terminal", .childProcesses)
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

    @Test("A repainted frame clears the whole screen first, inside the synchronised output")
    func frameClearingFirst() {
        #expect(
            Terminal.frame(["one"], rows: 24, clearingFirst: true)
                == "\(escape)[?2026h\(escape)[2J\(escape)[Hone\(escape)[K\(escape)[?2026l")
    }

    // MARK: - Copying through the terminal (OSC 52)

    @Test("OSC 52 carries the text only as base64, so ESC, BEL or ST in it cannot end the sequence")
    func osc52CarriesOnlyBase64() throws {
        let text = "a\u{1B}]52;c;x\u{07}b\u{1B}\\c\u{9C}"
        let sequence = try #require(Clipboard.osc52Sequence(for: text))
        let prefix = "\u{1B}]52;c;", terminator = "\u{1B}\\"
        #expect(sequence == prefix + Data(text.utf8).base64EncodedString() + terminator)
        let payload = sequence.dropFirst(prefix.count).dropLast(terminator.count)
        let base64 = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=".unicodeScalars)
        #expect(payload.unicodeScalars.allSatisfy(base64.contains))
        #expect(Clipboard.osc52Sequence(for: "") == prefix + terminator)
    }

    @Test("OSC 52 refuses text whose base64 would pass 100,000 bytes, rather than cutting it short")
    func osc52RefusesPastTheLimit() throws {
        #expect(Clipboard.osc52Limit == 100_000)
        // 75,000 bytes make exactly 100,000 of base64; one more byte makes 100,004.
        let atLimit = try #require(Clipboard.osc52Sequence(for: String(repeating: "x", count: 75_000)))
        #expect(atLimit.utf8.count == "\u{1B}]52;c;".utf8.count + 100_000 + 2)
        #expect(Clipboard.osc52Sequence(for: String(repeating: "x", count: 75_001)) == nil)
        // Bytes, not characters: 25,001 three-byte characters are 75,003 bytes.
        #expect(Clipboard.osc52Sequence(for: String(repeating: "界", count: 25_001)) == nil)
    }

    @Test("Copying goes through the terminal over SSH, and to the pasteboard otherwise")
    func routeIsTerminalOverSSH() {
        #expect(Clipboard.route(environment: ["SSH_TTY": "/dev/ttys999"]) == .terminal)
        #expect(Clipboard.route(environment: ["SSH_CONNECTION": "10.0.0.2 50000 10.0.0.1 22"]) == .terminal)
        #expect(Clipboard.route(environment: [:]) == .pasteboard)
        #expect(Clipboard.route(environment: ["SSH_TTY": "", "SSH_CONNECTION": ""]) == .pasteboard)
        #expect(Clipboard.route(environment: ["TMUX": "/tmp/tmux-501/default,1,0"]) == .pasteboard)
    }

    // MARK: - The window title

    @Test("The title is set only in terminals that push and pop it, never in tmux, GNU screen or with TERM=dumb")
    func titleSequencesOnlyForTerminalsThatPushAndPop() throws {
        let iTerm = try #require(TerminalTitle.sequences(forFileName: "plan.md", environment: ["TERM_PROGRAM": "iTerm.app"]))
        #expect(iTerm.enter == "\u{1B}[22;0t\u{1B}]2;plan.md\u{1B}\\")
        #expect(iTerm.leave == "\u{1B}[23;0t")
        #expect(TerminalTitle.sequences(forFileName: "plan.md", environment: ["TERM": "xterm-kitty"]) != nil)
        for environment: [String: String] in [
            [:],
            ["TERM_PROGRAM": "Apple_Terminal"],
            // Both parse the push and pop but ignore them (Ghostty's `stream_handler.zig` lists
            // `title_push` and `title_pop` as unimplemented; WezTerm's `terminalstate` drops
            // `PushWindowTitle` and `PopWindowTitle`), so the file name would outlive the viewer.
            ["TERM_PROGRAM": "ghostty"],
            ["TERM_PROGRAM": "WezTerm"],
            ["TERM_PROGRAM": "iTerm.app", "TMUX": "/tmp/tmux-501/default,1,0"],
            ["TERM_PROGRAM": "iTerm.app", "TERM": "dumb"],
            ["TERM": "xterm-kitty", "TMUX": ""],
            // GNU screen sets `STY` in every window it starts and, like tmux, keeps its own title.
            ["TERM_PROGRAM": "iTerm.app", "STY": "1234.ttys001.host"],
            ["TERM": "xterm-kitty", "STY": ""],
        ] {
            #expect(TerminalTitle.sequences(forFileName: "plan.md", environment: environment) == nil, "\(environment)")
        }
    }

    @Test("The title drops control and bidirectional characters and keeps at most 200 characters")
    func titleDropsControlAndBidiCharacters() {
        #expect(TerminalTitle.text(forFileName: "a\u{1B}]2;x\u{07}\u{202E}b.md") == "a]2;xb.md")
        #expect(TerminalTitle.text(forFileName: "\u{200F}\u{9B}c\u{2066}.md\u{2028}") == "c.md")
        let long = String(repeating: "界", count: 250) + ".md"
        #expect(TerminalTitle.text(forFileName: long) == String(repeating: "界", count: 200))
        #expect(TerminalTitle.set("a\u{1B}\\b.md") == "\u{1B}]2;a\\b.md\u{1B}\\")
    }

    @Test("Setting a new title sends only OSC 2, with no second push")
    func titleSetIsOSC2Only() {
        #expect(TerminalTitle.set("notes.md") == "\u{1B}]2;notes.md\u{1B}\\")
    }

    // MARK: - Handing the document to the editor, the app and Finder

    /// The script `sh -c` is given for an editor value, as git builds it.
    private static func editorScript(_ value: String) -> String { value + " \"$@\"" }

    @Test("The editor runs through sh -c with the path as its own argument, and +LINE only for editors that take it")
    func editorCommandPassesTheLineToEditorsThatTakeIt() {
        let file = URL(fileURLWithPath: "/tmp/notes/plan.md")
        #expect(HandOff.editorCommand(environment: ["EDITOR": "vim"], file: file, line: 12)
            == ["/bin/sh", "-c", Self.editorScript("vim"), "vim", "+12", "/tmp/notes/plan.md"])
        // A value with arguments works as it does for git; `code` is not on the list, so no line.
        #expect(HandOff.editorCommand(environment: ["VISUAL": "code -w"], file: file, line: 12)
            == ["/bin/sh", "-c", Self.editorScript("code -w"), "code -w", "/tmp/notes/plan.md"])
        // By the command's base name, whatever folder it is in and whatever follows it.
        for value in ["/opt/homebrew/bin/nvim", "emacsclient -t", "'/opt/My Tools/vi' -n", "\"/usr/bin/nano\""] {
            let command = HandOff.editorCommand(environment: ["EDITOR": value], file: file, line: 3)
            #expect(command?.dropFirst(4).first == "+3", "\(value)")
        }
        for name in ["vi", "vim", "nvim", "nano", "emacs", "emacsclient", "micro", "mg", "joe", "ne", "kak"] {
            #expect(HandOff.editorCommand(environment: ["EDITOR": name], file: file, line: 7)?[4] == "+7", "\(name)")
        }
        // A name not on the list, even one that starts like one, gets no line.
        for value in ["subl -w", "vimdiff", "/usr/local/bin/nanoo", "mate -w", "bbedit --wait"] {
            #expect(HandOff.editorCommand(environment: ["EDITOR": value], file: file, line: 7)?.count == 5, "\(value)")
        }
    }

    @Test("VISUAL comes before EDITOR, and an empty or blank one counts as unset")
    func editorCommandPrefersVisual() {
        let file = URL(fileURLWithPath: "/tmp/plan.md")
        #expect(HandOff.editorCommand(environment: ["VISUAL": "nvim", "EDITOR": "nano"], file: file, line: 1)?[3] == "nvim")
        #expect(HandOff.editorCommand(environment: ["VISUAL": "", "EDITOR": "nano"], file: file, line: 1)?[3] == "nano")
        #expect(HandOff.editorCommand(environment: ["VISUAL": " \t", "EDITOR": "nano"], file: file, line: 1)?[3] == "nano")
    }

    @Test("With neither VISUAL nor EDITOR set there is no editor command")
    func noEditorGivesNil() {
        let file = URL(fileURLWithPath: "/tmp/plan.md")
        #expect(HandOff.editorCommand(environment: [:], file: file, line: 1) == nil)
        #expect(HandOff.editorCommand(environment: ["VISUAL": "", "EDITOR": "  "], file: file, line: 1) == nil)
        #expect(HandOff.editorCommand(environment: ["PAGER": "less"], file: file, line: 1) == nil)
    }

    @Test("A file name with a leading dash, spaces, quotes or a newline stays one absolute argument, outside the script")
    func editorCommandKeepsAwkwardNamesWhole() throws {
        let folder = URL(fileURLWithPath: "/tmp/a folder", isDirectory: true)
        for name in ["-rf.md", "--help", "it's \"quoted\".md", "two\nlines.md", "$(touch x).md", "-c; echo hi.md", "+3.md"] {
            let file = URL(fileURLWithPath: name, relativeTo: folder)
            let command = try #require(HandOff.editorCommand(environment: ["EDITOR": "vim"], file: file, line: 2))
            #expect(command == ["/bin/sh", "-c", Self.editorScript("vim"), "vim", "+2", "/tmp/a folder/" + name], "\(name)")
            #expect(HandOff.openInAppCommand(file: file).last == "/tmp/a folder/" + name)
            #expect(HandOff.revealCommand(file: file).last == "/tmp/a folder/" + name)
        }
        // A relative file is made absolute, so even a bare leading dash can never read as an option.
        let relative = URL(fileURLWithPath: "-x.md")
        #expect(HandOff.editorCommand(environment: ["EDITOR": "vim"], file: relative, line: 1)?.last?.hasPrefix("/") == true)
        // A line below 1 (an empty document) is sent as 1.
        #expect(HandOff.editorCommand(environment: ["EDITOR": "vim"], file: folder, line: 0)?[4] == "+1")
    }

    /// Answers nil for its first `quietCalls` calls, then `signal`: a termination signal that
    /// arrives once the child has started.
    private final class ArrivingSignal {
        var calls = 0
        let quietCalls: Int, signal: Int32
        init(after quietCalls: Int, _ signal: Int32) { (self.quietCalls, self.signal) = (quietCalls, signal) }
        func next() -> Int32? {
            calls += 1
            return calls > quietCalls ? signal : nil
        }
    }

    @Test("No child is started once a termination signal has arrived; otherwise it runs and is reaped with its status")
    func childRunsOnlyWithoutAnArrivedTerminationSignal() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mdpreview-handoff-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let marker = folder.appendingPathComponent("ran").path
        let touch = ["/bin/sh", "-c", "touch \"$1\"", "sh", marker]
        for signal in [SIGTERM, SIGHUP, SIGINT, SIGQUIT] {
            #expect(HandOff.spawnAndWait(touch, streams: "/dev/null", passesOnTermination: true, arrivedSignal: { signal }) == -1)
            #expect(HandOff.spawnAndWait(touch, streams: "/dev/null", passesOnTermination: false, arrivedSignal: { signal }) == -1)
        }
        #expect(!FileManager.default.fileExists(atPath: marker), "nothing should have run")
        #expect(HandOff.spawnAndWait(touch, streams: "/dev/null", passesOnTermination: true, arrivedSignal: { nil }) == 0)
        #expect(FileManager.default.fileExists(atPath: marker))
        #expect(HandOff.spawnAndWait(["/bin/sh", "-c", "exit 3"], streams: "/dev/null", passesOnTermination: true,
                                     arrivedSignal: { nil }) == 3)
        #expect(HandOff.spawnAndWait(["/bin/sh", "-c", "kill -TERM $$"], streams: "/dev/null", passesOnTermination: true,
                                     arrivedSignal: { nil }) == 128 + SIGTERM)
        #expect(HandOff.spawnAndWait(["/no/such/program"], streams: "/dev/null", passesOnTermination: true,
                                     arrivedSignal: { nil }) == -1)
    }

    @Test("A termination signal arriving while a child runs is passed on to that child only; open's children are left alone")
    func terminationIsPassedOnToTheChildOnly() {
        // `exec`: the shell becomes `sleep`, so the child is the process that sleeps.
        let sleeper = ["/bin/sh", "-c", "exec sleep 30"]
        let started = ContinuousClock.now
        let arriving = ArrivingSignal(after: 1, SIGTERM)
        #expect(HandOff.spawnAndWait(sleeper, streams: "/dev/null", passesOnTermination: true, arrivedSignal: arriving.next)
            == 128 + SIGTERM)
        #expect(ContinuousClock.now - started < .seconds(10), "the child should have been ended, not waited for")
        // Without passing on, a short child is simply waited for.
        let quick = ["/bin/sh", "-c", "sleep 0.2; exit 4"]
        #expect(HandOff.spawnAndWait(quick, streams: "/dev/null", passesOnTermination: false,
                                     arrivedSignal: ArrivingSignal(after: 1, SIGTERM).next) == 4)
    }

    @Test("Only an editor that could not be started, or ended 126 or 127 as sh does for a command it cannot run, is reported")
    func editorNotices() {
        #expect(Controller.editorNotice(status: 0) == nil)
        #expect(Controller.editorNotice(status: 1) == nil)
        #expect(Controller.editorNotice(status: 130) == nil)
        #expect(Controller.editorNotice(status: -1) == "Could not start the editor")
        #expect(Controller.editorNotice(status: 126) == "Editor ended with status 126 — check VISUAL or EDITOR")
        #expect(Controller.editorNotice(status: 127) == "Editor ended with status 127 — check VISUAL or EDITOR")
    }

    @Test("The app is opened by its bundle identifier, and Finder reveals the file, both through /usr/bin/open")
    func openCommands() {
        let file = URL(fileURLWithPath: "/tmp/plan.md")
        #expect(HandOff.appBundleID == "io.github.jaydenk.mdPreview")
        #expect(HandOff.openInAppCommand(file: file) == ["/usr/bin/open", "-b", "io.github.jaydenk.mdPreview", "/tmp/plan.md"])
        #expect(HandOff.revealCommand(file: file) == ["/usr/bin/open", "-R", "--", "/tmp/plan.md"])
    }

    @Test(
        "Colour follows the flag, then NO_COLOR, then CLICOLOR_FORCE, then CLICOLOR, then the terminal",
        arguments: [
            // The terminal decides.
            (ColourChoice.auto, [String: String](), true, true),
            (.auto, [:], false, false),
            (.auto, ["TERM": "xterm-256color"], true, true),
            (.auto, ["TERM": "dumb"], true, false),
            // NO_COLOR: an empty value counts as unset.
            (.auto, ["TERM": "xterm-256color", "NO_COLOR": "1"], true, false),
            (.auto, ["TERM": "xterm-256color", "NO_COLOR": ""], true, true),
            // CLICOLOR_FORCE: set and not 0 forces colour, even off a terminal or with TERM=dumb.
            (.auto, ["CLICOLOR_FORCE": "1"], false, true),
            (.auto, ["CLICOLOR_FORCE": "1", "TERM": "dumb"], true, true),
            (.auto, ["CLICOLOR_FORCE": "0"], false, false),
            (.auto, ["CLICOLOR_FORCE": ""], false, false),
            // NO_COLOR beats CLICOLOR_FORCE, which beats CLICOLOR.
            (.auto, ["NO_COLOR": "1", "CLICOLOR_FORCE": "1"], true, false),
            (.auto, ["CLICOLOR_FORCE": "1", "CLICOLOR": "0"], false, true),
            // CLICOLOR=0 turns colour off; any other value leaves it to the terminal.
            (.auto, ["CLICOLOR": "0"], true, false),
            (.auto, ["CLICOLOR": "1"], true, true),
            (.auto, ["CLICOLOR": "1"], false, false),
            (.auto, ["CLICOLOR": ""], true, true),
            // The command line beats every variable.
            (.always, ["NO_COLOR": "1"], false, true),
            (.always, ["TERM": "dumb", "CLICOLOR": "0"], false, true),
            (.never, ["CLICOLOR_FORCE": "1"], true, false),
            (.never, [:], true, false),
        ] as [(ColourChoice, [String: String], Bool, Bool)])
    func colourFollowsTheFlagThenNoColorThenClicolor(
        choice: ColourChoice, environment: [String: String], outputIsTerminal: Bool, expected: Bool
    ) {
        #expect(ColourPolicy.usesColour(choice, environment: environment, outputIsTerminal: outputIsTerminal) == expected)
    }

    @Test(
        "The diagnostic describes each key",
        arguments: [
            (Key.tab, "tab"), (.backTab, "backTab"), (.enter, "enter"), (.escape, "escape"),
            (.backspace, "backspace"), (.up, "up"), (.down, "down"), (.left, "left"), (.right, "right"),
            (.pageUp, "pageUp"), (.pageDown, "pageDown"), (.home, "home"), (.end, "end"),
            (.character("é"), "char é"), (.control("a"), "control a"),
            (.mouseDown(column: 3, row: 7), "mouse 3,7"), (.scrollUp, "scrollUp"), (.scrollDown, "scrollDown"),
            (.paste("é q"), "paste 4"),
        ])
    func keyDescriptions(key: Key, description: String) {
        #expect(TerminalCheck.description(of: key) == description)
    }

    @Test("Bracketed paste is turned on when entering and off when leaving, crash path included")
    func bracketedPasteSequences() {
        #expect(Terminal.enterSequence.contains(bracketedPasteOn))
        #expect(Terminal.leaveSequence.contains(bracketedPasteOff))
    }

    // MARK: - The real binary under a pty

    @Test("A bracketed paste arrives as one key")
    func paste() async throws {
        let pty = try await startCheck()
        #expect(pty.outputSoFar.contains(bracketedPasteOn))
        try pty.send("\(escape)[200~ q\r\(escape)[201~x")
        let output = try await pty.waitForOutput(containing: "KEY char x", timeout: timeout)
        #expect(occursInOrder(["KEY paste 3", "KEY char x"], in: output))
        try pty.send("q")
        try await expectRestored(pty, ending: .exited(0))
        #expect(pty.outputSoFar.range(of: bracketedPasteOff, options: .backwards).map {
            $0.lowerBound > pty.outputSoFar.range(of: "KEY char x")!.upperBound
        } == true)
    }

    @Test("Bracketed paste is turned off by the crash handler and by a termination signal")
    func bracketedPasteOffOnEveryPath() async throws {
        let crashed = try await startCheck()
        try crashed.send("#")
        try await expectRestored(crashed, ending: .signalled(SIGUSR1))
        #expect(crashed.outputSoFar.contains(bracketedPasteOff))

        let signalled = try await startCheck()
        signalled.signal(SIGTERM)
        try await expectRestored(signalled, ending: .exited(143))
        #expect(signalled.outputSoFar.contains(bracketedPasteOff))
    }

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

    @Test("A lone ESC becomes the Escape key, no sooner than the escape delay")
    func loneEscape() async throws {
        let pty = try await startCheck()
        let sentAt = ContinuousClock.now
        try pty.send(escape)
        _ = try await pty.waitForOutput(containing: "KEY escape", timeout: timeout)
        // The key is seen here after the tool reported it, so this can only overstate the delay.
        #expect(ContinuousClock.now - sentAt >= KeyDecoder.escapeDelay)
        try pty.send("q")
        #expect(try await pty.waitForExit(timeout: timeout) == 0)
    }

    @Test("A sequence whose ESC arrives on its own is still one key when the rest follows quickly")
    func splitSequence() async throws {
        // A 10-second escape delay for the diagnostic, and a 10 ms gap timed by a thread sleep
        // (long enough for the ESC to be read on its own): the gap stays far inside the delay
        // however loaded the machine is. An earlier version slept with `Task.sleep`, which under the
        // parallel suite sometimes resumed more than a second late.
        let pty = try await startCheck(environment: ["MDPREVIEW_TERMINAL_CHECK_ESCAPE_DELAY_MS": "10000"])
        try pty.send(escape, thenAfter: .milliseconds(10), "[A")
        let output = try await pty.waitForOutput(containing: "KEY up", timeout: timeout)
        #expect(!output.contains("KEY escape"))
        try pty.send("q")
        #expect(try await pty.waitForExit(timeout: timeout) == 0)
    }

    @Test("The diagnostic takes its escape delay from the environment")
    func escapeDelayFromEnvironment() async throws {
        let pty = try await startCheck(environment: ["MDPREVIEW_TERMINAL_CHECK_ESCAPE_DELAY_MS": "1000"])
        let sentAt = ContinuousClock.now
        try pty.send(escape)
        _ = try await pty.waitForOutput(containing: "KEY escape", timeout: timeout)
        // Load can only lengthen what is measured here, never shorten it.
        #expect(ContinuousClock.now - sentAt >= .seconds(1))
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

    @Test("The crash handler restores the terminal, then the process dies from the re-raised signal")
    func crashHandlerPath() async throws {
        // `#` installs the crash handler for SIGUSR1 and raises it: the same restore, default-action
        // and re-raise path as a real crash, but SIGUSR1's default action leaves no crash report.
        let pty = try await startCheck()
        try pty.send("#")
        try await expectRestored(pty, ending: .signalled(SIGUSR1))
    }

    /// The real trap leaves a crash report in ~/Library/Logs/DiagnosticReports on every run, so it
    /// is opt-in: run it with `MDPREVIEW_CRASH_TESTS=1 swift test --filter Terminal`.
    @Test(
        "A crash restores the terminal, then the process dies from its signal",
        .enabled(if: ProcessInfo.processInfo.environment["MDPREVIEW_CRASH_TESTS"] == "1"))
    func crash() async throws {
        let pty = try await startCheck()
        try pty.send("!")
        // A Swift trap is a `brk` instruction on Apple silicon, which raises SIGTRAP.
        try await expectRestored(pty, ending: .signalled(SIGTRAP))
    }

    @Test("A broken pipe does not end the process")
    func brokenPipe() async throws {
        let pty = try await startCheck()
        pty.signal(SIGPIPE)
        try pty.send("x")
        _ = try await pty.waitForOutput(containing: "KEY char x", timeout: timeout)
        try pty.send("q")
        try await expectRestored(pty, ending: .exited(0))
    }

    @Test("The crash handler and the restore it calls make no Swift runtime or allocator calls (debug build)")
    func crashPathIsSignalSafe() async throws {
        try await expectCrashPathIsSignalSafe(in: PseudoTerminal.executableURL.path)
    }

    /// Checks the release binary too, when one has been built (`swift build -c release`). It
    /// checks whatever is at `.build/release/mdpreview`, so rebuild it after changing the code.
    @Test(
        "The crash path is also clean in the release build",
        .enabled(if: FileManager.default.isExecutableFile(atPath: releaseExecutable.path),
                 "no release build at .build/release/mdpreview"))
    func crashPathIsSignalSafeInRelease() async throws {
        try await expectCrashPathIsSignalSafe(in: releaseExecutable.path)
    }

    private func expectCrashPathIsSignalSafe(in binary: String) async throws {
        let calls = try await crashPathCalls(in: binary)
        // The handler must be found, with its own calls, so a rename cannot make this vacuous.
        let handlerCalls = Set(calls.filter { $0.function.contains("handleCrashSignal") }.map(\.target))
        #expect(handlerCalls.contains("_signal") && handlerCalls.contains("_raise"), "handler calls: \(handlerCalls)")
        #expect(calls.contains { $0.target == "_tcsetattr" }, "the restore function should be found")
        let indirect = calls.filter { $0.target.hasPrefix("<indirect") }
        #expect(indirect.isEmpty, "indirect calls cannot be checked: \(indirect)")
        let forbidden = calls.filter { $0.target.hasPrefix("_swift_") || $0.target == "_malloc" || $0.target == "_free" }
        #expect(forbidden.isEmpty, "forbidden calls: \(forbidden)")
        // Stricter still: outside the binary, only these. All are on sigaction(2)'s async-signal-safe
        // list, except `__error` (where `errno` lives; it only returns a thread-local address) and
        // `__stack_chk_fail` (reached only if the stack guard is found smashed).
        let allowed: Set = [
            "_write", "___error", "_sigemptyset", "_sigaddset", "_sigprocmask", "_tcsetattr", "_signal", "_raise",
            "___stack_chk_fail",
        ]
        let unexpected = calls.filter { !$0.isLocal && !allowed.contains($0.target) }
        #expect(unexpected.isEmpty, "unexpected calls: \(unexpected)")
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

        let quitAt = pty.outputSoFar.utf8.count  // Before sending, or a quick prompt is missed.
        try pty.send("q")
        _ = try await pty.waitForOutput(containing: PseudoTerminal.shellPrompt, afterOffset: quitAt, timeout: timeout)
        #expect(pty.isInCanonicalEchoMode)
        try pty.send("exit\r")  // The shell exits with the job's status.
        #expect(try await pty.waitForExit(timeout: timeout) == 0)
    }

    /// Stopped by Ctrl-Z, the job has already restored the terminal. Stopped by SIGSTOP from
    /// outside, it has not, so `kill %1` makes it restore from the background, where `tcsetattr`
    /// would raise SIGTTOU and stop it again unless the restore blocks that signal. With
    /// `stty tostop`, so would the restore's `write` of the leave sequences.
    ///
    /// The shell is not asked to exit afterwards; the helper kills it. Under load (about one case in
    /// 50 here) bash 3.2 never reaped the job after `kill %1`: the viewer had exited and sat as
    /// bash's zombie, bash still listed it as stopped and answered `exit` with "There are stopped
    /// jobs.", and the wait for the shell timed out. That was taken for a viewer that stayed
    /// stopped; the job's own end, checked below, is what this test is about.
    @Test(
        "After a stop and bg, the job stops again for the terminal and kill ends it",
        arguments: ["Ctrl-Z", "SIGSTOP", "SIGSTOP with tostop", "SIGSTOP with resize"])
    func backgroundJobCanBeKilled(stop: String) async throws {
        let (pty, job) = try await startJobAndSendToBackground(stop: stop)
        // SIGTERM from `kill %1` (bash adds SIGCONT for a stopped job): the job restores and exits.
        try pty.send("kill %1\r")
        try await pty.waitForProcessToEnd(job, timeout: timeout)
        #expect(pty.isInCanonicalEchoMode)
    }

    @Test("After Ctrl-Z, bg and fg, the viewer redraws, reads keys and quits cleanly")
    func backgroundThenForeground() async throws {
        let (pty, job) = try await startJobAndSendToBackground(stop: "Ctrl-Z")
        try await expectComesBackOnForeground(pty, job: job, size: "80x24")
    }

    @Test("A resize while stopped in the background draws nothing; fg shows the new size")
    func resizeWhileInBackground() async throws {
        let (pty, job) = try await startJobAndSendToBackground(stop: "Ctrl-Z")
        let resizedAt = pty.outputSoFar.utf8.count
        pty.resize(columns: 100, rows: 30)
        // A positive signal that the shell, not the job, has the terminal: it still lists the job
        // as stopped after the resize.
        try await pty.waitUntilShellListsJobStopped(timeout: timeout)
        #expect(!Self.drewAnything(in: pty.outputSoFar, after: resizedAt))
        try await expectComesBackOnForeground(pty, job: job, size: "100x30")
    }

    @Test("Started with &, the viewer stops for the terminal; fg brings it up")
    func startedInBackground() async throws {
        let pty = try PseudoTerminal(
            arguments: ["--terminal-check"], columns: 80, rows: 24, underJobControlShell: true, inBackground: true)
        let job = try await pty.waitForBackgroundJob(timeout: timeout)
        try await pty.waitForStop(of: job, by: SIGTTOU, timeout: timeout)
        try await pty.waitUntilShellListsJobStopped(timeout: timeout)
        #expect(!Self.drewAnything(in: pty.outputSoFar, after: 0))
        // SIGCONT must already be caught when the process stops inside `enter`, or `fg` could wait
        // for the kernel's next one-second retry. This is a wall-clock bound under a parallel
        // suite, so it is 2 s: above scheduling noise, guarding only against a longer stall. The
        // lag in question was at most a second and was never observed, so a tighter bound bought
        // little beyond the risk of spurious failures.
        try await expectComesBackOnForeground(pty, job: job, size: "80x24", within: .seconds(2))
    }

    /// Runs the diagnostic as a job, stops it (Ctrl-Z, or SIGSTOP from outside), then `bg`. Waits
    /// for positive signs that the job stopped again for the terminal: the kernel reports it
    /// stopped by SIGTTOU and bash lists the job as "Stopped". Checks nothing was drawn after `bg`.
    private func startJobAndSendToBackground(stop: String) async throws -> (PseudoTerminal, pid_t) {
        let pty = try PseudoTerminal(
            arguments: ["--terminal-check"], columns: 80, rows: 24, underJobControlShell: true)
        _ = try await pty.waitForOutput(containing: "READY 80x24", timeout: timeout)
        let job = pty.foregroundProcessGroup
        if stop == "Ctrl-Z" {
            try pty.send("\u{1A}")
        } else {
            #expect(pty.sendSignal(SIGSTOP, toProcess: job))
        }
        try await pty.waitForStop(of: job, timeout: timeout)
        if stop.hasSuffix("with resize") {
            // A size change reaching the stopped job: on `bg` its source may run before the
            // SIGCONT one, while the job still counts the terminal as taken.
            #expect(pty.sendSignal(SIGWINCH, toProcess: job))
        }
        if stop.hasSuffix("with tostop") {
            // Background writes to the terminal now stop the writer with SIGTTOU.
            let sttyAt = pty.outputSoFar.utf8.count
            try pty.send("stty tostop\r")
            _ = try await pty.waitForOutput(containing: PseudoTerminal.shellPrompt, afterOffset: sttyAt, timeout: timeout)
        }

        let backgroundAt = pty.outputSoFar.utf8.count
        try pty.send("bg\r")
        // Stopped again, this time by SIGTTOU: the first stop's state cannot satisfy this.
        try await pty.waitForStop(of: job, by: SIGTTOU, timeout: timeout)
        // And bash knows it, so `kill %1` will add the SIGCONT a stopped job needs. A "Stopped"
        // anywhere in the output is not enough: bash may print the first stop's notice late.
        try await pty.waitUntilShellListsJobStopped(timeout: timeout)
        #expect(!Self.drewAnything(in: pty.outputSoFar, after: backgroundAt), "a background job must not draw")
        #expect(pty.isInCanonicalEchoMode)
        return (pty, job)
    }

    /// `fg`, then expects a frame of the given size, a key echoed and a clean quit.
    private func expectComesBackOnForeground(
        _ pty: PseudoTerminal, job: pid_t, size: String, within limit: Duration? = nil
    ) async throws {
        let foregroundAt = pty.outputSoFar.utf8.count
        let sentAt = ContinuousClock.now
        try pty.send("fg\r")
        let redrawn = try await pty.waitForOutput(containing: "READY \(size)", afterOffset: foregroundAt, timeout: timeout)
        if let limit {
            // Timed to when the reader got `READY`, not to when this task resumed: in a parallel run
            // a task can resume seconds after its output arrived.
            let start = redrawn.utf8.index(redrawn.startIndex, offsetBy: foregroundAt)
            let ready = try #require(redrawn.range(of: "READY \(size)", range: start..<redrawn.endIndex))
            let arrived = try #require(pty.arrivalTime(ofByteAt: redrawn.utf8.distance(from: redrawn.startIndex, to: ready.upperBound) - 1))
            #expect(arrived - sentAt < limit, "READY should follow fg within \(limit)")
        }
        #expect(occursInOrder(
            [alternateScreenOn, "READY \(size)"], in: redrawn,
            from: redrawn.utf8.index(redrawn.startIndex, offsetBy: foregroundAt)))
        #expect(!pty.isInCanonicalEchoMode)
        try pty.send("x")
        _ = try await pty.waitForOutput(containing: "KEY char x", afterOffset: foregroundAt, timeout: timeout)
        let quitAt = pty.outputSoFar.utf8.count
        try pty.send("q")
        let quit = try await pty.waitForOutput(containing: PseudoTerminal.shellPrompt, afterOffset: quitAt, timeout: timeout)
        #expect(occursInOrder(
            [cursorShown, alternateScreenOff, PseudoTerminal.shellPrompt], in: quit,
            from: quit.utf8.index(quit.startIndex, offsetBy: quitAt)))
        try await pty.waitForProcessToEnd(job, timeout: timeout)
        #expect(pty.isInCanonicalEchoMode)
        try pty.send("exit\r")
        #expect(try await pty.waitForExit(timeout: timeout) == 0)
    }

    /// Whether the output after `offset` contains anything the viewer draws.
    private static func drewAnything(in output: String, after offset: Int) -> Bool {
        let tail = output[output.utf8.index(output.startIndex, offsetBy: offset)...]
        return tail.contains(alternateScreenOn) || tail.contains("READY") || tail.contains("\u{1B}[?2026h")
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
            (["CLICOLOR": "0"], "COLOUR off"),
            (["TERM": "dumb", "CLICOLOR_FORCE": "1"], "COLOUR on"),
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

    @Test(
        "Without MDPREVIEW_TERMINAL_CHECK=1 the hidden diagnostic is an unknown option",
        arguments: ["", "0", "yes", " 1"])
    func terminalCheckNeedsTheVariable(value: String) async throws {
        let (termination, standardError) = try await PseudoTerminal.runWithoutTerminal(
            arguments: ["--terminal-check"], environment: ["MDPREVIEW_TERMINAL_CHECK": value], timeout: timeout)
        #expect(termination == .exited(64))
        #expect(standardError.hasPrefix("mdpreview: unknown option --terminal-check\n"))
    }

    @Test("The diagnostic runs only for exactly its argument and MDPREVIEW_TERMINAL_CHECK=1")
    func terminalCheckGate() {
        let on = ["MDPREVIEW_TERMINAL_CHECK": "1"]
        #expect(TerminalCheck.isRequested(by: ["--terminal-check"], environment: on))
        #expect(!TerminalCheck.isRequested(by: ["--terminal-check"], environment: [:]))
        #expect(!TerminalCheck.isRequested(by: ["--terminal-check"], environment: ["MDPREVIEW_TERMINAL_CHECK": "0"]))
        #expect(!TerminalCheck.isRequested(by: ["--terminal-check", "a.md"], environment: on))
        #expect(!TerminalCheck.isRequested(by: ["a.md"], environment: on))
    }
}

/// The release build of `mdpreview`, next to the debug one under `.build`.
private let releaseExecutable = PseudoTerminal.executableURL
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("release/mdpreview")

/// A call or tail call found in the disassembly: the function it is in and the symbol it calls.
private struct Call: CustomStringConvertible {
    var function: String
    var target: String
    /// Whether the target is defined in the binary (its own calls are then included too).
    var isLocal: Bool
    var description: String { "\(function) -> \(target)" }
}

/// The calls made by the crash-signal handler and the restore function, following calls into
/// other functions defined in the same binary. Uses `otool -tV`, which names each call target:
/// a function in the binary by its symbol, one in a library as "symbol stub for: <name>".
///
/// otool takes a few seconds on the debug binary. It writes to a temporary file and its end is
/// awaited, so no thread of the shared test pool is blocked meanwhile (a blocked pool thread
/// delays every other test's resumptions).
private func crashPathCalls(in binary: String) async throws -> [Call] {
    let listing = FileManager.default.temporaryDirectory
        .appendingPathComponent("mdpreview-otool-\(UUID().uuidString).txt")
    FileManager.default.createFile(atPath: listing.path, contents: nil)
    defer { try? FileManager.default.removeItem(at: listing) }
    let output = try FileHandle(forWritingTo: listing)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/otool")
    process.arguments = ["-tV", binary]
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    let status: Int32 = try await withCheckedThrowingContinuation { continuation in
        process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            continuation.resume(throwing: error)
        }
    }
    try output.close()
    #expect(status == 0, "otool failed")
    let data = try Data(contentsOf: listing)

    var callsByFunction: [String: [String]] = [:]
    var current: String?
    for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
        if line.hasSuffix(":") && !line.hasPrefix("0") && !line.contains("\t") {
            current = String(line.dropLast())
            callsByFunction[current!, default: []] = []
            continue
        }
        guard let function = current else { continue }
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard fields.count >= 3 else { continue }
        if fields[1] == "blr" || fields[1] == "br" || fields[1].hasPrefix("blra") || fields[1].hasPrefix("bra") {
            callsByFunction[function, default: []].append("<indirect: \(fields[1]) \(fields[2])>")
            continue
        }
        guard fields[1] == "bl" || fields[1] == "b" else { continue }
        let operand = fields[2]
        if let stub = operand.range(of: "symbol stub for: ") {
            callsByFunction[function, default: []].append(String(operand[stub.upperBound...]))
        } else if operand.hasPrefix("_") {
            callsByFunction[function, default: []].append(String(operand))
        }
    }

    var pending = callsByFunction.keys.filter { $0.contains("restoreIfActive") || $0.contains("handleCrashSignal") }
    var visited: Set<String> = []
    var calls: [Call] = []
    while let function = pending.popLast() {
        guard visited.insert(function).inserted else { continue }
        for target in callsByFunction[function] ?? [] {
            let isLocal = callsByFunction[target] != nil
            calls.append(Call(function: function, target: target, isLocal: isLocal))
            if isLocal { pending.append(target) }
        }
    }
    return calls
}
