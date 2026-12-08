import Foundation
import MDPreviewCore
import Testing
@testable import MDPreviewTerminal

/// A document, its layout for one terminal size, and a view state, for driving the reducer.
struct Viewer {
    var document: Document
    var layout: LaidOutDocument
    var state: ViewState

    init(_ markdown: String, columns: Int = 60, rows: Int = 20) {
        document = MarkdownParser.parse(Data(markdown.utf8))
        layout = Viewer.layOut(document, columns: columns)
        state = ViewState(size: TerminalSize(columns: columns, rows: rows))
    }

    init(layout: LaidOutDocument, columns: Int = 60, rows: Int = 20) {
        document = MarkdownParser.parse(Data())
        self.layout = layout
        state = ViewState(size: TerminalSize(columns: columns, rows: rows))
    }

    static func layOut(_ document: Document, columns: Int) -> LaidOutDocument {
        DocumentLayout.layOut(document, options: LayoutOptions(width: max(1, columns - LayoutOptions.gutterWidth)))
    }

    /// Presses each key in turn and gathers the effects.
    @discardableResult
    mutating func press(_ keys: Key...) -> [Effect] {
        var effects: [Effect] = []
        for key in keys {
            effects += state.handle(key, document: document, layout: layout)
        }
        return effects
    }

    /// Types `/`, then `text`, then Enter.
    mutating func search(_ text: String) {
        press(.character("/"))
        for character in text { press(.character(character)) }
        press(.enter)
    }

    func line(of stop: Stop) throws -> Int {
        try #require(layout.lineIndex(of: stop))
    }

    var maximumTop: Int { max(0, layout.lines.count - state.viewportHeight) }

    func frame(title: String = "plan.md", canTick: Bool = true) -> [StyledLine] {
        ScreenFrame.compose(state: state, document: document, layout: layout, title: title, canTick: canTick)
    }
}

func filler(_ numbers: ClosedRange<Int>) -> String {
    numbers.map { "Filler \($0)." }.joined(separator: "\n\n")
}

/// Three headings and five tasks, long enough to scroll at 60 × 20.
let sectionsMarkdown = """
    # Alpha

    Intro paragraph that is long enough to wrap when the pane is narrow, so its lines shift.

    - [ ] one
    - [x] two

    \(filler(1...12))

    ## Beta

    - [ ] three

    \(filler(13...24))

    ## Gamma

    - [ ] four
    - [x] five

    \(filler(25...36))
    """

/// Sixty paragraphs, "Needle" in paragraphs 5, 25 and 45 (rendered lines 10, 50 and 90).
let needlesMarkdown = (0..<60).map { $0 % 20 == 5 ? "Needle \($0)." : "Line \($0)." }.joined(separator: "\n\n")

/// Two code blocks at the top, filler, then a third code block far below.
let codeMarkdown = """
    Text.

    ```swift
    let a = 1
    ```

    ```
    b
    ```

    \(filler(1...30))

    ```
    third
    ```
    """

@Suite("ViewState")
struct ViewStateTests {
    // MARK: Moving between stops

    @Test func tabFromNoFocusFocusesTheFirstStop() {
        var viewer = Viewer(sectionsMarkdown)
        #expect(viewer.press(.tab) == [])
        #expect(viewer.state.focus == .heading(0))
    }

