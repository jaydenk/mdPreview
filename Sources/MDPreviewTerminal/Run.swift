import Foundation

/// Runs the tool for the given arguments (without the program name) and returns the exit status.
@MainActor
public func run(arguments: [String]) async -> Int32 {
    if arguments == [TerminalCheck.argument] { return await TerminalCheck.run() }  // Hidden; for tests.
    let command: Command
    do {
        command = try Arguments.parse(arguments)
    } catch {
        write("mdpreview: \(error.message)\nTry 'mdpreview --help' for usage.\n", to: .standardError)
        return 64
    }

    switch command {
    case .help:
        write(Arguments.helpText, to: .standardOutput)
        return 0
    case .version:
        write("mdpreview \(Arguments.version)\n", to: .standardOutput)
        return 0
    case .view:
        write("not built yet\n", to: .standardError)
        return 70
    }
}

private func write(_ text: String, to handle: FileHandle) {
    handle.write(Data(text.utf8))
}
