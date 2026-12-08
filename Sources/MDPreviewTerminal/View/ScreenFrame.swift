import Foundation
import MDPreviewCore

/// Composes what the screen shows: the visible slice of the document with its gutter, any
/// overlay, and the status bar. Pure: no input or output.
enum ScreenFrame {
    static let focusGutter = "> "
    static let plainGutter = "  "
    static let focusStyle = Style(isBold: true)
    static let statusStyle = Style(isReversed: true)
    static let matchStyle = Style(isReversed: true)
    static let selectionStyle = Style(isReversed: true)
    static let choiceStyle = Style(isBold: true, isReversed: true)
    static let linkFocusStyle = Style(isReversed: true)
    /// Put at the left end of the status bar when it shows only the title and there is room.
    static let helpHint = " ? help "

    /// Exactly `size.rows` lines, each at most `size.columns` cells wide.
    static func compose(state: ViewState, document: Document, layout: LaidOutDocument,
                        title: String, canTick: Bool) -> [StyledLine] {
        let rows = max(state.size.rows, 0)
        let columns = max(state.size.columns, 0)
        guard rows > 0 else { return [] }
        var lines = (0..<state.viewportHeight).map { row in
            documentRow(state.top + row, state: state, layout: layout)
        }
        switch state.mode {
        case .outline(let selected):
            drawOutline(selected: selected, document: document, on: &lines, columns: columns, rows: rows)
        case .copyChoice(let blocks):
            drawChoiceLetters(blocks, state: state, layout: layout, on: &lines, columns: columns)
        case .help(let firstRow):
            drawHelp(firstRow: firstRow, on: &lines, columns: columns, rows: rows)
        case .reading, .search:
            break
        }
        lines.append(statusBar(state: state, document: document, layout: layout, title: title,
                               canTick: canTick, columns: columns))
        return lines.map { $0.truncated(to: columns) }
    }

    // MARK: Document

    private static func documentRow(_ index: Int, state: ViewState, layout: LaidOutDocument) -> StyledLine {
        guard layout.lines.indices.contains(index) else { return StyledLine(spans: []) }
        let line = layout.lines[index]
        var content = line.content
        if let ordinal = state.linkFocus?.ordinal {
            content.spans = content.spans.map { span in
                span.style.linkOrdinal == ordinal ? Span(text: span.text, style: span.style.adding(linkFocusStyle)) : span
            }
        }
        if let searchText = state.activeSearchText {
            content = highlighting(searchText, in: content)
        }
        if line.scrollsSideways {
            content = content.droppingFirst(state.sideways)
        }
        let isFocused = line.stop != nil && line.stop == state.focus
        let spans = [Span(text: isFocused ? focusGutter : plainGutter, style: .plain)] + content.spans
        return StyledLine(spans: isFocused ? spans.map { Span(text: $0.text, style: $0.style.adding(focusStyle)) } : spans)
    }

    /// The line with every match of `text` reversed.
    static func highlighting(_ text: String, in line: StyledLine) -> StyledLine {
        let plain = line.plainText
        let matches = TextSearch.ranges(of: text, in: plain).map { range in
            plain.distance(from: plain.startIndex, to: range.lowerBound)
                ..< plain.distance(from: plain.startIndex, to: range.upperBound)
        }
        guard !matches.isEmpty else { return line }
        // Walk the joined text, so a character whose scalars straddle two spans counts once, as
        // it does in the match offsets. It takes the style of the span its first scalar is in.
        var spanEnds: [Int] = []
        var scalarCount = 0
        for span in line.spans {
            scalarCount += span.text.unicodeScalars.count
            spanEnds.append(scalarCount)
        }
        var characters: [StyledCharacter] = []
        var spanIndex = 0
        var scalarOffset = 0
        for (offset, character) in plain.enumerated() {
            while spanIndex < spanEnds.count - 1, scalarOffset >= spanEnds[spanIndex] { spanIndex += 1 }
            scalarOffset += character.unicodeScalars.count
            let style = line.spans[spanIndex].style
            let isMatch = matches.contains { $0.contains(offset) }
            characters.append(StyledCharacter(character: character, style: isMatch ? style.adding(matchStyle) : style))
        }
        return InlineLayout.styledLine(characters)
    }

    // MARK: Status bar

