import Foundation
import MDPreviewCore

/// One laid-out line of the document and what the viewer needs to know about it.
struct RenderedLine: Sendable, Equatable {
    /// The line's text, without the 2-cell gutter.
    var content: StyledLine
    /// The 1-based source line of the block the line came from. Never decreases down the
    /// document; a blank line between blocks carries the line of the block above it.
    var sourceLine: Int
    /// Set on the first line of a heading or task.
    var stop: Stop?
    /// The index among code blocks, on every line of one.
    var codeBlock: Int?
    /// The index among tables, on every line of one.
    var table: Int?
    /// True only for lines of a table too wide to fit.
    var scrollsSideways: Bool
    /// On a task's first line, when its mark is shown: the cells from the start of `content` to
    /// the end of the mark (`[ ]` or `[x]`), any containers' prefix before it included.
    var taskMarkEnd: Int? = nil
}

struct LayoutOptions: Sendable, Equatable {
    /// Cells available for content, after the gutter.
    var width: Int
    /// Draws struck-through text between `~~` marks as well as in its style, for output that
    /// writes no attributes (printed output without colour), where the style alone would be lost.
    var marksStrikethrough = false
    /// The file the document came from; nil for standard input. Relative links and images
    /// resolve against its folder (see `LinkResolver`), for numbering in printed output.
    var documentURL: URL?
    /// Where relative links resolve when there is no `documentURL`: the working directory, which
    /// the viewer and the printer capture once when they start. With neither, local links are
    /// not numbered.
    var workingDirectory: URL?
    /// When set, each link and image whose `LinkResolver.listedText` is a key is followed by its
    /// number, as `text[1]`, before wrapping: for output that writes no hyperlinks, where the
    /// destination would otherwise be lost. Numbers come from `LinkResolver.destinations(in:…)`
    /// and `LinkResolver.numbers(for:)`.
    var linkNumbers: [String: Int]?
    static let gutterWidth = 2
    static let maximumContentWidth = 100
}

/// A fenced or indented code block as written in the document, for copying.
struct CodeBlock: Sendable, Equatable {
    var language: String?
    /// The verbatim content, not sanitised: it is never written to the terminal from here.
    var text: String
}

/// A link of the document as laid out, for focusing and following it from the keyboard.
struct LaidOutLink: Sendable, Equatable {
    /// The destination as written in the document, not resolved or cleaned. Never written to the
    /// terminal: following it goes through `LinkResolver`.
    var destination: String
    /// The first rendered line holding the link's text; nil when its text drew nothing.
    var line: Int?
}

/// A document laid out for one width.
struct LaidOutDocument: Sendable, Equatable {
    var lines: [RenderedLine]
    /// Every code block, in document order; `RenderedLine.codeBlock` indexes this.
    var codeBlocks: [CodeBlock]
    /// Cells the widest sideways-scrolling table exceeds the width by.
    var widestTableOverflow: Int
    /// Every link, in document order; `Style.linkOrdinal` on the spans of its text indexes this.
    /// Images are not links, but an image inside a link's text is part of that link.
    var links: [LaidOutLink] = []

    /// The line carrying `stop`, or nil when no line does (such as a task nested deeper than
    /// the core's nesting cap, which has no block).
    func lineIndex(of stop: Stop) -> Int? {
        lines.firstIndex { $0.stop == stop }
    }

    /// The first line whose source line is `line` or later; the last line when every line
    /// comes before it, and 0 when there are no lines.
    func firstLineIndex(atOrAfterSourceLine line: Int) -> Int {
        // `sourceLine` never decreases, so the lines are sorted by it.
        var low = 0
        var high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if lines[middle].sourceLine < line {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return min(low, max(lines.count - 1, 0))
    }
}