    @Test func tabWalksTheStopsInDocumentOrderAndStopsAtTheLast() throws {
        var viewer = Viewer(sectionsMarkdown)
        var visited: [Stop] = []
        for _ in viewer.document.stops {
            viewer.press(.tab)
            visited.append(try #require(viewer.state.focus))
        }
        #expect(visited == [.heading(0), .task(0), .task(1), .heading(1), .task(2), .heading(2), .task(3), .task(4)])
        #expect(visited == viewer.document.stops)
        viewer.press(.tab)
        #expect(viewer.state.focus == .task(4))
    }

    @Test func backTabWalksBackAndStopsAtTheFirst() throws {
        var viewer = Viewer(sectionsMarkdown)
        viewer.state.focus = .task(4)
        var visited: [Stop] = []
        for _ in 0..<7 {
            viewer.press(.backTab)
            visited.append(try #require(viewer.state.focus))
        }
        #expect(visited == [.task(3), .heading(2), .task(2), .heading(1), .task(1), .task(0), .heading(0)])
        viewer.press(.backTab)
        #expect(viewer.state.focus == .heading(0))
    }

    @Test func backTabFromNoFocusFocusesTheLastStop() {
        var viewer = Viewer(sectionsMarkdown)
        viewer.press(.backTab)
        #expect(viewer.state.focus == .task(4))
    }

    @Test func bracketsMoveBetweenHeadingsSkippingTasks() {
        var viewer = Viewer(sectionsMarkdown)
        viewer.press(.character("]"))
        #expect(viewer.state.focus == .heading(0))
        viewer.press(.character("]"))
        #expect(viewer.state.focus == .heading(1))
        viewer.press(.character("]"), .character("]"))
        #expect(viewer.state.focus == .heading(2))
        viewer.press(.character("["))
        #expect(viewer.state.focus == .heading(1))
        viewer.press(.character("["), .character("["))
        #expect(viewer.state.focus == .heading(0))

        viewer.state.focus = .task(2)
        viewer.press(.character("]"))
        #expect(viewer.state.focus == .heading(2))
        viewer.state.focus = .task(2)
        viewer.press(.character("["))
        #expect(viewer.state.focus == .heading(1))
    }

    @Test func stopsWithoutARenderedLineAreSkipped() {
        // A hand-made layout that renders heading 1 and task 1 nowhere.
        var viewer = Viewer(sectionsMarkdown)
        viewer.layout.lines = viewer.layout.lines.map { line in
            var line = line
            if line.stop == .heading(1) || line.stop == .task(1) { line.stop = nil }
            return line
        }
        viewer.press(.tab, .tab, .tab)
        #expect(viewer.state.focus == .task(2))
        viewer.press(.backTab, .backTab)
        #expect(viewer.state.focus == .heading(0))
        viewer.press(.character("]"))
        #expect(viewer.state.focus == .heading(2))
        viewer.press(.character("["))
        #expect(viewer.state.focus == .heading(0))
    }

    // MARK: Scrolling to the focus

    @Test func focusOutsideTheViewScrollsItToTheThirdRow() throws {
        var viewer = Viewer(sectionsMarkdown)
        viewer.press(.tab, .tab, .tab)
        #expect(viewer.state.top == 0)
        viewer.press(.tab)
        #expect(viewer.state.focus == .heading(1))
        #expect(viewer.state.top == (try viewer.line(of: .heading(1))) - 2)
    }

    @Test func focusAlreadyInViewDoesNotScroll() throws {
        var viewer = Viewer(sectionsMarkdown)
        let beta = try viewer.line(of: .heading(1))
        viewer.state.top = beta - 10
        viewer.state.focus = .task(1)
        viewer.press(.tab)
        #expect(viewer.state.focus == .heading(1))
        #expect(viewer.state.top == beta - 10)
    }

    @Test func focusNearTheStartScrollsAsNearAsTheStartAllows() {
        var viewer = Viewer(sectionsMarkdown)
        viewer.state.top = 40
        viewer.state.focus = .task(0)
        viewer.press(.backTab)
        #expect(viewer.state.focus == .heading(0))
        #expect(viewer.state.top == 0)
    }

    @Test func focusNearTheEndScrollsAsNearAsTheEndAllows() throws {
        var viewer = Viewer(filler(1...30) + "\n\n- [ ] last")
        viewer.press(.tab)
        #expect(viewer.state.focus == .task(0))
        #expect(try viewer.line(of: .task(0)) - 2 > viewer.maximumTop)
        #expect(viewer.state.top == viewer.maximumTop)
    }

    // MARK: Ticking

    @Test func spaceAndEnterOnAFocusedTaskToggleIt() throws {
        var viewer = Viewer(sectionsMarkdown)
        viewer.state.top = try viewer.line(of: .task(2)) - 5
        viewer.state.focus = .task(2)
        #expect(viewer.press(.character(" ")) == [.toggle(taskIndex: 2)])
        #expect(viewer.press(.enter) == [.toggle(taskIndex: 2)])
    }

    @Test(arguments: [Key.character(" "), .enter])
    func spaceOrEnterOnAFocusedTaskOutOfViewBringsItIntoViewFirst(key: Key) throws {
        var viewer = Viewer(sectionsMarkdown)
        let line = try viewer.line(of: .task(2))
        viewer.state.focus = .task(2)
        #expect(line >= viewer.state.viewportHeight, "the task starts out of view")
        #expect(viewer.press(key) == [])
        #expect(viewer.state.top == line - ViewState.focusRow, "placed as Tab places it")
        #expect(viewer.press(key) == [.toggle(taskIndex: 2)])

        // Above the view as well as below it.
        viewer.state.top = line + 1
        #expect(viewer.press(key) == [])
        #expect(viewer.state.top == line - ViewState.focusRow)
        #expect(viewer.press(key) == [.toggle(taskIndex: 2)])
    }

    @Test func spaceAndEnterOnAHeadingOrNoFocusDoNothing() {
        var viewer = Viewer(sectionsMarkdown)
        #expect(viewer.press(.character(" "), .enter) == [])
        viewer.state.focus = .heading(1)
        #expect(viewer.press(.character(" "), .enter) == [])
    }

    // MARK: Scrolling

    @Test func arrowsAndVimKeysScrollOneLine() {
        var viewer = Viewer(sectionsMarkdown)
        viewer.press(.down)
        #expect(viewer.state.top == 1)
        viewer.press(.character("j"), .character("j"))
        #expect(viewer.state.top == 3)
        viewer.press(.up)
        #expect(viewer.state.top == 2)
        viewer.press(.character("k"))
        #expect(viewer.state.top == 1)
    }

    @Test func pageKeysScrollByOneLessThanTheViewport() {
        var viewer = Viewer(sectionsMarkdown)
        #expect(viewer.state.viewportHeight == 19)
        viewer.press(.pageDown)
        #expect(viewer.state.top == 18)
        viewer.press(.control("f"))
        #expect(viewer.state.top == 36)
        viewer.press(.pageUp)
        #expect(viewer.state.top == 18)
        viewer.press(.control("b"))
        #expect(viewer.state.top == 0)
    }

    @Test func homeAndEndJumpToTheEnds() {
        var viewer = Viewer(sectionsMarkdown)
        viewer.press(.character("G"))
        #expect(viewer.state.top == viewer.maximumTop)
        viewer.press(.character("g"))
        #expect(viewer.state.top == 0)
        viewer.press(.end)
        #expect(viewer.state.top == viewer.maximumTop)
        viewer.press(.home)
        #expect(viewer.state.top == 0)
    }

    @Test func scrollingNeverPassesEitherEnd() {
        var viewer = Viewer(sectionsMarkdown)
        viewer.press(.up, .character("k"), .pageUp, .scrollUp)
        #expect(viewer.state.top == 0)
        for _ in 0..<20 { viewer.press(.pageDown) }
        #expect(viewer.state.top == viewer.maximumTop)
        viewer.press(.down, .scrollDown, .control("f"))
        #expect(viewer.state.top == viewer.maximumTop)
    }

    @Test func aDocumentThatFitsDoesNotScroll() {
        var viewer = Viewer("# Short\n\nText.")
        viewer.press(.down, .pageDown, .end, .scrollDown)
        #expect(viewer.state.top == 0)
    }

    @Test func mouseWheelScrollsThreeLines() {
        var viewer = Viewer(sectionsMarkdown)
        viewer.press(.scrollDown, .scrollDown)
        #expect(viewer.state.top == 6)
        viewer.press(.scrollUp)
        #expect(viewer.state.top == 3)
    }

    // MARK: Sideways

    private static func wideTableLayout(overflow: Int) -> LaidOutDocument {
        let row = RenderedLine(content: StyledLine(spans: [Span(text: "| a | b |", style: .plain)]), sourceLine: 1,
                               stop: nil, codeBlock: nil, table: 0, scrollsSideways: overflow > 0)
        return LaidOutDocument(lines: [row, row], codeBlocks: [], widestTableOverflow: overflow)
    }

    @Test func leftAndRightScrollSidewaysByEightCellsClamped() {
        var viewer = Viewer(layout: Self.wideTableLayout(overflow: 20))
        var positions: [Int] = []
        for _ in 0..<4 {
            viewer.press(.right)
            positions.append(viewer.state.sideways)
        }
        #expect(positions == [8, 16, 20, 20])
        positions = []
        for _ in 0..<4 {
            viewer.press(.left)
            positions.append(viewer.state.sideways)
        }
        #expect(positions == [12, 4, 0, 0])
    }

    @Test func leftAndRightDoNothingWhenNoTableScrollsSideways() {
        var viewer = Viewer(layout: Self.wideTableLayout(overflow: 0))
        viewer.press(.right)
        #expect(viewer.state.sideways == 0)
        viewer.press(.left)
        #expect(viewer.state.sideways == 0)
    }

    // MARK: Search

    @Test func slashStartsASearchAndTypingEditsIt() {
        var viewer = Viewer(needlesMarkdown)
        viewer.press(.character("/"))
        #expect(viewer.state.mode == .search(text: ""))
        viewer.press(.character("n"), .character("e"), .character("x"))
        #expect(viewer.state.mode == .search(text: "nex"))
        viewer.press(.backspace)
        #expect(viewer.state.mode == .search(text: "ne"))
        viewer.press(.backspace, .backspace, .backspace)
        #expect(viewer.state.mode == .search(text: ""))
    }

    @Test func enterJumpsToTheFirstMatchAtOrAfterTheTopIgnoringCase() {
        var viewer = Viewer(needlesMarkdown)
        viewer.state.top = 20
        viewer.press(.character("/"), .character("n"), .character("e"), .character("e"), .character("d"),
                     .character("l"), .character("e"), .enter)
        #expect(viewer.state.mode == .reading)
        #expect(viewer.state.searchText == "needle")
        #expect(viewer.state.top == 50)
    }

    @Test func searchIsCaseInsensitiveUntilAnUppercaseLetter() {
        #expect(!TextSearch.isCaseSensitive("needle 5."))
        #expect(TextSearch.isCaseSensitive("Needle"))
        #expect(TextSearch.isCaseSensitive("café É"))
        #expect(TextSearch.contains("Needle 5.", "needle"))
        #expect(!TextSearch.contains("needle", "Needle"))
        #expect(TextSearch.ranges(of: "needle", in: "needle NEEDLE Needle").count == 3)
        #expect(TextSearch.ranges(of: "Needle", in: "needle NEEDLE Needle").count == 1)

        var viewer = Viewer(needlesMarkdown)
        viewer.press(.character("/"), .character("n"), .character("E"), .character("E"), .character("D"),
                     .character("L"), .character("E"), .enter)
        #expect(viewer.state.notice == "No matches")
        #expect(viewer.state.top == 0)
    }

    @Test func enterShowsTheMatchPosition() {
        var viewer = Viewer(needlesMarkdown)
        #expect(viewer.state.matchStatus(in: viewer.layout) == nil)
        viewer.press(.character("/"))
        for character in "needle" { viewer.press(.character(character)) }
        viewer.press(.enter)
        #expect(viewer.state.currentMatch == 0)
        #expect(viewer.state.matchStatus(in: viewer.layout) == "1/3")
        viewer.press(.character("n"))
        #expect(viewer.state.matchStatus(in: viewer.layout) == "2/3")
        viewer.press(.character("N"))
        #expect(viewer.state.matchStatus(in: viewer.layout) == "1/3")
        viewer.press(.character("N"))
        #expect(viewer.state.matchStatus(in: viewer.layout) == "3/3")
        #expect(viewer.state.top == 90)

        // A search with no matches leaves no count behind from the one before.
        viewer.press(.character("/"), .character("x"), .character("y"), .enter)
        #expect(viewer.state.currentMatch == nil)
        #expect(viewer.state.matchStatus(in: viewer.layout) == nil)
    }

    @Test func nAndShiftNCountEveryMatchOnTheLastScreenWithoutMoving() {
        // Needles on rendered lines 104, 110 and 116, all on the last full view (top 100).
        let markdown = (0..<60).map { [52, 55, 58].contains($0) ? "Needle \($0)." : "Line \($0)." }
            .joined(separator: "\n\n")
        var viewer = Viewer(markdown)
        viewer.search("needle")
        #expect(viewer.state.top == viewer.maximumTop)
        var statuses: [String?] = []
        for _ in 0..<3 {
            viewer.press(.character("n"))
            statuses.append(viewer.state.matchStatus(in: viewer.layout))
            #expect(viewer.state.top == viewer.maximumTop)
        }
        #expect(statuses == ["2/3", "3/3", "1/3"])
        statuses = []
        for _ in 0..<2 {
            viewer.press(.character("N"))
            statuses.append(viewer.state.matchStatus(in: viewer.layout))
        }
        #expect(statuses == ["3/3", "2/3"])
        #expect(viewer.state.top == viewer.maximumTop)
    }

    @Test func scrollingWithAnActiveSearchDoesNotSearchAgain() {
        var viewer = Viewer(needlesMarkdown)
        viewer.search("needle")
        let stored = viewer.state.matchingLines
        #expect(stored == [10, 50, 90])
        // Swap in lines with no needle, without a new layout being adopted: a rescan would find
        // nothing, so a count that survives scrolling and drawing came from the stored lines.
        let threads = needlesMarkdown.replacingOccurrences(of: "Needle", with: "Thread")
        viewer.layout = Viewer.layOut(MarkdownParser.parse(Data(threads.utf8)), columns: 60)
        viewer.press(.character("j"), .character("k"), .pageDown, .scrollDown, .character("d"), .character("g"))
        #expect(viewer.state.matchingLines == stored)
        #expect(viewer.state.matchStatus(in: viewer.layout) == "1/3")
        #expect(viewer.frame().last?.plainText.contains("1/3") == true)
    }

    @Test func nCountsTheMatchItMovesToPastOnesBelowTheLastFullView() {
        let markdown = (0..<60).map { [5, 55].contains($0) ? "Needle \($0)." : "Line \($0)." }
            .joined(separator: "\n\n")
        var viewer = Viewer(markdown)
        viewer.search("needle")
        #expect(viewer.state.matchStatus(in: viewer.layout) == "1/2")
        viewer.press(.character("n"))
        #expect(viewer.state.top == viewer.maximumTop)
        #expect(viewer.state.matchStatus(in: viewer.layout) == "2/2")
        viewer.press(.character("n"))
        #expect(viewer.state.matchStatus(in: viewer.layout) == "1/2")
    }

    @Test func typingASearchDoesNotMoveTheViewOrTheCount() {
        var viewer = Viewer(needlesMarkdown)
        viewer.search("line")
        let top = viewer.state.top
        viewer.press(.character("/"))
        for character in "Needle" { viewer.press(.character(character)) }
        #expect(viewer.state.top == top)
        #expect(viewer.state.activeSearchText == "Needle")
        #expect(viewer.state.searchText == "line")
        #expect(viewer.state.currentMatch == 0)
        viewer.press(.escape)
        #expect(viewer.state.activeSearchText == "line")
    }

    @Test func adoptingANewLayoutKeepsTheMatchCountInRange() {
        var viewer = Viewer(needlesMarkdown)
        viewer.search("needle")
        viewer.press(.character("N"))
        #expect(viewer.state.matchStatus(in: viewer.layout) == "3/3")
        let anchor = viewer.state.anchor(in: viewer.layout)
        // The third needle is gone from the new version.
        viewer.document = MarkdownParser.parse(Data((0..<60).map { [5, 25].contains($0) ? "Needle \($0)." : "Line \($0)." }
            .joined(separator: "\n\n").utf8))
        viewer.layout = Viewer.layOut(viewer.document, columns: 60)
        viewer.state.adopt(layout: viewer.layout, document: viewer.document, keeping: anchor, previousFocus: nil)
        #expect(viewer.state.matchStatus(in: viewer.layout) == "2/2")
    }

    @Test func enterWrapsToTheFirstMatchWhenNoneFollow() {
        var viewer = Viewer(needlesMarkdown)
        viewer.state.top = 95
        viewer.press(.character("/"), .character("n"), .character("e"), .character("e"), .enter)
        #expect(viewer.state.top == 10)
    }

    @Test func searchIsDiacriticSensitive() {
        var viewer = Viewer("Line.\n\nCafé au lait.")
        viewer.press(.character("/"), .character("c"), .character("a"), .character("f"), .character("e"), .enter)
        #expect(viewer.state.notice == "No matches")
        // Lower case, so case is ignored, and the accent must match.
        viewer.press(.character("/"), .character("c"), .character("a"), .character("f"), .character("é"), .enter)
        #expect(viewer.state.notice == nil)
        #expect(viewer.state.searchText == "café")
        #expect(viewer.state.matchStatus(in: viewer.layout) == "1/1")
    }

    @Test func enterWithEmptyTextClearsTheSearch() {
        var viewer = Viewer(needlesMarkdown)
        viewer.search("needle")
        #expect(viewer.state.currentMatch == 0)
        viewer.press(.character("/"), .enter)
        #expect(viewer.state.searchText == nil)
        #expect(viewer.state.currentMatch == nil)
        #expect(viewer.state.mode == .reading)
    }

    @Test func escapeCancelsTheSearch() {
        var viewer = Viewer(needlesMarkdown)
        viewer.state.searchText = "line"
        viewer.press(.character("/"), .character("n"), .escape)
        #expect(viewer.state.mode == .reading)
        #expect(viewer.state.searchText == "line")
        #expect(viewer.state.top == 0)
    }

    @Test func nAndShiftNStepThroughMatchesWrapping() {
        var viewer = Viewer(needlesMarkdown)
        viewer.state.searchText = "needle"
        var tops: [Int] = []
        for _ in 0..<4 {
            viewer.press(.character("n"))
            tops.append(viewer.state.top)
        }
        #expect(tops == [10, 50, 90, 10])
        tops = []
        for _ in 0..<3 {
            viewer.press(.character("N"))
            tops.append(viewer.state.top)
        }
        #expect(tops == [90, 50, 10])
    }

    @Test func nDoesNotStickOnAMatchBelowTheLastFullView() {
        let markdown = (0..<60).map { [5, 55].contains($0) ? "Needle \($0)." : "Line \($0)." }
            .joined(separator: "\n\n")
        var viewer = Viewer(markdown)
        viewer.state.searchText = "needle"
        viewer.state.top = 20
        viewer.press(.character("n"))
        #expect(viewer.state.top == viewer.maximumTop)
        viewer.press(.character("n"))
        #expect(viewer.state.top == 10)
    }

    @Test func nWithNoMatchesSaysSo() {
        var viewer = Viewer(needlesMarkdown)
        viewer.state.searchText = "haystack"
        viewer.press(.character("n"))
        #expect(viewer.state.notice == "No matches")
        viewer.press(.character("N"))
        #expect(viewer.state.notice == "No matches")
        #expect(viewer.state.top == 0)
    }

    // MARK: Outline

    @Test func oOpensTheOutlineAtTheSectionAtTheTop() throws {
        var viewer = Viewer(sectionsMarkdown)
        viewer.press(.character("o"))
        #expect(viewer.state.mode == .outline(selected: 0))
        viewer.press(.escape)
        viewer.state.top = try viewer.line(of: .heading(1)) + 5
        viewer.press(.character("o"))
        #expect(viewer.state.mode == .outline(selected: 1))
    }

    @Test func outlineBeforeTheFirstHeadingSelectsTheFirst() {
        var viewer = Viewer("Intro.\n\n# A\n\n# B")
        viewer.press(.character("o"))
        #expect(viewer.state.mode == .outline(selected: 0))
    }

    @Test func outlineSelectionMovesClamped() {
        var viewer = Viewer(sectionsMarkdown)
        viewer.press(.character("o"), .down, .character("j"), .down)
        #expect(viewer.state.mode == .outline(selected: 2))
        viewer.press(.up)
        #expect(viewer.state.mode == .outline(selected: 1))
        viewer.press(.character("k"), .up)
        #expect(viewer.state.mode == .outline(selected: 0))
    }

    @Test func outlineEnterFocusesAndScrollsToTheHeading() throws {
        var viewer = Viewer(sectionsMarkdown)
        viewer.press(.character("o"), .down, .down, .enter)
        #expect(viewer.state.mode == .reading)
        #expect(viewer.state.focus == .heading(2))
        #expect(viewer.state.top == (try viewer.line(of: .heading(2))) - 2)
    }

    @Test func outlineEnterOnAHeadingWithNoRenderedLineOnlyCloses() {
        var viewer = Viewer(sectionsMarkdown)
        viewer.layout.lines = viewer.layout.lines.map { line in
            var line = line
            if line.stop == .heading(2) { line.stop = nil }
            return line
        }
        viewer.state.focus = .task(0)
        viewer.press(.character("o"), .down, .down, .enter)
        #expect(viewer.state.mode == .reading)
        #expect(viewer.state.focus == .task(0))
        #expect(viewer.state.top == 0)
    }

    @Test func escapeOrOClosesTheOutline() {
        var viewer = Viewer(sectionsMarkdown)
        viewer.press(.character("o"), .down, .escape)
        #expect(viewer.state.mode == .reading)
        #expect(viewer.state.focus == nil)
        viewer.press(.character("o"), .character("o"))
        #expect(viewer.state.mode == .reading)
    }

    @Test func outlineWithNoHeadingsSaysSo() {
        var viewer = Viewer("Just text.")
        viewer.press(.character("o"))
        #expect(viewer.state.mode == .reading)
        #expect(viewer.state.notice == "No headings")
    }

    // MARK: Help, half pages, repaint and Escape

    @Test func questionMarkOpensHelpAndEscapeClosesIt() {
        var viewer = Viewer(sectionsMarkdown)
        viewer.press(.character("?"))
        #expect(viewer.state.mode == .help(firstRow: 0))
        viewer.press(.escape)
        #expect(viewer.state.mode == .reading)
    }

    @Test func questionMarkOrQClosesHelpWithoutQuitting() {
        var viewer = Viewer(sectionsMarkdown)
        viewer.press(.character("?"), .character("?"))
        #expect(viewer.state.mode == .reading)
        viewer.press(.character("?"))
        #expect(viewer.press(.character("q")) == [])
        #expect(viewer.state.mode == .reading)
    }

    @Test func helpScrollsClampedAndLeavesTheDocumentStill() {
        // 60 × 20: the box shows 16 of the entries.
        var viewer = Viewer(sectionsMarkdown)
        let last = KeyHelp.entries.count - KeyHelp.shownCount(rows: 20)
        #expect(last > 0)
        viewer.press(.character("?"), .up, .character("k"))
        #expect(viewer.state.mode == .help(firstRow: 0))
        viewer.press(.down, .character("j"))
        #expect(viewer.state.mode == .help(firstRow: min(2, last)))
        for _ in 0..<KeyHelp.entries.count { viewer.press(.down) }
        #expect(viewer.state.mode == .help(firstRow: last))
        viewer.press(.up)
        #expect(viewer.state.mode == .help(firstRow: last - 1))
        // Keys that mean something in reading do nothing here.
        viewer.press(.character("G"), .tab, .character("/"))
        #expect(viewer.state.mode == .help(firstRow: last - 1))
        #expect(viewer.state.top == 0)
        #expect(viewer.state.focus == nil)
    }

    @Test func wheelScrollsTheHelpBoxNotTheDocument() {
        // 60 × 20: the box shows 16 of the entries; a notch moves it by the wheel's step, clamped.
        var viewer = Viewer(sectionsMarkdown)
        let last = KeyHelp.lastFirstRow(rows: 20)
        #expect(last > 0)
        viewer.press(.character("?"), .scrollDown)
        #expect(viewer.state.mode == .help(firstRow: min(ViewState.wheelStep, last)))
        for _ in 0..<KeyHelp.entries.count { viewer.press(.scrollDown) }
        #expect(viewer.state.mode == .help(firstRow: last))
        viewer.press(.scrollUp)
        #expect(viewer.state.mode == .help(firstRow: max(last - ViewState.wheelStep, 0)))
        for _ in 0..<KeyHelp.entries.count { viewer.press(.scrollUp) }
        #expect(viewer.state.mode == .help(firstRow: 0))
        #expect(viewer.state.top == 0)
    }

    @Test func adoptKeepsHelpOpenWithinTheNewSize() {
        var viewer = Viewer(sectionsMarkdown)
        viewer.state.mode = .help(firstRow: KeyHelp.entries.count)
        viewer.state.size = TerminalSize(columns: 60, rows: 10)
        viewer.state.adopt(layout: viewer.layout, document: viewer.document,
                           keeping: viewer.state.anchor(in: viewer.layout), previousFocus: nil)
        #expect(viewer.state.mode == .help(firstRow: KeyHelp.entries.count - KeyHelp.shownCount(rows: 10)))
    }

    @Test func dAndUMoveHalfAViewport() {
        // 60 × 20: viewport 19, half 9.
        var viewer = Viewer(sectionsMarkdown)
        viewer.press(.character("d"))
        #expect(viewer.state.top == 9)
        viewer.press(.character("d"))
        #expect(viewer.state.top == 18)
        viewer.press(.character("u"))
        #expect(viewer.state.top == 9)
        viewer.press(.character("u"), .character("u"))
        #expect(viewer.state.top == 0)
        for _ in 0..<40 { viewer.press(.character("d")) }
        #expect(viewer.state.top == viewer.maximumTop)
    }

    @Test func controlLAsksForARepaint() {
        var viewer = Viewer(sectionsMarkdown)
        #expect(viewer.press(.control("l")) == [.repaint])
        #expect(viewer.state.mode == .reading)
        viewer.press(.character("?"))
        #expect(viewer.press(.control("l")) == [.repaint])
        #expect(viewer.state.mode == .help(firstRow: 0))
    }

    @Test func escapeClearsTheSearchHighlight() {
        var viewer = Viewer(needlesMarkdown)
        viewer.press(.character("/"))
        for character in "Needle" { viewer.press(.character(character)) }
        viewer.press(.enter, .character("n"))
        #expect(viewer.state.searchText == "Needle")
        #expect(viewer.state.matchStatus(in: viewer.layout) == "2/3")
        let top = viewer.state.top
        viewer.press(.escape)
        #expect(viewer.state.searchText == nil)
        #expect(viewer.state.currentMatch == nil)
        #expect(viewer.state.matchingLines.isEmpty)
        #expect(viewer.state.matchStatus(in: viewer.layout) == nil)
        #expect(viewer.state.mode == .reading)
        #expect(viewer.state.top == top)
        // With no search, n finds nothing to count.
        viewer.press(.character("n"))
        #expect(viewer.state.currentMatch == nil)
    }

    // MARK: Copying code

    @Test func cWithOneCodeBlockInViewCopiesIt() throws {
        var viewer = Viewer(codeMarkdown)
        viewer.state.top = try #require(viewer.layout.lines.firstIndex { $0.codeBlock == 2 })
        #expect(viewer.press(.character("c")) == [.copyCodeBlock(2)])
        #expect(viewer.state.mode == .reading)
    }

    @Test func cWithSeveralCodeBlocksOffersAChoice() {
        var viewer = Viewer(codeMarkdown)
        #expect(viewer.press(.character("c")) == [])
        #expect(viewer.state.mode == .copyChoice(blocks: [0, 1]))
        #expect(viewer.press(.character("b")) == [.copyCodeBlock(1)])
        #expect(viewer.state.mode == .reading)
        viewer.press(.character("c"))
        #expect(viewer.press(.character("a")) == [.copyCodeBlock(0)])
    }

    @Test func anyOtherKeyCancelsTheCopyChoice() {
        var viewer = Viewer(codeMarkdown)
        viewer.press(.character("c"))
        #expect(viewer.press(.character("x")) == [])
        #expect(viewer.state.mode == .reading)
        viewer.press(.character("c"))
        #expect(viewer.press(.character("c")) == [])
        #expect(viewer.state.mode == .reading)
        viewer.press(.character("c"))
        #expect(viewer.press(.down) == [])
        #expect(viewer.state.mode == .reading)
        #expect(viewer.state.top == 0)
    }

    @Test func suspendingCancelsTheCopyChoice() {
        var viewer = Viewer(codeMarkdown)
        viewer.press(.character("c"))
        #expect(viewer.press(.control("z")) == [.suspend])
        #expect(viewer.state.mode == .reading)
    }

    @Test func copyChoiceOffersAtMostTwentySixBlocks() {
        let markdown = (0..<30).map { "```\nblock \($0)\n```" }.joined(separator: "\n\n")
        var viewer = Viewer(markdown, rows: 100)
        viewer.press(.character("c"))
        #expect(viewer.state.mode == .copyChoice(blocks: Array(0..<26)))
        #expect(viewer.press(.character("z")) == [.copyCodeBlock(25)])
    }

    @Test func cWithNoCodeBlockInViewSaysSo() {
        var viewer = Viewer(codeMarkdown)
        viewer.state.top = 20
        #expect(viewer.press(.character("c")) == [])
        #expect(viewer.state.notice == "No code block in view")
        #expect(viewer.state.mode == .reading)
    }

    // MARK: Mouse

    @Test func mTogglesMouseReporting() {
        var viewer = Viewer(sectionsMarkdown)
        #expect(viewer.press(.character("m")) == [.setMouseReporting(true)])
        #expect(viewer.state.isMouseOn)
        #expect(viewer.press(.character("m")) == [.setMouseReporting(false)])
        #expect(!viewer.state.isMouseOn)
    }

    @Test func clickOnATaskFocusesAndTogglesIt() throws {
        var viewer = Viewer(sectionsMarkdown)
        let row = try viewer.line(of: .task(0))
        #expect(viewer.press(.mouseDown(column: 4, row: row)) == [.toggle(taskIndex: 0)])
        #expect(viewer.state.focus == .task(0))

        let gamma = try viewer.line(of: .heading(2))
        viewer.state.top = gamma
        let fourRow = try viewer.line(of: .task(3)) - gamma
        #expect(viewer.press(.mouseDown(column: 0, row: fourRow)) == [.toggle(taskIndex: 3)])
        #expect(viewer.state.focus == .task(3))
    }

    @Test func clickOnATaskTicksOnlyFromTheGutterThroughItsMark() throws {
        var viewer = Viewer(sectionsMarkdown)
        let row = try viewer.line(of: .task(0))
        #expect(viewer.layout.lines[row].content.plainText.hasPrefix("[ ] one"))
        // Gutter: columns 0 and 1; the mark: 2 to 4.
        for column in 0...4 {
            viewer.state.focus = nil
            #expect(viewer.press(.mouseDown(column: column, row: row)) == [.toggle(taskIndex: 0)], "column \(column)")
        }
        // The space after the mark and the text only focus the task.
        for column in [5, 6, 9, 40] {
            viewer.state.focus = nil
            #expect(viewer.press(.mouseDown(column: column, row: row)) == [], "column \(column)")
            #expect(viewer.state.focus == .task(0))
        }
    }

    @Test func clickOnANestedTaskCountsItsPrefixAsPartOfTheMark() throws {
        var viewer = Viewer("> - [ ] quoted\n\n- a\n  - [ ] nested")
        let quoted = try viewer.line(of: .task(0))
        #expect(viewer.layout.lines[quoted].content.plainText == "│ [ ] quoted")
        #expect(viewer.press(.mouseDown(column: 6, row: quoted)) == [.toggle(taskIndex: 0)])
        #expect(viewer.press(.mouseDown(column: 7, row: quoted)) == [])
        let nested = try viewer.line(of: .task(1))
        #expect(viewer.layout.lines[nested].content.plainText == "  [ ] nested")
        #expect(viewer.press(.mouseDown(column: 6, row: nested)) == [.toggle(taskIndex: 1)])
        #expect(viewer.press(.mouseDown(column: 7, row: nested)) == [])
        #expect(viewer.state.focus == .task(1))
    }

    @Test func clickOnAHeadingFocusesIt() throws {
        var viewer = Viewer(sectionsMarkdown)
        #expect(viewer.press(.mouseDown(column: 4, row: try viewer.line(of: .heading(0)))) == [])
        #expect(viewer.state.focus == .heading(0))
    }

    @Test func clickElsewhereDoesNothing() throws {
        var viewer = Viewer(sectionsMarkdown)
        #expect(viewer.press(.mouseDown(column: 4, row: 1)) == [])
        #expect(viewer.press(.mouseDown(column: 4, row: 2)) == [])
        #expect(viewer.press(.mouseDown(column: 4, row: 19)) == [])
        #expect(viewer.state.focus == nil)

        var short = Viewer("- [ ] a")
        #expect(short.press(.mouseDown(column: 0, row: 3)) == [])
        #expect(short.state.focus == nil)
    }

    // MARK: Pasting

    @Test func aPasteGoesIntoAnOpenSearchAsItsFirstLineWithoutControls() {
        var viewer = Viewer(needlesMarkdown)
        viewer.press(.character("/"), .character("N"))
        #expect(viewer.press(.paste("eed\u{1B}[31mle\tx\r\nsecond line")) == [])
        #expect(viewer.state.mode == .search(text: "Need[31mlex"))
        viewer.press(.enter)
        #expect(viewer.state.searchText == "Need[31mlex")
    }

    @Test(arguments: ["  q", " \r\n ", "c", "m", "o", "/x\r", "\u{1A}", "\u{03}"])
    func aPasteOutsideASearchDoesNothing(text: String) throws {
        var viewer = Viewer(sectionsMarkdown)
        viewer.state.focus = .task(0)
        let before = viewer.state
        #expect(viewer.press(.paste(text)) == [])
        #expect(viewer.state == before)

        viewer.press(.character("o"))
        let outline = viewer.state
        #expect(viewer.press(.paste(text)) == [])
        #expect(viewer.state == outline)

        var code = Viewer(codeMarkdown)
        code.press(.character("c"))
        let choosing = code.state
        #expect(code.press(.paste(text)) == [])
        #expect(code.state == choosing)
    }

    // MARK: Quitting and other keys

    @Test func quitSuspendAndRedrawKeys() {
        var viewer = Viewer(sectionsMarkdown)
        #expect(viewer.press(.character("q")) == [.quit])
        #expect(viewer.press(.control("c")) == [.quit])
        #expect(viewer.press(.control("z")) == [.suspend])
        #expect(viewer.press(.control("l")) == [.repaint])
    }

    @Test func anyKeyClearsANotice() {
        var viewer = Viewer(sectionsMarkdown)
        viewer.state.notice = "No matches"
        viewer.press(.down)
        #expect(viewer.state.notice == nil)
        viewer.state.notice = "No headings"
        viewer.press(.control("l"))
        #expect(viewer.state.notice == nil)
    }

    // MARK: Handing off to the editor, the app and Finder

    @Test func eAEditsTheFocusedStopsLine() {
        var viewer = Viewer(sectionsMarkdown)
        viewer.press(.tab, .tab)
        #expect(viewer.state.focus == .task(0))
        #expect(viewer.press(.character("e")) == [.edit(sourceLine: viewer.document.tasks[0].line)])
        viewer.press(.character("]"))
        #expect(viewer.state.focus == .heading(1))
        #expect(viewer.press(.character("e")) == [.edit(sourceLine: viewer.document.headings[1].line)])
        // The view is left where it is.
        let top = viewer.state.top
        viewer.press(.character("e"))
        #expect(viewer.state.top == top && viewer.state.mode == .reading)
    }

    @Test func eWithoutAFocusEditsTheTopLine() {
        var viewer = Viewer(sectionsMarkdown)
        #expect(viewer.press(.character("e")) == [.edit(sourceLine: 1)])
        viewer.press(.character("d"))
        let topSourceLine = viewer.layout.lines[viewer.state.top].sourceLine
        #expect(topSourceLine > 1)
        #expect(viewer.press(.character("e")) == [.edit(sourceLine: topSourceLine)])
        // An empty document has no lines: the editor opens at line 1.
        var empty = Viewer("")
        #expect(empty.press(.character("e")) == [.edit(sourceLine: 1)])
    }

    @Test func capitalAOpensInApp() {
        var viewer = Viewer(sectionsMarkdown)
        #expect(viewer.press(.character("A")) == [.openInApp])
        // Lower case does nothing.
        #expect(viewer.press(.character("a")) == [])
    }

    @Test func capitalFReveals() {
        var viewer = Viewer(sectionsMarkdown)
        #expect(viewer.press(.character("F")) == [.revealInFinder])
        #expect(viewer.press(.character("f")) == [])
    }

    @Test func handOffKeysTypeIntoASearchAndDoNothingInOverlays() {
        var viewer = Viewer(sectionsMarkdown)
        viewer.press(.character("/"))
        #expect(viewer.press(.character("e"), .character("A"), .character("F")) == [])
        #expect(viewer.state.mode == .search(text: "eAF"))
        viewer.press(.escape, .character("?"))
        #expect(viewer.press(.character("e"), .character("A"), .character("F")) == [])
        viewer.press(.escape, .character("o"))
        #expect(viewer.press(.character("e"), .character("A"), .character("F")) == [])
    }

    // MARK: Adopting a new layout

    /// A wrapped paragraph and an eight-line code block between fillers, long enough to scroll.
    private static let blocksMarkdown = filler(1...3) + "\n\n" + Array(repeating: "word", count: 80).joined(separator: " ")
        + "\n\n```\n" + (1...8).map { "code \($0)" }.joined(separator: "\n") + "\n```\n\n" + filler(4...30)

    private static let unpositioned = ViewAnchor(sourceLine: 1, offset: 0, focusRow: nil)

    /// Adopting the layout already on screen, with its own anchor, leaves the view where it is.
    private static func expectRoundTrip(top: Int, in viewer: Viewer, sourceLocation: SourceLocation = #_sourceLocation) {
        var viewer = viewer
        viewer.state.top = top
        viewer.state.adopt(layout: viewer.layout, document: viewer.document,
                           keeping: viewer.state.anchor(in: viewer.layout), previousFocus: nil)
        #expect(viewer.state.top == top, sourceLocation: sourceLocation)
    }

    @Test func adoptRoundTripsMidParagraph() throws {
        let viewer = Viewer(Self.blocksMarkdown)
        let first = try #require(viewer.layout.lines.firstIndex { $0.content.plainText.hasPrefix("word") })
        #expect(viewer.layout.lines[first + 3].content.plainText.hasPrefix("word"))
        Self.expectRoundTrip(top: first + 2, in: viewer)
    }

    @Test func adoptRoundTripsOnTheFifthLineOfACodeBlock() throws {
        let viewer = Viewer(Self.blocksMarkdown)
        let first = try #require(viewer.layout.lines.firstIndex { $0.codeBlock == 0 })
        #expect(viewer.layout.lines[first + 4].content.plainText == "│ code 5")
        Self.expectRoundTrip(top: first + 4, in: viewer)
    }

    @Test func adoptRoundTripsOnTheBlankLineAfterABlock() throws {
        let viewer = Viewer(Self.blocksMarkdown)
        let last = try #require(viewer.layout.lines.lastIndex { $0.content.plainText.hasPrefix("word") })
        #expect(viewer.layout.lines[last + 1].content.plainText.isEmpty)
        Self.expectRoundTrip(top: last + 1, in: viewer)
    }

    @Test func adoptKeepsTheSourceLineAtTheTopAcrossWidths() throws {
        // A long paragraph above the anchored one wraps onto more lines at the narrower width, so
        // the anchored line's index differs between the layouts.
        let above = Array(repeating: "lorem", count: 40).joined(separator: " ")
        var viewer = Viewer(above + "\n\n" + Self.blocksMarkdown)
        let first = try #require(viewer.layout.lines.firstIndex { $0.content.plainText.hasPrefix("word") })
        viewer.state.top = first + 1
        let anchor = viewer.state.anchor(in: viewer.layout)
        #expect(anchor.offset == 1)
        let narrow = Viewer.layOut(viewer.document, columns: 30)
        let narrowFirst = narrow.firstLineIndex(atOrAfterSourceLine: anchor.sourceLine)
        #expect(narrowFirst != first)
        viewer.state.size = TerminalSize(columns: 30, rows: 20)
        viewer.state.adopt(layout: narrow, document: viewer.document, keeping: anchor, previousFocus: nil)
        #expect(narrow.lines[viewer.state.top].sourceLine == anchor.sourceLine)
        #expect(viewer.state.top == narrowFirst + 1)
    }

    /// A task on rendered line 50 of 101.
    private static let deepTaskMarkdown = filler(1...25) + "\n\n- [ ] target\n\n" + filler(26...50)

    /// Anchors with the task focused on row 15 at 60 × 20, resizes to `rows`, adopts the same
    /// layout, and checks the focus is visible whenever the viewport has rows.
    private static func adoptAfterResize(rows: Int, sourceLocation: SourceLocation = #_sourceLocation) throws -> Viewer {
        var viewer = Viewer(deepTaskMarkdown)
        let line = try viewer.line(of: .task(0))
        #expect(line == 50, sourceLocation: sourceLocation)
        viewer.state.top = line - 15
        viewer.state.focus = .task(0)
        let anchor = viewer.state.anchor(in: viewer.layout)
        #expect(anchor.focusRow == 15, sourceLocation: sourceLocation)
        viewer.state.size = TerminalSize(columns: 60, rows: rows)
        viewer.state.adopt(layout: viewer.layout, document: viewer.document, keeping: anchor,
                           previousFocus: (stop: .task(0), text: "- [ ] target"))
        #expect(viewer.state.focus == .task(0), sourceLocation: sourceLocation)
        #expect((0...viewer.maximumTop).contains(viewer.state.top), sourceLocation: sourceLocation)
        if viewer.state.viewportHeight > 0 {
            #expect((viewer.state.top..<viewer.state.top + viewer.state.viewportHeight).contains(line),
                    sourceLocation: sourceLocation)
        }
        return viewer
    }

    @Test func adoptKeepsAFocusVisibleWhenTheViewportShrinks() throws {
        let viewer = try Self.adoptAfterResize(rows: 5)
        #expect(viewer.state.viewportHeight == 4)
        #expect(try viewer.line(of: .task(0)) - viewer.state.top == 3)
    }

    @Test func adoptKeepsAFocusVisibleInAOneRowViewport() throws {
        let viewer = try Self.adoptAfterResize(rows: 2)
        #expect(viewer.state.top == 50)
    }

    @Test func adoptWithAZeroRowViewportDoesNotTrap() throws {
        let viewer = try Self.adoptAfterResize(rows: 1)
        #expect(viewer.state.viewportHeight == 0)
        #expect(viewer.state.top == 50)
    }

    @Test func adoptKeepsTheFocusRowWhenTheViewportGrows() throws {
        let viewer = try Self.adoptAfterResize(rows: 40)
        #expect(try viewer.line(of: .task(0)) - viewer.state.top == 15)
    }

    @Test func anchorRecordsTheVisibleFocusRow() throws {
        var viewer = Viewer(sectionsMarkdown)
        viewer.state.focus = .task(0)
        #expect(viewer.state.anchor(in: viewer.layout).focusRow == (try viewer.line(of: .task(0))))
        viewer.state.focus = .task(4)
        #expect(viewer.state.anchor(in: viewer.layout).focusRow == nil)
    }

    @Test func adoptKeepsAVisibleFocusOnItsScreenRowWhenLinesAreInsertedAbove() throws {
        var viewer = Viewer(sectionsMarkdown)
        let task = try viewer.line(of: .task(2))
        viewer.state.top = task - 7
        viewer.state.focus = .task(2)
        let anchor = viewer.state.anchor(in: viewer.layout)
        #expect(anchor.focusRow == 7)
        let inserted = sectionsMarkdown.replacingOccurrences(
            of: "Filler 1.", with: "Inserted one.\nInserted two.\nInserted three.\n\nFiller 1.")
        let new = Viewer(inserted)
        viewer.state.adopt(layout: new.layout, document: new.document, keeping: anchor,
                           previousFocus: (stop: .task(2), text: "- [ ] three"))
        #expect(viewer.state.focus == .task(2))
        #expect(try new.line(of: .task(2)) - viewer.state.top == 7)
    }

    private static let threeParagraphsAbove = "Inserted one.\n\nInserted two.\n\nInserted three.\n\n"

    @Test func linesInsertedAboveWithNothingFocusedKeepTheTopLineText() throws {
        var viewer = Viewer(sectionsMarkdown)
        viewer.state.top = try #require(viewer.layout.lines.firstIndex { $0.content.plainText == "Filler 20." })
        let anchor = viewer.state.anchor(in: viewer.layout)
        #expect(anchor.topText == "Filler 20.")
        let new = Viewer(Self.threeParagraphsAbove + sectionsMarkdown)
        viewer.state.adopt(layout: new.layout, document: new.document, keeping: anchor, previousFocus: nil)
        #expect(viewer.state.focus == nil)
        #expect(new.layout.lines[viewer.state.top].content.plainText == "Filler 20.")
    }

    @Test func linesRemovedAboveWithNothingFocusedKeepTheTopLineText() throws {
        let original = Self.threeParagraphsAbove + sectionsMarkdown
        var viewer = Viewer(original)
        viewer.state.top = try #require(viewer.layout.lines.firstIndex { $0.content.plainText == "Filler 20." })
        let anchor = viewer.state.anchor(in: viewer.layout)
        let new = Viewer(sectionsMarkdown)
        viewer.state.adopt(layout: new.layout, document: new.document, keeping: anchor, previousFocus: nil)
        #expect(new.layout.lines[viewer.state.top].content.plainText == "Filler 20.")
    }

    @Test func aTopLineTextMovedFurtherThanOneViewportFallsBackToTheSourceLine() throws {
        var viewer = Viewer(sectionsMarkdown)
        viewer.state.top = try #require(viewer.layout.lines.firstIndex { $0.content.plainText == "Filler 20." })
        let anchor = viewer.state.anchor(in: viewer.layout)
        // Twenty paragraphs are forty rendered lines, more than the 19-row viewport.
        let new = Viewer((1...20).map { "Inserted \($0)." }.joined(separator: "\n\n") + "\n\n" + sectionsMarkdown)
        viewer.state.adopt(layout: new.layout, document: new.document, keeping: anchor, previousFocus: nil)
        #expect(viewer.state.top == new.layout.firstLineIndex(atOrAfterSourceLine: anchor.sourceLine))
        #expect(new.layout.lines[viewer.state.top].content.plainText != "Filler 20.")
    }

    @Test func aWidthChangeIgnoresARepeatedTopLineTextAndKeepsTheSourceLineRule() throws {
        // At 60 columns the paragraph's second line is "Repeated.", which is also the next
        // paragraph. At 30 columns the paragraph wraps differently, so only the source line counts.
        let paragraph = Array(repeating: "word", count: 11).joined(separator: " ") + " Repeated."
        var viewer = Viewer(filler(1...3) + "\n\n" + paragraph + "\n\nRepeated.\n\n" + filler(4...30))
        let first = try #require(viewer.layout.lines.firstIndex { $0.content.plainText.hasPrefix("word") })
        try #require(viewer.layout.lines[first + 1].content.plainText == "Repeated.")
        viewer.state.top = first + 1
        let anchor = viewer.state.anchor(in: viewer.layout)
        let narrow = Viewer.layOut(viewer.document, columns: 30)
        let expected = narrow.firstLineIndex(atOrAfterSourceLine: anchor.sourceLine) + 1
        try #require(narrow.lines[expected].content.plainText != "Repeated.")
        viewer.state.size = TerminalSize(columns: 30, rows: 20)
        viewer.state.adopt(layout: narrow, document: viewer.document, keeping: anchor, previousFocus: nil)
        #expect(viewer.state.top == expected)
    }

    @Test func aBlankTopLineWithLinesInsertedAboveKeepsTheSourceLineRule() throws {
        var viewer = Viewer(sectionsMarkdown)
        let filler19 = try #require(viewer.layout.lines.firstIndex { $0.content.plainText == "Filler 19." })
        try #require(viewer.layout.lines[filler19 + 1].content.plainText.isEmpty)
        viewer.state.top = filler19 + 1
        let anchor = viewer.state.anchor(in: viewer.layout)
        #expect(anchor.topText == "")
        // One paragraph of two source lines: everything below moves down three source lines.
        let new = Viewer("Inserted one.\nInserted two.\n\n" + sectionsMarkdown)
        let first = new.layout.firstLineIndex(atOrAfterSourceLine: anchor.sourceLine)
        var expected = first
        if new.layout.lines[first].sourceLine == anchor.sourceLine {
            let run = new.layout.lines[first...].prefix { $0.sourceLine == anchor.sourceLine }.count
            expected = first + min(anchor.offset, run - 1)
        }
        try #require(!new.layout.lines[expected].content.plainText.isEmpty)
        viewer.state.adopt(layout: new.layout, document: new.document, keeping: anchor, previousFocus: nil)
        #expect(viewer.state.top == expected)
    }

    @Test func adoptPositionsBySourceLineWhenTheFocusedTaskWasRemoved() throws {
        var viewer = Viewer(sectionsMarkdown)
        viewer.state.top = try #require(viewer.layout.lines.firstIndex { $0.content.plainText == "Filler 12." })
        viewer.state.focus = .task(2)
        let anchor = viewer.state.anchor(in: viewer.layout)
        #expect(anchor.focusRow != nil)
        let removed = Viewer(sectionsMarkdown.replacingOccurrences(of: "- [ ] three\n\n", with: ""))
        viewer.state.adopt(layout: removed.layout, document: removed.document, keeping: anchor,
                           previousFocus: (stop: .task(2), text: "- [ ] three"))
        #expect(removed.layout.lines[viewer.state.top].content.plainText == "Filler 12.")
        // The same kind of stop at the old index still exists, so the focus moves to it.
        #expect(viewer.state.focus == .task(2))
        #expect(removed.document.tasks[2].lineText == "- [ ] four")
    }

    @Test func adoptFocusesTheNearestStopAfterTheOldFocusWhenItsIndexIsGone() throws {
        var viewer = Viewer(sectionsMarkdown)
        let five = try viewer.line(of: .task(4))
        viewer.state.top = five - 5
        viewer.state.focus = .task(4)
        let anchor = viewer.state.anchor(in: viewer.layout)
        let topText = viewer.layout.lines[five - 5].content.plainText
        let changed = Viewer(sectionsMarkdown.replacingOccurrences(of: "- [x] five", with: "- five") + "\n\n## Delta")
        #expect(changed.document.tasks.count == 4)
        viewer.state.adopt(layout: changed.layout, document: changed.document, keeping: anchor,
                           previousFocus: (stop: .task(4), text: "- [x] five"))
        #expect(viewer.state.focus == .heading(3))
        #expect(changed.layout.lines[viewer.state.top].content.plainText == topText)
    }

    @Test func adoptKeepsTheFocusWhenTheStopHasTheSameText() {
        var viewer = Viewer(sectionsMarkdown)
        let document = MarkdownParser.parse(Data(sectionsMarkdown.utf8))
        viewer.state.adopt(layout: viewer.layout, document: document, keeping: Self.unpositioned,
                           previousFocus: (stop: .task(2), text: "- [ ] three"))
        #expect(viewer.state.focus == .task(2))
        viewer.state.adopt(layout: viewer.layout, document: document, keeping: Self.unpositioned,
                           previousFocus: (stop: .heading(1), text: "Beta"))
        #expect(viewer.state.focus == .heading(1))
    }

    @Test func adoptKeepsTheFocusOnATaskThatWasTicked() {
        let ticked = sectionsMarkdown.replacingOccurrences(of: "- [ ] three", with: "- [x] three")
        var viewer = Viewer(ticked)
        viewer.state.adopt(layout: viewer.layout, document: viewer.document, keeping: Self.unpositioned,
                           previousFocus: (stop: .task(2), text: "- [ ] three"))
        #expect(viewer.state.focus == .task(2))
    }

    /// Focuses `stop` in `old`, visible on row `row`, then adopts the layout of `new` with that
    /// anchor and the stop's text. Returns the viewer, showing `new`'s layout.
    private static func adoptFocused(
        _ stop: Stop, row: Int, from old: String, to new: String, sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> Viewer {
        var viewer = Viewer(old)
        let line = try viewer.line(of: stop)
        viewer.state.top = max(line - row, 0)
        viewer.state.focus = stop
        let anchor = viewer.state.anchor(in: viewer.layout)
        #expect(anchor.focusRow == line - viewer.state.top, sourceLocation: sourceLocation)
        let text = try #require(ViewState.focusText(of: stop, in: viewer.document))
        let changed = Viewer(new)
        viewer.state.adopt(layout: changed.layout, document: changed.document, keeping: anchor,
                           previousFocus: (stop: stop, text: text))
        viewer.document = changed.document
        viewer.layout = changed.layout
        return viewer
    }

    @Test func adoptFollowsAFocusedTaskWhenATaskIsInsertedAboveIt() throws {
        let old = filler(1...4) + "\n\n- [ ] Apples\n- [ ] Bread\n- [ ] Cheese\n\n" + filler(5...30)
        let new = old.replacingOccurrences(of: "- [ ] Bread", with: "- [ ] Inserted\n- [ ] Bread")
        let viewer = try Self.adoptFocused(.task(2), row: 6, from: old, to: new)
        #expect(viewer.state.focus == .task(3))
        #expect(viewer.document.tasks[3].lineText == "- [ ] Cheese")
        #expect(try viewer.line(of: .task(3)) - viewer.state.top == 6, "the focus keeps its screen row")
    }

    @Test func adoptFollowsAFocusedTaskWhenATaskAboveItIsRemoved() throws {
        let old = filler(1...4) + "\n\n- [ ] Apples\n- [ ] Bread\n- [ ] Cheese\n- [ ] Dates\n\n" + filler(5...30)
        let new = old.replacingOccurrences(of: "- [ ] Apples\n", with: "")
        let viewer = try Self.adoptFocused(.task(2), row: 9, from: old, to: new)
        #expect(viewer.state.focus == .task(1))
        #expect(viewer.document.tasks[1].lineText == "- [ ] Cheese")
        #expect(try viewer.line(of: .task(1)) - viewer.state.top == 9)
    }

    @Test func adoptFollowsAFocusedHeadingWhenAHeadingIsInsertedAboveIt() throws {
        let old = "# One\n\n" + filler(1...4) + "\n\n## Two\n\n" + filler(5...30)
        let new = old.replacingOccurrences(of: "## Two", with: "## Inserted\n\n## Two")
        let viewer = try Self.adoptFocused(.heading(1), row: 4, from: old, to: new)
        #expect(viewer.state.focus == .heading(2))
        #expect(viewer.document.headings[2].text == "Two")
        #expect(try viewer.line(of: .heading(2)) - viewer.state.top == 4)
    }

    @Test func adoptPicksTheNearestOfSeveralTasksWithTheSameText() throws {
        // Tasks dup, a, b, dup with the last focused; one inserted at the top makes index 3 "b".
        // Both "dup" tasks match; the one at index 4 is nearer the old index.
        let old = "- [ ] dup\n- [ ] a\n- [ ] b\n- [ ] dup\n\n" + filler(1...30)
        let new = "- [ ] new\n" + old
        let viewer = try Self.adoptFocused(.task(3), row: 3, from: old, to: new)
        #expect(viewer.state.focus == .task(4))
    }

    @Test func adoptBreaksATieBetweenEquallyNearMatchesByTheSourceLine() throws {
        // Old: a, dup (focused, line 2), b. New: dup (line 1), c, then dup (line 6) in a second
        // list. Both are one index from the old one; the first is nearer the old source line.
        let old = "- [ ] a\n- [ ] dup\n- [ ] b\n\n" + filler(1...30)
        let new = "- [ ] dup\n- [ ] c\n\nPara.\n\n- [ ] dup\n\n" + filler(1...30)
        let viewer = try Self.adoptFocused(.task(1), row: 1, from: old, to: new)
        #expect(viewer.state.focus == .task(0))
    }

    @Test func adoptingAHighlightedLayoutKeepsTheCopyChoiceOpen() {
        var viewer = Viewer(codeMarkdown)
        viewer.press(.character("c"))
        #expect(viewer.state.mode == .copyChoice(blocks: [0, 1]))
        let highlighted = DocumentLayout.layOut(
            viewer.document, options: LayoutOptions(width: 58), highlights: [0: [HighlightToken(kind: "keyword", text: "let a = 1\n")]])
        viewer.state.adopt(layout: highlighted, document: viewer.document, keeping: viewer.state.anchor(in: viewer.layout),
                           previousFocus: nil, keepsMode: true)
        viewer.layout = highlighted
        #expect(viewer.state.mode == .copyChoice(blocks: [0, 1]))
        #expect(viewer.press(.character("b")) == [.copyCodeBlock(1)])
    }

    @Test func adoptingAHighlightedLayoutKeepsAnOpenSearchAndTheActiveOne() {
        var viewer = Viewer(needlesMarkdown)
        viewer.state.searchText = "needle"
        viewer.press(.character("/"), .character("x"))
        viewer.state.adopt(layout: viewer.layout, document: viewer.document, keeping: viewer.state.anchor(in: viewer.layout),
                           previousFocus: nil, keepsMode: true)
        #expect(viewer.state.mode == .search(text: "x"))
        #expect(viewer.state.searchText == "needle")
    }

    @Test func adoptingANewDocumentStillClosesTheCopyChoice() {
        var viewer = Viewer(codeMarkdown)
        viewer.press(.character("c"))
        viewer.state.adopt(layout: viewer.layout, document: viewer.document, keeping: viewer.state.anchor(in: viewer.layout),
                           previousFocus: nil)
        #expect(viewer.state.mode == .reading)
    }

    @Test func adoptOfAnEmptyDocumentClearsTheFocusAndTop() {
        var viewer = Viewer("")
        viewer.state.top = 40
        viewer.state.adopt(layout: viewer.layout, document: viewer.document,
                           keeping: ViewAnchor(sourceLine: 50, offset: 3, focusRow: 4),
                           previousFocus: (stop: .task(2), text: "- [ ] three"))
        #expect(viewer.state.focus == nil)
        #expect(viewer.state.top == 0)
    }

    @Test func adoptClampsTheTopWhenTheDocumentShrank() {
        var viewer = Viewer(filler(1...10))
        viewer.state.top = 71
        viewer.state.adopt(layout: viewer.layout, document: viewer.document,
                           keeping: ViewAnchor(sourceLine: 80, offset: 2, focusRow: nil), previousFocus: nil)
        #expect(viewer.state.top == viewer.maximumTop)
        #expect(viewer.state.top == 0)
    }

    @Test func anchorOfAnEmptyLayoutIsTheFirstLine() {
        let viewer = Viewer("")
        #expect(viewer.state.anchor(in: viewer.layout) == Self.unpositioned)
    }

    // MARK: Links

    /// Two links near the top, one far below them, and the heading that one points at.
    private static let linksMarkdown = """
        # Links

        See [the notes](file:///tmp/plan/notes.md) and [the site](https://example.com/).

        \(filler(1...30))

        ## Far

        A [jump](#links) back up.
        """

    private static func linkLine(_ text: String, in viewer: Viewer) throws -> Int {
        try #require(viewer.layout.lines.firstIndex { $0.content.plainText.contains(text) })
    }

    @Test func theLayoutListsEveryLinkInDocumentOrderWithItsFirstLine() throws {
        let viewer = Viewer(Self.linksMarkdown)
        let see = try Self.linkLine("the notes", in: viewer)
        let far = try Self.linkLine("jump", in: viewer)
        #expect(viewer.layout.links == [
            LaidOutLink(destination: "file:///tmp/plan/notes.md", line: see),
            LaidOutLink(destination: "https://example.com/", line: see),
            LaidOutLink(destination: "#links", line: far),
        ])
        let ordinals = viewer.layout.lines[see].content.spans.compactMap(\.style.linkOrdinal)
        #expect(Set(ordinals) == [0, 1])
    }

