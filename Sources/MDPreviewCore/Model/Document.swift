/// A parsed Markdown file. Immutable once built; produced by `MarkdownParser`.
public struct Document: Sendable, Equatable {
    /// The top-level blocks, in document order.
    public var blocks: [Block]
    /// Every heading, in document order.
    public var headings: [Heading]
    /// The size of the parsed input in bytes.
    public var byteCount: Int
}

/// A block-level element and the blocks it contains.
public struct Block: Sendable, Equatable {
    /// The 1-based source line the block starts on. A block with no text of
    /// its own, such as a thematic break, gets an approximate line.
    public var line: Int
    public var kind: Kind
    /// Nested blocks. Inline content lives in `kind`, not here.
    public var children: [Block]

    public enum Kind: Sendable, Equatable {
        /// `headingIndex` is the heading's position among all headings in the
        /// document, counting from 0.
        case heading(level: Int, content: [Inline], headingIndex: Int)
        /// Also used for the text of a tight list item, which md4c reports
        /// without a paragraph; the list's `isTight` says how to show it.
        case paragraph([Inline])
        /// Children are `listItem` blocks. `start` is 0 for a bullet list.
        case list(ordered: Bool, start: Int, isTight: Bool)
        case listItem(taskIndex: Int?)
        case blockQuote
        /// `text` is the verbatim content, each line ending in `\n`.
        case codeBlock(language: String?, text: String)
        /// Children are `tableRow` blocks, one alignment per column.
        case table(alignments: [ColumnAlignment])
        /// Children are `tableCell` blocks.
        case tableRow(isHeader: Bool)
        case tableCell([Inline])
        case thematicBreak
        /// The raw HTML of an HTML block, verbatim.
        case html(String)
    }
}

public enum ColumnAlignment: Sendable, Equatable {
    case none, left, center, right
}

/// An inline element of a paragraph, heading or table cell.
public indirect enum Inline: Sendable, Equatable {
    case text(String)
    case softBreak
    case lineBreak
    case code(String)
    /// Raw inline HTML, such as a single tag.
    case html(String)
    case emphasis([Inline])
    case strong([Inline])
    case strikethrough([Inline])
    case link(destination: String, title: String?, content: [Inline])
    /// `alt` is the image description flattened to plain text.
    case image(source: String, title: String?, alt: String)
}

extension Array where Element == Inline {
    /// The text a reader sees, without formatting. A soft break reads as a
    /// space, a hard break as a newline, inline HTML as nothing and an image
    /// as its alt text.
    public var plainText: String {
        var result = ""
        for inline in self {
            switch inline {
            case .text(let text), .code(let text):
                result += text
            case .softBreak:
                result += " "
            case .lineBreak:
                result += "\n"
            case .html:
                break
            case .emphasis(let content), .strong(let content), .strikethrough(let content),
                 .link(_, _, let content):
                result += content.plainText
            case .image(_, _, let alt):
                result += alt
            }
        }
        return result
    }
}
