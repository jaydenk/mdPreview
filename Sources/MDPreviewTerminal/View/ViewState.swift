import Foundation
import MDPreviewCore

/// Something the viewer asks the outside world to do in response to a key.
enum Effect: Sendable, Equatable {
    /// Tick or untick a task. Returned whether or not the document can be ticked: the
    /// controller refuses (and says so) when it is read-only.
    case toggle(taskIndex: Int)
    case copyCodeBlock(Int)
    case setMouseReporting(Bool)
    /// Clear the whole screen and draw the next frame in full (Ctrl-L), for a screen that
    /// something else has written over.
    case repaint
    /// Open the file in the reader's editor (`VISUAL`, else `EDITOR`) at this source line, with
    /// the terminal given up until the editor ends.
    case edit(sourceLine: Int)
    /// Open the file in the mdPreview app.
    case openInApp
    /// Show the file selected in a Finder window.
    case revealInFinder
    /// Follow a link: its destination as written in the document. The controller resolves it
    /// (`LinkResolver.target`) and decides what, if anything, may happen.
    case followLink(String)
    /// Return to the document shown before the last link was followed.
    case goBack
    case suspend, quit
}

/// The link the reader has moved to with `l` or `L`.
struct LinkFocus: Sendable, Equatable {
    /// The first rendered line of the link's text.
    var line: Int
    /// Its index in `LaidOutDocument.links`.
    var ordinal: Int
    /// Its destination as written, for following it and for finding it again in a new layout.
    var destination: String
}

/// What keys currently mean.
enum Mode: Sendable, Equatable {
    case reading
    /// Typing a search.
    case search(text: String)
    /// The headings overlay.
    case outline(selected: Int)
    /// Several code blocks are visible; awaiting the letter of one.
    case copyChoice(blocks: [Int])
    /// The keys box, scrolled so `KeyHelp.entries[firstRow]` is its first entry shown.
    case help(firstRow: Int)
}

/// Where the view is, kept across a new layout (a resize or a reload) by `ViewState.adopt`.
struct ViewAnchor: Sendable, Equatable {
    /// The source line of the rendered line at the top.
    var sourceLine: Int
    /// How many rendered lines into that source line's run of lines the top is.
    var offset: Int
    /// The screen row of the focused stop's first line, when it is visible.
    var focusRow: Int?
    /// The source line of the focused stop's first line, when it has one: where to look for a
    /// replacement focus if the stop is gone.
    var focusSourceLine: Int?
    /// The plain text of the rendered line at the top: where to put the top back when lines were
    /// inserted or removed above it and no focus was re-found to hold the view.
    var topText: String?
    /// The terminal's columns when the anchor was taken. At other columns the lines may wrap
    /// differently, so `topText` says nothing about where the top line went.
    var columns: Int?
}

/// The viewer's state and its reducer. Pure: no input or output, no clocks.
struct ViewState: Sendable, Equatable {
    /// Cells moved by one press of left or right.
    static let sidewaysStep = 8
    /// Lines moved by one notch of the mouse wheel.
    static let wheelStep = 3
    /// The row a stop is brought to when focusing it scrolls the view.
    static let focusRow = 2
    /// The letters offered for choosing a code block, in order.
    static let choiceLetters = Array("abcdefghijklmnopqrstuvwxyz")

    /// Index of the first visible rendered line.
    var top = 0
    /// The focused heading or checkbox. Never set together with `linkFocus`.
    var focus: Stop?
    /// The focused link. Never set together with `focus`: `l` and `L` clear the stop focus, and
    /// anything that focuses a stop clears this.
    var linkFocus: LinkFocus?
    /// Cells scrolled for sideways tables.
    var sideways = 0
    var mode: Mode = .reading
    /// The active search, after Enter.
    var searchText: String?
    /// Which of the active search's matching lines the view was last taken to (by Enter, `n` or
    /// `N`), counting from 0; nil with no search or no match.
    var currentMatch: Int?
    /// The indices of the rendered lines that match the active search, found when the search is
    /// made, stepped through or given a new layout, so drawing a frame never scans the document.
    /// Empty with no search.
    var matchingLines: [Int] = []
    var isMouseOn = false
    var notice: String?
    var size: TerminalSize

    init(size: TerminalSize) {
        self.size = size
    }

    /// Rows available for the document (rows minus the status bar), at least 0.
    var viewportHeight: Int { max(0, size.rows - 1) }

    /// The text to highlight: what is being typed while a search is open, else the active search.
    var activeSearchText: String? {
        if case .search(let text) = mode { return text }
        return searchText
    }

