import Foundation
import MDPreviewCore

/// Printing a rendered document to standard output when it is not a terminal: no viewer, just
/// the text, so `mdpreview README.md | less` works.
enum PlainOutput {
    /// Writes all of `text` to `descriptor`, retrying after a signal or a partial write.
    /// Returns false at the first failed write, such as a pipe whose reader has gone: a closed
    /// pipe is the reader's choice (`| head -1`), not an error to report.
    ///
    /// SIGPIPE is ignored first, so a write to a closed pipe fails with EPIPE rather than
    /// ending the process.
    static func write(_ text: String, to descriptor: Int32) -> Bool {
        signal(SIGPIPE, SIG_IGN)
        var remaining = Array(text.utf8)[...]
        while !remaining.isEmpty {
            let count = remaining.withUnsafeBytes { Foundation.write(descriptor, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                return false
            }
            remaining = remaining.dropFirst(count)
        }
        return true
    }
}

private let defaultWidth = 80
private let failureStatus: Int32 = 66

/// Renders the document for standard output that is not a terminal.
///
/// - `width` is the whole line width including the 2-cell gutter; 80 when nil.
/// - Colour and hyperlinks are used only for `always`: here `auto` means no terminal, so none.
///   With `always` the function waits for the highlighting of each code block, in document
///   order, and a block that cannot be highlighted is printed plain.
/// - A table too wide for the width is printed whole, so a line can exceed `width`.
///
/// On failure the output is empty, the status is 66 and `error` holds the message for standard error.
func renderPlain(
    input: Input, colour: ColourChoice, width: Int?, standardInput: FileHandle
) async -> (output: String, status: Int32, error: String?) {
    let document: Document
    switch input {
    case .file(let url):
        // `relativePath` keeps the path as it was typed; `path` would make it absolute.
        let shown = url.relativePath
        do {
            document = try DocumentLoader.load(url).document
        } catch {
            let reason = switch error {
            case .missing: "no such file"
            case .notAFile: "not a file"
            case .unreadable: "cannot read"
            case .tooLarge: "file is larger than 16 MB"
            }
            return ("", failureStatus, "mdpreview: \(reason): \(shown)")
        }
    case .standardInput:
        guard let bytes = readCapped(standardInput) else {
            return ("", failureStatus, "mdpreview: input is larger than 16 MB")
        }
        document = MarkdownParser.parse(bytes)
    }

    let contentWidth = max(1, (width ?? defaultWidth) - LayoutOptions.gutterWidth)
    let options = LayoutOptions(width: contentWidth)
    var laidOut = DocumentLayout.layOut(document, options: options)

    let usesColour = colour == .always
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
        output += usesColour && !shown.spans.isEmpty ? encoder.encode(shown) : shown.plainText
        output += "\n"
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

/// Everything up to the end of the handle, or nil when it is longer than the document limit.
private func readCapped(_ handle: FileHandle) -> Data? {
    var data = Data()
    while true {
        guard let chunk = try? handle.read(upToCount: 64 * 1024), !chunk.isEmpty else { return data }
        guard data.count + chunk.count <= DocumentLoader.maximumByteCount else { return nil }
        data.append(chunk)
    }
}

private extension StyledLine {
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
