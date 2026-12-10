import MDPreviewCore

/// Fits a table's columns to the space available and draws it with light box-drawing borders.
///
/// A table that fits is drawn in the width given, its widest columns narrowed first and its cells
/// wrapped inside them. One that cannot fit even with every column at its minimum keeps its
/// natural column widths, capped at `sidewaysColumnCap` cells, and is scrolled sideways by the
/// view instead.
enum TableLayout {
    static let minimumColumnWidth = 8
    /// The widest a column of a sideways-scrolling table grows; wider cells wrap.
    static let sidewaysColumnCap = 40

    /// One drawn line of a table and the source line of the row it belongs to.
    struct Line: Sendable, Equatable {
        var content: StyledLine
        var sourceLine: Int
    }

    struct LaidOutTable: Sendable, Equatable {
        var lines: [Line]
        /// True when the table is too wide for the width it was given.
        var scrollsSideways: Bool
    }

    /// Column widths that fit `available` cells, or nil when the table must scroll sideways.
    ///
    /// Takes from the widest columns first, never narrowing a column below the smaller of its
    /// natural width and `minimumColumnWidth`. Columns of equal width narrow together; when the
    /// cells to remove cannot be shared evenly, the later columns give up the extra cell.
    static func fit(naturalWidths: [Int], available: Int) -> [Int]? {
        guard !naturalWidths.isEmpty else { return [] }
        var widths = naturalWidths
        var excess = widths.reduce(0, +) - available
        guard excess > 0 else { return widths }
        let floors = naturalWidths.map { min($0, minimumColumnWidth) }
        guard floors.reduce(0, +) <= available else { return nil }
        // Each round narrows the widest columns together down to the next width that matters:
        // the next widest column still above its floor, or the highest floor among them. This
        // removes in bulk exactly what narrowing one cell at a time would.
        while excess > 0 {
            let shrinkable = widths.indices.filter { widths[$0] > floors[$0] }
            guard let widest = shrinkable.map({ widths[$0] }).max() else { return nil }
            let group = shrinkable.filter { widths[$0] == widest }
            let nextWidth = shrinkable.map { widths[$0] }.filter { $0 < widest }.max() ?? 0
            let target = max(nextWidth, group.map { floors[$0] }.max() ?? 0)
            let roundCost = group.count * (widest - target)
            if roundCost <= excess {
                for index in group { widths[index] = target }
                excess -= roundCost
            } else {
                let wholeCells = excess / group.count
                let extraColumns = excess % group.count
                for (position, index) in group.enumerated() {
                    widths[index] -= wholeCells + (position >= group.count - extraColumns ? 1 : 0)
                }
                excess = 0
            }
        }
        return widths
    }

    /// Lays out a table's rows in `available` cells.
    ///
    /// `rows` are the table's `tableRow` blocks. Rows with fewer cells than the table has
    /// columns are padded with empty cells. Header rows are bold and separated from the body by
    /// a rule; a table with no body rows has no rule. `options` is passed to the cells'
    /// inline layout; its width is not used. The cells' links are appended to `links`, row by
    /// row and cell by cell (see `InlineLayout.rows`).
    static func layOut(
        _ rows: [Block], alignments: [ColumnAlignment], available: Int, options: LayoutOptions,
        links: inout [String]
    ) -> LaidOutTable {
        var parsed: [ParsedRow] = []
        for row in rows {
            if let row = ParsedRow(row, options: options, links: &links) { parsed.append(row) }
        }
        let columnCount = max(alignments.count, parsed.map(\.cells.count).max() ?? 0)
        guard columnCount > 0, let first = parsed.first, let last = parsed.last else {
            return LaidOutTable(lines: [], scrollsSideways: false)
        }
        var naturalWidths = Array(repeating: 1, count: columnCount)
        for row in parsed {
            for (column, cell) in row.cells.enumerated() {
                // Measured as wrapping will draw it, so a cell starting with a lone mark that
                // gets a dotted circle still fits its column on one row.
                for line in cell {
                    naturalWidths[column] = max(naturalWidths[column], cellCount(InlineLayout.startingLine(line)))
                }
            }
        }
        // Each column has a cell of padding either side, and there is a border between and
        // around the columns.
        let cellsAvailable = available - 3 * columnCount - 1
        let fitted = fit(naturalWidths: naturalWidths, available: cellsAvailable)
        let widths = fitted ?? naturalWidths.map { min($0, sidewaysColumnCap) }
        let columnAlignments = (0..<columnCount).map { alignments.indices.contains($0) ? alignments[$0] : .none }

        var lines = [Line(content: rule("┌", "┬", "┐", widths: widths), sourceLine: first.line)]
        for (index, row) in parsed.enumerated() {
            for content in rowLines(row.cells, widths: widths, alignments: columnAlignments) {
                lines.append(Line(content: content, sourceLine: row.line))
            }
            let isLastHeaderRow = row.isHeader && index + 1 < parsed.count && !parsed[index + 1].isHeader
            if isLastHeaderRow {
                lines.append(Line(content: rule("├", "┼", "┤", widths: widths), sourceLine: row.line))
            }
        }
        lines.append(Line(content: rule("└", "┴", "┘", widths: widths), sourceLine: last.line))
        return LaidOutTable(lines: lines, scrollsSideways: fitted == nil)
    }