    /// Where the view is among the active search's matching lines, such as `3/12`; nil with no
    /// search or no current match. Reads the stored `matchingLines` and does not scan `layout`;
    /// nil if they reach past its end, as they would for a layout never adopted.
    func matchStatus(in layout: LaidOutDocument) -> String? {
        guard searchText != nil, let currentMatch, matchingLines.indices.contains(currentMatch),
              let last = matchingLines.last, last < layout.lines.count else { return nil }
        return "\(currentMatch + 1)/\(matchingLines.count)"
    }

    /// Handles one key against the document and layout currently on screen.
    mutating func handle(_ key: Key, document: Document, layout: LaidOutDocument) -> [Effect] {
        notice = nil
        // Pasted text is never run as keys: it can only add to an open search.
        if case .paste(let text) = key {
            if case .search(let current) = mode { mode = .search(text: current + Self.searchText(pasted: text)) }
            return []
        }
        switch key {
        case .control("c"): return [.quit]
        case .control("z"):
            if case .copyChoice = mode { mode = .reading }
            return [.suspend]
        // Whatever is open stays open: the same frame is drawn again, from a cleared screen.
        case .control("l"): return [.repaint]
        default: break
        }
        switch mode {
        case .reading:
            return handleReading(key, document: document, layout: layout)
        case .search(let text):
            handleSearch(key, text: text, layout: layout)
            return []
        case .outline(let selected):
            handleOutline(key, selected: selected, document: document, layout: layout)
            return []
        case .copyChoice(let blocks):
            mode = .reading
            if case .character(let letter) = key, let choice = Self.choiceLetters.firstIndex(of: letter),
               choice < blocks.count {
                return [.copyCodeBlock(blocks[choice])]
            }
            return []
        case .help(let firstRow):
            handleHelp(key, firstRow: firstRow)
            return []
        }
    }

    /// Re-fit after a resize or a new layout, keeping the reader's place and the focus where it
    /// still exists.
    ///
    /// `previousFocus.text` is what `focusText(of:in:)` gave for the stop in the previous
    /// document. The focus is re-found when a rendered stop of the same kind has the same text (a
    /// task's tick mark is ignored, so ticking keeps the focus): the one at the same index if its
    /// text matches, else the matching one nearest the old index, a tie going to the one nearest
    /// the old focus's source line. So a stop inserted or removed above the focus never moves it
    /// to another stop's text. Only when no stop has the text does it fall back to the stop of
    /// the same kind at the old index if there is one, else to the nearest stop at or after the
    /// old focus's source line.
    ///
    /// The view is placed, in order:
    /// 1. with a re-found focus that was visible (`anchor.focusRow`), so that stop's first line is
    ///    on the same screen row, which holds even when lines were inserted or removed above. The
    ///    row is limited to the current viewport, so the focus stays visible after a shrink;
    /// 2. with no focus re-found, at the same columns as the anchor and a top text that is not
    ///    blank, when the line rule 3 picks no longer reads `anchor.topText` (lines were
    ///    inserted or removed above), at the line with that text nearest the old `top`, if one
    ///    is within a viewport's height of it;
    /// 3. otherwise `anchor.offset` lines into the run of lines with `anchor.sourceLine`, or at
    ///    the first line after it when that source line has no lines now.
    /// `top` is then clamped. A focus found only by the fallback never moves the view.
    ///
    /// A focused link is kept on the link of the same destination nearest its old place among
    /// the links (see `refind(_:in:)`), and dropped when no drawn link has that destination; it
    /// never moves the view.
    ///
    /// An open outline is kept (its selection limited to the headings there are) and an open copy
    /// choice is closed, since its blocks may now be others. The search's matching lines are found
    /// again, and the current match among them. With `keepsMode`, for a new layout of the same
    /// document at the same width (newly highlighted code), the mode and the current match are
    /// kept as they are.
    mutating func adopt(layout: LaidOutDocument, document: Document,
                        keeping anchor: ViewAnchor, previousFocus: (stop: Stop, text: String)?,
                        keepsMode: Bool = false) {
        let stopLines = StopLines(layout)
        var refound: Stop?
        if let previous = previousFocus {
            let near = anchor.focusSourceLine ?? anchor.sourceLine
            if let stop = Self.refind(previous, near: near, document: document, stopLines: stopLines) {
                refound = stop
                focus = stop
            } else {
                focus = fallbackFocus(for: previous.stop, near: near, document: document, stopLines: stopLines)
            }
        } else {
            focus = nil
        }
        linkFocus = linkFocus.flatMap { Self.refind($0, in: layout) }

        if layout.lines.isEmpty {
            top = 0
        } else if let refound, let row = anchor.focusRow, let line = stopLines.index(of: refound) {
            // The anchor may come from a taller viewport: keep the row only as far down as the
            // new viewport reaches, so a focus that was visible stays visible.
            let targetRow = min(max(row, 0), max(viewportHeight - 1, 0))
            top = clampedTop(line - targetRow, in: layout)
        } else {
            let first = layout.firstLineIndex(atOrAfterSourceLine: anchor.sourceLine)
            var offset = 0
            if layout.lines[first].sourceLine == anchor.sourceLine {
                let run = layout.lines[first...].prefix { $0.sourceLine == anchor.sourceLine }.count
                offset = min(max(anchor.offset, 0), run - 1)
            }
            let bySourceLine = first + offset
            // A blank line matches any separator, and after a width change the text has re-wrapped:
            // in both cases the text says nothing, so only the source line counts.
            if refound == nil, anchor.columns == size.columns, let text = anchor.topText,
               !text.allSatisfy(\.isWhitespace), layout.lines[bySourceLine].content.plainText != text,
               let line = Self.nearestLine(withText: text, around: top, within: viewportHeight, in: layout) {
                top = clampedTop(line, in: layout)
            } else {
                top = clampedTop(bySourceLine, in: layout)
            }
        }

        sideways = min(max(sideways, 0), max(layout.widestTableOverflow, 0))
        refindMatches(in: layout, keepsCurrent: keepsMode)
        guard !keepsMode else { return }
        switch mode {
        case .outline(let selected):
            mode = document.headings.isEmpty ? .reading : .outline(selected: min(selected, document.headings.count - 1))
        case .copyChoice:
            mode = .reading
        case .help(let firstRow):
            mode = .help(firstRow: min(max(firstRow, 0), KeyHelp.lastFirstRow(rows: size.rows)))
        case .reading, .search:
            break
        }
    }

