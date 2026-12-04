import MDPreviewCore

/// Lays out a document's blocks as styled lines for a given width. Pure: no input or output.
enum DocumentLayout {
    /// `highlights` maps code block indices to their tokens. A block's tokens colour its code\n    /// only when their text joined is exactly the block's text; otherwise the code stays plain.
    static func layOut(
        _ document: Document, options: LayoutOptions, highlights: [Int: [HighlightToken]] = [:]
    ) -> LaidOutDocument {
        let width = max(1, min(options.width, LayoutOptions.maximumContentWidth))
        var builder = LayoutBuilder(document: document, width: width, highlights: highlights)
        builder.layOut(document.blocks, separatedByBlankLines: true)
        return LaidOutDocument(lines: builder.lines, codeBlocks: builder.codeBlocks,
                               widestTableOverflow: builder.widestTableOverflow)
    }
}

/// A container drawn as a prefix on each of its lines: a list item's marker, a quote's bar or
/// a code block's bar.
private struct Frame {
    /// The prefix of the container's first line.
    var first: [Span]
    /// The prefix of every later line; the same width as `first`.
    var rest: [Span]
    /// The stop of a task item, carried by its first line.
    var stop: Stop?
    var hasStarted = false

    init(first: [Span], rest: [Span], stop: Stop? = nil) {
        self.first = first
        self.rest = rest
        self.stop = stop
    }

    init(both prefix: [Span]) {
        self.init(first: prefix, rest: prefix)
    }

    var width: Int { StyledLine(spans: rest).displayWidth }
}

private struct LayoutBuilder {
    private static let bullets = ["•", "◦", "▪"]

    let document: Document
    /// The content width, already limited to the maximum and at least 1.
    let width: Int
    /// Tokens by code block index.
    let highlights: [Int: [HighlightToken]]
    private(set) var lines: [RenderedLine] = []
    private(set) var codeBlocks: [CodeBlock] = []
    /// Cells the widest sideways-scrolling table, with its containers' prefix, exceeds the width by.
    private(set) var widestTableOverflow = 0
    private var tableCount = 0
    private var frames: [Frame] = []
    private var listDepth = 0
    /// The walk's pending steps; the next is last.
    private var steps: [Step] = []
    /// Set when a blank line is due before the next line: the number of containers the blank
    /// line shares with both the block above and the block below it.
    private var pendingBlankDepth: Int?

    init(document: Document, width: Int, highlights: [Int: [HighlightToken]]) {
        self.document = document
        self.width = width
        self.highlights = highlights
    }

    /// Cells left for content inside the open containers; at least 1.
    private var availableWidth: Int {
        max(1, width - frames.reduce(0) { $0 + $1.width })
    }

    // MARK: Blocks

    /// A step of the walk over the blocks. The walk keeps its own stack rather than recursing,
    /// so nesting as deep as the core allows cannot exhaust the thread's stack.
    private enum Step {
        case block(Block)
        case openItem(Block, ordered: Bool, number: Int, numberWidth: Int)
        case closeItem(line: Int)
        case closeQuote(line: Int)
        case blankLine
    }

    mutating func layOut(_ blocks: [Block], separatedByBlankLines: Bool) {
        schedule(blocks, separatedByBlankLines: separatedByBlankLines)
        while let step = steps.popLast() {
            perform(step)
        }
    }

    /// Queues the steps to lay out `blocks` next, before anything already queued.
    private mutating func schedule(_ blocks: [Block], separatedByBlankLines: Bool, then last: [Step] = []) {
        var upcoming: [Step] = []
        for block in blocks {
            upcoming.append(.block(block))
            if separatedByBlankLines { upcoming.append(.blankLine) }
        }
        steps += (upcoming + last).reversed()
    }

    private mutating func perform(_ step: Step) {
        switch step {
        case .block(let block):
            layOut(block)
        case .openItem(let item, let ordered, let number, let numberWidth):
            frames.append(itemFrame(item, ordered: ordered, number: number, numberWidth: numberWidth))
            listDepth += 1
        case .closeItem(let line):
            listDepth -= 1
            closeFrame(line: line)
        case .closeQuote(let line):
            closeFrame(line: line)
        case .blankLine:
            requestBlankLine()
        }
    }

