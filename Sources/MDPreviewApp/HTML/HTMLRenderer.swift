import Foundation
import MDPreviewCore
import os

struct RenderOptions {
    var allowRemoteImages: Bool
    /// False: every checkbox is disabled.
    var tasksEnabled: Bool
    /// The tokens for a code block, or nil to render it plain and list it in `wantedHighlights`.
    var highlights: (CodeKey) -> [HighlightToken]?
}

/// Turns a parsed document into the chunks the page shows.
///
/// One chunk per top-level block, except that a chunk whose raw HTML leaves block containers
/// open (an unclosed `<details>`) takes the following top-level blocks until they close; at the
/// end of the document whatever is still open is closed. Positions inside a chunk are relative
/// to the chunk's `line`, `firstTask` and `firstHeading`, so a chunk's HTML does not change when
/// lines, tasks or headings are added above it. For the same reason headings carry no `id`: the
/// core's anchors are de-duplicated with suffixes (`a`, `a-1`), so a heading with the same text
/// added above would change a later one's anchor. Document ids could also collide with the page
/// shell's own. Anchor links are resolved in Swift to a heading index (`data-h`).
///
/// Raw HTML goes through `HTMLSanitiser`, everything else through `HTMLEscape`. Each sanitiser
/// has a deliberately limited reach:
/// - top-level HTML blocks share one per chunk, which is what lets an open `<details>` join
///   blocks; at the end of each top-level block its open inline elements are closed and any
///   raw-text run (an unclosed `<svg>` or `<script>` shown as text) ends there;
/// - HTML blocks inside a list item or block quote share one per item or quote, closed with it,
///   as the browser would close them at the item's or quote's end tag;
/// - inline HTML shares one per paragraph, heading or table cell, closed with it.
enum HTMLRenderer {
    static func render(_ document: Document, options: RenderOptions) -> RenderedDocument {
        var writer = ChunkWriter(document: document, options: options)
        return writer.run()
    }

    /// `kind` with dots replaced by `-` and every character outside `[a-z0-9_-]` removed.
    static func tokenClassSuffix(_ kind: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in kind.unicodeScalars {
            if scalar == "." {
                out.append("-")
            } else if (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9") || scalar == "_"
                || scalar == "-"
            {
                out.append(scalar)
            }
        }
        return String(out)
    }
}

private struct ChunkWriter {
    static let taskLabelLimit = 200
    static let log = Logger(subsystem: "mdpreview.app", category: "renderer")

    let document: Document
    let options: RenderOptions

    private var chunks: [Chunk] = []
    private var blockedRemoteImages = 0
    private var wantedHighlights: [CodeKey] = []
    private var wantedSet: Set<CodeKey> = []
    /// The first task, and the first heading, on or after the line of the chunk being written.
    private var taskCursor = 0
    private var headingCursor = 0

    // The chunk being written.
    private var isOpen = false
    private var html = ""
    private var line = 0
    private var firstTask = 0
    private var firstHeading = 0
    /// The sanitisers for raw HTML blocks, innermost container last. The first is the chunk's.
    private var sanitisers: [HTMLSanitiser] = []

    init(document: Document, options: RenderOptions) {
        self.document = document
        self.options = options
    }

    mutating func run() -> RenderedDocument {
        chunks.reserveCapacity(document.blocks.count)
        for block in document.blocks {
            if !isOpen { openChunk(at: block.line) }
            writeTree(block)
            html += sanitisers[0].closeInline()
            sanitisers[0].endRawText()
            if sanitisers[0].openElements.isEmpty { closeChunk() }
        }
        if isOpen {
            html += sanitisers[0].closeAll()
            closeChunk()
        }
        return RenderedDocument(
            chunks: chunks, blockedRemoteImages: blockedRemoteImages, wantedHighlights: wantedHighlights)
    }

    // MARK: Chunks

    private mutating func openChunk(at line: Int) {
        while taskCursor < document.tasks.count, document.tasks[taskCursor].line < line { taskCursor += 1 }
        while headingCursor < document.headings.count, document.headings[headingCursor].line < line {
            headingCursor += 1
        }
        isOpen = true
        self.line = line
        firstTask = taskCursor
        firstHeading = headingCursor
        html = ""
        html.reserveCapacity(256)
        sanitisers = [HTMLSanitiser(allowRemoteImages: options.allowRemoteImages)]
    }

