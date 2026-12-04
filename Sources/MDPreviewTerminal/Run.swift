import Foundation

/// Runs the tool for the given arguments (without the program name) and returns the exit status.
@MainActor
public func run(arguments: [String]) async -> Int32 {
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
    case .view(let input, let colour, let width):
        guard isatty(STDOUT_FILENO) == 0 else {
            write("not built yet\n", to: .standardError)
            return 70
        }
        let result = await renderPlain(input: input, colour: colour, width: width,
                                       standardInput: .standardInput)
        if let message = result.error { write(message + "\n", to: .standardError) }
        // A reader that has gone (`| head -1`) is not an error.
        _ = PlainOutput.write(result.output, to: STDOUT_FILENO)
        return result.status
    }
}

private func write(_ text: String, to handle: FileHandle) {
    handle.write(Data(text.utf8))
}