    @Test func linksInATableAreCountedInReadingOrder() {
        let viewer = Viewer("| A | B |\n|---|---|\n| [one](1.md) | [two](2.md) |\n| [three](3.md) | x |\n")
        #expect(viewer.layout.links.map(\.destination) == ["1.md", "2.md", "3.md"])
        #expect(viewer.layout.links.allSatisfy { $0.line != nil })
    }

    @Test func lFocusesTheNextLinkAndScrollsItIn() throws {
        var viewer = Viewer(Self.linksMarkdown)
        let see = try Self.linkLine("the notes", in: viewer)
        let far = try Self.linkLine("jump", in: viewer)
        #expect(viewer.press(.character("l")) == [])
        #expect(viewer.state.linkFocus == LinkFocus(line: see, ordinal: 0, destination: "file:///tmp/plan/notes.md"))
        #expect(viewer.state.top == 0)
        viewer.press(.character("l"))
        #expect(viewer.state.linkFocus == LinkFocus(line: see, ordinal: 1, destination: "https://example.com/"))
        viewer.press(.character("l"))
        #expect(viewer.state.linkFocus == LinkFocus(line: far, ordinal: 2, destination: "#links"))
        #expect(viewer.state.top == min(far - ViewState.focusRow, viewer.maximumTop))
        // At the last link, as Tab at the last stop: it stays.
        viewer.press(.character("l"))
        #expect(viewer.state.linkFocus?.ordinal == 2)
    }