    private mutating func closeChunk() {
        blockedRemoteImages += sanitisers[0].blockedRemoteImages
        sanitisers = []
        chunks.append(Chunk(html: html, line: line, firstTask: firstTask, firstHeading: firstHeading))
        html = ""
        isOpen = false
    }

    /// ` data-l="N"` for a block starting on source line `blockLine`.
    private func position(_ blockLine: Int) -> String {
        " data-l=\"\(blockLine - line)\""
    }

    // MARK: Blocks

    /// A step of the walk over one top-level block. The walk keeps its own stack rather than
    /// recursing: nesting as deep as the core allows (256 containers) overflows the 512 KB stack
    /// of a secondary thread in a debug build when each level takes a few stack frames.
    private enum Step {
        /// `bare`: the block is a paragraph of a tight list item, written without `<p>`.
        case block(Block, bare: Bool)
        case markup(String)
        /// Ends a list item or block quote: closes the raw HTML inside it, then writes `endTag`.
        case endContainer(endTag: String)
    }

    private mutating func writeTree(_ root: Block) {
        var steps: [Step] = [.block(root, bare: false)]
        while let step = steps.popLast() {
            switch step {
            case .block(let block, let bare):
                write(block, bare: bare, steps: &steps)
            case .markup(let markup):
                html += markup
            case .endContainer(let endTag):
                var sanitiser = sanitisers.removeLast()
                html += sanitiser.closeAll()
                blockedRemoteImages += sanitiser.blockedRemoteImages
                html += endTag
            }
        }
    }

    /// Writes a leaf block whole; for a container, writes its start tag and queues its children
    /// and end tag on `steps`.
    private mutating func write(_ block: Block, bare: Bool, steps: inout [Step]) {
        switch block.kind {
        case .heading(let level, let content, let headingIndex):
            let name = "h\(min(max(level, 1), 6))"
            html += "<" + name + " data-h=\"\(headingIndex - firstHeading)\" data-stop tabindex=\"-1\"" + position(block.line) + ">"
            writeInlines(content)
            html += "</" + name + ">"
        case .paragraph(let content):
            if bare {
                writeInlines(content)
            } else {
                html += "<p" + position(block.line) + ">"
                writeInlines(content)
                html += "</p>"
            }
        case .list(let ordered, let start, let isTight):
            let name = ordered ? "ol" : "ul"
            html += "<" + name + position(block.line)
            if ordered && start != 1 { html += " start=\"\(start)\"" }
            html += ">"
            steps.append(.markup("</" + name + ">"))
            steps += block.children.reversed().map { .block($0, bare: isTight) }
        case .listItem(let taskIndex):
            writeListItemStart(block, taskIndex: taskIndex)
            queueContained(block.children, bare: bare, endTag: "</li>", steps: &steps)
        case .blockQuote:
            html += "<blockquote" + position(block.line) + ">"
            queueContained(block.children, bare: false, endTag: "</blockquote>", steps: &steps)
        case .codeBlock(let language, let text):
            writeCode(language: language, text: text, line: block.line)
        case .table(let alignments):
            html += "<div class=\"table-wrap\"" + position(block.line) + "><table>"
            let header = block.children.filter { if case .tableRow(true) = $0.kind { true } else { false } }
            let body = block.children.filter { if case .tableRow(true) = $0.kind { false } else { true } }
            if !header.isEmpty {
                html += "<thead>"
                for row in header { writeRow(row, alignments: alignments) }
                html += "</thead>"
            }
            if !body.isEmpty {
                html += "<tbody>"
                for row in body { writeRow(row, alignments: alignments) }
                html += "</tbody>"
            }
            html += "</table></div>"
        case .tableRow, .tableCell:
            // The core puts rows only in a table and cells only in a row, and the table writes
            // both itself. Anywhere else a `<tr>` or `<td>` would be misplaced markup, so nothing
            // is written.
            assertionFailure("table row or cell outside a table")
        case .thematicBreak:
            html += "<hr" + position(block.line) + ">"
        case .html(let raw):
            html += sanitisers[sanitisers.count - 1].sanitise(raw)
        }
    }

