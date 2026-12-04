import Foundation
import MDPreviewCore
import Testing
@testable import MDPreviewTerminal

@Suite("TableLayout")
struct TableLayoutTests {
    private static func lines(_ markdown: String, width: Int) -> [String] {
        snapshot(markdown, width: width).components(separatedBy: "\n")
    }

    // MARK: Fitting columns

    @Test func fitLeavesATableThatFitsUnchanged() {
        #expect(TableLayout.fit(naturalWidths: [5, 5, 5], available: 40) == [5, 5, 5])
    }

    @Test func fitShrinksOnlyTheWidestColumn() {
        #expect(TableLayout.fit(naturalWidths: [10, 40, 10], available: 50) == [10, 30, 10])
    }

    @Test func fitShrinksTheWidestColumnsTogether() {
        #expect(TableLayout.fit(naturalWidths: [30, 30, 4], available: 50) == [23, 23, 4])
    }

    @Test func fitGivesAnOddCellToTheEarlierColumn() {
        #expect(TableLayout.fit(naturalWidths: [30, 30, 4], available: 49) == [23, 22, 4])
    }

    @Test func fitMovesOnToTheNextWidestOnceTheWidestReachesIt() {
        #expect(TableLayout.fit(naturalWidths: [20, 12, 30], available: 36) == [12, 12, 12])
        #expect(TableLayout.fit(naturalWidths: [20, 12, 30], available: 35) == [12, 12, 11])
    }

    @Test func fitNeverShrinksAColumnBelowTheMinimum() {
        #expect(TableLayout.fit(naturalWidths: [20, 20, 20], available: 20) == nil)
        #expect(TableLayout.fit(naturalWidths: [20, 20, 20], available: 24) == [8, 8, 8])
        #expect(TableLayout.fit(naturalWidths: [6, 30], available: 20) == [6, 14])
    }

    @Test func fitNeverShrinksAColumnAlreadyNarrowerThanTheMinimum() {
        #expect(TableLayout.fit(naturalWidths: [6, 6], available: 10) == nil)
    }

    @Test func fitOfNoColumnsIsEmpty() {
        #expect(TableLayout.fit(naturalWidths: [], available: 40) == [])
        #expect(TableLayout.fit(naturalWidths: [], available: -3) == [])
    }

    @Test func fitHandlesHugeNaturalWidths() {
        #expect(TableLayout.fit(naturalWidths: [1_000_000, 900_000, 5], available: 60) == [28, 27, 5])
    }

    // MARK: Rendering