    @Test func capitalLWalksBackFromTheLastLink() throws {
        var viewer = Viewer(Self.linksMarkdown)
        viewer.press(.character("L"))
        #expect(viewer.state.linkFocus?.ordinal == 2)
        viewer.press(.character("L"))
        #expect(viewer.state.linkFocus?.ordinal == 1)
        #expect(viewer.state.top == max(try Self.linkLine("the notes", in: viewer) - ViewState.focusRow, 0))
        viewer.press(.character("L"), .character("L"))
        #expect(viewer.state.linkFocus?.ordinal == 0)
    }

    @Test func lWithNoLinksSaysSo() {
        var viewer = Viewer(sectionsMarkdown)
        #expect(viewer.press(.character("l")) == [])
        #expect(viewer.state.linkFocus == nil)
        #expect(viewer.state.notice == "No links")
    }

    @Test func enterOnAFocusedLinkFollowsIt() {
        var viewer = Viewer(Self.linksMarkdown)
        viewer.press(.character("l"))
        #expect(viewer.press(.enter) == [.followLink("file:///tmp/plan/notes.md")])
        viewer.press(.character("l"))
        #expect(viewer.press(.character(" ")) == [.followLink("https://example.com/")])
        // Following leaves the focus where it was, for when the reader comes back.
        #expect(viewer.state.linkFocus?.ordinal == 1)
    }

