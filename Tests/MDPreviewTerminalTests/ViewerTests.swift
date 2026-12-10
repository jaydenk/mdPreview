import Darwin
import Foundation
import MDPreviewCore
import Testing
@testable import MDPreviewTerminal

private let timeout = Duration.seconds(10)
private let alternateScreenOn = "\u{1B}[?1049h"

/// A private temporary folder for one test: the document, the position store and the file the
/// clipboard writes to. Removed when the test ends. Tests only ever open files in here, never a
/// tracked file of the repository.
private final class Workspace: Sendable {
    let directory: URL

    init() throws {
        var template = Array((NSTemporaryDirectory() as NSString).appendingPathComponent("mdpreview-viewer.XXXXXX").utf8CString)
        guard let created = mkdtemp(&template) else { throw PseudoTerminalError.systemCall("mkdtemp", errno) }
        directory = URL(fileURLWithPath: String(cString: created), isDirectory: true)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    var stateDirectory: URL { directory.appendingPathComponent("state", isDirectory: true) }
    var clipboardFile: URL { directory.appendingPathComponent("clipboard.txt") }
    var positionsFile: URL { stateDirectory.appendingPathComponent("terminal-positions.json") }

    /// Where `open` commands are recorded instead of run (`MDPREVIEW_OPEN_LOG`).
    var openLog: URL { directory.appendingPathComponent("open-log.jsonl") }
    /// Where the stand-in editor writes the arguments it was given.
    var editorArguments: URL { directory.appendingPathComponent("editor-arguments") }

    /// Keeps the position store, the clipboard and every `open` inside the workspace: no test can
    /// start the mdPreview app or Finder, whatever key it presses.
    var environment: [String: String] {
        ["MDPREVIEW_STATE_DIR": stateDirectory.path, "MDPREVIEW_CLIPBOARD_FILE": clipboardFile.path,
         "MDPREVIEW_OPEN_LOG": openLog.path]
    }

    /// Where the stand-in editor writes its process ID.
    var editorProcessFile: URL { directory.appendingPathComponent("editor-pid") }

    /// A stand-in editor for `VISUAL`, never a real one: a script named `vim` in the workspace's
    /// `bin` folder, so the viewer gives it `+LINE`. It writes each argument followed by a NUL to
    /// `editorArguments` and its process ID to `editorProcessFile`; when `STANDIN_EDITOR_APPENDS`
    /// is `1` it appends a line to the file it was given (its last argument); it prints
    /// `editor-ready`, and, when `STANDIN_EDITOR_WAITS` is `1`, reads a line from the terminal
    /// before it exits.
    func makeStandInEditor() throws -> URL {
        let bin = directory.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = bin.appendingPathComponent("vim")
        let target = editorArguments.path.replacingOccurrences(of: "'", with: "'\\''")
        let pidTarget = editorProcessFile.path.replacingOccurrences(of: "'", with: "'\\''")
        try Data("""
            #!/bin/sh
            printf '%s\\0' "$@" > '\(target)'
            echo $$ > '\(pidTarget)'
            if [ "$STANDIN_EDITOR_APPENDS" = 1 ]; then
                for last; do :; done
                printf '\\nAdded by the editor.\\n' >> "$last"
            fi
            printf 'editor-ready\\n'
            if [ "$STANDIN_EDITOR_WAITS" = 1 ]; then IFS= read -r reply; fi
            exit 0

            """.utf8).write(to: script)
        guard chmod(script.path, 0o755) == 0 else { throw PseudoTerminalError.systemCall("chmod", errno) }
        return script
    }

    /// The arguments the stand-in editor was last given.
    func recordedEditorArguments() throws -> [String] {
        let data = try Data(contentsOf: editorArguments)
        return data.split(separator: 0, omittingEmptySubsequences: false).dropLast().map { String(decoding: $0, as: UTF8.self) }
    }

    /// Every `open` command recorded in `openLog`, in order.
    func recordedOpens() throws -> [[String]] {
        guard FileManager.default.fileExists(atPath: openLog.path) else { return [] }
        return try Data(contentsOf: openLog).split(separator: UInt8(ascii: "\n")).map {
            try JSONDecoder().decode([String].self, from: Data($0))
        }
    }

    @discardableResult
    func write(_ name: String, _ text: String) throws -> URL {
        try write(name, Data(text.utf8))
    }

    @discardableResult
    func write(_ name: String, _ data: Data) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    /// Replaces `url` the way many editors save: write a new file beside it, rename it over.
    func replaceByRename(_ url: URL, with text: String) throws {
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).new")
        try Data(text.utf8).write(to: temporary)
        guard rename(temporary.path, url.path) == 0 else { throw PseudoTerminalError.systemCall("rename", errno) }
    }

    /// Runs the viewer under an 80 × 24 pty (or the given size) with this workspace's environment.
    func open(
        _ arguments: [String], columns: Int = 80, rows: Int = 24, environment: [String: String] = [:],
        standardInput: URL? = nil
    ) throws -> PseudoTerminal {
        try PseudoTerminal(
            arguments: arguments, columns: columns, rows: rows,
            environment: self.environment.merging(environment) { _, new in new }, standardInput: standardInput)
    }
}

// MARK: - Reading the screen

/// The frames written after `offset` bytes of `output`, each as its rows with the escape sequences
/// kept. A frame is everything between the synchronised-output brackets `Terminal.frame` writes;
/// rows are separated by CR LF and each ends with erase-to-end-of-line. A repainted frame's
/// clear-screen is dropped.
private func rawFrames(in output: String, after offset: Int) -> [[String]] {
    let utf8 = output.utf8
    let start = utf8.index(utf8.startIndex, offsetBy: min(offset, utf8.count))
    var frames: [[String]] = []
    var rest = Substring(output[start...].replacingOccurrences(of: repaintedFrameStart, with: "\u{1B}[?2026h\u{1B}[H"))
    while let open = rest.range(of: "\u{1B}[?2026h\u{1B}[H"), let close = rest.range(of: "\u{1B}[?2026l", range: open.upperBound..<rest.endIndex) {
        let body = rest[open.upperBound..<close.lowerBound]
        frames.append(body.components(separatedBy: "\r\n").map { $0.replacingOccurrences(of: "\u{1B}[K", with: "") })
        rest = rest[close.upperBound...]
    }
    return frames
}

/// How a frame drawn after Ctrl-L starts: the clear-screen inside the synchronised output.
private let repaintedFrameStart = "\u{1B}[?2026h\u{1B}[2J\u{1B}[H"

private let styleSequence = try! NSRegularExpression(pattern: "\u{1B}\\[[0-9;]*m")
private let hyperlinkSequence = try! NSRegularExpression(pattern: "\u{1B}\\]8;;[^\u{1B}]*\u{1B}\\\\")

/// A row as the reader sees it: styles and hyperlinks removed.
private func plain(_ row: String) -> String {
    var text = row
    for expression in [styleSequence, hyperlinkSequence] {
        text = expression.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }
    return text
}

/// True when every string occurs in `output` after its first `offset` UTF-8 bytes, in the given
/// order, each after the previous one.
private func occursInOrder(_ parts: [String], in output: String, afterOffset offset: Int) -> Bool {
    let utf8 = output.utf8
    var position = utf8.index(utf8.startIndex, offsetBy: min(offset, utf8.count))
    for part in parts {
        guard let range = output.range(of: part, range: position..<output.endIndex) else { return false }
        position = range.upperBound
    }
    return true
}

/// Whether process `id` has gone (and been reaped by whoever its parent is now) within the timeout.
/// Only asks (`kill` with signal 0); never signals it.
private func processEnds(_ id: pid_t) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if kill(id, 0) == -1 && errno == ESRCH { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return false
}

/// The rows of the last complete frame written after `offset`, as plain text; nil before one.
private func screen(in output: String, after offset: Int = 0) -> [String]? {
    rawFrames(in: output, after: offset).last.map { $0.map(plain) }
}

/// Every SGR parameter written in `output`.
private func styleParameters(in output: String) -> [Int] {
    styleSequence.matches(in: output, range: NSRange(output.startIndex..., in: output)).flatMap { match -> [Int] in
        let sequence = (output as NSString).substring(with: match.range)
        return sequence.dropFirst(2).dropLast().split(separator: ";").compactMap { Int($0) }
    }
}

extension PseudoTerminal {
    /// Waits until the last complete frame written after `offset` satisfies `predicate`; returns its rows.
    @discardableResult
    fileprivate func waitForScreen(
        after offset: Int = 0, _ description: String, where predicate: @escaping @Sendable ([String]) -> Bool
    ) async throws -> [String] {
        try await waitForFrame(after: offset, description, where: predicate).rows
    }

    /// As `waitForScreen`, and also where that frame ends in the output. Every frame drawn after it
    /// starts at or past `end`, however late this call returns; `pty.offset` read afterwards can
    /// already be past a frame that a timer or a file change drew meanwhile.
    @discardableResult
    fileprivate func waitForFrame(
        after offset: Int = 0, _ description: String, timeout: Duration = timeout,
        where predicate: @escaping @Sendable ([String]) -> Bool
    ) async throws -> (rows: [String], end: Int) {
        let output = try await waitForOutput(describedAs: "a screen with \(description)", timeout: timeout) { output in
            screen(in: output, after: offset).map(predicate) ?? false
        }
        let rows = try #require(screen(in: output, after: offset))
        let close = try #require(output.range(of: "\u{1B}[?2026l", options: .backwards))
        return (rows, output.utf8.distance(from: output.startIndex, to: close.upperBound))
    }

    fileprivate var offset: Int { outputSoFar.utf8.count }

    /// Sends `q` and expects a clean exit with the terminal restored.
    fileprivate func quit(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try send("q")
        let ended = try await waitForTermination(timeout: timeout)
        #expect(ended == .exited(0), sourceLocation: sourceLocation)
        #expect(isInCanonicalEchoMode, "the terminal should be restored", sourceLocation: sourceLocation)
        #expect(settingsDifferencesFromInitial.isEmpty, sourceLocation: sourceLocation)
    }
}

private extension Array where Element == String {
    var statusBar: String { last ?? "" }
    func row(containing text: String) -> String? { first { $0.contains(text) } }
    func rowIndex(containing text: String) -> Int? { firstIndex { $0.contains(text) } }
}

/// How many bytes differ between two files of the same length; nil when the lengths differ.
private func differingByteCount(_ a: Data, _ b: Data) -> Int? {
    guard a.count == b.count else { return nil }
    return zip(a, b).count { $0 != $1 }
}

// MARK: - Fixtures

private let shopping = """
    # Shopping

    Things to buy this week.

    - [ ] Apples
    - [ ] Bread
    - [ ] Cheese

    ## Notes

    Pay with card.

    """