    private mutating func layOut(_ block: Block) {
        let line = sourceLine(block)
        switch block.kind {
        case .heading(let level, let content, let headingIndex):
            layOutHeading(level: level, content: content, stop: .heading(headingIndex), line: line)
        case .paragraph(let content):
            for row in InlineLayout.rows(content, style: .plain) {
                for wrapped in InlineLayout.wrap(row, width: availableWidth) {
                    emit(wrapped, line: line)
                }
            }
        case .list(let ordered, let start, let isTight):
            scheduleList(block.children, ordered: ordered, start: start, isTight: isTight)
        case .blockQuote:
            frames.append(Frame(both: [Span(text: "│ ", style: Palette.quoteBar)]))
            schedule(block.children, separatedByBlankLines: true, then: [.closeQuote(line: line)])
        case .codeBlock(let language, let text):
            layOutCode(language: language, text: text, line: line)
        case .table(let alignments):
            layOutTable(block.children, alignments: alignments)
        case .thematicBreak:
            let rule = String(repeating: "─", count: availableWidth)
            emit(StyledLine(spans: [Span(text: rule, style: Palette.rule)]), line: line)
        case .html(let html):
            for row in InlineLayout.rows(verbatim: html, style: Palette.htmlText) {
                for wrapped in InlineLayout.wrap(row, width: availableWidth) {
                    emit(wrapped, line: line)
                }
            }
        case .listItem, .tableRow, .tableCell:
            // Only found inside a list or a table, which lay them out themselves.
            schedule(block.children, separatedByBlankLines: true)
        }
    }

    private mutating func layOutHeading(level: Int, content: [Inline], stop: Stop, line: Int) {
        let style = Palette.heading(level: level)
        var wrapped: [StyledLine] = []
        for row in InlineLayout.rows(content, style: style) {
            wrapped += InlineLayout.wrap(row, width: availableWidth)
        }
        for (index, text) in wrapped.enumerated() {
            emit(text, line: line, stop: index == 0 ? stop : nil)
        }
        let ruleCharacter = switch level {
        case 1: "═"
        case 2: "─"
        default: ""
        }
        let ruleWidth = min(wrapped.map(\.displayWidth).max() ?? 0, availableWidth)
        if !ruleCharacter.isEmpty, ruleWidth > 0 {
            let rule = String(repeating: ruleCharacter, count: ruleWidth)
            emit(StyledLine(spans: [Span(text: rule, style: style)]), line: line)
        }
    }

    /// Queues each item: its marker frame, its children (separated by blank lines only in a
    /// loose list), then the frame's close.
    private mutating func scheduleList(_ items: [Block], ordered: Bool, start: Int, isTight: Bool) {
        let numberWidth = String(start + max(items.count - 1, 0)).count + 1
        var upcoming: [Step] = []
        for (position, item) in items.enumerated() {
            upcoming.append(.openItem(item, ordered: ordered, number: start + position, numberWidth: numberWidth))
            var children: [Step] = []
            for child in item.children {
                children.append(.block(child))
                if !isTight { children.append(.blankLine) }
            }
            upcoming += children
            upcoming.append(.closeItem(line: item.line))
            if !isTight { upcoming.append(.blankLine) }
        }
        steps += upcoming.reversed()
    }

    private func itemFrame(_ item: Block, ordered: Bool, number: Int, numberWidth: Int) -> Frame {
        if case .listItem(let taskIndex?) = item.kind, document.tasks.indices.contains(taskIndex) {
            let isChecked = document.tasks[taskIndex].isChecked
            let mark = Span(text: isChecked ? "[x]" : "[ ]", style: isChecked ? Palette.taskDone : Palette.taskOpen)
            return Frame(first: [mark, Span(text: " ", style: .plain)],
                         rest: [Span(text: "    ", style: .plain)], stop: .task(taskIndex))
        }
        let marker = ordered ? "\(number)." : Self.bullets[listDepth % Self.bullets.count]
        let padding = ordered ? String(repeating: " ", count: max(numberWidth - marker.count, 0)) : ""
        let markerWidth = padding.count + marker.count
        return Frame(
            first: [Span(text: padding, style: .plain), Span(text: marker, style: Palette.listMarker),
                    Span(text: " ", style: .plain)].filter { !$0.text.isEmpty },
            rest: [Span(text: String(repeating: " ", count: markerWidth + 1), style: .plain)]
        )
    }

    private mutating func layOutCode(language: String?, text: String, line: Int) {
        let index = codeBlocks.count
        codeBlocks.append(CodeBlock(language: language, text: text))
        frames.append(Frame(both: [Span(text: "│ ", style: Palette.codeBar)]))
        let rows: [[StyledCharacter]]
        if let tokens = highlights[index], tokens.map(\.text).joined() == text {
            rows = InlineLayout.rows(verbatim: tokens.map { ($0.text, Palette.token(kind: $0.kind)) })
        } else {
            rows = InlineLayout.rows(verbatim: text, style: .plain)
        }
        for row in rows {
            for wrapped in InlineLayout.hardWrap(row, width: availableWidth) {
                emit(wrapped, line: line, codeBlock: index)
            }
        }
        frames.removeLast()
    }