    /// The index of the line whose plain text is `text` nearest `index` and at most `distance`
    /// lines from it, the earlier on a tie; nil when there is none.
    private static func nearestLine(withText text: String, around index: Int, within distance: Int,
                                    in layout: LaidOutDocument) -> Int? {
        for step in 0...max(distance, 0) {
            for candidate in [index - step, index + step]
            where layout.lines.indices.contains(candidate) && layout.lines[candidate].content.plainText == text {
                return candidate
            }
        }
        return nil
    }

    /// The drawn link with the same destination as `focus` whose ordinal is nearest the old one,
    /// the earlier on a tie; nil when there is none.
    private static func refind(_ focus: LinkFocus, in layout: LaidOutDocument) -> LinkFocus? {
        var best: (ordinal: Int, line: Int)?
        for (ordinal, link) in layout.links.enumerated() {
            guard link.destination == focus.destination, let line = link.line else { continue }
            if let current = best, abs(current.ordinal - focus.ordinal) <= abs(ordinal - focus.ordinal) { continue }
            best = (ordinal, line)
        }
        return best.map { LinkFocus(line: $0.line, ordinal: $0.ordinal, destination: focus.destination) }
    }

    /// Where the view is, for putting it back after a new layout with `adopt`.
    func anchor(in layout: LaidOutDocument) -> ViewAnchor {
        guard !layout.lines.isEmpty else { return ViewAnchor(sourceLine: 1, offset: 0, focusRow: nil) }
        let index = topLineIndex(in: layout)
        let sourceLine = layout.lines[index].sourceLine
        var anchor = ViewAnchor(sourceLine: sourceLine,
                                offset: index - layout.firstLineIndex(atOrAfterSourceLine: sourceLine),
                                focusRow: nil, topText: layout.lines[index].content.plainText,
                                columns: size.columns)
        if let focus, let line = StopLines(layout).index(of: focus) {
            anchor.focusSourceLine = layout.lines[line].sourceLine
            if visibleLines(in: layout).contains(line) { anchor.focusRow = line - top }
        }
        return anchor
    }

    /// The heading of the section at the top of the view: the nearest heading at or above the
    /// top line's source line, or nil before the first heading.
    func sectionHeading(in document: Document, layout: LaidOutDocument) -> Heading? {
        guard !layout.lines.isEmpty else { return nil }
        let line = layout.lines[topLineIndex(in: layout)].sourceLine
        return document.headings.last { $0.line <= line }
    }

