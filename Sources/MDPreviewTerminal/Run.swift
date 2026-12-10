import Foundation

/// Runs the tool for the given arguments (without the program name) and returns the exit status.
@MainActor
public func run(arguments: [String]) async -> Int32 {
    // A write to a closed pipe (`mdpreview --help | head -1`) must fail with EPIPE, not end the process.
    // Ignored here, first thing, for every mode: help, version and printed output never create a
    // `Terminal`. The full-screen viewer's `Terminal` then replaces this with a caught, empty
    // handler (`TerminalRestore.ignoreBrokenPipes`), which also keeps the process alive but, unlike
    // an ignored signal, is reset to the default by `exec`; both are kept on purpose.
    signal(SIGPIPE, SIG_IGN)
    // Hidden, for the tests, and only with MDPREVIEW_TERMINAL_CHECK=1.
    if TerminalCheck.isRequested(by: arguments, environment: ProcessInfo.processInfo.environment) {
        return await TerminalCheck.run()
    }
    let command: Command
    do {
        command = try Arguments.parse(arguments, standardInputIsTerminal: isatty(STDIN_FILENO) != 0)
    } catch {
        write("mdpreview: \(error.message)\n\(Arguments.usageHint)\n", to: .standardError)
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
        let path: String? = if case .file(let url) = input { typedPath(for: url, in: arguments) } else { nil }
        if isatty(STDOUT_FILENO) != 0 {
            return await runViewer(input: input, colour: colour, width: width, typedPath: path)
        }
        let result = await renderPlain(input: input, colour: colour, width: width,
                                       environment: ProcessInfo.processInfo.environment,
                                       standardInput: .standardInput, typedPath: path)
        if let message = result.error { write(message + "\n", to: .standardError) }
        switch PlainOutput.write(result.output, to: STDOUT_FILENO) {
        case .complete, .readerGone:
            // A reader that has gone (`| head -1`) is not an error.
            return result.status
        case .failed:
            write("mdpreview: cannot write output\n", to: .standardError)
            return result.status == 0 ? 74 : result.status
        }
    }
}

/// The full-screen viewer, for standard output that is a terminal. The document is read first, so
/// a file that cannot be opened (status 66), or empty implied standard input (status 64), is
/// reported before the terminal is touched.
@MainActor
private func runViewer(input: Input, colour: ColourChoice, width: Int?, typedPath: String?) async -> Int32 {
    let opened: OpenedInput
    switch openInput(input, standardInput: .standardInput, typedPath: typedPath) {
    case .success(let result): opened = result
    case .failure(let failure):
        write(failure.message + "\n", to: .standardError)
        return failure.status
    }
    // Only a file sets the window title; standard input has no name worth showing there.
    let title = opened.file.flatMap {
        TerminalTitle.sequences(forFileName: $0.lastPathComponent, environment: ProcessInfo.processInfo.environment)
    }
    guard let terminal = Terminal(titleSequences: title) else {
        write("mdpreview: no terminal available\n", to: .standardError)
        return 70
    }
    return await Controller(input: opened, terminal: terminal, colour: colour, width: width).run()
}

/// Writes to a standard stream without ever raising: a closed stream just loses the text.
private func write(_ text: String, to handle: FileHandle) {
    _ = PlainOutput.write(text, to: handle.fileDescriptor)
}