    // MARK: Drawing

    /// A row's cells, each one row of characters per hard break.
    private struct ParsedRow {
        var isHeader: Bool
        var line: Int
        var cells: [[[StyledCharacter]]]

        init?(_ block: Block, options: LayoutOptions, links: inout [String]) {
            guard case .tableRow(let isHeader) = block.kind else { return nil }
            self.isHeader = isHeader
            line = block.line
            let style = isHeader ? Palette.tableHeader : .plain
            cells = []
            for cell in block.children {
                guard case .tableCell(let content) = cell.kind else { continue }
                cells.append(InlineLayout.rows(content, style: style, options: options, links: &links))
            }
        }
    }

    /// The lines of one row: every cell wrapped to its column, and the shorter cells padded
    /// with blank lines so the borders run unbroken.
    private static func rowLines(
        _ cells: [[[StyledCharacter]]], widths: [Int], alignments: [ColumnAlignment]
    ) -> [StyledLine] {
        let wrapped = widths.indices.map { column in
            (cells.indices.contains(column) ? cells[column] : [[]]).flatMap {
                InlineLayout.wrap($0, width: widths[column])
            }
        }
        let height = wrapped.map(\.count).max() ?? 1
        let border = Span(text: "│", style: Palette.rule)
        let padding = Span(text: " ", style: .plain)
        return (0..<height).map { lineIndex in
            var spans = [border]
            for column in widths.indices {
                let text = wrapped[column].indices.contains(lineIndex) ? wrapped[column][lineIndex] : StyledLine(spans: [])
                spans.append(padding)
                spans += aligned(text, width: widths[column], alignment: alignments[column]).spans
                spans += [padding, border]
            }
            return StyledLine(spans: spans)
        }
    }

    /// The line padded with spaces to `width` cells. A centred line's odd cell goes on the right.
    private static func aligned(_ line: StyledLine, width: Int, alignment: ColumnAlignment) -> StyledLine {
        let extra = max(width - line.displayWidth, 0)
        let leading = switch alignment {
        case .none, .left: 0
        case .center: extra / 2
        case .right: extra
        }
        let spaces = { (count: Int) in [Span(text: String(repeating: " ", count: count), style: .plain)] }
        return StyledLine(spans: (spaces(leading) + line.spans + spaces(extra - leading)).filter { !$0.text.isEmpty })
    }

    /// A horizontal border spanning every column and its padding.
    private static func rule(_ left: String, _ middle: String, _ right: String, widths: [Int]) -> StyledLine {
        let segments = widths.map { String(repeating: "─", count: $0 + 2) }
        return StyledLine(spans: [Span(text: left + segments.joined(separator: middle) + right, style: Palette.rule)])
    }

    private static func cellCount(_ characters: [StyledCharacter]) -> Int {
        characters.reduce(0) { $0 + $1.character.displayWidth }
    }
}