    /// `top` limited to the layout's lines. Precondition: the layout has lines.
    private func topLineIndex(in layout: LaidOutDocument) -> Int {
        min(max(top, 0), layout.lines.count - 1)
    }

    /// The text that identifies a stop across reloads: a heading's text or a task's source line.
    static func focusText(of stop: Stop, in document: Document) -> String? {
        switch stop {
        case .heading(let index):
            document.headings.indices.contains(index) ? document.headings[index].text : nil
        case .task(let index):
            document.tasks.indices.contains(index) ? document.tasks[index].lineText : nil
        }
    }

    // MARK: Reading

    private mutating func handleReading(_ key: Key, document: Document, layout: LaidOutDocument) -> [Effect] {
        switch key {
        case .tab:
            linkFocus = nil
            moveFocus(forward: true, headingsOnly: false, document: document, layout: layout)
        case .backTab:
            linkFocus = nil
            moveFocus(forward: false, headingsOnly: false, document: document, layout: layout)
        case .character("]"):
            linkFocus = nil
            moveFocus(forward: true, headingsOnly: true, document: document, layout: layout)
        case .character("["):
            linkFocus = nil
            moveFocus(forward: false, headingsOnly: true, document: document, layout: layout)
        case .character("l"):
            moveLinkFocus(forward: true, in: layout)
        case .character("L"):
            moveLinkFocus(forward: false, in: layout)
        case .character(" "), .enter:
            return linkFocus == nil ? toggleFocusedTask(in: layout) : followFocusedLink(in: layout)
        case .backspace:
            return [.goBack]
        case .down, .character("j"):
            scroll(by: 1, in: layout)
        case .up, .character("k"):
            scroll(by: -1, in: layout)
        case .pageDown, .control("f"):
            scroll(by: pageStep, in: layout)
        case .pageUp, .control("b"):
            scroll(by: -pageStep, in: layout)
        case .character("d"):
            scroll(by: halfPageStep, in: layout)
        case .character("u"):
            scroll(by: -halfPageStep, in: layout)
        case .home, .character("g"):
            top = 0
        case .end, .character("G"):
            top = maximumTop(in: layout)
        case .scrollDown:
            scroll(by: Self.wheelStep, in: layout)
        case .scrollUp:
            scroll(by: -Self.wheelStep, in: layout)
        case .right:
            sideways = min(sideways + Self.sidewaysStep, max(layout.widestTableOverflow, 0))
        case .left:
            sideways = max(min(sideways - Self.sidewaysStep, max(layout.widestTableOverflow, 0)), 0)
        case .character("/"):
            mode = .search(text: "")
        case .escape:
            clearSearch()
            linkFocus = nil
        case .character("n"):
            stepThroughMatches(forward: true, in: layout)
        case .character("N"):
            stepThroughMatches(forward: false, in: layout)
        case .character("o"):
            if document.headings.isEmpty {
                notice = "No headings"
            } else {
                mode = .outline(selected: sectionHeading(in: document, layout: layout)?.index ?? 0)
            }
        case .character("c"):
            return copy(in: layout)
        case .character("e"):
            return [.edit(sourceLine: editLine(document: document, layout: layout))]
        case .character("A"):
            return [.openInApp]
        case .character("F"):
            return [.revealInFinder]
        case .character("m"):
            isMouseOn.toggle()
            return [.setMouseReporting(isMouseOn)]
        case .character("?"):
            mode = .help(firstRow: 0)
        case .mouseDown(let column, let row):
            return click(column: column, row: row, in: layout)
        case .character("q"):
            return [.quit]
        default:
            break
        }
        return []
    }

    /// Ticks the focused task only while the reader can see it. A focused task whose first line
    /// is out of view (paged or searched away from; Space pages in `less`) is brought into view
    /// as Tab places it, and nothing is ticked until the next press.
    private mutating func toggleFocusedTask(in layout: LaidOutDocument) -> [Effect] {
        guard case .task(let index)? = focus, let line = layout.lineIndex(of: .task(index)) else { return [] }
        guard visibleLines(in: layout).contains(line) else {
            focus(.task(index), line: line, in: layout)
            return []
        }
        return [.toggle(taskIndex: index)]
    }

    /// Follows the focused link only while the reader can see it; one scrolled out of view, up,
    /// down or (in a table too wide for the pane) sideways, is first brought back into view, as a
    /// focused task is.
    private mutating func followFocusedLink(in layout: LaidOutDocument) -> [Effect] {
        guard let linkFocus else { return [] }
        guard isShowing(linkFocus, in: layout) else {
            bringIntoView(linkFocus, in: layout)
            return []
        }
        return [.followLink(linkFocus.destination)]
    }