    /// Queues the children of a list item or block quote. Raw HTML among them gets a sanitiser of
    /// its own, closed before the container's end tag, as the browser would close it there.
    private mutating func queueContained(_ children: [Block], bare: Bool, endTag: String, steps: inout [Step]) {
        sanitisers.append(HTMLSanitiser(allowRemoteImages: options.allowRemoteImages))
        steps.append(.endContainer(endTag: endTag))
        steps += children.reversed().map { .block($0, bare: bare) }
    }

    private mutating func writeListItemStart(_ item: Block, taskIndex: Int?) {
        guard let taskIndex else {
            html += "<li" + position(item.line) + ">"
            return
        }
        html += "<li class=\"task\"" + position(item.line) + "><input type=\"checkbox\""
        // An index the document has no task for cannot be ticked or reached.
        let exists = document.tasks.indices.contains(taskIndex)
        if exists { html += " data-t=\"\(taskIndex - firstTask)\" data-stop" }
        html += " aria-label=\"" + HTMLEscape.attribute(Self.taskLabel(item)) + "\""
        if exists && document.tasks[taskIndex].isChecked { html += " checked" }
        if !exists || !options.tasksEnabled { html += " disabled" }
        html += ">"
    }

    /// The item's first paragraph as plain text, at most `taskLabelLimit` characters.
    private static func taskLabel(_ item: Block) -> String {
        for child in item.children {
            if case .paragraph(let content) = child.kind {
                return String(content.plainText.prefix(taskLabelLimit))
            }
        }
        return ""
    }

    private mutating func writeRow(_ row: Block, alignments: [ColumnAlignment]) {
        let isHeader = if case .tableRow(true) = row.kind { true } else { false }
        let name = isHeader ? "th" : "td"
        html += "<tr" + position(row.line) + ">"
        for (column, cell) in row.children.enumerated() {
            html += "<" + name
            switch column < alignments.count ? alignments[column] : .none {
            case .left: html += " class=\"al-left\""
            case .center: html += " class=\"al-center\""
            case .right: html += " class=\"al-right\""
            case .none: break
            }
            html += ">"
            if case .tableCell(let content) = cell.kind {
                writeInlines(content)
            }
            html += "</" + name + ">"
        }
        html += "</tr>"
    }

    private mutating func writeInlines(_ content: [Inline]) {
        InlineHTML.write(
            content, allowRemoteImages: options.allowRemoteImages, into: &html,
            blockedRemoteImages: &blockedRemoteImages)
    }

    // MARK: Code

    private mutating func writeCode(language: String?, text: String, line blockLine: Int) {
        html += "<div class=\"code\"" + position(blockLine)
            + "><button type=\"button\" class=\"copy\">Copy</button><pre><code"
        let canonical = language.flatMap(Highlighter.canonicalLanguage(for:))
        if let canonical { html += " data-lang=\"" + HTMLEscape.attribute(canonical) + "\"" }
        html += ">"
        if let canonical {
            let key = CodeKey(language: canonical, text: text)
            if let tokens = options.highlights(key) {
                writeTokens(tokens, text: text)
            } else {
                html += HTMLEscape.text(text)
                if wantedSet.insert(key).inserted { wantedHighlights.append(key) }
            }
        } else {
            html += HTMLEscape.text(text)
        }
        html += "</code></pre></div>"
    }

    /// The tokens colour the code only when their text joined is the code, scalar for scalar
    /// (`==` on String is canonical equivalence, which would accept a different spelling).
    private mutating func writeTokens(_ tokens: [HighlightToken], text: String) {
        guard tokens.map(\.text).joined().unicodeScalars.elementsEqual(text.unicodeScalars) else {
            ChunkWriter.log.debug("Ignored highlight tokens that do not spell their code block")
            html += HTMLEscape.text(text)
            return
        }
        for token in tokens {
            let suffix = token.kind.map(HTMLRenderer.tokenClassSuffix) ?? ""
            if suffix.isEmpty {
                html += HTMLEscape.text(token.text)
            } else {
                html += "<span class=\"tok-" + suffix + "\">" + HTMLEscape.text(token.text) + "</span>"
            }
        }
    }
}