    private static func statusBar(state: ViewState, document: Document, layout: LaidOutDocument,
                                  title: String, canTick: Bool, columns: Int) -> StyledLine {
        var left: String
        var keepsEnd = false
        var offersHint = false
        var isTyping = false
        if case .search(let text) = state.mode {
            isTyping = true
            left = " /" + displayable(text)
            keepsEnd = true
        } else if let notice = state.notice {
            left = " " + displayable(notice)
        } else if let heading = state.sectionHeading(in: document, layout: layout) {
            left = " " + displayable(title) + " › " + displayable(heading.text)
        } else {
            left = " " + displayable(title)
            offersHint = state.mode == .reading && state.searchText == nil
        }

        let percent = "\(percentage(state: state, layout: layout))%"
        let readOnly = canTick ? "" : " read-only"
        let progress = document.progress
        let count = progress.total > 0 ? "\(progress.done)/\(progress.total) done  " : ""
        // The match count belongs to the active search, not to one being typed.
        let matches = isTyping ? "" : state.matchStatus(in: layout).map { $0 + "  " } ?? ""
        // Dropped in this order as the width shrinks: the left part, the match count, the task
        // count, read-only.
        let candidates = [count + matches + percent + readOnly + " ", count + percent + readOnly + " ",
                          percent + readOnly + " ", percent + " "]
        let right = candidates.first { $0.displayWidth <= columns } ?? candidates[candidates.count - 1]

        let room = columns - right.displayWidth - 1
        // The hint only when the title still fits whole beside it.
        if offersHint, (helpHint + left).displayWidth <= room { left = helpHint + left }
        let shownLeft = left.displayWidth <= room ? left : (keepsEnd ? truncatingStart(left, to: room) : truncatingEnd(left, to: room))
        let padding = max(columns - shownLeft.displayWidth - right.displayWidth, 0)
        let text = shownLeft + String(repeating: " ", count: padding) + right
        return StyledLine(spans: [Span(text: text, style: statusStyle)])
    }

    /// 100 when the document fits or its last line is visible; otherwise how far the top has
    /// come through the scrollable range, rounded down.
    static func percentage(state: ViewState, layout: LaidOutDocument) -> Int {
        let height = state.viewportHeight
        let count = layout.lines.count
        guard count > height, state.top + height < count else { return 100 }
        return max(state.top, 0) * 100 / (count - height)
    }

    // MARK: Outline

    private static func drawOutline(selected: Int, document: Document, on lines: inout [StyledLine],
                                    columns: Int, rows: Int) {
        let headings = document.headings
        let maximumWidth = columns - 2
        let maximumHeight = min(rows - 2, lines.count)
        // Borders, one padding cell each side and at least one cell of text.
        guard !headings.isEmpty, maximumWidth >= 5, maximumHeight >= 3 else { return }

        let entries = headings.map { heading in
            let label = String(repeating: " ", count: 2 * max(heading.level - 1, 0)) + displayable(heading.text)
            let count: String? = heading.rolledUpTasks.isEmpty ? nil : {
                let progress = document.progress(in: heading.rolledUpTasks)
                return "\(progress.done)/\(progress.total)"
            }()
            return (label: label, count: count)
        }
        let naturalWidth = entries.map { $0.label.displayWidth + ($0.count.map { 2 + $0.displayWidth } ?? 0) }.max() ?? 0
        let width = min(naturalWidth + 4, maximumWidth)
        let height = min(entries.count + 2, maximumHeight)
        let textWidth = width - 4
        let visibleCount = height - 2
        let selected = min(max(selected, 0), entries.count - 1)
        let firstShown = min(max(selected - visibleCount / 2, 0), entries.count - visibleCount)

        let boxRows = (firstShown..<(firstShown + visibleCount)).map { index in
            (text: entryText(entries[index], width: textWidth), style: index == selected ? selectionStyle : Style.plain)
        }
        drawBox(boxRows, width: width, on: &lines, columns: columns)
    }

    /// A bordered box `width` cells wide, centred on the document rows, holding `rows` of text
    /// each `width - 4` cells wide, with a padding cell either side. The caller makes sure it fits.
    private static func drawBox(_ rows: [(text: String, style: Style)], width: Int,
                                on lines: inout [StyledLine], columns: Int) {
        var box = [StyledLine(spans: [Span(text: "┌" + String(repeating: "─", count: width - 2) + "┐", style: .plain)])]
        for row in rows {
            box.append(StyledLine(spans: [
                Span(text: "│", style: .plain),
                Span(text: " " + row.text + " ", style: row.style),
                Span(text: "│", style: .plain),
            ]))
        }
        box.append(StyledLine(spans: [Span(text: "└" + String(repeating: "─", count: width - 2) + "┘", style: .plain)]))

        let firstRow = (lines.count - box.count + 1) / 2
        let column = (columns - width) / 2
        for (offset, boxRow) in box.enumerated() {
            lines[firstRow + offset] = overlay(boxRow, on: lines[firstRow + offset], at: column)
        }
    }