    @Test func enterOnAFocusedLinkScrolledAwayBringsItBackFirst() throws {
        var viewer = Viewer(Self.linksMarkdown)
        viewer.press(.character("l"), .character("G"))
        #expect(viewer.state.top > 0)
        #expect(viewer.press(.enter) == [])
        #expect(viewer.state.visibleLines(in: viewer.layout).contains(try Self.linkLine("the notes", in: viewer)))
        #expect(viewer.press(.enter) == [.followLink("file:///tmp/plan/notes.md")])
    }

    /// A task whose text is a link: Tab can focus the task and `l` the link on the same line.
    private static let taskWithLink = "# Plan\n\n- [ ] Read [the notes](notes.md)\n"

    @Test func lClearsTheStopFocusSoEnterFollowsTheLink() {
        var viewer = Viewer(Self.taskWithLink)
        viewer.press(.tab, .tab)
        #expect(viewer.state.focus == .task(0))
        viewer.press(.character("l"))
        #expect(viewer.state.focus == nil)
        #expect(viewer.state.linkFocus?.destination == "notes.md")
        #expect(viewer.press(.enter) == [.followLink("notes.md")])
    }

    @Test func tabClearsLinkFocusSoEnterTicks() {
        var viewer = Viewer(Self.taskWithLink)
        viewer.press(.character("l"), .tab)
        #expect(viewer.state.linkFocus == nil)
        #expect(viewer.state.focus == .heading(0))
        viewer.press(.tab)
        #expect(viewer.press(.enter) == [.toggle(taskIndex: 0)])
    }

