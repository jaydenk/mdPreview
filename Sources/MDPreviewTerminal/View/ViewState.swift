import Foundation
import MDPreviewCore

/// Something the viewer asks the outside world to do in response to a key.
enum Effect: Sendable, Equatable {
    /// Tick or untick a task. Returned whether or not the document can be ticked: the
    /// controller refuses (and says so) when it is read-only.
    case toggle(taskIndex: Int)
    case copyCodeBlock(Int)
    case setMouseReporting(Bool)
    case suspend, quit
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
    var focus: Stop?
    /// Cells scrolled for sideways tables.
    var sideways = 0
    var mode: Mode = .reading
    /// The active search, after Enter.
    var searchText: String?
    var isMouseOn = false
    var notice: String?
    var size: TerminalSize

    init(size: TerminalSize) {
        self.size = size
    }

    /// Rows available for the document (rows minus the status bar), at least 0.
    var viewportHeight: Int { max(0, size.rows - 1) }

    /// Handles one key against the document and layout currently on screen.
    mutating func handle(_ key: Key, document: Document, layout: LaidOutDocument) -> [Effect] {
        notice = nil
        switch key {
        case .control("c"): return [.quit]
        case .control("z"):
            if case .copyChoice = mode { mode = .reading }
            return [.suspend]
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
        }
    }

    /// Re-fit after a resize or a new layout, keeping `sourceLine` at the top
    /// and the focus where it still exists.
    ///
    /// `previousFocus.text` is what `focusText(of:in:)` gave for the stop in the previous
    /// document. The focus stays on the same stop when the new document's stop with that index
    /// has the same text (a task's tick mark is ignored, so ticking keeps the focus); otherwise
    /// it moves to the nearest stop at or after `line`.
    mutating func adopt(layout: LaidOutDocument, document: Document,
                        keepingSourceLine line: Int, previousFocus: (stop: Stop, text: String)?) {
        let stopLines = StopLines(layout)
        top = layout.lines.isEmpty ? 0 : clampedTop(layout.firstLineIndex(atOrAfterSourceLine: line), in: layout)
        sideways = min(max(sideways, 0), max(layout.widestTableOverflow, 0))
        focus = previousFocus.flatMap { previous in
            refocus(previous, line: line, document: document, stopLines: stopLines)
        }
        switch mode {
        case .outline(let selected):
            mode = document.headings.isEmpty ? .reading : .outline(selected: min(selected, document.headings.count - 1))
        case .copyChoice:
            mode = .reading
        case .reading, .search:
            break
        }
    }

    /// The source line currently at the top of the view; 1 when there are no lines.
    func topSourceLine(in layout: LaidOutDocument) -> Int {
        guard !layout.lines.isEmpty else { return 1 }
        return layout.lines[min(max(top, 0), layout.lines.count - 1)].sourceLine
    }

    /// The heading of the section at the top of the view: the nearest heading at or above the
    /// top line's source line, or nil before the first heading.
    func sectionHeading(in document: Document, layout: LaidOutDocument) -> Heading? {
        guard !layout.lines.isEmpty else { return nil }
        let line = topSourceLine(in: layout)
        return document.headings.last { $0.line <= line }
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
            moveFocus(forward: true, headingsOnly: false, document: document, layout: layout)
        case .backTab:
            moveFocus(forward: false, headingsOnly: false, document: document, layout: layout)
        case .character("]"):
            moveFocus(forward: true, headingsOnly: true, document: document, layout: layout)
        case .character("["):
            moveFocus(forward: false, headingsOnly: true, document: document, layout: layout)
        case .character(" "), .enter:
            if case .task(let index)? = focus { return [.toggle(taskIndex: index)] }
        case .down, .character("j"):
            scroll(by: 1, in: layout)
        case .up, .character("k"):
            scroll(by: -1, in: layout)
        case .pageDown, .control("f"):
            scroll(by: pageStep, in: layout)
        case .pageUp, .control("b"):
            scroll(by: -pageStep, in: layout)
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
        case .character("m"):
            isMouseOn.toggle()
            return [.setMouseReporting(isMouseOn)]
        case .mouseDown(_, let row):
            return click(row: row, in: layout)
        case .character("q"):
            return [.quit]
        default:
            break
        }
        return []
    }

    private var pageStep: Int { max(1, viewportHeight - 1) }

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
        guard let line, line < top || line >= top + viewportHeight else { return }
        top = clampedTop(line - Self.focusRow, in: layout)
    }

    private func refocus(_ previous: (stop: Stop, text: String), line: Int, document: Document,
                         stopLines: StopLines) -> Stop? {
        if stopLines.index(of: previous.stop) != nil, let text = Self.focusText(of: previous.stop, in: document),
           Self.sameStopText(text, previous.text, isTask: previous.stop.isTask) {
            return previous.stop
        }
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
                searchText = nil
                return
            }
            searchText = text
            let matches = matchingLines(text, in: layout)
            guard let first = matches.first else {
                notice = "No matches"
                return
            }
            top = clampedTop(matches.first { $0 >= top } ?? first, in: layout)
        case .escape:
            mode = .reading
        default:
            break
        }
    }

    /// Jumps to the next or previous matching line that moves the view, wrapping. Matches
    /// that would leave the view where it is (all already on screen) are passed over.
    private mutating func stepThroughMatches(forward: Bool, in layout: LaidOutDocument) {
        guard let searchText else { return }
        let matches = matchingLines(searchText, in: layout)
        guard !matches.isEmpty else {
            notice = "No matches"
            return
        }
        let current = top
        let ordered = forward
            ? matches.filter { $0 > current } + matches.filter { $0 <= current }
            : matches.filter { $0 < current }.reversed() + matches.filter { $0 >= current }.reversed()
        let maximum = maximumTop(in: layout)
        if let target = ordered.map({ min($0, maximum) }).first(where: { $0 != current }) {
            top = target
        }
    }

    private func matchingLines(_ text: String, in layout: LaidOutDocument) -> [Int] {
        layout.lines.indices.filter { TextSearch.contains(layout.lines[$0].content.plainText, text) }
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

    private mutating func click(row: Int, in layout: LaidOutDocument) -> [Effect] {
        guard row >= 0, row < viewportHeight else { return [] }
        let index = top + row
        guard layout.lines.indices.contains(index), case .task(let task)? = layout.lines[index].stop else { return [] }
        focus = .task(task)
        return [.toggle(taskIndex: task)]
    }
}

/// How the viewer matches search text against a line: case-insensitively, diacritic-sensitively.
enum TextSearch {
    static func contains(_ line: String, _ text: String) -> Bool {
        !text.isEmpty && line.range(of: text, options: .caseInsensitive) != nil
    }

    /// Every non-overlapping match of `text` in `line`, in order.
    static func ranges(of text: String, in line: String) -> [Range<String.Index>] {
        guard !text.isEmpty else { return [] }
        var ranges: [Range<String.Index>] = []
        var searchStart = line.startIndex
        while searchStart < line.endIndex,
              let range = line.range(of: text, options: .caseInsensitive, range: searchStart..<line.endIndex) {
            ranges.append(range)
            searchStart = range.upperBound
        }
        return ranges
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
