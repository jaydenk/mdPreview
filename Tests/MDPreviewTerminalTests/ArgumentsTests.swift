import Foundation
import Testing
@testable import MDPreviewTerminal

@Suite("Arguments", .childProcesses)
struct ArgumentsTests {
    private func absolute(_ path: String) -> URL {
        URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: path)
            .standardizedFileURL
    }

    private func expectError(_ arguments: [String], _ message: String) {
        #expect(throws: UsageError(message: message)) {
            try Arguments.parse(arguments)
        }
    }

    @Test func fileGivesViewWithDefaults() throws {
        let command = try Arguments.parse(["a.md"])
        guard case let .view(input, colour, width) = command, case let .file(url) = input else {
            Issue.record("expected a file view, got \(command)")
            return
        }
        #expect(url.standardizedFileURL == absolute("a.md"))
        #expect(url.isFileURL)
        #expect(url.path.hasPrefix("/"))
        #expect(colour == .auto)
        #expect(width == nil)
    }

    @Test func absolutePathIsKept() throws {
        let command = try Arguments.parse(["/tmp/x.md"])
        #expect(command == .view(input: .file(URL(fileURLWithPath: "/tmp/x.md")), colour: .auto, width: nil))
    }

    @Test func dashIsStandardInput() throws {
        #expect(try Arguments.parse(["-"]) == .view(input: .standardInput, colour: .auto, width: nil))
    }

    @Test func colourChoices() throws {
        for (argument, expected) in [
            ("--color=always", ColourChoice.always),
            ("--colour=never", .never),
            ("--color=auto", .auto),
            ("--colour=always", .always),
        ] {
            guard case let .view(_, colour, _) = try Arguments.parse([argument, "a.md"]) else {
                Issue.record("expected a view for \(argument)")
                continue
            }
            #expect(colour == expected)
        }
    }

    @Test func widthSeparateAndJoined() throws {
        for arguments in [["--width", "72", "a.md"], ["--width=72", "a.md"], ["a.md", "--width", "72"]] {
            guard case let .view(_, _, width) = try Arguments.parse(arguments) else {
                Issue.record("expected a view for \(arguments)")
                continue
            }
            #expect(width == 72)
        }
    }

    @Test func helpAndVersion() throws {
        #expect(try Arguments.parse(["--help"]) == .help)
        #expect(try Arguments.parse(["-h"]) == .help)
        #expect(try Arguments.parse(["--version"]) == .version)
    }

    @Test func doubleDashEndsOptions() throws {
        let command = try Arguments.parse(["--", "-odd.md"])
        guard case let .view(.file(url), _, _) = command else {
            Issue.record("expected a file view, got \(command)")
            return
        }
        #expect(url.lastPathComponent == "-odd.md")
        #expect(url.standardizedFileURL == absolute("-odd.md"))
    }

    @Test func noFile() {
        expectError([], "no file given")
        expectError(["--color=always"], "no file given")
        expectError(["--"], "no file given")
        #expect(throws: UsageError(message: "no file given")) {
            try Arguments.parse([], standardInputIsTerminal: true)
        }
    }

    @Test func noFileWithPipedStandardInputReadsIt() throws {
        #expect(try Arguments.parse([], standardInputIsTerminal: false)
                == .view(input: .impliedStandardInput, colour: .auto, width: nil))
        #expect(try Arguments.parse(["--width", "40", "--"], standardInputIsTerminal: false)
                == .view(input: .impliedStandardInput, colour: .auto, width: 40))
        // A file named, or `-`, means what it always does.
        #expect(try Arguments.parse(["a.md"], standardInputIsTerminal: false)
                == .view(input: .file(URL(fileURLWithPath: "a.md")), colour: .auto, width: nil))
        #expect(try Arguments.parse(["-"], standardInputIsTerminal: false)
                == .view(input: .standardInput, colour: .auto, width: nil))
    }

    @Test("With no file named, empty standard input is a usage error, in the viewer and in printed output")
    func impliedEmptyStandardInputIsAUsageError() async throws {
        let message = "mdpreview: no file given and standard input is empty"
        // Output to a terminal: the viewer would open. `mdpreview </dev/null`.
        let pty = try PseudoTerminal(
            arguments: [], columns: 80, rows: 24, standardInput: URL(fileURLWithPath: "/dev/null"))
        #expect(try await pty.waitForTermination(timeout: .seconds(10)) == .exited(64))
        #expect(pty.outputSoFar.contains(message))
        #expect(!pty.outputSoFar.contains("\u{1B}[?1049h"), "the terminal should not be touched")
        // Output not a terminal: the document would be printed.
        let (termination, standardError) = try await PseudoTerminal.runWithoutTerminal(
            arguments: [], timeout: .seconds(10))
        #expect(termination == .exited(64))
        #expect(standardError == message + "\nTry 'mdpreview --help' for usage.\n")
    }

    @Test("An explicit - with empty standard input is an empty document, not an error")
    func explicitEmptyStandardInputIsAnEmptyDocument() async throws {
        let (termination, standardError) = try await PseudoTerminal.runWithoutTerminal(
            arguments: ["-"], timeout: .seconds(10))
        #expect(termination == .exited(0))
        #expect(standardError.isEmpty)
    }

    @Test func tooManyFiles() {
        expectError(["a.md", "b.md"], "only one file can be opened")
        expectError(["a.md", "-"], "only one file can be opened")
    }

    @Test func badWidth() {
        let message = "--width needs a whole number of 1 or more"
        expectError(["--width", "0", "a.md"], message)
        expectError(["--width=0", "a.md"], message)
        expectError(["--width", "-3", "a.md"], message)
        expectError(["--width", "wide", "a.md"], message)
        expectError(["--width=", "a.md"], message)
        expectError(["a.md", "--width"], message)
    }

    @Test func unknownOption() {
        expectError(["--bogus"], "unknown option --bogus")
        expectError(["-x", "a.md"], "unknown option -x")
    }

    @Test func badColour() {
        let message = "--color must be auto, always or never"
        expectError(["--color=sometimes", "a.md"], message)
        expectError(["--colour=sometimes", "a.md"], message)
        expectError(["--color", "a.md"], message)
    }

    @Test func versionString() {
        #expect(Arguments.version == "0.2.0")
    }

    @Test func helpTextCoversUsageOptionsAndKeys() {
        let text = Arguments.helpText
        for expected in [
            "mdpreview [options] FILE", "mdpreview -", "| mdpreview", "--color=auto|always|never", "--colour",
            "--width N", "--help", "--version", "Tab", "Shift-Tab", "Space", "Enter", "PageUp",
            "/", "n", "N", "outline", "Quit",
        ] {
            #expect(text.contains(expected), "missing \(expected)")
        }
        #expect(text.hasSuffix("\n"))
    }

    @Test func helpTextFits79ColumnsAndHasEnvironmentAndExitStatus() {
        #expect(Arguments.helpText.split(separator: "\n").allSatisfy { String($0).displayWidth <= 79 })
        #expect(Arguments.helpText.contains("ENVIRONMENT") && Arguments.helpText.contains("EXIT STATUS"))
        for entry in KeyHelp.entries {
            #expect(Arguments.helpText.contains(entry.keys), "missing \(entry.keys)")
            #expect(Arguments.helpText.contains(entry.action), "missing \(entry.action)")
        }
        for name in ["NO_COLOR", "CLICOLOR_FORCE", "CLICOLOR", "TERM", "MDPREVIEW_STATE_DIR"] {
            #expect(Arguments.helpText.contains(name), "missing \(name)")
        }
        for status in ["0", "64", "66", "70", "74", "128+n"] {
            #expect(Arguments.helpText.contains("\n  \(status) "), "missing status \(status)")
        }
    }

    @Test func quitEntryNamesCtrlCToo() {
        #expect(KeyHelp.entries.contains { $0.keys == "q or Ctrl-C" && $0.action == "Quit" })
    }

    // MARK: The man page

    /// `Packaging/man/mdpreview.1`, read from the checkout this test was built from.
    private static func manPage() throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appending(path: "Packaging/man/mdpreview.1"), encoding: .utf8)
    }

    /// The source lines of one `.Sh` section of the man page, without the `.Sh` line itself.
    private static func section(_ name: String, of page: String) -> [String] {
        let lines = page.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let start = lines.firstIndex(of: ".Sh \(name)") else { return [] }
        let rest = lines[(start + 1)...]
        return Array(rest.prefix { !$0.hasPrefix(".Sh ") })
    }

    /// The keys of each `.It` entry in the KEYS section, as written: quotes and the zero-width
    /// `\&` that keeps a lone `?` from being read as punctuation are removed.
    private static func manPageKeys(_ page: String) -> [String] {
        section("KEYS", of: page).compactMap { line -> String? in
            guard line.hasPrefix(".It ") else { return nil }
            var keys = String(line.dropFirst(4)).replacingOccurrences(of: "\\&", with: "")
            if keys.hasPrefix("\""), keys.hasSuffix("\""), keys.count >= 2 {
                keys = String(keys.dropFirst().dropLast())
            }
            return keys
        }
    }

    @Test func manPageListsEveryKey() throws {
        let keys = Self.manPageKeys(try Self.manPage())
        let listed = KeyHelp.entries.map(\.keys)
        // The same keys in the same order: a key added to one and not the other fails here.
        #expect(keys == listed)
        for missing in listed where !keys.contains(missing) {
            Issue.record("the man page has no entry for \(missing)")
        }
        for extra in keys where !listed.contains(extra) {
            Issue.record("the man page lists \(extra), which KeyHelp.entries does not")
        }
    }

    /// The Mac app's Help document (`Sources/MDPreviewApp/Resources/Help/mdPreview Help.md`) lists
    /// the viewer's keys in a table under its "Keys in the viewer" heading: each row is a key
    /// (`keys` in code) and what it does, word for word as `KeyHelp.entries` has them.
    @Test func helpDocumentListsEveryKey() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let help = try String(
            contentsOf: root.appending(path: "Sources/MDPreviewApp/Resources/Help/mdPreview Help.md"), encoding: .utf8)
        var rows: [KeyHelp.Entry] = []
        var inKeys = false
        for line in help.components(separatedBy: "\n") {
            if line.hasPrefix("#") {
                inKeys = line == "### Keys in the viewer"
            } else if inKeys, line.hasPrefix("| `") {
                let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                guard cells.count == 2, cells[0].hasPrefix("`"), cells[0].hasSuffix("`") else {
                    Issue.record("not a key row: \(line)")
                    continue
                }
                rows.append(KeyHelp.Entry(keys: String(cells[0].dropFirst().dropLast()), action: cells[1]))
            }
        }
        #expect(rows == KeyHelp.entries)
        for entry in KeyHelp.entries where !rows.contains(entry) {
            Issue.record("the Help has no row for \(entry.keys): \(entry.action)")
        }
        #expect(help.contains("man mdpreview"))
    }

    @Test func manPageCoversTheHelpTextsOptionsEnvironmentAndExitStatus() throws {
        let page = try Self.manPage()
        for section in ["NAME", "SYNOPSIS", "DESCRIPTION", "OPTIONS", "KEYS", "ENVIRONMENT", "FILES",
                        "EXIT STATUS", "SEE ALSO"] {
            #expect(page.contains("\n.Sh \(section)\n"), "missing section \(section)")
        }
        let options = Self.section("OPTIONS", of: page).joined(separator: "\n")
        for option in ["color", "colour", "width", "help", "version"] {
            #expect(options.contains("Fl \\-\(option)"), "missing --\(option)")
        }
        #expect(options.contains("Fl h"))
        let environment = Self.section("ENVIRONMENT", of: page).joined(separator: "\n")
        for name in ["NO_COLOR", "CLICOLOR_FORCE", "CLICOLOR", "TERM", "VISUAL", "EDITOR", "SSH_TTY",
                     "SSH_CONNECTION", "MDPREVIEW_STATE_DIR"] {
            #expect(environment.contains(".It Ev \(name)") || environment.contains("Ev \(name)"),
                    "missing \(name)")
        }
        // Test-only variables are not for users.
        for hidden in ["MDPREVIEW_OPEN_LOG", "MDPREVIEW_CLIPBOARD_FILE", "MDPREVIEW_TERMINAL_CHECK"] {
            #expect(!page.contains(hidden), "\(hidden) is documented")
        }
        let exitStatus = Self.section("EXIT STATUS", of: page).joined(separator: "\n")
        for status in ["0", "64", "66", "70", "74"] {
            #expect(exitStatus.contains(".It \(status)\n"), "missing status \(status)")
        }
        #expect(exitStatus.contains("128"))
        #expect(Self.section("FILES", of: page).joined(separator: "\n").contains("terminal-positions.json"))
    }
}
