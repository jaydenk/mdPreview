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

    @Test func spaceAndEnterOnAFocusedTaskToggleIt() {
        var viewer = Viewer(sectionsMarkdown)
        viewer.state.focus = .task(2)
        #expect(viewer.press(.character(" ")) == [.toggle(taskIndex: 2)])
        #expect(viewer.press(.enter) == [.toggle(taskIndex: 2)])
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
        viewer.press(.character("/"), .character("n"), .character("E"), .character("E"), .character("D"),
                     .character("L"), .character("E"), .enter)
        #expect(viewer.state.mode == .reading)
        #expect(viewer.state.searchText == "nEEDLE")
        #expect(viewer.state.top == 50)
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
        viewer.press(.character("/"), .character("C"), .character("A"), .character("F"), .character("É"), .enter)
        #expect(viewer.state.notice == nil)
        #expect(viewer.state.searchText == "CAFÉ")
    }

    @Test func enterWithEmptyTextClearsTheSearch() {
        var viewer = Viewer(needlesMarkdown)
        viewer.state.searchText = "needle"
        viewer.press(.character("/"), .enter)
        #expect(viewer.state.searchText == nil)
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

    @Test func clickElsewhereDoesNothing() throws {
        var viewer = Viewer(sectionsMarkdown)
        #expect(viewer.press(.mouseDown(column: 4, row: 0)) == [])
        #expect(viewer.press(.mouseDown(column: 4, row: 1)) == [])
        #expect(viewer.press(.mouseDown(column: 4, row: 19)) == [])
        #expect(viewer.state.focus == nil)

        var short = Viewer("- [ ] a")
        #expect(short.press(.mouseDown(column: 0, row: 3)) == [])
        #expect(short.state.focus == nil)
    }

    // MARK: Quitting and other keys

    @Test func quitSuspendAndRedrawKeys() {
        var viewer = Viewer(sectionsMarkdown)
        #expect(viewer.press(.character("q")) == [.quit])
        #expect(viewer.press(.control("c")) == [.quit])
        #expect(viewer.press(.control("z")) == [.suspend])
        #expect(viewer.press(.control("l")) == [])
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

    // MARK: Adopting a new layout

    @Test func adoptKeepsTheSourceLineAtTheTopAcrossWidths() throws {
        var viewer = Viewer(sectionsMarkdown)
        viewer.state.top = try viewer.line(of: .task(2))
        let sourceLine = viewer.state.topSourceLine(in: viewer.layout)
        let narrow = Viewer.layOut(viewer.document, columns: 30)
        #expect(narrow.lineIndex(of: .task(2)) != viewer.layout.lineIndex(of: .task(2)))
        viewer.state.size = TerminalSize(columns: 30, rows: 20)
        viewer.state.adopt(layout: narrow, document: viewer.document, keepingSourceLine: sourceLine, previousFocus: nil)
        #expect(narrow.lines[viewer.state.top].sourceLine == sourceLine)
        #expect(narrow.lines[viewer.state.top - 1].sourceLine < sourceLine)
        #expect(viewer.state.topSourceLine(in: narrow) == sourceLine)
    }

    @Test func adoptKeepsTheFocusWhenTheStopHasTheSameText() {
        var viewer = Viewer(sectionsMarkdown)
        let document = MarkdownParser.parse(Data(sectionsMarkdown.utf8))
        viewer.state.adopt(layout: viewer.layout, document: document, keepingSourceLine: 1,
                           previousFocus: (stop: .task(2), text: "- [ ] three"))
        #expect(viewer.state.focus == .task(2))
        viewer.state.adopt(layout: viewer.layout, document: document, keepingSourceLine: 1,
                           previousFocus: (stop: .heading(1), text: "Beta"))
        #expect(viewer.state.focus == .heading(1))
    }

    @Test func adoptKeepsTheFocusOnATaskThatWasTicked() {
        let ticked = sectionsMarkdown.replacingOccurrences(of: "- [ ] three", with: "- [x] three")
        var viewer = Viewer(ticked)
        viewer.state.adopt(layout: viewer.layout, document: viewer.document, keepingSourceLine: 1,
                           previousFocus: (stop: .task(2), text: "- [ ] three"))
        #expect(viewer.state.focus == .task(2))
    }

    @Test func adoptMovesTheFocusToTheNearestStopWhenTheTextDiffers() {
        let old = MarkdownParser.parse(Data(sectionsMarkdown.utf8))
        let betaLine = old.headings[1].line
        let inserted = sectionsMarkdown.replacingOccurrences(of: "- [ ] one", with: "- [ ] zero\n- [ ] one")
        var viewer = Viewer(inserted)
        #expect(viewer.document.tasks[2].lineText == "- [x] two")
        viewer.state.adopt(layout: viewer.layout, document: viewer.document, keepingSourceLine: betaLine,
                           previousFocus: (stop: .task(2), text: "- [ ] three"))
        #expect(viewer.state.focus == .heading(1))
    }

    @Test func adoptOfAnEmptyDocumentClearsTheFocusAndTop() {
        var viewer = Viewer("")
        viewer.state.top = 40
        viewer.state.adopt(layout: viewer.layout, document: viewer.document, keepingSourceLine: 50,
                           previousFocus: (stop: .task(2), text: "- [ ] three"))
        #expect(viewer.state.focus == nil)
        #expect(viewer.state.top == 0)
    }

    @Test func adoptClampsTheTopWhenTheDocumentShrank() {
        var viewer = Viewer(filler(1...10))
        viewer.state.top = 71
        viewer.state.adopt(layout: viewer.layout, document: viewer.document, keepingSourceLine: 80, previousFocus: nil)
        #expect(viewer.state.top == viewer.maximumTop)
        #expect(viewer.state.top == 0)
    }

    @Test func topSourceLineOfAnEmptyLayoutIsOne() {
        let viewer = Viewer("")
        #expect(viewer.state.topSourceLine(in: viewer.layout) == 1)
    }

    // MARK: Sizes

    static let everyKey: [Key] = [
        .tab, .backTab, .enter, .escape, .backspace, .up, .down, .left, .right, .pageUp,
        .pageDown, .home, .end, .scrollUp, .scrollDown, .character(" "), .character("j"), .character("k"),
        .character("g"), .character("G"), .character("/"), .character("n"), .character("N"), .character("o"),
        .character("c"), .character("m"), .character("]"), .character("["), .mouseDown(column: 0, row: 0),
        .control("l"), .control("f"), .control("b"),
    ]

    @Test(arguments: [TerminalSize(columns: 1, rows: 1), TerminalSize(columns: 10, rows: 3),
                      TerminalSize(columns: 0, rows: 0)])
    func everyKeyIsSafeAtTinySizes(size: TerminalSize) {
        #expect(Self.everyKey.count == 32)
        var viewer = Viewer(sectionsMarkdown + "\n\n" + codeMarkdown, columns: size.columns, rows: size.rows)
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