    /// Draws a table in the width left inside the open containers. A table too wide for that
    /// width keeps its containers' whole prefix and is not cut: the view scrolls it sideways.
    private mutating func layOutTable(_ rows: [Block], alignments: [ColumnAlignment]) {
        let index = tableCount
        tableCount += 1
        let table = TableLayout.layOut(rows, alignments: alignments, available: availableWidth)
        for tableLine in table.lines {
            let line = max(tableLine.sourceLine, lines.last?.sourceLine ?? tableLine.sourceLine)
            emit(tableLine.content, line: line, table: index, scrollsSideways: table.scrollsSideways)
            if table.scrollsSideways, let drawn = lines.last {
                widestTableOverflow = max(widestTableOverflow, drawn.content.displayWidth - width)
            }
        }
    }

    /// Ends the innermost container. One that drew nothing still shows its prefix once, so an
    /// empty list item keeps its marker and an empty quote its bar.
    private mutating func closeFrame(line: Int) {
        if let last = frames.last, !last.hasStarted {
            emit(StyledLine(spans: []), line: max(line, lines.last?.sourceLine ?? line))
        }
        frames.removeLast()
    }

    // MARK: Lines

    /// The block's line, raised to the last line emitted so `sourceLine` never decreases
    /// (the core gives blocks with no text of their own an approximate line).
    private func sourceLine(_ block: Block) -> Int {
        max(block.line, lines.last?.sourceLine ?? block.line)
    }

    private mutating func requestBlankLine() {
        pendingBlankDepth = min(pendingBlankDepth ?? frames.count, frames.count)
    }

    /// Adds a line inside the open containers, after any blank line that is due.
    private mutating func emit(
        _ content: StyledLine, line: Int, stop: Stop? = nil, codeBlock: Int? = nil, table: Int? = nil,
        scrollsSideways: Bool = false
    ) {
        emitPendingBlankLine()
        // A line carries one stop. When a task item's first line would carry another (a nested
        // task or a heading as its first content), the item's marker gets a line of its own.
        while let outer = frames.firstIndex(where: { !$0.hasStarted && $0.stop != nil }),
              stop != nil || frames[(outer + 1)...].contains(where: { !$0.hasStarted && $0.stop != nil }) {
            let markerLine = fit(prefix: prefixAndStartFrames(through: outer), content: StyledLine(spans: []))
            append(markerLine, line: line, stop: frames[outer].stop)
        }
        let frameStop = frames.first { !$0.hasStarted && $0.stop != nil }?.stop
        let prefix = prefixAndStartFrames(through: frames.count - 1)
        // A sideways-scrolling line is wider than the pane by design; the view shifts and cuts it.
        let shown = scrollsSideways
            ? StyledLine(spans: prefix.spans + content.spans)
            : fit(prefix: prefix, content: content)
        append(shown, line: line, stop: stop ?? frameStop, codeBlock: codeBlock, table: table,
               scrollsSideways: scrollsSideways)
    }

    /// The prefix of the containers up to `last`, marking them started.
    private mutating func prefixAndStartFrames(through last: Int) -> StyledLine {
        var spans: [Span] = []
        for index in frames.indices where index <= last {
            spans += frames[index].hasStarted ? frames[index].rest : frames[index].first
            frames[index].hasStarted = true
        }
        return StyledLine(spans: spans)
    }

    /// The prefix and content, with the prefix cut short if together they exceed the width.
    /// Content is never cut: it was wrapped to at least one cell.
    private func fit(prefix: StyledLine, content: StyledLine) -> StyledLine {
        let room = width - content.displayWidth
        let shownPrefix = prefix.displayWidth > room ? prefix.truncated(to: room) : prefix
        return StyledLine(spans: shownPrefix.spans + content.spans)
    }

    private mutating func emitPendingBlankLine() {
        guard let depth = pendingBlankDepth else { return }
        pendingBlankDepth = nil
        guard let previous = lines.last else { return }
        var spans = frames.prefix(depth).flatMap(\.rest)
        // Only the bars of shared quotes show; trailing spaces are dropped.
        while let last = spans.indices.last {
            while spans[last].text.last == " " { spans[last].text.removeLast() }
            guard spans[last].text.isEmpty else { break }
            spans.removeLast()
        }
        append(StyledLine(spans: spans).truncated(to: width), line: previous.sourceLine)
    }

    private mutating func append(
        _ content: StyledLine, line: Int, stop: Stop? = nil, codeBlock: Int? = nil, table: Int? = nil,
        scrollsSideways: Bool = false
    ) {
        lines.append(RenderedLine(content: content, sourceLine: line, stop: stop, codeBlock: codeBlock,
                                  table: table, scrollsSideways: scrollsSideways))
    }
}