    @Test(arguments: [Key.backTab, .character("]"), .character("["), .escape])
    func otherKeysClearLinkFocus(key: Key) {
        var viewer = Viewer(Self.taskWithLink)
        viewer.press(.character("l"))
        #expect(viewer.state.linkFocus != nil)
        viewer.press(key)
        #expect(viewer.state.linkFocus == nil)
    }

    @Test func clickingAStopClearsLinkFocus() throws {
        var viewer = Viewer(Self.taskWithLink)
        viewer.press(.character("l"))
        let row = try viewer.line(of: .task(0)) - viewer.state.top
        // On the task's text, past its mark: focuses it without ticking.
        #expect(viewer.press(.mouseDown(column: 20, row: row)) == [])
        #expect(viewer.state.focus == .task(0))
        #expect(viewer.state.linkFocus == nil)
    }

    @Test func choosingAHeadingInTheOutlineClearsLinkFocus() {
        var viewer = Viewer(Self.linksMarkdown)
        viewer.press(.character("l"), .character("o"), .down, .enter)
        #expect(viewer.state.focus == .heading(1))
        #expect(viewer.state.linkFocus == nil)
    }

    @Test func backspaceGoesBack() {
        var viewer = Viewer(Self.linksMarkdown)
        #expect(viewer.press(.backspace) == [.goBack])
    }