    @Test func tableIsDrawnWithBordersWrappedCellsAndAlignment() {
        let markdown = """
            | Name | Notes | Qty |
            |:-----|:-----:|----:|
            | Apple | A crisp red fruit that keeps well | 3 |
            | Kiwi | Brown | 12 |
            """
        #expect(Self.lines(markdown, width: 40) == [
            "┌───────┬────────────────────────┬─────┐",
            "│ Name  │         Notes          │ Qty │",
            "├───────┼────────────────────────┼─────┤",
            "│ Apple │ A crisp red fruit that │   3 │",
            "│       │       keeps well       │     │",
            "│ Kiwi  │         Brown          │  12 │",
            "└───────┴────────────────────────┴─────┘",
        ])
    }

    @Test func availableWidthIsTheContentWidthLessBordersAndPadding() {
        let markdown = "| aaaaaaaaaa | bbbbbbbbbb | cccccccccc |\n|---|---|---|"
        // Three columns of 10 cells: 30 cells of text, 4 separators and 6 cells of padding.
        #expect(Self.lines(markdown, width: 40)[1] == "│ aaaaaaaaaa │ bbbbbbbbbb │ cccccccccc │")
        #expect(Self.lines(markdown, width: 39) == [
            "┌────────────┬────────────┬───────────┐",
            "│ aaaaaaaaaa │ bbbbbbbbbb │ ccccccccc │",
            "│            │            │ c         │",
            "└────────────┴────────────┴───────────┘",
        ])
    }

    @Test func headerIsBoldBordersAreRuleColouredAndCellsKeepInlineStyles() {
        let markdown = "| a | `b` |\n|---|---|\n| `x` | [l](https://example.com/) |"
        #expect(styledSnapshot(markdown, width: 40) == """
            [brightBlack]┌───┬───┐[/]
            [brightBlack]│[/] [b]a[/] [brightBlack]│[/] [b,cyan]b[/] [brightBlack]│[/]
            [brightBlack]├───┼───┤[/]
            [brightBlack]│[/] [cyan]x[/] [brightBlack]│[/] [u,blue,link=https://example.com/]l[/] [brightBlack]│[/]
            [brightBlack]└───┴───┘[/]
            """)
    }

    @Test func naturalWidthCountsStyledTextWithoutItsMarkup() {
        let markdown = "| h |\n|---|\n| **bold** `code` [link](https://example.com/) |"
        #expect(Self.lines(markdown, width: 60)[3] == "│ bold code link │")
    }

    @Test func raggedRowsArePaddedWithEmptyCells() {
        let markdown = "| a | b | c |\n|---|---|---|\n| 1 |\n| 1 | 2 |"
        #expect(Self.lines(markdown, width: 40) == [
            "┌───┬───┬───┐",
            "│ a │ b │ c │",
            "├───┼───┼───┤",
            "│ 1 │   │   │",
            "│ 1 │ 2 │   │",
            "└───┴───┴───┘",
        ])
    }

    @Test func tableWithNoBodyRowsShowsOnlyItsHeader() {
        #expect(Self.lines("| a | bb |\n|---|---|", width: 40) == [
            "┌───┬────┐",
            "│ a │ bb │",
            "└───┴────┘",
        ])
    }

    @Test func emptyCellsAreOneCellWide() {
        #expect(Self.lines("| | a |\n|---|---|\n| | |", width: 40) == [
            "┌───┬───┐",
            "│   │ a │",
            "├───┼───┤",
            "│   │   │",
            "└───┴───┘",
        ])
    }

    @Test func wideAndJoinedCharactersKeepTheRightBorderAligned() {
        let markdown = """
            | Word | Emoji | Note |
            |------|:-----:|-----:|
            | 日本語 | 👨‍👩‍👧‍👦 | 日本語のテキストを表示する長い文 |
            | café | 🇦🇺🇳🇿 | ok |
            """
        for width in [40, 30, 24, 60] {
            let table = layOut(markdown, width: width).lines
            let tableWidth = table[0].content.displayWidth
            for line in table {
                #expect(line.content.displayWidth == tableWidth, "\(width): \(line.content.plainText)")
                #expect(["┐", "│", "┤", "┘"].contains(line.content.plainText.last.map { String($0) }),
                        "\(width): \(line.content.plainText)")
            }
        }
        // At 40 the note column shrinks from 32 cells to 19, so nine CJK characters fit a line.
        let wrapped = Self.lines(markdown, width: 40)
        #expect(wrapped[3] == "│ 日本語 │  👨‍👩‍👧‍👦   │  日本語のテキストを │")
        #expect(wrapped[4] == "│        │       │      表示する長い文 │")
    }

    // MARK: Tables that cannot fit

    private static let wideTable = """
        | h1 | h2 | h3 | h4 | h5 |
        |----|----|----|----|----|
        | one two three four five six seven eight nine ten eleven | eightchr | eightchr | eightchr | eightchr |
        """

    @Test func tableThatCannotFitKeepsNaturalWidthsCappedAndScrollsSideways() {
        let document = layOut(Self.wideTable, width: 40)
        // 40 + 4 × 8 cells of text, 6 separators and 10 cells of padding.
        #expect(document.lines.map(\.content.plainText) == [
            "┌" + String(repeating: "─", count: 42) + String(repeating: "┬──────────", count: 4) + "┐",
            "│ h1" + String(repeating: " ", count: 38) + " │ h2       │ h3       │ h4       │ h5       │",
            "├" + String(repeating: "─", count: 42) + String(repeating: "┼──────────", count: 4) + "┤",
            "│ one two three four five six seven eight  │ eightchr │ eightchr │ eightchr │ eightchr │",
            "│ nine ten eleven" + String(repeating: " ", count: 25) + " │          │          │          │          │",
            "└" + String(repeating: "─", count: 42) + String(repeating: "┴──────────", count: 4) + "┘",
        ])
        #expect(document.lines.allSatisfy { $0.scrollsSideways })
        #expect(document.lines.allSatisfy { $0.content.displayWidth == 88 })
        #expect(document.widestTableOverflow == 48)
    }

    @Test func tableThatFitsDoesNotScrollSideways() {
        let document = layOut("| a | b |\n|---|---|\n| c | d |", width: 40)
        #expect(document.lines.allSatisfy { !$0.scrollsSideways })
        #expect(document.widestTableOverflow == 0)
    }

    @Test func overflowIsThatOfTheWidestSidewaysTable() {
        let narrower = "| a | b | c | d | e |\n|---|---|---|---|---|\n| eightchr | eightchr | eightchr | eightchr | eightchr |"
        let document = layOut(narrower + "\n\ntext\n\n" + Self.wideTable + "\n\n" + narrower, width: 40)
        // The narrower table is 5 × 8 cells of text plus 16 cells of borders and padding: 56.
        #expect(document.lines.filter { $0.table == 0 }.allSatisfy { $0.content.displayWidth == 56 })
        #expect(document.widestTableOverflow == 48)
        #expect(document.lines.filter { $0.table == nil }.allSatisfy { !$0.scrollsSideways })
    }

    @Test func paneTooNarrowForAnyColumnScrollsSideways() {
        let document = layOut("| a | b |\n|---|---|\n| c | d |", width: 6)
        #expect(document.lines.map(\.content.plainText) == ["┌───┬───┐", "│ a │ b │", "├───┼───┤", "│ c │ d │", "└───┴───┘"])
        #expect(document.lines.allSatisfy { $0.scrollsSideways })
        #expect(document.widestTableOverflow == 3)
    }

    // MARK: Containers

    @Test func tableInAQuoteKeepsTheBarOnEveryLine() {
        #expect(Self.lines("> | a | b |\n> |---|---|\n> | c | d |", width: 40) == [
            "│ ┌───┬───┐",
            "│ │ a │ b │",
            "│ ├───┼───┤",
            "│ │ c │ d │",
            "│ └───┴───┘",
        ])
    }

    @Test func tableInAListItemIsIndentedUnderTheMarker() {
        #expect(Self.lines("- | a |\n  |---|\n  | b |", width: 40) == [
            "• ┌───┐",
            "  │ a │",
            "  ├───┤",
            "  │ b │",
            "  └───┘",
        ])
    }

    @Test func tableInAQuoteFitsTheWidthLeftAfterTheBar() {
        let markdown = "> | aaaaaaaaaa | bbbbbbbbbb |\n> |---|---|"
        // Two columns of 10 need 27 cells; with the bar, 29.
        #expect(Self.lines(markdown, width: 29)[1] == "│ │ aaaaaaaaaa │ bbbbbbbbbb │")
        #expect(Self.lines(markdown, width: 28)[1] == "│ │ aaaaaaaaaa │ bbbbbbbbb │")
    }

    @Test func sidewaysTableInAQuoteKeepsItsWholePrefix() {
        let document = layOut("> " + Self.wideTable.replacing("\n", with: "\n> "), width: 40)
        #expect(document.lines.allSatisfy { $0.content.plainText.hasPrefix("│ ") })
        #expect(document.lines.allSatisfy { $0.content.displayWidth == 90 })
        #expect(document.widestTableOverflow == 50)
    }

    // MARK: Line metadata

    @Test func everyTableLineCarriesItsTableAndItsRowsSourceLine() {
        let markdown = "intro\n\n| a |\n|---|\n| b |\n| c |\n\n| d |\n|---|"
        let document = layOut(markdown, width: 40)
        #expect(document.lines.map(\.table) == [nil, nil, 0, 0, 0, 0, 0, 0, nil, 1, 1, 1])
        #expect(document.lines.map(\.sourceLine) == [1, 1, 3, 3, 3, 5, 6, 6, 6, 8, 8, 8])
    }

    // MARK: Safety

    @Test(arguments: Array(1...10))
    func narrowWidthsLayOutWithoutCrashing(width: Int) throws {
        let document = layOut(try fixture("tables"), width: width)
        #expect(!document.lines.isEmpty)
        for line in document.lines where !line.scrollsSideways {
            #expect(line.table == nil || line.content.displayWidth <= width, "\(width): \(line.content.plainText)")
        }
    }

    @Test func escapesInCellsNeverReachASpan() {
        let document = layOut("| a\u{1B}[31m |\n|---|\n| b\u{07} |", width: 40)
        for span in document.lines.flatMap(\.content.spans) {
            #expect(!span.text.unicodeScalars.contains { $0.value < 0x20 })
        }
        #expect(document.lines[1].content.plainText == "│ a\u{FFFD}[31m │")
    }
}
