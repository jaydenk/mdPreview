import Foundation
import MDPreviewCore
import Testing
@testable import MDPreviewTerminal

@Suite("ScreenFrame")
struct ScreenFrameTests {
    /// Fits a 40 × 12 terminal with room to spare.
    private static let small = """
        # Alpha

        - [ ] one
        - [x] two

        ## Beta

        Text.
        """

    private static func plain(_ lines: [StyledLine]) -> [String] {
        lines.map(\.plainText)
    }

    /// The cells `range` of a row of single-cell characters, padded with spaces.
    private static func cells(_ line: StyledLine, _ range: Range<Int>) -> String {
        let text = Array(line.plainText) + Array(repeating: " ", count: max(0, range.upperBound - line.plainText.count))
        return String(text[range])
    }

    // MARK: Gutter

    @Test func focusedStopShowsAPointerAndIsBold() {
        var viewer = Viewer(Self.small, columns: 40, rows: 12)
        viewer.state.focus = .task(0)
        let frame = viewer.frame()
        #expect(Array(Self.plain(frame).prefix(11)) == [
            "  Alpha", "  ═════", "  ", "> [ ] one", "  [x] two", "  ", "  Beta", "  ────", "  ", "  Text.", "",
        ])
        #expect(frame[3].spans.allSatisfy { $0.style.isBold })
        #expect(!frame[4].spans.contains { $0.style.isBold })
    }

    // MARK: Status bar

    @Test func statusBarShowsTitleSectionCountAndPosition() {
        let viewer = Viewer(Self.small, columns: 40, rows: 12)
        let frame = viewer.frame()
        #expect(frame.count == 12)
        #expect(frame[11].plainText == " plan.md › Alpha         1/2 done  100% ")
        #expect(frame[11].spans.allSatisfy { $0.style.isReversed })
    }

    @Test func statusBarNamesTheSectionAtTheTopAndThePercentage() throws {
        var viewer = Viewer(sectionsMarkdown)
        viewer.state.top = try viewer.line(of: .heading(1)) + 5
        let percent = viewer.state.top * 100 / (viewer.layout.lines.count - 19)
        let right = "2/5 done  \(percent)% "
        let left = " plan.md › Beta"
        let expected = left + String(repeating: " ", count: 60 - left.count - right.count) + right
        #expect(viewer.frame().last?.plainText == expected)
    }

    @Test func statusBarShowsOneHundredPercentWhenTheLastLineIsVisible() {
        var viewer = Viewer(sectionsMarkdown)
        viewer.state.top = viewer.maximumTop
        #expect(viewer.frame().last?.plainText.hasSuffix(" 100% ") == true)
    }

    @Test func statusBarBeforeTheFirstHeadingShowsTheHintAndTheTitle() {
        let viewer = Viewer("Intro.\n\n# A", columns: 40, rows: 12)
        #expect(viewer.frame().last?.plainText == " ? help  plan.md" + String(repeating: " ", count: 19) + "100% ")
    }

    @Test func statusBarShowsTheHelpHintWhenThereIsRoom() {
        let wide = Viewer("Intro.\n\n# A", columns: 80, rows: 12)
        #expect(wide.frame().last?.plainText.hasPrefix(" ? help  plan.md ") == true)
        let narrow = Viewer("Intro.\n\n# A", columns: 20, rows: 12)
        #expect(narrow.frame().last?.plainText == " plan.md" + String(repeating: " ", count: 7) + "100% ")
    }

    @Test func helpHintGivesWayToASectionANoticeOrASearch() {
        let sectioned = Viewer("# A\n\nText.", columns: 80, rows: 12)
        #expect(sectioned.frame().last?.plainText.contains("? help") == false)
        var viewer = Viewer("Intro.\n\n# A", columns: 80, rows: 12)
        viewer.state.notice = "No matches"
        #expect(viewer.frame().last?.plainText.contains("? help") == false)
        viewer.state.notice = nil
        viewer.state.searchText = "intro"
        #expect(viewer.frame().last?.plainText.contains("? help") == false)
        viewer.state.searchText = nil
        viewer.state.mode = .search(text: "x")
        #expect(viewer.frame().last?.plainText.contains("? help") == false)
    }

    @Test func statusBarOmitsTheCountWithNoTasks() {
        let viewer = Viewer("# Alpha\n\nText.", columns: 40, rows: 12)
        #expect(viewer.frame().last?.plainText == " plan.md › Alpha" + String(repeating: " ", count: 19) + "100% ")
    }

    @Test func noticeReplacesTheLeftPart() {
        var viewer = Viewer(Self.small, columns: 40, rows: 12)
        viewer.state.notice = "No matches"
        #expect(viewer.frame().last?.plainText
            == " No matches" + String(repeating: " ", count: 14) + "1/2 done  100% ")
    }

    @Test func readOnlyEndsTheStatusBar() {
        let wide = Viewer(Self.small, columns: 50, rows: 12)
        #expect(wide.frame(canTick: false).last?.plainText
            == " plan.md › Alpha" + String(repeating: " ", count: 9) + "1/2 done  100% read-only ")
        let narrow = Viewer(Self.small, columns: 40, rows: 12)
        #expect(narrow.frame(canTick: false).last?.plainText == " plan.md › Al… 1/2 done  100% read-only ")
    }

    @Test func statusBarTruncatesTheLeftPartFirst() {
        let viewer = Viewer(sectionsMarkdown, columns: 20, rows: 20)
        let status = viewer.frame().last
        #expect(status?.plainText == " plan… 2/5 done  0% ")
        #expect(status?.displayWidth == 20)
        #expect(viewer.frame(canTick: false).last?.plainText == " plan… 0% read-only ")
    }

    @Test func statusBarKeepsThePercentageLongest() {
        let viewer = Viewer(sectionsMarkdown, columns: 12, rows: 20)
        #expect(viewer.frame().last?.plainText == " plan.m… 0% ")
        #expect(viewer.frame(canTick: false).last?.plainText == " plan.m… 0% ")
        let tiny = Viewer(sectionsMarkdown, columns: 4, rows: 20)
        #expect(tiny.frame().last?.plainText == " 0% ")
    }

    @Test func statusBarInSearchShowsTheTextTyped() {
        var viewer = Viewer(Self.small, columns: 40, rows: 12)
        viewer.state.mode = .search(text: "need")
        #expect(viewer.frame().last?.plainText
            == " /need" + String(repeating: " ", count: 19) + "1/2 done  100% ")
    }

    @Test func statusBarInSearchKeepsTheEndOfALongText() {
        var viewer = Viewer(Self.small, columns: 20, rows: 12)
        viewer.state.mode = .search(text: "abcdefghijklmnop")
        #expect(viewer.frame().last?.plainText == "…nop 1/2 done  100% ")
    }

    @Test func searchHighlightFollowsAClusterSplitAcrossSpans() {
        // "e" and its combining acute accent sit in different spans but form one character.
        let content = StyledLine(spans: [Span(text: "e", style: .plain), Span(text: "\u{301} needle", style: Style(isBold: true))])
        let layout = LaidOutDocument(lines: [
            RenderedLine(content: content, sourceLine: 1, stop: nil, codeBlock: nil, table: nil, scrollsSideways: false),
        ], codeBlocks: [], widestTableOverflow: 0)
        var viewer = Viewer(layout: layout, columns: 30, rows: 3)
        viewer.state.searchText = "needle"
        #expect(styledText(viewer.frame()[0]) == "  e\u{301}[b] [/][b,r]needle[/]")
    }

    @Test func searchMatchesAreReversed() {
        var viewer = Viewer("A needle here, and a NEEDLE there.", columns: 60, rows: 5)
        viewer.state.searchText = "needle"
        #expect(styledText(viewer.frame()[0]) == "  A [r]needle[/] here, and a [r]NEEDLE[/] there.")
        viewer.state.searchText = "NEEDLE"
        #expect(styledText(viewer.frame()[0]) == "  A needle here, and a [r]NEEDLE[/] there.")
    }

    @Test func typingHighlightsWithoutMoving() {
        var viewer = Viewer(needlesMarkdown)
        viewer.press(.character("/"))
        for character in "Needle" { viewer.press(.character(character)) }
        #expect(viewer.state.top == 0)
        let frame = viewer.frame()
        #expect(styledText(frame[10]) == "  [r]Needle[/] 5.")
        #expect(frame.last?.plainText.hasPrefix(" /Needle") == true)
    }

    @Test func statusBarShowsTheMatchCountBeforeThePercentageAndDropsItFirst() throws {
        var viewer = Viewer(sectionsMarkdown, columns: 60, rows: 20)
        viewer.press(.character("/"))
        for character in "filler" { viewer.press(.character(character)) }
        // While typing, the count is not shown: it belongs to the search before.
        #expect(viewer.frame().last?.plainText.contains("/36") == false)
        viewer.press(.enter)
        #expect(viewer.state.matchStatus(in: viewer.layout) == "1/36")
        let percent = "\(ScreenFrame.percentage(state: viewer.state, layout: viewer.layout))% "
        let status = try #require(viewer.frame().last?.plainText)
        #expect(status.hasSuffix("2/5 done  1/36  " + percent))
        #expect(status.displayWidth == 60)

        // One column too few for everything on the right: the match count goes first.
        viewer.state.size = TerminalSize(columns: ("2/5 done  1/36  " + percent).displayWidth - 1, rows: 20)
        let narrow = try #require(viewer.frame().last?.plainText)
        #expect(narrow.hasSuffix("2/5 done  " + percent))
        #expect(!narrow.contains("1/36"))
    }

    // MARK: Outline

    @Test func outlineDrawsABorderedBoxOfHeadings() {
        var viewer = Viewer(sectionsMarkdown)
        viewer.state.mode = .outline(selected: 1)
        let frame = viewer.frame()
        #expect((7...11).map { Self.cells(frame[$0], 22..<38) } == [
            "┌──────────────┐",
            "│ Alpha    2/5 │",
            "│   Beta   0/1 │",
            "│   Gamma  1/2 │",
            "└──────────────┘",
        ])
        #expect(frame[9].spans.contains { $0.style.isReversed && $0.text == "   Beta   0/1 " })
        #expect(!frame[8].spans.contains { $0.style.isReversed })
        #expect(Self.cells(frame[6], 22..<38).trimmingCharacters(in: .whitespaces).isEmpty)
    }

    @Test func outlineOmitsTheCountForSectionsWithoutTasks() {
        var viewer = Viewer("# One\n\n## Two\n\n- [ ] task\n\n# Three", columns: 40, rows: 12)
        viewer.state.mode = .outline(selected: 0)
        let box = viewer.frame().filter { $0.plainText.contains("│") }
        #expect(box.map { Self.cells($0, 13..<27) } == [
            "│ One    0/1 │", "│   Two  0/1 │", "│ Three      │",
        ])
    }

    @Test func outlineScrollsToKeepTheSelectionVisible() {
        let markdown = (0..<30).map { "# H\($0)" }.joined(separator: "\n\n")
        var viewer = Viewer(markdown, columns: 60, rows: 10)
        viewer.state.mode = .outline(selected: 20)
        let frame = viewer.frame()
        let rows = frame.filter { $0.plainText.contains("│") }
        #expect(rows.count == 6)
        #expect(rows.contains { row in row.spans.contains { $0.style.isReversed && $0.text.contains("H20 ") } })
        #expect(!rows.contains { $0.plainText.contains("H0 ") })
    }

    @Test func outlineIsAtMostTheTerminalLessTwoCells() {
        let markdown = "# " + String(repeating: "word ", count: 30) + "\n\n- [ ] task"
        var viewer = Viewer(markdown, columns: 30, rows: 10)
        viewer.state.mode = .outline(selected: 0)
        let frame = Self.plain(viewer.frame())
        let top = frame.first { $0.contains("┌") }
        #expect(Self.cells(StyledLine(spans: [Span(text: top ?? "", style: .plain)]), 0..<30)
            == " ┌" + String(repeating: "─", count: 26) + "┐ ")
        #expect(frame.contains { $0.contains("… 0/1 │") })
        #expect(frame.filter { $0.contains("┌") || $0.contains("└") || $0.contains("│") }.count <= 8)
    }

    // MARK: Help

    @Test func helpBoxListsEveryEntryAndFitsAt60x20() {
        var viewer = Viewer(sectionsMarkdown)
        viewer.press(.character("?"))
        var seen: Set<String> = []
        for _ in 0...KeyHelp.entries.count {
            let frame = viewer.frame()
            #expect(frame.count == 20)
            #expect(frame.allSatisfy { $0.displayWidth <= 60 })
            #expect(frame.contains { $0.plainText.contains("┌") && $0.plainText.contains("┐") })
            #expect(frame.contains { $0.plainText.contains("└") && $0.plainText.contains("┘") })
            // The text between a box row's borders, less its padding cell.
            let inners = frame.map(\.plainText).filter { $0.contains("│") }.map { row in
                String(row.drop { $0 != "│" }.dropFirst().prefix { $0 != "│" }.dropFirst())
            }
            for entry in KeyHelp.entries where inners.contains(where: { $0.hasPrefix(entry.keys + "  ") }) {
                seen.insert(entry.keys)
            }
            viewer.press(.down)
        }
        #expect(seen == Set(KeyHelp.entries.map(\.keys)))
    }

    @Test func helpBoxShowsEveryActionWholeAt60x20() {
        var viewer = Viewer(sectionsMarkdown)
        viewer.press(.character("?"))
        var whole: Set<String> = []
        for _ in 0...KeyHelp.entries.count {
            let rows = viewer.frame().map(\.plainText)
            #expect(!rows.contains { $0.contains("…") }, "an entry is cut at 60 columns")
            for entry in KeyHelp.entries where rows.contains(where: { $0.contains(entry.keys) && $0.contains(entry.action) }) {
                whole.insert(entry.keys)
            }
            viewer.press(.down)
        }
        #expect(whole == Set(KeyHelp.entries.map(\.keys)))
    }

    @Test func helpBoxPutsEachActionAfterItsKeys() {
        var viewer = Viewer(sectionsMarkdown, columns: 120, rows: 40)
        viewer.press(.character("?"))
        let rows = viewer.frame().map(\.plainText)
        for entry in KeyHelp.entries {
            #expect(rows.contains { $0.contains(entry.keys) && $0.contains(entry.action) }, "missing \(entry.keys)")
        }
    }

    // MARK: Copy choice

    @Test func copyChoiceLabelsEachBlocksFirstVisibleLine() {
        var viewer = Viewer(codeMarkdown)
        viewer.state.mode = .copyChoice(blocks: [0, 1])
        let frame = viewer.frame()
        #expect(frame[2].plainText == "  │ let a = 1" + String(repeating: " ", count: 44) + "[a]")
        #expect(frame[3].plainText == "  ")
        #expect(frame[4].plainText == "  │ b" + String(repeating: " ", count: 52) + "[b]")
    }

    @Test func copyChoiceLabelsSitAtTheRightOfTheContentInAWidePane() {
        var viewer = Viewer(codeMarkdown, columns: 200, rows: 20)
        viewer.state.mode = .copyChoice(blocks: [0, 1])
        let frame = viewer.frame()
        // The right edge of the content area: the gutter plus the maximum content width, 102 cells.
        #expect(frame[2].plainText == "  │ let a = 1" + String(repeating: " ", count: 86) + "[a]")
    }

    // MARK: Sideways

    @Test func onlySidewaysLinesAreShifted() {
        let text = StyledLine(spans: [Span(text: "abcdefghij", style: .plain)])
        let layout = LaidOutDocument(lines: [
            RenderedLine(content: text, sourceLine: 1, stop: nil, codeBlock: nil, table: 0, scrollsSideways: true),
            RenderedLine(content: text, sourceLine: 2, stop: nil, codeBlock: nil, table: nil, scrollsSideways: false),
        ], codeBlocks: [], widestTableOverflow: 5)
        var viewer = Viewer(layout: layout, columns: 20, rows: 4)
        viewer.state.sideways = 3
        #expect(Array(Self.plain(viewer.frame()).prefix(2)) == ["  defghij", "  abcdefghij"])
    }

    // MARK: Sizes

    @Test func aNegativeTopWithACodeBlockLowInTheViewDoesNotTrap() {
        let lines = (0..<30).map { index in
            RenderedLine(content: StyledLine(spans: [Span(text: "line \(index)", style: .plain)]), sourceLine: index + 1,
                         stop: nil, codeBlock: index >= 16 ? 0 : nil, table: nil, scrollsSideways: false)
        }
        var viewer = Viewer(layout: LaidOutDocument(lines: lines, codeBlocks: [], widestTableOverflow: 0))
        viewer.state.top = -5
        viewer.state.mode = .copyChoice(blocks: [0])
        let frame = viewer.frame()
        #expect(frame.count == 20)
        #expect(frame[0].plainText == "")
        #expect(frame[5].plainText == "  line 0")
    }

    @Test(arguments: [-5, 10_000])
    func anOutOfRangeTopNeverTraps(top: Int) {
        let modes: [Mode] = [.reading, .search(text: "x"), .outline(selected: 1), .copyChoice(blocks: [0, 1, 2]),
                             .help(firstRow: 0), .help(firstRow: 1_000)]
        var viewer = Viewer(codeMarkdown + "\n\n" + sectionsMarkdown)
        viewer.state.top = top
        viewer.state.focus = .task(0)
        viewer.state.searchText = "filler"
        for mode in modes {
            viewer.state.mode = mode
            let frame = viewer.frame()
            #expect(frame.count == 20)
            #expect(frame.allSatisfy { $0.displayWidth <= 60 })
        }
    }

    static let sizes = [
        TerminalSize(columns: 1, rows: 1), TerminalSize(columns: 10, rows: 3),
        TerminalSize(columns: 60, rows: 20), TerminalSize(columns: 200, rows: 50),
    ]

    static let modes: [Mode] = [.reading, .search(text: "filler"), .outline(selected: 1), .copyChoice(blocks: [0, 1]),
                                .help(firstRow: 0), .help(firstRow: 1_000)]

    @Test(arguments: sizes, modes)
    func everyFrameFitsTheTerminal(size: TerminalSize, mode: Mode) {
        var viewer = Viewer(codeMarkdown + "\n\n" + sectionsMarkdown, columns: size.columns, rows: size.rows)
        viewer.state.mode = mode
        viewer.state.focus = .task(0)
        viewer.state.searchText = "filler"
        for notice in [nil, "No code block in view"] {
            viewer.state.notice = notice
            for canTick in [true, false] {
                let frame = viewer.frame(canTick: canTick)
                #expect(frame.count == size.rows)
                #expect(frame.allSatisfy { $0.displayWidth <= size.columns })
            }
        }
    }

    @Test(arguments: sizes + [TerminalSize(columns: 0, rows: 0)])
    func framesFitThroughoutAKeySequence(size: TerminalSize) {
        var viewer = Viewer(codeMarkdown + "\n\n" + sectionsMarkdown, columns: size.columns, rows: size.rows)
        viewer.state.searchText = "filler"
        for key in ViewStateTests.everyKey + ViewStateTests.everyKey {
            viewer.press(key)
            let frame = viewer.frame()
            #expect(frame.count == max(0, size.rows))
            #expect(frame.allSatisfy { $0.displayWidth <= max(0, size.columns) })
        }
    }

    @Test(arguments: sizes + [TerminalSize(columns: 0, rows: 0)])
    func anEmptyDocumentComposesAndHandlesEveryKey(size: TerminalSize) {
        var viewer = Viewer("", columns: size.columns, rows: size.rows)
        #expect(viewer.layout.lines.isEmpty)
        viewer.state.adopt(layout: viewer.layout, document: viewer.document,
                           keeping: ViewAnchor(sourceLine: 12, offset: 2, focusRow: 1),
                           previousFocus: (stop: .heading(0), text: "Gone"))
        #expect(viewer.state.top == 0)
        #expect(viewer.state.focus == nil)
        let modes: [Mode] = [.search(text: "x"), .outline(selected: 3), .copyChoice(blocks: [0, 1]), .help(firstRow: 2)]
        for mode in modes {
            viewer.state.mode = mode
            #expect(viewer.frame().count == size.rows)
        }
        viewer.state.mode = .reading
        viewer.state.searchText = "x"
        for key in ViewStateTests.everyKey + [.character("q"), .control("z")] + ViewStateTests.everyKey {
            viewer.press(key)
            #expect(viewer.state.top == 0)
            let frame = viewer.frame(canTick: false)
            #expect(frame.count == size.rows)
            #expect(frame.allSatisfy { $0.displayWidth <= size.columns })
        }
        #expect(viewer.state.anchor(in: viewer.layout) == ViewAnchor(sourceLine: 1, offset: 0, focusRow: nil))
    }
}