/// Twelve sections, each with two lines of text and one task: long enough to scroll at 80 × 24.
private let sections = (1...12).map { number in
    "## Section \(number)\n\nFirst line of section \(number).\n\nSecond line of section \(number).\n\n- [ ] Task \(number)\n"
}.joined(separator: "\n")

/// The index of the rendered line carrying `stop` when `markdown` is laid out for `columns`.
private func lineIndex(of stop: Stop, in markdown: String, columns: Int = 80) throws -> Int {
    try #require(layOut(markdown, width: columns - LayoutOptions.gutterWidth).lineIndex(of: stop))
}

// MARK: - Tests

@Suite("Viewer", .childProcesses)
struct ViewerTests {
    /// The action the keys box shows for `keys`, taken from `KeyHelp.entries` (the list the box is drawn from), so
    /// rewording an entry cannot leave these tests waiting for text that is no longer drawn. A key with no entry gives
    /// text no screen shows, so the wait fails by name rather than passing.
    static func keysBoxAction(_ keys: String) -> String {
        KeyHelp.entries.first { $0.keys == keys }?.action ?? "<no KeyHelp entry for \(keys)>"
    }

    /// The `?` entry's action: a screen showing it has the keys box open.
    static let keysBoxMarker = keysBoxAction("?")

    // MARK: Pure pieces

    @Test(
        "The layout width is the pane, or --width when narrower, less the gutter",
        arguments: [(80, nil, 78), (80, 40, 38), (40, 80, 38), (1, nil, 1), (0, nil, 1), (80, 1, 1)] as [(Int, Int?, Int)])
    func contentWidth(columns: Int, width: Int?, expected: Int) {
        #expect(Controller.contentWidth(columns: columns, width: width) == expected)
    }

    @Test(
        "The copy notice counts the lines copied",
        arguments: [("alpha\nbeta\ngamma\n", "Copied 3 lines"), ("solo\n", "Copied 1 line"), ("solo", "Copied 1 line"),
                    ("a\n\nb", "Copied 3 lines"), ("", "Copied 0 lines")])
    func copyNotice(text: String, expected: String) {
        #expect(Controller.copiedNotice(for: text) == expected)
    }

    @Test("A copy through the terminal says so")
    func copyNoticeThroughTerminal() {
        #expect(Controller.copiedNotice(for: "a\nb\nc\n", route: .terminal) == "Copied 3 lines through the terminal")
        #expect(Controller.copiedNotice(for: "solo", route: .terminal) == "Copied 1 line through the terminal")
        #expect(Controller.copiedNotice(for: "solo", route: .pasteboard) == "Copied 1 line")
    }

    // MARK: Opening