    /// The label, padded or cut with `…`, and the count right-aligned, exactly `width` cells.
    private static func entryText(_ entry: (label: String, count: String?), width: Int) -> String {
        var labelWidth = width
        var suffix = ""
        if let count = entry.count, count.displayWidth + 2 <= width {
            labelWidth = width - count.displayWidth - 1
            suffix = " " + count
        }
        let label = truncatingEnd(entry.label, to: labelWidth)
        return label + String(repeating: " ", count: max(labelWidth - label.displayWidth, 0)) + suffix
    }

    // MARK: Help

    /// The keys box, in the outline's style: each entry's keys in a column, then what they do,
    /// cut with `…` when the box is narrower than the longest. Scrolled so the entry at
    /// `firstRow` (limited to what the terminal allows) is the first shown.
    private static func drawHelp(firstRow: Int, on lines: inout [StyledLine], columns: Int, rows: Int) {
        let entries = KeyHelp.entries
        let shownCount = KeyHelp.shownCount(rows: rows)
        let maximumWidth = columns - 2
        // As for the outline: borders, one padding cell each side and at least one cell of text.
        guard shownCount > 0, maximumWidth >= 5, lines.count >= shownCount + 2 else { return }

        let keysWidth = entries.map(\.keys.displayWidth).max() ?? 0
        let texts = entries.map { entry in
            entry.keys + String(repeating: " ", count: keysWidth - entry.keys.displayWidth) + "  " + entry.action
        }
        let width = min((texts.map(\.displayWidth).max() ?? 0) + 4, maximumWidth)
        let textWidth = width - 4
        let first = min(max(firstRow, 0), KeyHelp.lastFirstRow(rows: rows))
        let shown = texts[first..<(first + shownCount)].map { text in
            let cut = truncatingEnd(text, to: textWidth)
            return (text: cut + String(repeating: " ", count: max(textWidth - cut.displayWidth, 0)), style: Style.plain)
        }
        drawBox(shown, width: width, on: &lines, columns: columns)
    }

    // MARK: Copy choice

    private static func drawChoiceLetters(_ blocks: [Int], state: ViewState, layout: LaidOutDocument,
                                          on lines: inout [StyledLine], columns: Int) {
        let rightEdge = min(columns, LayoutOptions.gutterWidth + LayoutOptions.maximumContentWidth)
        let visible = state.visibleLines(in: layout)
        for (letter, block) in zip(ViewState.choiceLetters, blocks) {
            guard let index = visible.first(where: { layout.lines[$0].codeBlock == block }) else { continue }
            let label = StyledLine(spans: [Span(text: "[\(letter)]", style: choiceStyle)])
            let row = index - state.top
            guard lines.indices.contains(row) else { continue }
            lines[row] = overlay(label, on: lines[row], at: max(rightEdge - label.displayWidth, 0))
        }
    }

    // MARK: Helpers

    /// `top` drawn over `line` starting at `column`, padding the line with spaces if short.
    private static func overlay(_ top: StyledLine, on line: StyledLine, at column: Int) -> StyledLine {
        let before = line.truncated(to: column)
        var spans = before.spans
        let gap = column - before.displayWidth
        if gap > 0 { spans.append(Span(text: String(repeating: " ", count: gap), style: .plain)) }
        spans += top.spans
        spans += line.droppingFirst(column + top.displayWidth).spans
        return StyledLine(spans: spans)
    }

    /// Document or file text made safe for one row: controls neutralised, line breaks as spaces.
    private static func displayable(_ text: String) -> String {
        Sanitiser.clean(text).replacingOccurrences(of: "\n", with: " ")
    }

    /// The text cut to `width` cells, ending in `…` when cut.
    private static func truncatingEnd(_ text: String, to width: Int) -> String {
        guard text.displayWidth > width else { return text }
        guard width > 0 else { return "" }
        return StyledLine(spans: [Span(text: text, style: .plain)]).truncated(to: width - 1).plainText + "…"
    }

    /// The text cut to its last `width` cells, starting with `…` when cut.
    private static func truncatingStart(_ text: String, to width: Int) -> String {
        guard text.displayWidth > width else { return text }
        guard width > 0 else { return "" }
        let line = StyledLine(spans: [Span(text: text, style: .plain)])
        return "…" + line.droppingFirst(text.displayWidth - (width - 1)).plainText
    }
}