    /// Cells of a row's content the screen shows: the columns less the gutter.
    private var shownCells: Int { max(size.columns - LayoutOptions.gutterWidth, 1) }

    /// Where the link's text starts on its first line, in cells from the start of the content.
    private static func startCell(ofLink ordinal: Int, on line: RenderedLine) -> Int? {
        var cells = 0
        for span in line.content.spans {
            if span.style.linkOrdinal == ordinal { return cells }
            cells += span.text.displayWidth
        }
        return nil
    }

    /// True when the link's first line is in view and, on a row that scrolls sideways, the start
    /// of its text is too.
    private func isShowing(_ link: LinkFocus, in layout: LaidOutDocument) -> Bool {
        guard visibleLines(in: layout).contains(link.line) else { return false }
        let line = layout.lines[link.line]
        guard line.scrollsSideways, let start = Self.startCell(ofLink: link.ordinal, on: line) else { return true }
        return (sideways..<(sideways + shownCells)).contains(start)
    }

    /// Scrolls the link's first line to the focus row when it is out of view, and on a row that
    /// scrolls sideways, sideways so its text starts in view.
    private mutating func bringIntoView(_ link: LinkFocus, in layout: LaidOutDocument) {
        scrollIntoView(link.line, in: layout)
        guard layout.lines.indices.contains(link.line) else { return }
        let line = layout.lines[link.line]
        guard line.scrollsSideways, let start = Self.startCell(ofLink: link.ordinal, on: line),
              !(sideways..<(sideways + shownCells)).contains(start) else { return }
        sideways = min(start, max(layout.widestTableOverflow, 0))
    }

    /// The line `e` opens the editor at: the focused stop's source line, else the top line's,
    /// else (an empty document) 1.
    private func editLine(document: Document, layout: LaidOutDocument) -> Int {
        if let focus { return Self.sourceLine(of: focus, in: document) }
        return layout.lines.isEmpty ? 1 : layout.lines[topLineIndex(in: layout)].sourceLine
    }

    private var pageStep: Int { max(1, viewportHeight - 1) }

    /// Half the viewport, rounded down, as `d` and `u` move in `less`.
    private var halfPageStep: Int { max(1, viewportHeight / 2) }

    private func maximumTop(in layout: LaidOutDocument) -> Int {
        max(0, layout.lines.count - viewportHeight)
    }

    private func clampedTop(_ candidate: Int, in layout: LaidOutDocument) -> Int {
        min(max(candidate, 0), maximumTop(in: layout))
    }

    private mutating func scroll(by lines: Int, in layout: LaidOutDocument) {
        top = clampedTop(top + lines, in: layout)
    }

    // MARK: Focus

    /// Moves to the next or previous stop in document order that has a rendered line, and
    /// stays put when there is none.
    private mutating func moveFocus(forward: Bool, headingsOnly: Bool, document: Document, layout: LaidOutDocument) {
        let stops = document.stops
        let stopLines = StopLines(layout)
        let order: StrideTo<Int>
        if let focus, let current = stops.firstIndex(of: focus) {
            order = forward ? stride(from: current + 1, to: stops.count, by: 1) : stride(from: current - 1, to: -1, by: -1)
        } else {
            order = forward ? stride(from: 0, to: stops.count, by: 1) : stride(from: stops.count - 1, to: -1, by: -1)
        }
        for index in order {
            let stop = stops[index]
            if headingsOnly, case .task = stop { continue }
            guard let line = stopLines.index(of: stop) else { continue }
            focus(stop, line: line, in: layout)
            return
        }
    }

    /// Focuses `stop`, scrolling so `line` sits on the focus row when it is out of view.
    private mutating func focus(_ stop: Stop, line: Int?, in layout: LaidOutDocument) {
        focus = stop
        linkFocus = nil
        guard let line else { return }
        scrollIntoView(line, in: layout)
    }

    /// Scrolls so `line` sits on the focus row, when it is out of view.
    private mutating func scrollIntoView(_ line: Int, in layout: LaidOutDocument) {
        guard line < top || line >= top + viewportHeight else { return }
        top = clampedTop(line - Self.focusRow, in: layout)
    }