    @Test("Opening a file shows its first heading and a status bar with the file name and progress")
    func opens() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", shopping)
        let pty = try workspace.open([file.path])
        let rows = try await pty.waitForScreen("the first heading and the status bar") {
            $0.row(containing: "Shopping") != nil && $0.statusBar.contains("plan.md") && $0.statusBar.contains("0/3 done")
        }
        #expect(rows.count == 24)
        #expect(rows[0].contains("Shopping"))
        #expect(pty.outputSoFar.hasPrefix(alternateScreenOn))
        try await pty.quit()
    }

    @Test("Ctrl-L redraws from a cleared screen, and ? shows the keys until q closes them")
    func repaintAndHelpKeys() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", shopping)
        let pty = try workspace.open([file.path])
        try await pty.waitForScreen("the status bar") { $0.statusBar.contains("plan.md") }

        var offset = pty.offset
        try pty.send("\u{0C}")
        _ = try await pty.waitForOutput(containing: repaintedFrameStart, afterOffset: offset, timeout: timeout)
        try await pty.waitForScreen(after: offset, "the document again") {
            $0.row(containing: "Shopping") != nil && $0.statusBar.contains("plan.md")
        }

        offset = pty.offset
        try pty.send("?")
        try await pty.waitForScreen(after: offset, "the keys box") {
            // At 24 rows the box shows its first 20 entries; Ctrl-L's is further down.
            $0.row(containing: Self.keysBoxMarker) != nil && $0.row(containing: Self.keysBoxAction("o")) != nil
        }
        offset = pty.offset
        try pty.send("q")
        try await pty.waitForScreen(after: offset, "the box closed and the viewer still running") {
            $0.row(containing: Self.keysBoxMarker) == nil && $0.row(containing: "Shopping") != nil
        }
        try await pty.quit()
    }

    @Test("A missing file is reported on standard error before the terminal is touched, with status 66")
    func missingFile() async throws {
        let workspace = try Workspace()
        let path = workspace.directory.appendingPathComponent("missing.md").path
        let pty = try workspace.open([path])
        #expect(try await pty.waitForTermination(timeout: timeout) == .exited(66))
        let output = pty.outputSoFar
        #expect(output.contains("mdpreview: no such file: \(path)"))
        #expect(!output.contains(alternateScreenOn))
        #expect(pty.isInCanonicalEchoMode)
    }

    @Test("Where the terminal can put the title back, the file name is the window title until quitting")
    func windowTitle() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", shopping)
        let pty = try workspace.open([file.path], environment: ["TERM_PROGRAM": "iTerm.app"])
        try await pty.waitForScreen("the status bar") { $0.statusBar.contains("plan.md") }
        let opened = pty.outputSoFar
        let push = "\u{1B}[22;0t\u{1B}]2;plan.md\u{1B}\\"
        let pushAt = try #require(opened.range(of: push), "the title should be pushed and set")
        #expect(opened.range(of: alternateScreenOn)!.upperBound <= pushAt.lowerBound)
        try await pty.quit()
        let output = pty.outputSoFar
        #expect(output.components(separatedBy: "\u{1B}[23;0t").count == 2, "the title should be popped once")
        #expect(output.range(of: "\u{1B}[23;0t")!.lowerBound > output.range(of: "\u{1B}[?2026l", options: .backwards)!.lowerBound)
    }

    @Test("Standard input, or a terminal that cannot put the title back, sets no title")
    func windowTitleNotSet() async throws {
        let workspace = try Workspace()
        let input = try workspace.write("input.md", shopping)
        for (arguments, environment, standardInput) in [
            (["-"], ["TERM_PROGRAM": "iTerm.app"], input as URL?),
            ([input.path], ["TERM_PROGRAM": "Apple_Terminal"], nil),
        ] {
            let pty = try workspace.open(arguments, environment: environment, standardInput: standardInput)
            try await pty.waitForScreen("the document") { $0.row(containing: "Shopping") != nil }
            try await pty.quit()
            #expect(!pty.outputSoFar.contains("\u{1B}]2;"), "\(arguments)")
            #expect(!pty.outputSoFar.contains("\u{1B}[22;"), "\(arguments)")
        }
    }

    @Test("An outside SIGTSTP leaves the alternate screen before stopping, and SIGCONT takes it again")
    func outsideStop() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", shopping)
        // Under a job-control shell, so the stop is not discarded as it would be in the orphaned
        // process group of a direct child (see TerminalTests' `suspendWhenOrphaned`).
        let pty = try PseudoTerminal(
            arguments: [file.path], columns: 80, rows: 24,
            environment: workspace.environment.merging(["TERM_PROGRAM": "iTerm.app"]) { _, new in new },
            underJobControlShell: true)
        try await pty.waitForScreen("the document") { $0.statusBar.contains("plan.md") }
        let job = pty.foregroundProcessGroup
        #expect(job != pty.processID, "mdpreview should run as its own foreground job")

        var offset = pty.offset
        #expect(pty.sendSignal(SIGTSTP, toProcess: job))
        _ = try await pty.waitForOutput(containing: "\u{1B}[?1049l", afterOffset: offset, timeout: timeout)
        try await pty.waitForStop(of: job, timeout: timeout)

        // `fg` sends SIGCONT and gives the job the terminal back (a bare SIGCONT would leave the
        // job in the background, where taking the terminal stops it again with SIGTTOU).
        offset = pty.offset
        try pty.send("fg\r")
        _ = try await pty.waitForOutput(containing: alternateScreenOn, afterOffset: offset, timeout: timeout)
        try await pty.waitForScreen(after: offset, "the document again") { $0.statusBar.contains("plan.md") }

        // Still running, and not stopped again by its own stop's signal: a key still works.
        offset = pty.offset
        try pty.send("?")
        try await pty.waitForScreen(after: offset, "the keys box") { $0.row(containing: Self.keysBoxMarker) != nil }

        let quitAt = pty.offset
        try pty.send("qq")
        _ = try await pty.waitForOutput(containing: PseudoTerminal.shellPrompt, afterOffset: quitAt, timeout: timeout)
        try await pty.waitForProcessToEnd(job, timeout: timeout)
        #expect(pty.isInCanonicalEchoMode)
        try pty.send("exit\r")  // The shell exits with the job's status.
        #expect(try await pty.waitForExit(timeout: timeout) == 0)
        // The title was saved and put back once for each time the terminal was held: taking it
        // again after the stop must not save the viewer's own title over the one from before.
        let output = pty.outputSoFar
        #expect(output.components(separatedBy: TerminalTitle.push).count == 3, "two pushes")
        #expect(output.components(separatedBy: TerminalTitle.pop).count == 3, "two pops")
    }

    // MARK: Ticking

    @Test("Tab, Tab, Space ticks the first task by one byte; Space again unticks it")
    func tickAndUntick() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", shopping)
        let original = try Data(contentsOf: file)
        let pty = try workspace.open([file.path])
        try await pty.waitForScreen("the document") { $0.statusBar.contains("0/3 done") }

        var offset = pty.offset
        try pty.send("\t\t ")
        try await pty.waitForScreen(after: offset, "the first task ticked and focused") {
            $0.statusBar.contains("1/3 done") && $0.row(containing: "[x] Apples")?.hasPrefix("> ") == true
        }
        let ticked = try Data(contentsOf: file)
        #expect(differingByteCount(ticked, original) == 1)
        #expect(ticked == Data(shopping.replacingOccurrences(of: "- [ ] Apples", with: "- [x] Apples").utf8))

        offset = pty.offset
        try pty.send(" ")
        try await pty.waitForScreen(after: offset, "the first task unticked and still focused") {
            $0.statusBar.contains("0/3 done") && $0.row(containing: "[ ] Apples")?.hasPrefix("> ") == true
        }
        #expect(try Data(contentsOf: file) == original)
        try await pty.quit()
    }

    @Test("Space on a focused task paged out of view brings it back without ticking; Space again ticks it")
    func spaceOnATaskOutOfView() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", sections)
        let original = try Data(contentsOf: file)
        let pty = try workspace.open([file.path])
        try await pty.waitForScreen("the document") { $0.statusBar.contains("0/12 done") }
        var offset = pty.offset
        try pty.send("\t\t")  // Section 1, Task 1.
        try await pty.waitForScreen(after: offset, "Task 1 focused") {
            $0.row(containing: "[ ] Task 1")?.hasPrefix("> ") == true
        }

        offset = pty.offset
        try pty.send("\u{1B}[6~")  // Page Down.
        try await pty.waitForScreen(after: offset, "Task 1 out of view") {
            $0.row(containing: "Task 1") == nil && $0.statusBar.contains("0/12 done")
        }

        offset = pty.offset
        try pty.send(" ")
        let back = try await pty.waitForScreen(after: offset, "Task 1 in view again") {
            $0.row(containing: "[ ] Task 1")?.hasPrefix("> ") == true
        }
        #expect(back.statusBar.contains("0/12 done"))
        #expect(try Data(contentsOf: file) == original)

        offset = pty.offset
        try pty.send(" ")
        try await pty.waitForScreen(after: offset, "Task 1 ticked") { $0.statusBar.contains("1/12 done") }
        let ticked = try Data(contentsOf: file)
        #expect(differingByteCount(ticked, original) == 1)
        #expect(ticked == Data(sections.replacingOccurrences(of: "- [ ] Task 1\n", with: "- [x] Task 1\n").utf8))
        try await pty.quit()
    }

    @Test("Pasting spaces and q with a task focused neither ticks nor quits")
    func pasteIsIgnored() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", shopping)
        let pty = try workspace.open([file.path])
        try await pty.waitForScreen("the document") { $0.statusBar.contains("0/3 done") }
        #expect(pty.outputSoFar.contains("\u{1B}[?2004h"), "bracketed paste should be turned on")
        var offset = pty.offset
        try pty.send("\t\t")
        try await pty.waitForScreen(after: offset, "the first task focused") {
            $0.row(containing: "[ ] Apples")?.hasPrefix("> ") == true
        }

        // `]` after the paste: once its effect shows, the paste before it has been handled.
        offset = pty.offset
        try pty.send("\u{1B}[200~  q\u{1B}[201~]")
        let rows = try await pty.waitForScreen(after: offset, "the next heading focused") {
            $0.row(containing: "Notes")?.hasPrefix("> ") == true
        }
        #expect(rows.statusBar.contains("0/3 done"))
        #expect(try Data(contentsOf: file) == Data(shopping.utf8))
        try await pty.quit()
    }

    @Test("A file replaced between display and Space is not written, and the reader is told")
    func replacedBeforeSpace() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", shopping)
        let pty = try workspace.open([file.path])
        var offset = pty.offset
        try pty.send("\t\t")
        try await pty.waitForScreen(after: offset, "the first task focused") {
            $0.row(containing: "[ ] Apples")?.hasPrefix("> ") == true
        }

        // Stopped, the viewer cannot see the replacement before it reads the Space: the watcher's
        // settle timer only starts once the process runs again, while the key is already waiting.
        pty.signal(SIGSTOP)
        try await pty.waitForStop(of: pty.processID, timeout: timeout)
        let replacement = "A line added at the top.\n\n" + shopping
        try workspace.replaceByRename(file, with: replacement)
        offset = pty.offset
        try pty.send(" ")
        pty.signal(SIGCONT)

        let rows = try await pty.waitForScreen(after: offset, "the file-changed notice") {
            $0.statusBar.contains("File changed — try again")
        }
        #expect(try Data(contentsOf: file) == Data(replacement.utf8))
        #expect(rows.row(containing: "A line added at the top.") != nil, "the new file should be shown")
        try await pty.quit()
    }

    @Test("A file replaced by one that cannot be read before Space keeps the read failure notice")
    func replacedByUnreadableBeforeSpace() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", shopping)
        let pty = try workspace.open([file.path])
        let offset = pty.offset
        try pty.send("\t\t")
        try await pty.waitForScreen(after: offset, "the first task focused") {
            $0.row(containing: "[ ] Apples")?.hasPrefix("> ") == true
        }

        // Over the 16 MiB limit: the tick refuses it as a changed file, and the reload cannot read it.
        pty.signal(SIGSTOP)
        try await pty.waitForStop(of: pty.processID, timeout: timeout)
        let replacement = Data(repeating: 0x61, count: DocumentLoader.maximumByteCount + 1)
        let temporary = try workspace.write(".plan.md.new", replacement)
        #expect(rename(temporary.path, file.path) == 0)
        let spaceOffset = pty.offset
        try pty.send(" ")
        pty.signal(SIGCONT)

        // The first frame with either notice is the one drawn for the Space.
        let notices = ["File changed — try again", "Cannot read file"]
        let output = try await pty.waitForOutput(describedAs: "a notice after Space", timeout: timeout) { output in
            rawFrames(in: output, after: spaceOffset).contains { $0.last.map { row in notices.contains { plain(row).contains($0) } } ?? false }
        }
        let frame = try #require(rawFrames(in: output, after: spaceOffset).first {
            $0.last.map { row in notices.contains { plain(row).contains($0) } } ?? false
        })
        #expect(plain(try #require(frame.last)).contains("Cannot read file"))
        #expect(try Data(contentsOf: file) == replacement)
        try await pty.quit()
    }

    @Test("Space on a read-only file leaves it unchanged and says so")
    func readOnlyFile() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", shopping)
        let pty = try workspace.open([file.path])
        var offset = pty.offset
        try pty.send("\t\t")
        try await pty.waitForScreen(after: offset, "the first task focused") {
            $0.row(containing: "[ ] Apples")?.hasPrefix("> ") == true
        }
        #expect(chmod(file.path, 0o444) == 0)
        offset = pty.offset
        try pty.send(" ")
        try await pty.waitForScreen(after: offset, "the read-only notice") {
            $0.statusBar.contains("Cannot tick: file is read-only")
        }
        #expect(try Data(contentsOf: file) == Data(shopping.utf8))
        try await pty.quit()
    }

    @Test("Space on a file that is not valid UTF-8 refuses without writing")
    func invalidUTF8() async throws {
        let workspace = try Workspace()
        var bytes = Data("# Bytes\n\nBroken ".utf8)
        bytes.append(0xFF)
        bytes.append(contentsOf: Data(" here.\n\n- [ ] Apples\n".utf8))
        let file = try workspace.write("plan.md", bytes)
        let pty = try workspace.open([file.path])
        try await pty.waitForScreen("the document, read-only") {
            $0.row(containing: "Apples") != nil && $0.statusBar.contains("read-only")
        }
        let offset = pty.offset
        try pty.send("\t\t ")
        try await pty.waitForScreen(after: offset, "the UTF-8 notice") {
            $0.statusBar.contains("Cannot tick: file is not valid UTF-8")
        }
        #expect(try Data(contentsOf: file) == bytes)
        try await pty.quit()
    }

    @Test("With mouse support on, a click on a task ticks it; with it off, the same report does nothing")
    func mouseClick() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", shopping)
        let pty = try workspace.open([file.path])
        let rows = try await pty.waitForScreen("the document") { $0.row(containing: "[ ] Apples") != nil }
        let row = try #require(rows.rowIndex(containing: "[ ] Apples"))
        // SGR mouse report of a left-button press: 1-based column and row.
        let click = "\u{1B}[<0;5;\(row + 1)M"

        var offset = pty.offset
        try pty.send("m" + click)
        try await pty.waitForScreen(after: offset, "the clicked task ticked") { $0.statusBar.contains("1/3 done") }
        let ticked = try Data(contentsOf: file)
        #expect(ticked == Data(shopping.replacingOccurrences(of: "- [ ] Apples", with: "- [x] Apples").utf8))

        // `]` after the click: once its effect shows, the click before it has been handled.
        offset = pty.offset
        try pty.send("m" + click + "]")
        let after = try await pty.waitForScreen(after: offset, "the next heading focused") {
            $0.row(containing: "Notes")?.hasPrefix("> ") == true
        }
        #expect(after.statusBar.contains("1/3 done"))
        #expect(try Data(contentsOf: file) == ticked)
        try await pty.quit()
    }

    // MARK: Live reload

    /// No key is sent: the watcher alone brings the new version, within 2 s of the other process's
    /// write. The time runs from the moment the write has completed (on this thread, which is running
    /// then) to the moment this helper's reader received the frame showing the task
    /// (`arrivalTime`), so it does not include however long this test took to resume after its
    /// wait. What it does include, as a reader would see it: the file-events daemon, the viewer's
    /// settle delay (75 ms), its reload and drawing, and the pty. At most two viewers per processor
    /// run at once (`ChildSlots`).
    ///
    /// The old bound read the test's clock after the wait: it failed on CI's parallel run
    /// (2026-12-06, the test taking 12 s) and here under load.
    @Test("A task appended by another process shows within 2 s, with the top line unchanged")
    func appendedTask() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", shopping)
        let pty = try workspace.open([file.path])
        let before = try await pty.waitForScreen("the document") { $0.statusBar.contains("0/3 done") }

        let offset = pty.offset
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\n- [ ] Dates\n".utf8))
        try handle.close()
        let writtenAt = ContinuousClock.now
        let after = try await pty.waitForFrame(after: offset, "the appended task") {
            $0.row(containing: "[ ] Dates") != nil && $0.statusBar.contains("0/4 done")
        }
        let shownAt = try #require(pty.arrivalTime(ofByteAt: after.end - 1))
        #expect(shownAt - writtenAt < .seconds(2), "shown \(shownAt - writtenAt) after the write")
        #expect(after.rows[0] == before[0])
        try await pty.quit()
    }

    /// Live reload keeps position by source line; a focused stop that was in view keeps its row
    /// even when lines are inserted above it (`ViewState.adopt`, rule 1).
    @Test("Lines inserted above a focused task keep it, and the view around it, on the same rows")
    func insertedAboveKeepsFocusRow() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", sections)
        let pty = try workspace.open([file.path])
        try await pty.waitForScreen("the document") { $0.statusBar.contains("0/12 done") }
        var offset = pty.offset
        try pty.send(String(repeating: "\t", count: 10))  // Stop 9: Task 5.
        let before = try await pty.waitForScreen(after: offset, "Task 5 focused") {
            $0.row(containing: "[ ] Task 5")?.hasPrefix("> ") == true
        }

        // Stops before the focus keep their indices and text; the appended task shows the reload.
        offset = pty.offset
        try workspace.replaceByRename(file, with: "Added above.\n\nAnd more.\n\n" + sections + "\n- [ ] Task 13\n")
        let after = try await pty.waitForScreen(after: offset, "the reloaded document") { $0.statusBar.contains("0/13 done") }
        #expect(after.rowIndex(containing: "> [ ] Task 5") == before.rowIndex(containing: "> [ ] Task 5"))
        #expect(Array(after.dropLast()) == Array(before.dropLast()))
        try await pty.quit()
    }

    @Test("A task inserted above the focused one by another process: Space ticks the task that was focused")
    func insertedAboveThenSpaceTicksTheFocusedTask() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", shopping)
        let pty = try workspace.open([file.path])
        try await pty.waitForScreen("the document") { $0.statusBar.contains("0/3 done") }
        var offset = pty.offset
        try pty.send("\t\t\t\t")  // Shopping, Apples, Bread, Cheese.
        try await pty.waitForScreen(after: offset, "Cheese focused") {
            $0.row(containing: "[ ] Cheese")?.hasPrefix("> ") == true
        }

        offset = pty.offset
        let inserted = shopping.replacingOccurrences(of: "- [ ] Bread", with: "- [ ] Inserted\n- [ ] Bread")
        try workspace.replaceByRename(file, with: inserted)
        let reloaded = try await pty.waitForScreen(after: offset, "the inserted task") {
            $0.statusBar.contains("0/4 done") && $0.row(containing: "Inserted") != nil
        }
        #expect(reloaded.row(containing: "[ ] Cheese")?.hasPrefix("> ") == true, "Cheese should still be focused")

        offset = pty.offset
        try pty.send(" ")
        try await pty.waitForScreen(after: offset, "one task ticked") { $0.statusBar.contains("1/4 done") }
        let ticked = try Data(contentsOf: file)
        #expect(differingByteCount(ticked, Data(inserted.utf8)) == 1)
        #expect(ticked == Data(inserted.replacingOccurrences(of: "- [ ] Cheese", with: "- [x] Cheese").utf8))
        try await pty.quit()
    }

    @Test("A file replaced by rename with different content is shown")
    func replacedByRename() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", shopping)
        let pty = try workspace.open([file.path])
        try await pty.waitForScreen("the document") { $0.statusBar.contains("0/3 done") }
        let offset = pty.offset
        try workspace.replaceByRename(file, with: "# Replaced\n\n- [x] Only\n")
        try await pty.waitForScreen(after: offset, "the new content") {
            $0.row(containing: "Replaced") != nil && $0.statusBar.contains("1/1 done")
        }
        try await pty.quit()
    }

    @Test("A deleted file keeps the document on screen; re-creating it shows the new content")
    func deletedThenRecreated() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", shopping)
        let pty = try workspace.open([file.path])
        try await pty.waitForScreen("the document") { $0.statusBar.contains("0/3 done") }

        var offset = pty.offset
        try FileManager.default.removeItem(at: file)
        try await pty.waitForScreen(after: offset, "the removed notice with the document kept") {
            $0.statusBar.contains("File removed") && $0.row(containing: "Apples") != nil
        }
        offset = pty.offset
        try workspace.write("plan.md", "# Back again\n")
        try await pty.waitForScreen(after: offset, "the new content") {
            $0.row(containing: "Back again") != nil && $0.row(containing: "Apples") == nil
        }
        try await pty.quit()
    }

    // MARK: Size and position

    @Test("A resize while scrolled keeps the heading at the top")
    func resizeKeepsTop() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", sections)
        let pty = try workspace.open([file.path])
        try await pty.waitForScreen("the document") { $0.statusBar.contains("0/12 done") }
        let target = try lineIndex(of: .heading(4), in: sections)
        var offset = pty.offset
        try pty.send(String(repeating: "j", count: target))
        try await pty.waitForScreen(after: offset, "Section 5 at the top") { $0.first?.contains("Section 5") == true }

        offset = pty.offset
        pty.resize(columns: 40, rows: 10)
        let rows = try await pty.waitForScreen(after: offset, "a 10-row frame") { $0.count == 10 }
        #expect(rows[0].contains("Section 5"))
        #expect(rows.statusBar.displayWidth <= 40)
        try await pty.quit()
    }

    @Test("Reopening returns to the same top line and focus, and to the saved line when the task has gone")
    func positionRemembered() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", sections)

        // Focus Task 6 (stop 11), then put Section 6 at the top with the task still in view.
        let headingLine = try lineIndex(of: .heading(5), in: sections)
        let taskLine = try lineIndex(of: .task(5), in: sections)
        let topAfterFocus = taskLine - ViewState.focusRow
        let scroll = headingLine - topAfterFocus
        let keys = String(repeating: "\t", count: 12) + String(repeating: scroll >= 0 ? "j" : "k", count: abs(scroll))

        let first = try workspace.open([file.path])
        try await first.waitForScreen("the document") { $0.statusBar.contains("0/12 done") }
        let offset = first.offset
        try first.send(keys)
        try await first.waitForScreen(after: offset, "Section 6 at the top and Task 6 focused") {
            $0.first?.contains("Section 6") == true && $0.row(containing: "[ ] Task 6")?.hasPrefix("> ") == true
        }
        try await first.quit()
        #expect(FileManager.default.fileExists(atPath: workspace.positionsFile.path))

        let second = try workspace.open([file.path])
        try await second.waitForScreen("the same place") {
            $0.first?.contains("Section 6") == true && $0.row(containing: "[ ] Task 6")?.hasPrefix("> ") == true
        }
        try await second.quit()

        try workspace.write("plan.md", sections.replacingOccurrences(of: "- [ ] Task 6\n", with: ""))
        let third = try workspace.open([file.path])
        let rows = try await third.waitForScreen("the saved line") { $0.statusBar.contains("0/11 done") }
        #expect(rows[0].contains("Section 6"))
        #expect(rows.row(containing: "Task 6") == nil)
        try await third.quit()
    }

    @Test("A positions file with extreme numbers reopens without crashing")
    func extremePositions() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", shopping)
        // The key the store uses: the document's real path.
        let key = file.standardizedFileURL.resolvingSymlinksInPath().path
        let keyJSON = String(decoding: try JSONEncoder().encode(key), as: UTF8.self)
        try FileManager.default.createDirectory(at: workspace.stateDirectory, withIntermediateDirectories: true)
        let positions = """
            {"version":1,"entries":{\(keyJSON):{"savedAt":1,"position":{"sourceLine":9223372036854775807,\
            "focusKind":"task","focusIndex":-9223372036854775808,"focusText":"- [ ] Apples"}}}}
            """
        try Data(positions.utf8).write(to: workspace.positionsFile)

        let pty = try workspace.open([file.path])
        // The focus on Apples shows the entry was read: its index clamps to 0 and its text matches.
        try await pty.waitForScreen("the status bar and Apples focused") {
            $0.statusBar.contains("plan.md") && $0.row(containing: "[ ] Apples")?.hasPrefix("> ") == true
        }
        try await pty.quit()
    }

    /// Closing the pane or window sends SIGHUP; that is the ordinary end of a split-pane session.
    @Test(
        "A termination signal restores the terminal, leaves the document alone and saves the position",
        arguments: [(SIGTERM, 143), (SIGHUP, 129)] as [(Int32, Int32)])
    func terminationSignal(signal: Int32, status: Int32) async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", sections)

        // Focus Task 6 (stop 11), then put Section 6 at the top with the task still in view.
        let headingLine = try lineIndex(of: .heading(5), in: sections)
        let taskLine = try lineIndex(of: .task(5), in: sections)
        let scroll = headingLine - (taskLine - ViewState.focusRow)
        let keys = String(repeating: "\t", count: 12) + String(repeating: scroll >= 0 ? "j" : "k", count: abs(scroll))

        let first = try workspace.open([file.path])
        try await first.waitForScreen("the document") { $0.statusBar.contains("0/12 done") }
        let offset = first.offset
        try first.send(keys)
        try await first.waitForScreen(after: offset, "Section 6 at the top and Task 6 focused") {
            $0.first?.contains("Section 6") == true && $0.row(containing: "[ ] Task 6")?.hasPrefix("> ") == true
        }
        first.signal(signal)
        #expect(try await first.waitForTermination(timeout: timeout) == .exited(status))
        #expect(first.isInCanonicalEchoMode)
        #expect(first.settingsDifferencesFromInitial.isEmpty)
        #expect(try Data(contentsOf: file) == Data(sections.utf8))
        #expect(FileManager.default.fileExists(atPath: workspace.positionsFile.path))

        let second = try workspace.open([file.path])
        try await second.waitForScreen("the same place") {
            $0.first?.contains("Section 6") == true && $0.row(containing: "[ ] Task 6")?.hasPrefix("> ") == true
        }
        try await second.quit()
    }

    // MARK: Standard input

    @Test("A document on standard input is shown read-only and takes keys from the terminal")
    func standardInput() async throws {
        let workspace = try Workspace()
        let input = try workspace.write("input.md", shopping)
        let pty = try workspace.open(["-"], standardInput: input)
        try await pty.waitForScreen("the document, read-only") {
            $0.row(containing: "Shopping") != nil && $0.statusBar.contains("standard input")
                && $0.statusBar.contains("read-only")
        }
        var offset = pty.offset
        try pty.send("\t\t")
        try await pty.waitForScreen(after: offset, "the first task focused") {
            $0.row(containing: "[ ] Apples")?.hasPrefix("> ") == true
        }
        offset = pty.offset
        try pty.send(" ")
        try await pty.waitForScreen(after: offset, "the standard-input notice") {
            $0.statusBar.contains("Cannot tick: reading from standard input")
        }
        try await pty.quit()
        #expect(try Data(contentsOf: input) == Data(shopping.utf8))
        #expect(!FileManager.default.fileExists(atPath: workspace.positionsFile.path), "no position is saved for standard input")
    }

    @Test("A document piped in with no file named is shown read-only")
    func pipedWithoutDash() async throws {
        let workspace = try Workspace()
        let input = try workspace.write("input.md", shopping)
        let pty = try workspace.open([], standardInput: input)
        try await pty.waitForScreen("the document, read-only") {
            $0.row(containing: "Shopping") != nil && $0.statusBar.contains("standard input")
                && $0.statusBar.contains("read-only")
        }
        try await pty.quit()
    }

    @Test("An explicit - with empty standard input shows an empty document")
    func explicitEmptyStandardInput() async throws {
        let workspace = try Workspace()
        let pty = try workspace.open(["-"], standardInput: URL(fileURLWithPath: "/dev/null"))
        try await pty.waitForScreen("the empty document") { $0.statusBar.contains("standard input") }
        try await pty.quit()
    }

    // MARK: Notices, copying, colour

    /// The notice's timer starts after the key is sent, so the time from sending it is an upper
    /// bound on how long the notice stayed: load can only lengthen it, never make a short notice
    /// pass.
    ///
    /// What failed on CI (parallel run, 2026-12-08, 19 s): the wait for the notice to go looked
    /// only at output after `pty.offset`, read once the wait for the notice had returned. Under
    /// load the test resumed more than 4 s after the notice was drawn, the clearing frame had
    /// already arrived (the failure's output shows it), and the wait timed out on output that
    /// would never come. It now looks after the end of the notice's own frame. That wait also
    /// holds the notice's 4 seconds, so it is given those plus the standard timeout.
    @Test("A notice clears by itself after 4 seconds")
    func noticeTimesOut() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", "No headings here.\n")
        let pty = try workspace.open([file.path])
        try await pty.waitForScreen("the document") { $0.row(containing: "No headings here.") != nil }
        let offset = pty.offset
        let sentAt = ContinuousClock.now
        try pty.send("o")
        let shown = try await pty.waitForFrame(after: offset, "the notice") { $0.statusBar.contains("No headings") }
        try await pty.waitForFrame(after: shown.end, "the notice gone", timeout: Controller.noticeDuration + timeout) {
            !$0.statusBar.contains("No headings") && $0.statusBar.contains("plan.md")
        }
        // The 4 seconds the README promises, written out so a shorter `noticeDuration` fails here.
        #expect(ContinuousClock.now - sentAt >= .seconds(4))
        try await pty.quit()
    }

    @Test(
        "c copies the one code block in view exactly and counts its lines",
        arguments: [("alpha\nbeta\ngamma\n", "Copied 3 lines"), ("solo\n", "Copied 1 line")])
    func copy(code: String, notice: String) async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", "# Code\n\n```\n\(code)```\n\nAfter.\n")
        let pty = try workspace.open([file.path])
        try await pty.waitForScreen("the document") { $0.row(containing: "After.") != nil }
        let offset = pty.offset
        try pty.send("c")
        try await pty.waitForScreen(after: offset, "the copy notice") { $0.statusBar.contains(notice) }
        #expect(try String(contentsOf: workspace.clipboardFile, encoding: .utf8) == code)
        try await pty.quit()
    }

    @Test("Over SSH, c sends the block through the terminal and leaves the pasteboard file alone")
    func copyOverSSH() async throws {
        let workspace = try Workspace()
        let code = "alpha\n\u{1B}]52;c;x\u{07}beta\ngamma\n"
        let file = try workspace.write("plan.md", "# Code\n\n```\n\(code)```\n\nAfter.\n")
        let pty = try workspace.open([file.path], environment: ["SSH_TTY": "/dev/ttys999"])
        try await pty.waitForScreen("the document") { $0.row(containing: "After.") != nil }
        let offset = pty.offset
        try pty.send("c")
        try await pty.waitForScreen(after: offset, "the copy notice") {
            $0.statusBar.contains("Copied 3 lines through the terminal")
        }
        let expected = "\u{1B}]52;c;" + Data(code.utf8).base64EncodedString() + "\u{1B}\\"
        #expect(pty.outputSoFar.contains(expected))
        #expect(!FileManager.default.fileExists(atPath: workspace.clipboardFile.path))
        try await pty.quit()
    }

    @Test("Over SSH, a block too long for the terminal is refused with a notice, not cut short")
    func copyOverSSHTooLong() async throws {
        let workspace = try Workspace()
        // 2,000 lines of 39 bytes and a line break: 80,000 bytes, so 106,668 bytes of base64.
        let code = String(repeating: String(repeating: "x", count: 39) + "\n", count: 2_000)
        let file = try workspace.write("plan.md", "# Code\n\n```\n\(code)```\n")
        let pty = try workspace.open([file.path], environment: ["SSH_CONNECTION": "10.0.0.2 50000 10.0.0.1 22"])
        try await pty.waitForScreen("the code block") { $0.row(containing: "xxxxxxxxxx") != nil }
        let offset = pty.offset
        try pty.send("c")
        try await pty.waitForScreen(after: offset, "the refusal") {
            $0.statusBar.contains("Too long to copy through the terminal")
        }
        #expect(!pty.outputSoFar.contains("\u{1B}]52;"))
        #expect(!FileManager.default.fileExists(atPath: workspace.clipboardFile.path))
        try await pty.quit()
    }

    @Test("A copy that fails says so instead of claiming it copied")
    func failedCopy() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", "# Code\n\n```\nalpha\n```\n\nAfter.\n")
        let unwritable = workspace.directory.appendingPathComponent("missing/clipboard.txt").path
        let pty = try workspace.open([file.path], environment: ["MDPREVIEW_CLIPBOARD_FILE": unwritable])
        try await pty.waitForScreen("the document") { $0.row(containing: "After.") != nil }
        let offset = pty.offset
        try pty.send("c")
        let rows = try await pty.waitForScreen(after: offset, "the failure notice") { $0.statusBar.contains("Could not copy") }
        #expect(!rows.statusBar.contains("Copied"))
        try await pty.quit()
    }

    // MARK: Handing off

    @Test("e runs the editor at the line and comes back")
    func editorRunsAtTheLineAndComesBack() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", shopping)
        let editor = try workspace.makeStandInEditor()
        let pty = try workspace.open([file.path], environment: ["VISUAL": editor.path])
        try await pty.waitForScreen("the status bar") { $0.statusBar.contains("plan.md") }

        // Tab, Tab focuses the first task, on line 5.
        let offset = pty.offset
        try pty.send("\t\te")
        _ = try await pty.waitForOutput(describedAs: "the alternate screen left, the editor, then the screen taken again",
                                        timeout: timeout) { output in
            occursInOrder(["\u{1B}[?1049l", "editor-ready", alternateScreenOn], in: output, afterOffset: offset)
        }
        try await pty.waitForScreen(after: offset, "the document again") {
            $0.row(containing: "Shopping") != nil && $0.statusBar.contains("plan.md")
        }
        #expect(try workspace.recordedEditorArguments() == ["+5", file.path])
        // Raw mode is back: a key still works at once.
        let helpOffset = pty.offset
        try pty.send("?")
        try await pty.waitForScreen(after: helpOffset, "the keys box") { $0.row(containing: Self.keysBoxMarker) != nil }
        try pty.send("q")
        try await pty.quit()
    }

    @Test("The editor gets a file name with a leading dash, spaces, quotes and a newline as one argument")
    func editorGetsAnAwkwardFileNameWhole() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("-c it's \"q\"\n$(x).md", shopping)
        let editor = try workspace.makeStandInEditor()
        let pty = try workspace.open([file.path], environment: ["VISUAL": editor.path])
        try await pty.waitForScreen("the document") { $0.row(containing: "Shopping") != nil }
        let offset = pty.offset
        try pty.send("e")
        _ = try await pty.waitForOutput(describedAs: "the editor run and the screen taken again", timeout: timeout) { output in
            occursInOrder(["editor-ready", alternateScreenOn], in: output, afterOffset: offset)
        }
        try await pty.waitForScreen(after: offset, "the document again") { $0.row(containing: "Shopping") != nil }
        #expect(try workspace.recordedEditorArguments() == ["+1", file.path])
        try await pty.quit()
    }

    @Test("Ctrl-Z in the editor stops the viewer with it; after fg and the editor's exit the viewer is drawn and running")
    func editorStoppedWithCtrlZ() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", shopping)
        let editor = try workspace.makeStandInEditor()
        let environment = workspace.environment.merging(["VISUAL": editor.path, "STANDIN_EDITOR_WAITS": "1"]) { _, new in new }
        let pty = try PseudoTerminal(arguments: [file.path], columns: 80, rows: 24, environment: environment,
                                     underJobControlShell: true)
        try await pty.waitForScreen("the document") { $0.statusBar.contains("plan.md") }
        let job = pty.foregroundProcessGroup

        var offset = pty.offset
        try pty.send("e")
        _ = try await pty.waitForOutput(containing: "editor-ready", afterOffset: offset, timeout: timeout)
        let editorID = try #require(pid_t(
            String(contentsOf: workspace.editorProcessFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        try pty.send("\u{1A}")
        // Ctrl-Z stops the whole foreground group, viewer and editor, but each process stops when it
        // next runs, and bash takes the terminal back only once it has seen the stop. Typed before
        // all three, `fg` was read by an editor not yet stopped: under load here it vanished, the
        // job stayed stopped, and bash read the next line as a command. (The loop below could not
        // tell: until bash takes the terminal back, the job is still the foreground group.) So
        // wait for both stops and for bash to list the job as stopped.
        try await pty.waitForStop(of: job, by: SIGTSTP, timeout: timeout)
        try await pty.waitForStop(of: editorID, by: SIGTSTP, timeout: timeout)
        try await pty.waitUntilShellListsJobStopped(timeout: timeout)

        offset = pty.offset
        try pty.send("fg\r")
        let deadline = ContinuousClock.now + timeout
        while pty.foregroundProcessGroup != job {
            guard ContinuousClock.now < deadline else { throw PseudoTerminalError.timedOut("the job in the foreground again", output: pty.outputSoFar) }
            try await Task.sleep(for: .milliseconds(20))
        }
        try pty.send("done\n")
        _ = try await pty.waitForOutput(containing: alternateScreenOn, afterOffset: offset, timeout: timeout)
        try await pty.waitForScreen(after: offset, "the document again") { $0.statusBar.contains("plan.md") }

        // Still running, and not stopped again by a stop left over from the editor: a key works.
        offset = pty.offset
        try pty.send("?")
        try await pty.waitForScreen(after: offset, "the keys box") { $0.row(containing: Self.keysBoxMarker) != nil }

        let quitAt = pty.offset
        try pty.send("qq")
        _ = try await pty.waitForOutput(containing: PseudoTerminal.shellPrompt, afterOffset: quitAt, timeout: timeout)
        try await pty.waitForProcessToEnd(job, timeout: timeout)
        #expect(pty.isInCanonicalEchoMode)
        try pty.send("exit\r")
        #expect(try await pty.waitForExit(timeout: timeout) == 0)
    }

    @Test("Ctrl-C in a waiting editor ends the editor, not the viewer, which redraws and quits normally")
    func editorInterruptedWithCtrlC() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", shopping)
        let editor = try workspace.makeStandInEditor()
        let pty = try workspace.open([file.path], environment: ["VISUAL": editor.path, "STANDIN_EDITOR_WAITS": "1"])
        try await pty.waitForScreen("the document") { $0.statusBar.contains("plan.md") }
        let offset = pty.offset
        try pty.send("e")
        _ = try await pty.waitForOutput(containing: "editor-ready", afterOffset: offset, timeout: timeout)
        try pty.send("\u{03}")
        try await pty.waitForScreen(after: offset, "the document again") {
            $0.row(containing: "Shopping") != nil && $0.statusBar.contains("plan.md")
        }
        let editorID = try #require(pid_t(String(decoding: Data(contentsOf: workspace.editorProcessFile), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(await processEnds(editorID), "the stand-in editor should have ended")
        // Still running: a key works, and q quits with status 0.
        let helpOffset = pty.offset
        try pty.send("?")
        try await pty.waitForScreen(after: helpOffset, "the keys box") { $0.row(containing: Self.keysBoxMarker) != nil }
        try pty.send("q")
        try await pty.quit()
    }

    @Test(
        "A termination signal while the editor runs ends the editor too, and the viewer with the usual status",
        arguments: [(SIGTERM, 143), (SIGHUP, 129)] as [(Int32, Int32)])
    func editorEndsWithTheViewer(signal: Int32, status: Int32) async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", shopping)
        let editor = try workspace.makeStandInEditor()
        let pty = try workspace.open([file.path], environment: ["VISUAL": editor.path, "STANDIN_EDITOR_WAITS": "1"])
        try await pty.waitForScreen("the document") { $0.statusBar.contains("plan.md") }
        let offset = pty.offset
        try pty.send("e")
        _ = try await pty.waitForOutput(containing: "editor-ready", afterOffset: offset, timeout: timeout)
        let editorID = try #require(pid_t(String(decoding: Data(contentsOf: workspace.editorProcessFile), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        pty.signal(signal)
        #expect(try await pty.waitForTermination(timeout: timeout) == .exited(status))
        #expect(await processEnds(editorID), "the stand-in editor should not be left reading the terminal")
        #expect(pty.isInCanonicalEchoMode)
        #expect(pty.settingsDifferencesFromInitial.isEmpty)
        // The terminal was not taken again after the editor: the last alternate-screen switch is off.
        let output = pty.outputSoFar
        let lastOn = output.range(of: alternateScreenOn, options: .backwards)
        let lastOff = output.range(of: "\u{1B}[?1049l", options: .backwards)
        #expect(lastOff != nil && (lastOn == nil || lastOn!.lowerBound < lastOff!.lowerBound))
    }

    @Test("A SIGTERM for the viewer while the editor runs goes on to the editor only, never to the viewer's parent")
    func editorSignalNotPassedToTheParent() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", shopping)
        let editor = try workspace.makeStandInEditor()
        // A stand-in parent, as `make` or a script runs the viewer: no job control, so the viewer
        // shares its process group. It records every termination signal it receives, and the
        // viewer's process ID.
        let record = workspace.directory.appendingPathComponent("parent-signals")
        let viewerIDFile = workspace.directory.appendingPathComponent("viewer-pid")
        let parent = workspace.directory.appendingPathComponent("parent.sh")
        try Data("""
            #!/bin/sh
            record=$1; viewer=$2; shift 2
            for signal in TERM HUP INT QUIT; do trap "echo $signal >> '$record'" $signal; done
            exec 3<&0
            "$@" <&3 3<&- &
            child=$!
            echo "$child" > "$viewer"
            while kill -0 "$child" 2>/dev/null; do wait "$child"; done
            echo done >> "$record"

            """.utf8).write(to: parent)
        guard chmod(parent.path, 0o755) == 0 else { throw PseudoTerminalError.systemCall("chmod", errno) }
        let environment = workspace.environment.merging(["VISUAL": editor.path, "STANDIN_EDITOR_WAITS": "1"]) { _, new in new }
        let pty = try PseudoTerminal(arguments: [file.path], columns: 80, rows: 24, environment: environment,
                                     parent: [parent.path, record.path, viewerIDFile.path])
        try await pty.waitForScreen("the document") { $0.statusBar.contains("plan.md") }
        let offset = pty.offset
        try pty.send("e")
        _ = try await pty.waitForOutput(containing: "editor-ready", afterOffset: offset, timeout: timeout)
        let viewerID = try #require(pid_t(String(decoding: Data(contentsOf: viewerIDFile), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        let editorID = try #require(pid_t(String(decoding: Data(contentsOf: workspace.editorProcessFile), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(getpgid(viewerID) == pty.processID, "the viewer should share its parent's process group")
        #expect(pty.acceptSessionProcess(viewerID))
        #expect(pty.sendSignal(SIGTERM, toProcess: viewerID))

        // The parent ends once the viewer has, and records nothing but that.
        #expect(try await pty.waitForTermination(timeout: timeout) == .exited(0))
        #expect(await processEnds(editorID), "the stand-in editor should have ended")
        #expect(try String(contentsOf: record, encoding: .utf8) == "done\n", "the parent must receive no signal")
        #expect(pty.isInCanonicalEchoMode)
        #expect(pty.settingsDifferencesFromInitial.isEmpty)
    }

    @Test("What the editor saved is shown when the viewer comes back")
    func editorChangeIsShown() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", shopping)
        let editor = try workspace.makeStandInEditor()
        let pty = try workspace.open([file.path], environment: ["VISUAL": editor.path, "STANDIN_EDITOR_APPENDS": "1"])
        try await pty.waitForScreen("the document") { $0.statusBar.contains("plan.md") }
        let offset = pty.offset
        try pty.send("e")
        try await pty.waitForScreen(after: offset, "the line the editor added") {
            $0.row(containing: "Added by the editor.") != nil && $0.row(containing: "Shopping") != nil
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == shopping + "\nAdded by the editor.\n")
        try await pty.quit()
    }

    @Test("e with no editor set, an editor that cannot run, or standard input says why and stays")
    func editorRefusals() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", shopping)
        let missing = workspace.directory.appendingPathComponent("bin/no-such-editor").path
        for (arguments, environment, standardInput, notice) in [
            ([file.path], [:], nil, "Set VISUAL or EDITOR to edit"),
            ([file.path], ["EDITOR": missing], nil, "Editor ended with status 127 — check VISUAL or EDITOR"),
            (["-"], ["EDITOR": missing], file as URL?, "Cannot edit standard input"),
        ] as [([String], [String: String], URL?, String)] {
            let pty = try workspace.open(arguments, environment: environment, standardInput: standardInput)
            try await pty.waitForScreen("the document") { $0.row(containing: "Shopping") != nil }
            let offset = pty.offset
            try pty.send("e")
            try await pty.waitForScreen(after: offset, "the notice \(notice)") {
                $0.statusBar.contains(notice) && $0.row(containing: "Shopping") != nil
            }
            try await pty.quit()
        }
    }

    @Test("A opens the file in the mdPreview app and F reveals it in Finder, through open")
    func handOffToTheAppAndFinder() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", shopping)
        let pty = try workspace.open([file.path])
        try await pty.waitForScreen("the document") { $0.statusBar.contains("plan.md") }
        try pty.send("A")
        try pty.send("F")
        try pty.send("?")
        try await pty.waitForScreen("the keys box") { $0.row(containing: Self.keysBoxMarker) != nil }
        #expect(try workspace.recordedOpens() == [
            ["/usr/bin/open", "-b", "io.github.jaydenk.mdPreview", file.path],
            ["/usr/bin/open", "-R", "--", file.path],
        ])
        #expect(!pty.outputSoFar.contains("\u{1B}[?1049l"), "open never needs the terminal given up")
        try pty.send("q")
        try await pty.quit()
    }

    @Test("A failed open says the app is not installed; standard input cannot be opened or revealed")
    func handOffRefusals() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", shopping)
        // An open log that cannot be written stands for an open that fails.
        let failing = workspace.directory.appendingPathComponent("missing/open-log.jsonl").path
        for (arguments, environment, standardInput, key, notice) in [
            ([file.path], ["MDPREVIEW_OPEN_LOG": failing], nil, "A", "The mdPreview app is not installed"),
            ([file.path], ["MDPREVIEW_OPEN_LOG": failing], nil, "F", "Could not reveal the file in Finder"),
            (["-"], [:], file as URL?, "A", "Cannot open standard input in the app"),
            (["-"], [:], file as URL?, "F", "Cannot reveal standard input in Finder"),
        ] as [([String], [String: String], URL?, String, String)] {
            let pty = try workspace.open(arguments, environment: environment, standardInput: standardInput)
            try await pty.waitForScreen("the document") { $0.row(containing: "Shopping") != nil }
            let offset = pty.offset
            try pty.send(key)
            try await pty.waitForScreen(after: offset, "the notice \(notice)") { $0.statusBar.contains(notice) }
            try await pty.quit()
        }
        #expect(try workspace.recordedOpens() == [])
    }

    // MARK: Following links
    //
    // Every open these tests cause goes to the workspace's open log (`MDPREVIEW_OPEN_LOG`): none
    // starts a browser, Finder, Mail or the app.

    @Test("A relative Markdown link opens in place and Backspace comes back")
    func linkOpensMarkdownInPlaceAndBackspaceComesBack() async throws {
        let workspace = try Workspace()
        let plan = try workspace.write("plan.md", sections + "\nRead [the notes](notes.md) next.\n")
        try workspace.write("notes.md", "# Notes\n\nNotes body.\n")
        let pty = try workspace.open([plan.path])
        try await pty.waitForScreen("the plan") { $0.statusBar.contains("plan.md") }

        var offset = pty.offset
        try pty.send("l")
        let before = try await pty.waitForScreen(after: offset, "the link scrolled into view") {
            $0.row(containing: "Read the notes next.") != nil
        }
        offset = pty.offset
        try pty.send("\r")
        try await pty.waitForScreen(after: offset, "the notes in place") {
            $0.statusBar.contains("notes.md") && $0.row(containing: "Notes body.") != nil
        }
        offset = pty.offset
        try pty.send("\u{7F}")
        let after = try await pty.waitForScreen(after: offset, "the plan again") { $0.statusBar.contains("plan.md") }
        #expect(after[0] == before[0], "the plan should come back at the same top line")
        #expect(try workspace.recordedOpens() == [])
        try await pty.quit()
    }

    @Test("A web link and a mail link are passed to open as they are written, and nothing else is run")
    func linkToTheWebIsPassedToOpen() async throws {
        let workspace = try Workspace()
        let plan = try workspace.write(
            "plan.md", "# Plan\n\nSee [the site](https://example.com/) or [write](mailto:someone@example.com).\n")
        let pty = try workspace.open([plan.path])
        try await pty.waitForScreen("the plan") { $0.statusBar.contains("plan.md") }
        try pty.send("l\rl\r?")
        try await pty.waitForScreen("the keys box") { $0.row(containing: Self.keysBoxMarker) != nil }
        #expect(try workspace.recordedOpens() == [
            ["/usr/bin/open", "https://example.com/"],
            ["/usr/bin/open", "mailto:someone@example.com"],
        ])
        #expect(!pty.outputSoFar.contains("\u{1B}[?1049l"), "open never needs the terminal given up")
        try pty.send("q")
        try await pty.quit()
    }

    @Test("A symbolic link named guide.md to a script is only read as text, never run")
    func linkThroughASymbolicLinkIsReadAsTextAndNeverRun() async throws {
        let workspace = try Workspace()
        let marker = workspace.directory.appendingPathComponent("launched")
        let script = try workspace.write("run.command", "#!/bin/sh\necho launched > '\(marker.path)'\n")
        #expect(chmod(script.path, 0o755) == 0)
        let guide = workspace.directory.appendingPathComponent("guide.md")
        try FileManager.default.createSymbolicLink(at: guide, withDestinationURL: script)
        let plan = try workspace.write("plan.md", "# Plan\n\nRead [the guide](guide.md).\n")
        let pty = try workspace.open([plan.path])
        try await pty.waitForScreen("the plan") { $0.statusBar.contains("plan.md") }
        let offset = pty.offset
        try pty.send("l\r")
        try await pty.waitForScreen(after: offset, "the script shown as text") {
            $0.statusBar.contains("guide.md") && $0.row(containing: "echo launched") != nil
        }
        #expect(try workspace.recordedOpens() == [])
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        try await pty.quit()
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test("A file inside a package, a package and a folder named notes.md are only revealed in Finder")
    func linkToAPackageOrAFolderIsOnlyRevealed() async throws {
        let workspace = try Workspace()
        let package = workspace.directory.appendingPathComponent("Evil.app", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try workspace.write("Evil.app/x", "#!/bin/sh\n")
        let folder = workspace.directory.appendingPathComponent("notes.md", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let plan = try workspace.write("plan.md", "# Plan\n\n[inside](Evil.app/x) [package](Evil.app) [folder](notes.md)\n")
        let pty = try workspace.open([plan.path])
        try await pty.waitForScreen("the plan") { $0.statusBar.contains("plan.md") }
        try pty.send("l\rl\rl\r?")
        try await pty.waitForScreen("the keys box") { $0.row(containing: Self.keysBoxMarker) != nil }
        let base = workspace.directory.path
        #expect(try workspace.recordedOpens() == [
            ["/usr/bin/open", "-R", "--", base + "/Evil.app/x"],
            ["/usr/bin/open", "-R", "--", base + "/Evil.app"],
            ["/usr/bin/open", "-R", "--", base + "/notes.md"],
        ])
        try pty.send("q")
        let rows = try await pty.waitForScreen("the plan still shown") { $0.row(containing: "Show or close") == nil }
        #expect(rows.statusBar.contains("plan.md"))
        try await pty.quit()
    }

    @Test("A Markdown link to a file over 16 MiB, or to a missing file, gives a notice and stays")
    func linkToATooLargeOrMissingFileGivesANotice() async throws {
        let workspace = try Workspace()
        let big = try workspace.write("big.md", "# Big\n")
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(DocumentLoader.maximumByteCount) + 1)
        try handle.close()
        let plan = try workspace.write("plan.md", "# Plan\n\n[big](big.md) [gone](gone.md) [gone too](gone.txt)\n")
        let pty = try workspace.open([plan.path])
        try await pty.waitForScreen("the plan") { $0.statusBar.contains("plan.md") }
        for notice in ["Not opened: big.md is larger than 16 MiB", "Not found: gone.md", "Not found: gone.txt"] {
            let offset = pty.offset
            try pty.send("l\r")
            try await pty.waitForScreen(after: offset, "the notice \(notice)") {
                $0.statusBar.contains(notice) && $0.row(containing: "Plan") != nil
            }
        }
        #expect(try workspace.recordedOpens() == [])
        try await pty.quit()
    }

    @Test("A link followed from a followed document resolves against its folder; Backspace goes back level by level")
    func linkFromAFollowedDocumentAndBackSeveralLevels() async throws {
        let workspace = try Workspace()
        let sub = workspace.directory.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let plan = try workspace.write("plan.md", sections + "\nRead [the notes](sub/notes.md).\n")
        try workspace.write("sub/notes.md", "# Notes\n\n" + filler(1...30) + "\n\nGo [deeper](deeper.md).\n")
        try workspace.write("sub/deeper.md", "# Deeper in sub\n")
        // A decoy beside the plan: the link must not resolve against the first document's folder.
        try workspace.write("deeper.md", "# Wrong deeper\n")
        let pty = try workspace.open([plan.path])
        try await pty.waitForScreen("the plan") { $0.statusBar.contains("plan.md") }

        var offset = pty.offset
        try pty.send("l")
        let planTop = try await pty.waitForScreen(after: offset, "the plan's link in view") {
            $0.row(containing: "Read the notes.") != nil
        }[0]
        offset = pty.offset
        try pty.send("\rl")
        let notesTop = try await pty.waitForScreen(after: offset, "the notes' link in view") {
            // Scrolled: the heading has gone above the top (the status bar still names it).
            $0.statusBar.contains("notes.md") && $0.row(containing: "Go deeper.") != nil
                && !$0.dropLast().contains { $0.contains("Notes") }
        }[0]
        offset = pty.offset
        try pty.send("\r")
        try await pty.waitForScreen(after: offset, "the deeper document in sub") {
            $0.statusBar.contains("deeper.md") && $0.row(containing: "Deeper in sub") != nil
        }
        offset = pty.offset
        try pty.send("\u{7F}")
        let notes = try await pty.waitForScreen(after: offset, "the notes again") { $0.statusBar.contains("notes.md") }
        #expect(notes[0] == notesTop)
        offset = pty.offset
        try pty.send("\u{7F}")
        let back = try await pty.waitForScreen(after: offset, "the plan again") { $0.statusBar.contains("plan.md") }
        #expect(back[0] == planTop)
        offset = pty.offset
        try pty.send("\u{7F}")
        try await pty.waitForScreen(after: offset, "nothing further back") { $0.statusBar.contains("Nothing to go back to") }
        try await pty.quit()
    }

    @Test("Backspace to a document that cannot be read for now says so and keeps it, so a later Backspace still goes back")
    func linkBackToAnUnreadableDocumentKeepsIt() async throws {
        let workspace = try Workspace()
        let plan = try workspace.write("plan.md", "# Plan\n\n[the notes](notes.md)\n")
        try workspace.write("notes.md", "# Notes\n")
        let pty = try workspace.open([plan.path])
        try await pty.waitForScreen("the plan") { $0.statusBar.contains("plan.md") }
        var offset = pty.offset
        try pty.send("l\r")
        try await pty.waitForScreen(after: offset, "the notes") { $0.statusBar.contains("notes.md") }

        #expect(chmod(plan.path, 0) == 0)
        defer { chmod(plan.path, 0o644) }
        offset = pty.offset
        try pty.send("\u{7F}")
        try await pty.waitForScreen(after: offset, "the refusal") {
            $0.statusBar.contains("Cannot go back: plan.md cannot be read") && $0.row(containing: "Notes") != nil
        }
        #expect(chmod(plan.path, 0o644) == 0)
        offset = pty.offset
        try pty.send("\u{7F}")
        try await pty.waitForScreen(after: offset, "the plan again") {
            $0.statusBar.contains("plan.md") && $0.row(containing: "Plan") != nil
        }
        try await pty.quit()
    }

    /// The paths the positions file holds places for.
    private func savedKeys(in workspace: Workspace) throws -> [String] {
        let data = try Data(contentsOf: workspace.positionsFile)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(object["entries"] as? [String: Any]).keys.sorted()
    }

    /// The plan with a link to `other.md` in its third section.
    private static let planWithLink = sections.replacingOccurrences(
        of: "Second line of section 3.", with: "Second line of section 3, see [other](other.md).")

    /// Opens the plan, scrolls Section 3 to the top, follows its link to `other.md` and scrolls
    /// that to its end; returns the viewer.
    private func followFromTheThirdSection(in workspace: Workspace, plan: URL) async throws -> PseudoTerminal {
        let pty = try workspace.open([plan.path])
        try await pty.waitForScreen("the plan") { $0.statusBar.contains("plan.md") }
        var offset = pty.offset
        let down = try lineIndex(of: .heading(2), in: Self.planWithLink)
        try pty.send(String(repeating: "j", count: down))
        try await pty.waitForScreen(after: offset, "Section 3 at the top") { $0.first?.contains("Section 3") == true }
        offset = pty.offset
        try pty.send("l\r")
        try await pty.waitForScreen(after: offset, "the other file") { $0.statusBar.contains("other.md") }
        offset = pty.offset
        try pty.send("G")
        try await pty.waitForScreen(after: offset, "its end") { $0.row(containing: "Filler 40.") != nil }
        return pty
    }

    @Test("A document reached by a link has no place saved: it opens at the top again, in the same run or the next")
    func linkFollowedDocumentsHaveNoPlaceSaved() async throws {
        let workspace = try Workspace()
        try workspace.write("other.md", "# Other\n\n" + filler(1...40) + "\n")
        let plan = try workspace.write("plan.md", Self.planWithLink)
        let pty = try await followFromTheThirdSection(in: workspace, plan: plan)
        var offset = pty.offset
        try pty.send("\u{7F}")
        try await pty.waitForScreen(after: offset, "the plan") { $0.statusBar.contains("plan.md") }
        offset = pty.offset
        try pty.send("\r")
        try await pty.waitForScreen(after: offset, "the other file from the top") {
            $0.statusBar.contains("other.md") && $0[0].contains("Other")
        }
        try await pty.quit()
        let keys = try savedKeys(in: workspace)
        #expect(keys.count == 1 && keys.allSatisfy { $0.hasSuffix("/plan.md") }, "\(keys)")
    }

    @Test(
        "Quitting, or a termination signal, inside a followed document saves the opening document's place and nothing else",
        arguments: [0, SIGTERM])
    func linkQuittingFromAFollowedDocumentSavesTheOpeningDocumentsPlace(signal: Int32) async throws {
        let workspace = try Workspace()
        try workspace.write("other.md", "# Other\n\n" + filler(1...40) + "\n")
        let plan = try workspace.write("plan.md", Self.planWithLink)
        let pty = try await followFromTheThirdSection(in: workspace, plan: plan)
        if signal == 0 {
            try await pty.quit()
        } else {
            pty.signal(signal)
            #expect(try await pty.waitForTermination(timeout: timeout) == .exited(128 + signal))
        }
        let keys = try savedKeys(in: workspace)
        #expect(keys.count == 1 && keys.allSatisfy { $0.hasSuffix("/plan.md") }, "\(keys)")

        let again = try workspace.open([plan.path])
        try await again.waitForScreen("the plan at Section 3") {
            $0.statusBar.contains("plan.md") && $0.first?.contains("Section 3") == true
        }
        try await again.quit()
    }

    @Test("A followed file replaced by a symbolic link while shown: after the reload and quitting, neither path is saved")
    func linkReplacedByASymbolicLinkWhileShownHasNoPlaceSaved() async throws {
        let workspace = try Workspace()
        let docs = workspace.directory.appendingPathComponent("docs", isDirectory: true)
        let outside = workspace.directory.appendingPathComponent("private-folder", isDirectory: true)
        for folder in [docs, outside] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let other = try workspace.write("docs/other.md", "# Other\n\n" + filler(1...40) + "\n")
        let secret = try workspace.write("private-folder/secret.md", "# Secret\n\n" + filler(1...40) + "\n")
        let plan = try workspace.write("docs/plan.md", "# Plan\n\n[other](other.md)\n")

        let pty = try workspace.open([plan.path])
        try await pty.waitForScreen("the plan") { $0.statusBar.contains("plan.md") }
        var offset = pty.offset
        try pty.send("l\r")
        try await pty.waitForScreen(after: offset, "the other file") { $0.statusBar.contains("other.md") }
        // As a `git pull` might: a symbolic link renamed over the file.
        let link = docs.appendingPathComponent(".other.md.new")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: secret)
        offset = pty.offset
        #expect(rename(link.path, other.path) == 0)
        try await pty.waitForScreen(after: offset, "the reloaded file") { $0.row(containing: "Secret") != nil }
        offset = pty.offset
        try pty.send("G")
        try await pty.waitForScreen(after: offset, "its end") { $0.row(containing: "Filler 40.") != nil }
        try await pty.quit()

        let saved = try String(contentsOf: workspace.positionsFile, encoding: .utf8)
        #expect(!saved.contains("private-folder") && !saved.contains("secret"), "\(saved)")
        #expect(!saved.contains("other.md"), "\(saved)")
    }

    @Test("A link with an anchor opens the file at that heading, and a link within the document scrolls to its heading")
    func linkWithAnAnchorShowsItsHeading() async throws {
        let workspace = try Workspace()
        let plan = try workspace.write("plan.md", "# Plan\n\n[later notes](notes.md#later) [this one](#plan)\n")
        try workspace.write("notes.md", "# Notes\n\n" + filler(1...30) + "\n\n## Later\n\nThe end.\n")
        let pty = try workspace.open([plan.path])
        try await pty.waitForScreen("the plan") { $0.statusBar.contains("plan.md") }
        var offset = pty.offset
        try pty.send("l\r")
        try await pty.waitForScreen(after: offset, "the notes at Later") {
            $0.statusBar.contains("notes.md") && $0.row(containing: "Later")?.hasPrefix("> ") == true
        }
        offset = pty.offset
        try pty.send("\u{7F}ll\r")
        try await pty.waitForScreen(after: offset, "the plan's heading focused") {
            $0.statusBar.contains("plan.md") && $0.row(containing: "Plan")?.hasPrefix("> ") == true
        }
        try await pty.quit()
    }

    @Test("From standard input, local links give a notice; web links and links within the document still work")
    func linksFromStandardInput() async throws {
        let workspace = try Workspace()
        try workspace.write("notes.md", "# Notes\n")
        let input = try workspace.write("input.md", shopping + "\n[notes](notes.md) [site](https://example.com/) [top](#shopping)\n")
        let pty = try workspace.open(["-"], standardInput: input)
        try await pty.waitForScreen("the document") { $0.statusBar.contains("standard input") }
        var offset = pty.offset
        try pty.send("l\r")
        try await pty.waitForScreen(after: offset, "the notice") {
            $0.statusBar.contains("Cannot follow local links from standard input")
        }
        offset = pty.offset
        try pty.send("l\rl\r")
        try await pty.waitForScreen(after: offset, "the heading focused") {
            $0.row(containing: "Shopping")?.hasPrefix("> ") == true
        }
        #expect(try workspace.recordedOpens() == [["/usr/bin/open", "https://example.com/"]])
        try await pty.quit()
    }

    @Test("Links with any other scheme, or a file: URL with a remote host, run nothing and say so")
    func linkWithAnotherSchemeIsNotOpened() async throws {
        let workspace = try Workspace()
        let plan = try workspace.write("plan.md", """
            # Plan

            [a](ftp://example.com/x) [b](javascript:alert(1)) [c](things:///show) [d](ssh://host) [e](file://server/share/notes.md)

            """)
        let pty = try workspace.open([plan.path])
        try await pty.waitForScreen("the plan") { $0.statusBar.contains("plan.md") }
        for notice in ["Not opened: ftp links", "Not opened: javascript links", "Not opened: things links",
                       "Not opened: ssh links", "Not opened: file links"] {
            let offset = pty.offset
            try pty.send("l\r")
            try await pty.waitForScreen(after: offset, "the notice \(notice)") { $0.statusBar.contains(notice) }
        }
        #expect(try workspace.recordedOpens() == [])
        try await pty.quit()
    }

    @Test("Opening a link in place retitles the window, neutralising the name, and quitting puts the title back once")
    func linkOpenedInPlaceRetitlesTheWindow() async throws {
        let workspace = try Workspace()
        let hostile = "evil\u{1B}]2;pwned\u{07}.md"
        try workspace.write(hostile, "# Evil\n")
        try workspace.write("notes.md", "# Notes\n\n[evil](evil%1B%5D2;pwned%07.md)\n")
        let plan = try workspace.write("plan.md", "# Plan\n\n[notes](notes.md)\n")
        let pty = try workspace.open([plan.path], environment: ["TERM_PROGRAM": "iTerm.app"])
        try await pty.waitForScreen("the plan") { $0.statusBar.contains("plan.md") }
        var offset = pty.offset
        try pty.send("l\r")
        try await pty.waitForScreen(after: offset, "the notes") { $0.statusBar.contains("notes.md") }
        #expect(occursInOrder(["\u{1B}]2;notes.md\u{1B}\\"], in: pty.outputSoFar, afterOffset: offset))
        offset = pty.offset
        try pty.send("l\r")
        try await pty.waitForScreen(after: offset, "the hostile file") { $0.row(containing: "Evil") != nil }
        let output = pty.outputSoFar
        #expect(occursInOrder(["\u{1B}]2;evil]2;pwned.md\u{1B}\\"], in: output, afterOffset: offset))
        #expect(!output.contains("\u{1B}]2;pwned"))
        #expect(!output.contains("pwned\u{07}"))
        try await pty.quit()
        #expect(pty.outputSoFar.components(separatedBy: "\u{1B}[23;0t").count == 2, "the title should be popped once")
    }

    @Test("A Swift code block is drawn plain first, then in colour, without moving the view")
    func highlighting() async throws {
        let workspace = try Workspace()
        let file = try workspace.write("plan.md", "# Swift\n\n```swift\nlet answer = 42\nprint(answer)\n```\n")
        let pty = try workspace.open([file.path])
        let output = try await pty.waitForOutput(describedAs: "a coloured keyword", timeout: timeout) { output in
            rawFrames(in: output, after: 0).last?.contains { $0.contains("35mlet") } == true
        }
        let frames = rawFrames(in: output, after: 0)
        let firstFrame = try #require(frames.first)
        let codeRow = try #require(firstFrame.first { plain($0).contains("let answer") })
        #expect(!codeRow.contains("35mlet"), "the first frame should be drawn before highlighting")
        #expect(plain(try #require(frames.last)[0]) == plain(firstFrame[0]))
        try await pty.quit()
    }

    @Test("With NO_COLOR the screen has bold but no colour")
    func noColour() async throws {
        let workspace = try Workspace()
        let markdown = "# Title\n\n- [x] Done\n\nA [link](https://example.com/) and `code`.\n\n```swift\nlet x = 1\n```\n"
        let file = try workspace.write("plan.md", markdown)
        let pty = try workspace.open([file.path], environment: ["NO_COLOR": "1"])
        try await pty.waitForScreen("the document") { $0.row(containing: "Title") != nil && $0.statusBar.contains("1/1 done") }
        try await pty.quit()
        let parameters = styleParameters(in: pty.outputSoFar)
        #expect(parameters.contains(1), "bold should still be used")
        let colours = parameters.filter { (30...37).contains($0) || (90...97).contains($0) }
        #expect(colours.isEmpty, "colour codes found: \(colours)")
    }

    // MARK: A whole session

    /// Stands in for trying the tool by hand: the same session, scripted, on a temporary copy of
    /// this repository's terminal plan. A person still needs to try it in a real terminal.
    @Test("A whole session on the plan: tick, untick, search, outline, resize, quit")
    func wholeSession() async throws {
        let plan = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/superpowers/plans/2026-12-04-mdpreview-terminal.md")
        let workspace = try Workspace()
        let original = try Data(contentsOf: plan)
        let file = try workspace.write("plan.md", original)
        let document = MarkdownParser.parse(original)
        let firstTaskStop = try #require(document.stops.firstIndex { if case .task = $0 { true } else { false } })
        let taskText = try #require(document.tasks.first).lineText
        let progress = document.progress

        let pty = try workspace.open([file.path])
        try await pty.waitForScreen("the plan") { $0.statusBar.contains("\(progress.done)/\(progress.total) done") }

        // Tab to the first task and tick it.
        var offset = pty.offset
        try pty.send(String(repeating: "\t", count: firstTaskStop + 1))
        let focused = try await pty.waitForScreen(after: offset, "a focused task") {
            $0.contains { $0.hasPrefix("> ") && $0.contains("[ ]") }
        }
        offset = pty.offset
        try pty.send(" ")
        try await pty.waitForScreen(after: offset, "one more task done") {
            $0.statusBar.contains("\(progress.done + 1)/\(progress.total) done")
        }
        let ticked = try Data(contentsOf: file)
        #expect(differingByteCount(ticked, original) == 1)
        #expect(MarkdownParser.parse(ticked).tasks.first?.isChecked == true, "the first task, \(taskText), is ticked")

        offset = pty.offset
        try pty.send(" ")
        let unticked = try await pty.waitForScreen(after: offset, "the task unticked") {
            $0.statusBar.contains("\(progress.done)/\(progress.total) done")
        }
        #expect(try Data(contentsOf: file) == original)
        #expect(unticked.first { $0.hasPrefix("> ") } == focused.first { $0.hasPrefix("> ") })

        // Search.
        offset = pty.offset
        try pty.send("/Task 11\r")
        try await pty.waitForScreen(after: offset, "a match in view") {
            $0.dropLast().contains { $0.contains("Task 11") } && !$0.statusBar.hasPrefix(" /")
        }

        // The outline opens and closes.
        offset = pty.offset
        try pty.send("o")
        try await pty.waitForScreen(after: offset, "the outline") { $0.contains { $0.contains("┌") } }
        offset = pty.offset
        try pty.send("o")
        try await pty.waitForScreen(after: offset, "the outline closed") { !$0.contains { $0.contains("┌") } }

        // Resize.
        offset = pty.offset
        pty.resize(columns: 100, rows: 30)
        try await pty.waitForScreen(after: offset, "a 30-row frame") {
            $0.count == 30 && $0.statusBar.contains("\(progress.done)/\(progress.total) done")
        }

        try await pty.quit()
        #expect(try Data(contentsOf: file) == original)
    }
}
