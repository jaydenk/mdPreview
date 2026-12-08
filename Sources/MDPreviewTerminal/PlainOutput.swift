import Foundation
import MDPreviewCore

/// Printing a rendered document to standard output when it is not a terminal: no viewer, just
/// the text, so `mdpreview README.md | less` works.
enum PlainOutput {
    enum WriteResult: Equatable {
        case complete
        /// The reader closed the pipe (EPIPE), as `| head -1` does. Not an error.
        case readerGone
        /// Any other failure, such as a full disk.
        case failed
    }

    /// Writes all of `text` to `descriptor`, retrying after a signal or a partial write and
    /// waiting with `poll` when a non-blocking descriptor is full. The caller must have
    /// ignored SIGPIPE, or a write to a closed pipe ends the process instead of giving
    /// `.readerGone`.
    static func write(_ text: String, to descriptor: Int32) -> WriteResult {
        var remaining = Array(text.utf8)[...]
        while !remaining.isEmpty {
            let count = remaining.withUnsafeBytes { Foundation.write(descriptor, $0.baseAddress, $0.count) }
            if count < 0 {
                switch errno {
                case EINTR: continue
                case EAGAIN: waitUntilWritable(descriptor)
                case EPIPE: return .readerGone
                default: return .failed
                }
                continue
            }
            remaining = remaining.dropFirst(count)
        }
        return .complete
    }

    /// The printed link list: `Links:`, then one `  [n] destination` line per destination (a web
    /// or mail address, a local file's absolute path, or `#name`), numbered from 1. Control and
    /// bidirectional characters (`ControlCharacters`) become U+FFFD: a percent-decoded path or
    /// anchor can hold them.
    static func linkList(_ destinations: [String]) -> String {
        var output = "Links:\n"
        for (index, destination) in destinations.enumerated() {
            var scalars = String.UnicodeScalarView()
            for scalar in destination.unicodeScalars {
                scalars.append(ControlCharacters.contains(scalar) ? "\u{FFFD}" : scalar)
            }
            output += "  [\(index + 1)] \(String(scalars))\n"
        }
        return output
    }

    private static func waitUntilWritable(_ descriptor: Int32) {
        var request = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
        while poll(&request, 1, -1) < 0 && errno == EINTR {}
    }
}

/// The argument the person typed for `url`, so an error names the path exactly as given
/// (a trailing slash included). Falls back to the URL's relative path.
func typedPath(for url: URL, in arguments: [String]) -> String {
    arguments.first { !$0.hasPrefix("-") || $0 == "-" ? URL(fileURLWithPath: $0) == url : false }
        ?? url.relativePath
}

private let defaultWidth = 80

/// Renders the document for standard output that is not a terminal.
///
/// - `width` is the whole line width including the 2-cell gutter; 80 when nil.
/// - Colour follows `ColourPolicy` for output that is not a terminal, so `auto` gives colour only
///   when `environment` forces it (`CLICOLOR_FORCE`). With colour come attributes and
///   hyperlinks (web and mail links only), and the function waits for the highlighting of each code block, in document
///   order; a block that cannot be highlighted is printed plain.
/// - Without colour the text is plain, so struck-through text keeps its `~~` marks, and each link
///   or image is followed by a number, `text[1]` (one number per destination, in document
///   order), with the destinations listed after a blank line and `Links:`, as `lynx -dump` does,
///   so they are not lost: web addresses, local files as absolute paths, anchors as `#name`. The numbers are part of the layout, so lines still fit the width.
/// - A table too wide for the width is printed whole, so a line can exceed `width`.
///
/// On failure the output is empty, the status is the failure's (66, or 64 for empty implied
/// standard input) and `error` holds the message for standard error.
func renderPlain(
    input: Input, colour: ColourChoice, width: Int?, environment: [String: String], standardInput: FileHandle,
    typedPath: String? = nil
) async -> (output: String, status: Int32, error: String?) {
    let document: Document
    let file: URL?
    switch openInput(input, standardInput: standardInput, typedPath: typedPath) {
    case .success(let opened): (document, file) = (opened.document, opened.file)
    case .failure(let failure): return ("", failure.status, failure.message)
    }

    let usesColour = ColourPolicy.usesColour(colour, environment: environment, outputIsTerminal: false)
    let contentWidth = max(1, (width ?? defaultWidth) - LayoutOptions.gutterWidth)
    let workingDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    var options = LayoutOptions(width: contentWidth, marksStrikethrough: !usesColour, documentURL: file,
                                workingDirectory: workingDirectory)
    // Hyperlinks come with colour; without them each link is numbered and listed at the end.
    let destinations = usesColour ? [] : LinkResolver.destinations(
        in: document, documentURL: file, workingDirectory: workingDirectory)
    if !usesColour { options.linkNumbers = LinkResolver.numbers(for: destinations) }
    var laidOut = DocumentLayout.layOut(document, options: options)

    if usesColour {
        let highlights = await highlights(for: laidOut.codeBlocks)
        if !highlights.isEmpty {
            laidOut = DocumentLayout.layOut(document, options: options, highlights: highlights)
        }
    }

    let encoder = ANSIEncoder(usesColour: usesColour, usesHyperlinks: usesColour)
    let gutter = Span(text: String(repeating: " ", count: LayoutOptions.gutterWidth), style: .plain)
    var output = ""
    for line in laidOut.lines {
        let shown = StyledLine(spans: [gutter] + line.content.spans).removingTrailingSpaces()
        output += usesColour && !shown.spans.isEmpty
            ? encoder.encode(shown)
            : ANSIEncoder.neutralisingControls(shown.plainText)
        output += "\n"
    }
    if !destinations.isEmpty {
        output += "\n" + PlainOutput.linkList(destinations)
    }
    return (output, 0, nil)
}