    /// Moves the link focus to the next or previous drawn link in document order, as Tab moves
    /// between stops: from no link focus, to the first or the last; at the end, it stays. Clears
    /// the stop focus, so Space and Enter then follow the link.
    private mutating func moveLinkFocus(forward: Bool, in layout: LaidOutDocument) {
        let drawn = layout.links.indices.filter { layout.links[$0].line != nil }
        guard !drawn.isEmpty else {
            notice = "No links"
            return
        }
        focus = nil
        let next: Int?
        if let current = linkFocus?.ordinal {
            next = forward ? drawn.first { $0 > current } : drawn.last { $0 < current }
        } else {
            next = forward ? drawn.first : drawn.last
        }
        guard let ordinal = next, let line = layout.links[ordinal].line else { return }
        let link = LinkFocus(line: line, ordinal: ordinal, destination: layout.links[ordinal].destination)
        linkFocus = link
        bringIntoView(link, in: layout)
    }

    /// Focuses the heading whose anchor is `anchor`, compared exactly and then ignoring case (as
    /// the app does), scrolling to it as Tab does; false, changing nothing, when no drawn heading
    /// has it. For a link to a heading.
    mutating func showHeading(anchor: String, document: Document, layout: LaidOutDocument) -> Bool {
        let heading = document.headings.first { $0.anchor == anchor }
            ?? document.headings.first { $0.anchor.caseInsensitiveCompare(anchor) == .orderedSame }
        guard let heading, let line = StopLines(layout).index(of: .heading(heading.index)) else { return false }
        focus(.heading(heading.index), line: line, in: layout)
        return true
    }

    /// The rendered stop of the same kind as `previous.stop` whose text matches `previous.text`:
    /// the one at the same index when it matches, else the match nearest that index, ties going
    /// to the match whose source line is nearest `line`, then to the lower index. Nil when no
    /// rendered stop of that kind has the text.
    private static func refind(_ previous: (stop: Stop, text: String), near line: Int, document: Document,
                               stopLines: StopLines) -> Stop? {
        func matches(_ stop: Stop) -> Bool {
            guard stopLines.index(of: stop) != nil, let text = focusText(of: stop, in: document) else { return false }
            return sameStopText(text, previous.text, isTask: previous.stop.isTask)
        }
        if matches(previous.stop) { return previous.stop }
        let (oldIndex, count, make): (Int, Int, (Int) -> Stop) = switch previous.stop {
        case .heading(let index): (index, document.headings.count, Stop.heading)
        case .task(let index): (index, document.tasks.count, Stop.task)
        }
        var best: (stop: Stop, indexDistance: Int, lineDistance: Int)?
        for index in 0..<count {
            let stop = make(index)
            guard matches(stop) else { continue }
            let candidate = (stop: stop, indexDistance: abs(index - oldIndex),
                             lineDistance: abs(sourceLine(of: stop, in: document) - line))
            // Indices are visited in increasing order, so a strict comparison keeps the lower one.
            if let current = best,
               (current.indexDistance, current.lineDistance) <= (candidate.indexDistance, candidate.lineDistance) {
                continue
            }
            best = candidate
        }
        return best?.stop
    }

    /// The stop of the same kind at the old index when it is rendered, else the nearest
    /// rendered stop at or after `line`, else the last rendered stop.
    private func fallbackFocus(for previous: Stop, near line: Int, document: Document, stopLines: StopLines) -> Stop? {
        let exists = switch previous {
        case .heading(let index): document.headings.indices.contains(index)
        case .task(let index): document.tasks.indices.contains(index)
        }
        if exists, stopLines.index(of: previous) != nil { return previous }
        let candidates = document.stops.filter { stopLines.index(of: $0) != nil }
        return candidates.first { Self.sourceLine(of: $0, in: document) >= line } ?? candidates.last
    }

    private static func sourceLine(of stop: Stop, in document: Document) -> Int {
        switch stop {
        case .heading(let index): document.headings.indices.contains(index) ? document.headings[index].line : 0
        case .task(let index): document.tasks.indices.contains(index) ? document.tasks[index].line : 0
        }
    }

    private static func sameStopText(_ new: String, _ old: String, isTask: Bool) -> Bool {
        isTask ? uncheckingMark(new) == uncheckingMark(old) : new == old
    }

    /// The line with its first task mark (`[x]` or `[X]`) written as `[ ]`. The mark is the
    /// first bracketed space or x on a task's line: only list and quote markers precede it.
    private static func uncheckingMark(_ line: String) -> String {
        var characters = Array(line)
        for index in characters.indices.dropLast(2)
            where characters[index] == "[" && characters[index + 2] == "]" && "xX ".contains(characters[index + 1]) {
            characters[index + 1] = " "
            break
        }
        return String(characters)
    }

    // MARK: Search