    @Test func showingAHeadingByItsAnchorFocusesIt() throws {
        var viewer = Viewer(Self.linksMarkdown)
        viewer.press(.character("l"))
        let (document, layout) = (viewer.document, viewer.layout)
        let far = viewer.state.showHeading(anchor: "far", document: document, layout: layout)
        #expect(far)
        #expect(viewer.state.focus == .heading(1))
        #expect(viewer.state.linkFocus == nil)
        #expect(viewer.state.top == min(try viewer.line(of: .heading(1)) - ViewState.focusRow, viewer.maximumTop))
        // As the app does: exactly first, then ignoring case.
        let links = viewer.state.showHeading(anchor: "LINKS", document: document, layout: layout)
        #expect(links)
        #expect(viewer.state.focus == .heading(0))
        let nowhere = viewer.state.showHeading(anchor: "nowhere", document: document, layout: layout)
        #expect(!nowhere)
        #expect(viewer.state.focus == .heading(0))
    }

    /// Five columns of at least 8 cells cannot fit 38: the table scrolls sideways, its last
    /// column (holding the link) beyond the right edge.
    private static let wideTableWithLink = """
        | Column 1 | Column 2 | Column 3 | Column 4 | Column 5 |
        |---|---|---|---|---|
        | aaaaaaaa | bbbbbbbb | cccccccc | dddddddd | [farlink](far.md) |
        """

