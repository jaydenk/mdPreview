import Foundation

/// The hidden diagnostic mode `mdpreview --terminal-check`, driven by the end-to-end tests.
///
/// It enters the terminal and draws a frame of `READY <columns>x<rows>`, `COLOUR on|off` and a
/// `KEY <description>` line for each key received. `q` or Ctrl-C quits with status 0, Ctrl-Z
/// suspends, `!` traps deliberately so the tests can check the terminal is restored on a crash,
/// and `#` runs the same crash-handler path for `SIGUSR1`, which leaves no crash report.
/// It is not listed in the help text, and because it can crash on purpose it runs only when the
/// environment variable `MDPREVIEW_TERMINAL_CHECK` is `1` (the tests set it); otherwise the
/// argument is an unknown option like any other.
@MainActor
enum TerminalCheck {
    nonisolated static let argument = "--terminal-check"
    nonisolated static let environmentVariable = "MDPREVIEW_TERMINAL_CHECK"

    /// Whether the command line asks for the diagnostic and the environment allows it.
    nonisolated static func isRequested(by arguments: [String], environment: [String: String]) -> Bool {
        arguments == [argument] && environment[environmentVariable] == "1"
    }

    static func run() async -> Int32 {
        guard let terminal = Terminal() else {
            FileHandle.standardError.write(Data("mdpreview: no terminal available\n".utf8))
            return 70
        }
        terminal.escapeDelay = escapeDelay(environment: ProcessInfo.processInfo.environment)
        return await withCheckedContinuation { continuation in
            Session(terminal: terminal) { continuation.resume(returning: $0) }.begin()
        }
    }

    /// The escape delay for this mode only: `MDPREVIEW_TERMINAL_CHECK_ESCAPE_DELAY_MS` when it is a
    /// whole number of milliseconds, otherwise `KeyDecoder.escapeDelay`. The tests set a long
    /// delay so that timing on a busy machine cannot split a sequence.
    nonisolated static func escapeDelay(environment: [String: String]) -> Duration {
        guard let text = environment["MDPREVIEW_TERMINAL_CHECK_ESCAPE_DELAY_MS"], let milliseconds = Int(text),
            milliseconds >= 0
        else { return KeyDecoder.escapeDelay }
        return .milliseconds(milliseconds)
    }

    nonisolated static func description(of key: Key) -> String {
        switch key {
        case .character(let character): "char \(character)"
        case .control(let letter): "control \(letter)"
        case .mouseDown(let column, let row): "mouse \(column),\(row)"
        case .tab: "tab"
        case .backTab: "backTab"
        case .enter: "enter"
        case .escape: "escape"
        case .backspace: "backspace"
        case .up: "up"
        case .down: "down"
        case .left: "left"
        case .right: "right"
        case .pageUp: "pageUp"
        case .pageDown: "pageDown"
        case .home: "home"
        case .end: "end"
        case .scrollUp: "scrollUp"
        case .scrollDown: "scrollDown"
        case .paste(let text): "paste \(text.utf8.count)"
        }
    }

    /// One run of the diagnostic. The terminal's callbacks keep it alive until the process ends.
    @MainActor
    private final class Session {
        private let terminal: Terminal
        private var finish: ((Int32) -> Void)?
        private var keyLines: [String] = []

        init(terminal: Terminal, finish: @escaping (Int32) -> Void) {
            self.terminal = terminal
            self.finish = finish
        }

        func begin() {
            terminal.enter()
            terminal.start(onKey: { [self] in handle($0) }, onResize: { [self] in redraw() })
            redraw()
        }

        private func handle(_ key: Key) {
            guard let finish else { return }
            switch key {
            case .character("q"), .control("c"):
                terminal.leave()
                self.finish = nil
                finish(0)
            case .control("z"):
                terminal.suspend()
            case .character("!"):
                fatalError("deliberate trap requested through --terminal-check")
            case .character("#"):
                TerminalRestore.installCrashHandler(for: SIGUSR1)
                raise(SIGUSR1)
            default:
                keyLines.append("KEY \(TerminalCheck.description(of: key))")
                redraw()
            }
        }

        private func redraw() {
            let size = terminal.size
            let header = ["READY \(size.columns)x\(size.rows)", "COLOUR \(terminal.supportsColour ? "on" : "off")"]
            terminal.draw(header + keyLines.suffix(max(0, size.rows - header.count)))
        }
    }
}