    private mutating func handleSearch(_ key: Key, text: String, layout: LaidOutDocument) {
        switch key {
        case .character(let character):
            mode = .search(text: text + String(character))
        case .backspace:
            mode = .search(text: String(text.dropLast()))
        case .enter:
            mode = .reading
            guard !text.isEmpty else {
                clearSearch()
                return
            }
            searchText = text
            let matches = Self.scanMatchingLines(text, in: layout)
            matchingLines = matches
            guard !matches.isEmpty else {
                currentMatch = nil
                notice = "No matches"
                return
            }
            let match = matches.firstIndex { $0 >= top } ?? 0
            currentMatch = match
            top = clampedTop(matches[match], in: layout)
        case .escape:
            mode = .reading
        default:
            break
        }
    }

    /// What a paste adds to a search: its first line, without control characters.
    private static func searchText(pasted text: String) -> String {
        var kept = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar == "\n" || scalar == "\r" { break }
            if scalar.properties.generalCategory != .control { kept.append(scalar) }
        }
        return String(kept)
    }

    /// Ends the active search: no highlights, no match count.
    private mutating func clearSearch() {
        searchText = nil
        currentMatch = nil
        matchingLines = []
    }

    /// Makes the next or previous matching line the current match, wrapping, so every match is
    /// counted in turn.
    ///
    /// While the current match is on screen, the step is from it, and the view moves only when
    /// the new match is off screen: matches that share the last screen are stepped through with
    /// the view still. Otherwise (no current match, or the reader has scrolled it away) the step
    /// is from the view: forward to the first match below the top line, back to the last match
    /// above it, and the view is taken to that match as Enter does.
    private mutating func stepThroughMatches(forward: Bool, in layout: LaidOutDocument) {
        guard let searchText else { return }
        let matches = Self.scanMatchingLines(searchText, in: layout)
        matchingLines = matches
        guard !matches.isEmpty else {
            currentMatch = nil
            notice = "No matches"
            return
        }
        let visible = visibleLines(in: layout)
        if let current = currentMatch, matches.indices.contains(current), visible.contains(matches[current]) {
            let match = (current + (forward ? 1 : matches.count - 1)) % matches.count
            currentMatch = match
            if !visible.contains(matches[match]) { top = clampedTop(matches[match], in: layout) }
        } else {
            let match = forward
                ? matches.firstIndex { $0 > top } ?? 0
                : matches.lastIndex { $0 < top } ?? matches.count - 1
            currentMatch = match
            top = clampedTop(matches[match], in: layout)
        }
    }

    /// After a new layout the lines may match differently: they are found again, and the current
    /// match becomes the first at or after the top, else the last, and nil when nothing matches.
    /// With `keepsCurrent` (the same text laid out again) the current match stays as it is.
    private mutating func refindMatches(in layout: LaidOutDocument, keepsCurrent: Bool) {
        guard let searchText else {
            matchingLines = []
            return
        }
        let matches = Self.scanMatchingLines(searchText, in: layout)
        matchingLines = matches
        guard !keepsCurrent, currentMatch != nil else { return }
        currentMatch = matches.isEmpty ? nil : (matches.firstIndex { $0 >= top } ?? matches.count - 1)
    }

    /// The indices of the rendered lines that match `text`: a scan of the whole layout, made
    /// only when a key or a new layout calls for it.
    private static func scanMatchingLines(_ text: String, in layout: LaidOutDocument) -> [Int] {
        layout.lines.indices.filter { TextSearch.contains(layout.lines[$0].content.plainText, text) }
    }

    // MARK: Help

    private mutating func handleHelp(_ key: Key, firstRow: Int) {
        let last = KeyHelp.lastFirstRow(rows: size.rows)
        switch key {
        case .up, .character("k"):
            mode = .help(firstRow: min(max(firstRow - 1, 0), last))
        case .down, .character("j"):
            mode = .help(firstRow: min(max(firstRow + 1, 0), last))
        // The wheel (it reports only while mouse support is on) scrolls the box, not the document
        // under it, by the step it scrolls a document.
        case .scrollUp:
            mode = .help(firstRow: min(max(firstRow - Self.wheelStep, 0), last))
        case .scrollDown:
            mode = .help(firstRow: min(max(firstRow + Self.wheelStep, 0), last))
        case .escape, .character("?"), .character("q"):
            mode = .reading
        default:
            break
        }
    }

    // MARK: Outline

    private mutating func handleOutline(_ key: Key, selected: Int, document: Document, layout: LaidOutDocument) {
        let last = document.headings.count - 1
        guard last >= 0 else {
            mode = .reading
            return
        }
        switch key {
        case .up, .character("k"):
            mode = .outline(selected: min(max(selected - 1, 0), last))
        case .down, .character("j"):
            mode = .outline(selected: min(max(selected + 1, 0), last))
        case .enter:
            mode = .reading
            // A heading with no rendered line is skipped, as Tab skips it: the outline just closes.
            let stop = Stop.heading(min(max(selected, 0), last))
            if let line = StopLines(layout).index(of: stop) {
                focus(stop, line: line, in: layout)
            }
        case .escape, .character("o"):
            mode = .reading
        default:
            break
        }
    }

    // MARK: Copying and clicking

    /// The code blocks with a line in view, in order.
    func visibleCodeBlocks(in layout: LaidOutDocument) -> [Int] {
        var blocks: [Int] = []
        for index in visibleLines(in: layout) {
            if let block = layout.lines[index].codeBlock, !blocks.contains(block) {
                blocks.append(block)
            }
        }
        return blocks
    }

    /// The indices of the rendered lines in view: those drawn on rows `0 ..< viewportHeight`,
    /// row `index - top`. Empty when `top` is out of range so far that no line shows.
    func visibleLines(in layout: LaidOutDocument) -> Range<Int> {
        let start = min(max(top, 0), layout.lines.count)
        let end = min(max(top + viewportHeight, start), layout.lines.count)
        return start..<end
    }

    private mutating func copy(in layout: LaidOutDocument) -> [Effect] {
        let blocks = visibleCodeBlocks(in: layout)
        switch blocks.count {
        case 0:
            notice = "No code block in view"
        case 1:
            return [.copyCodeBlock(blocks[0])]
        default:
            mode = .copyChoice(blocks: Array(blocks.prefix(Self.choiceLetters.count)))
        }
        return []
    }

    /// A click on a stop's first line focuses it. It ticks a task only when it lands on the
    /// gutter or the cells up to and including the task's mark, so a click made just to bring
    /// the pane forward does not tick whatever task is under the pointer.
    private mutating func click(column: Int, row: Int, in layout: LaidOutDocument) -> [Effect] {
        guard row >= 0, row < viewportHeight else { return [] }
        let index = top + row
        guard layout.lines.indices.contains(index), let stop = layout.lines[index].stop else { return [] }
        focus = stop
        linkFocus = nil
        guard case .task(let task) = stop, let markEnd = layout.lines[index].taskMarkEnd,
              column < LayoutOptions.gutterWidth + markEnd else { return [] }
        return [.toggle(taskIndex: task)]
    }
}