    private static func linkIsOnScreen(_ viewer: Viewer) -> Bool {
        viewer.frame().dropLast().contains { $0.plainText.contains("farlink") }
    }

    @Test func aLinkInATableScrolledSidewaysIsBroughtIntoViewWhenFocused() {
        var viewer = Viewer(Self.wideTableWithLink, columns: 40)
        #expect(viewer.layout.widestTableOverflow > 0)
        #expect(!Self.linkIsOnScreen(viewer))
        viewer.press(.character("l"))
        #expect(viewer.state.sideways > 0)
        #expect(Self.linkIsOnScreen(viewer))
    }

    @Test func aLinkScrolledOutOfViewSidewaysIsBroughtBackBeforeItIsFollowed() {
        var viewer = Viewer(Self.wideTableWithLink, columns: 40)
        viewer.press(.character("l"))
        while viewer.state.sideways > 0 { viewer.press(.left) }
        #expect(!Self.linkIsOnScreen(viewer))
        #expect(viewer.press(.enter) == [])
        #expect(Self.linkIsOnScreen(viewer))
        #expect(viewer.press(.enter) == [.followLink("far.md")])
    }

    @Test func adoptKeepsTheLinkFocusAtANewWidth() throws {
        var viewer = Viewer(Self.linksMarkdown)
        viewer.press(.character("l"), .character("l"), .character("l"))
        let anchor = viewer.state.anchor(in: viewer.layout)
        viewer.layout = Viewer.layOut(viewer.document, columns: 24)
        viewer.state.size = TerminalSize(columns: 24, rows: 20)
        viewer.state.adopt(layout: viewer.layout, document: viewer.document, keeping: anchor, previousFocus: nil)
        let far = try Self.linkLine("jump", in: viewer)
        #expect(viewer.state.linkFocus == LinkFocus(line: far, ordinal: 2, destination: "#links"))
    }

    @Test func adoptFollowsAFocusedLinkWhenALinkIsInsertedAboveIt() {
        var viewer = Viewer(Self.linksMarkdown)
        viewer.press(.character("l"), .character("l"))
        let edited = MarkdownParser.parse(Data(("[new](new.md)\n\n" + Self.linksMarkdown).utf8))
        viewer.layout = Viewer.layOut(edited, columns: 60)
        viewer.state.adopt(layout: viewer.layout, document: edited, keeping: Self.unpositioned, previousFocus: nil)
        #expect(viewer.state.linkFocus?.ordinal == 2)
        #expect(viewer.state.linkFocus?.destination == "https://example.com/")
    }

    @Test func adoptDropsALinkFocusWhoseLinkIsGone() {
        var viewer = Viewer(Self.linksMarkdown)
        viewer.press(.character("l"))
        let edited = MarkdownParser.parse(Data("# Links\n\nNo links now.\n".utf8))
        viewer.layout = Viewer.layOut(edited, columns: 60)
        viewer.state.adopt(layout: viewer.layout, document: edited, keeping: Self.unpositioned, previousFocus: nil)
        #expect(viewer.state.linkFocus == nil)
    }

    @Test func theFocusedLinkIsDrawnReversedOnEveryLineItWrapsTo() throws {
        var viewer = Viewer("Start [a link whose text wraps over lines](x.md) end [other](y.md).", columns: 22)
        viewer.press(.character("l"))
        // The status bar is reversed too; only the document rows are looked at.
        let documentRows = viewer.frame().dropLast()
        let rowsWithReversedText = documentRows.map { row in
            row.spans.filter(\.style.isReversed).map(\.text).joined()
        }.filter { !$0.isEmpty }
        #expect(rowsWithReversedText.count >= 2)
        #expect(rowsWithReversedText.joined(separator: " ").split(separator: " ").joined(separator: " ")
                == "a link whose text wraps over lines")
        viewer.press(.character("l"))
        let other = viewer.frame().dropLast().flatMap(\.spans).filter(\.style.isReversed).map(\.text).joined()
        #expect(other == "other")
    }

    // MARK: Sizes

    static let everyKey: [Key] = [
        .tab, .backTab, .enter, .escape, .backspace, .up, .down, .left, .right, .pageUp,
        .pageDown, .home, .end, .scrollUp, .scrollDown, .character(" "), .character("j"), .character("k"),
        .character("g"), .character("G"), .character("/"), .character("n"), .character("N"), .character("o"),
        .character("c"), .character("m"), .character("]"), .character("["), .mouseDown(column: 0, row: 0),
        .control("l"), .control("f"), .control("b"), .character("d"), .character("u"), .character("?"),
        .character("l"), .character("L"),
    ]

    @Test(arguments: [TerminalSize(columns: 1, rows: 1), TerminalSize(columns: 10, rows: 3),
                      TerminalSize(columns: 0, rows: 0)])
    func everyKeyIsSafeAtTinySizes(size: TerminalSize) {
        #expect(Self.everyKey.count == 37)
        var viewer = Viewer(sectionsMarkdown + "\n\n" + codeMarkdown + "\n\n" + Self.linksMarkdown,
                            columns: size.columns, rows: size.rows)
        viewer.state.searchText = "filler"
        for _ in 0..<3 {
            for key in Self.everyKey {
                viewer.press(key)
                #expect(viewer.state.viewportHeight >= 0)
                #expect((0...viewer.maximumTop).contains(viewer.state.top))
            }
        }
        for key in Self.everyKey {
            var fresh = Viewer(sectionsMarkdown, columns: size.columns, rows: size.rows)
            fresh.press(key)
            #expect(fresh.state.viewportHeight >= 0)
        }
    }
}