/// Tokens for the code blocks that have a language and could be highlighted, by block index.
private func highlights(for blocks: [CodeBlock]) async -> [Int: [HighlightToken]] {
    let highlighter = Highlighter()
    var result: [Int: [HighlightToken]] = [:]
    for (index, block) in blocks.enumerated() {
        guard let language = block.language, !language.isEmpty else { continue }
        if let tokens = await highlighter.highlight(block.text, language: language) {
            result[index] = tokens
        }
    }
    return result
}

/// A document read from a file or from standard input, ready to show.
struct OpenedInput: Sendable {
    var document: Document
    /// The file it came from; nil for standard input.
    var file: URL?
    /// The identity of the file as read; nil for standard input.
    var identity: FileIdentity?
}

/// Why the input could not be read, worded for standard error, and the exit status for it.
struct InputFailure: Error {
    var message: String
    /// 66 (`EX_NOINPUT`) when the input cannot be read; 64 (`EX_USAGE`) when nothing was asked for.
    var status: Int32 = 66
}

/// Reads and parses the input. A file error names the path as typed (`typedPath`, else the URL's
/// relative path); standard input is read to its end, up to the document limit. Standard input
/// read only because no file was named (`.impliedStandardInput`) must not be empty: that is
/// `mdpreview </dev/null`, a command line that asks for nothing, so it is a usage error. Asked
/// for with `-`, empty input is an empty document.
func openInput(_ input: Input, standardInput: FileHandle, typedPath: String? = nil) -> Result<OpenedInput, InputFailure> {
    switch input {
    case .file(let url):
        // `relativePath` keeps the path as it was typed; `path` would make it absolute.
        let shown = typedPath ?? url.relativePath
        do {
            let loaded = try DocumentLoader.load(url)
            return .success(OpenedInput(document: loaded.document, file: url, identity: loaded.identity))
        } catch {
            let reason = switch error {
            case .missing: "no such file"
            case .notAFile: "not a file"
            case .unreadable: "cannot read"
            case .tooLarge: "file is larger than 16 MiB"
            }
            return .failure(InputFailure(message: "mdpreview: \(reason): \(shown)"))
        }
    case .standardInput, .impliedStandardInput:
        switch readCapped(standardInput) {
        case .data(let bytes) where bytes.isEmpty && input == .impliedStandardInput:
            return .failure(InputFailure(
                message: "mdpreview: no file given and standard input is empty\n\(Arguments.usageHint)", status: 64))
        case .data(let bytes): return .success(OpenedInput(document: MarkdownParser.parse(bytes)))
        case .tooLarge: return .failure(InputFailure(message: "mdpreview: input is larger than 16 MiB"))
        case .failed: return .failure(InputFailure(message: "mdpreview: cannot read input"))
        }
    }
}

private enum ReadOutcome {
    case data(Data), tooLarge, failed
}

/// Everything up to the end of the handle, unless it is longer than the document limit or a
/// read fails (a read error is not the end of the input).
private func readCapped(_ handle: FileHandle) -> ReadOutcome {
    var data = Data()
    while true {
        let chunk: Data?
        do { chunk = try handle.read(upToCount: 64 * 1024) } catch { return .failed }
        guard let chunk, !chunk.isEmpty else { return .data(data) }
        guard data.count + chunk.count <= DocumentLoader.maximumByteCount else { return .tooLarge }
        data.append(chunk)
    }
}

extension StyledLine {
    /// The line without the spaces at its end; spans left empty are dropped.
    func removingTrailingSpaces() -> StyledLine {
        var spans = spans
        while let last = spans.indices.last {
            while spans[last].text.last == " " { spans[last].text.removeLast() }
            guard spans[last].text.isEmpty else { break }
            spans.removeLast()
        }
        return StyledLine(spans: spans)
    }
}