/// How the viewer matches search text against a line: diacritic-sensitively, and
/// case-insensitively unless the search text holds an uppercase letter ("smartcase").
enum TextSearch {
    /// True when `text` holds an uppercase letter, so case must match.
    static func isCaseSensitive(_ text: String) -> Bool {
        text.contains { $0.isUppercase }
    }

    static func contains(_ line: String, _ text: String) -> Bool {
        !text.isEmpty && line.range(of: text, options: options(for: text)) != nil
    }

    /// Every non-overlapping match of `text` in `line`, in order.
    static func ranges(of text: String, in line: String) -> [Range<String.Index>] {
        guard !text.isEmpty else { return [] }
        let options = options(for: text)
        var ranges: [Range<String.Index>] = []
        var searchStart = line.startIndex
        while searchStart < line.endIndex,
              let range = line.range(of: text, options: options, range: searchStart..<line.endIndex) {
            ranges.append(range)
            searchStart = range.upperBound
        }
        return ranges
    }

    private static func options(for text: String) -> String.CompareOptions {
        isCaseSensitive(text) ? [] : .caseInsensitive
    }
}

/// The rendered line of each stop in a layout, found in one pass.
private struct StopLines {
    private var headings: [Int: Int] = [:]
    private var tasks: [Int: Int] = [:]

    init(_ layout: LaidOutDocument) {
        for (index, line) in layout.lines.enumerated() {
            switch line.stop {
            case .heading(let heading)?: if headings[heading] == nil { headings[heading] = index }
            case .task(let task)?: if tasks[task] == nil { tasks[task] = index }
            case nil: break
            }
        }
    }

    func index(of stop: Stop) -> Int? {
        switch stop {
        case .heading(let index): headings[index]
        case .task(let index): tasks[index]
        }
    }
}

private extension Stop {
    var isTask: Bool {
        if case .task = self { true } else { false }
    }
}
