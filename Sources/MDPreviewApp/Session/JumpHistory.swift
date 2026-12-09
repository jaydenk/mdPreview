import Foundation

/// Where Back and Forward go in one document window: the places the reader jumped from, kept by
/// the app (the page has no history of its own, and the web view never navigates).
///
/// A settled place is a `SavedPosition`, the same anchor the app keeps a document's place by: the
/// source line of the element at the top of the view and how far it is scrolled past. The page finds
/// that line again however the layout has changed (another theme, a zoom, a resized window), and
/// after an edit from outside it finds the same source line, as it does when the document is
/// reopened. A place can also be where a move is still going (a heading, the top or the bottom), when
/// the next command comes before the page has reported landing there.
///
/// Three rules keep the history to places worth returning to:
/// - A run of steps is one entry. Consecutive steps of one kind (the sidebar's selection moved with
///   the keyboard, or Next and Previous Heading) keep only the place before the first. Any other
///   recorded jump, Back or Forward, or the reader's own scrolling (`breakRun()`) ends the run.
/// - Back and Forward never go nowhere. Places on top of their stack that are where the reader
///   already is are skipped and forgotten when they are pressed, and they are possible only while a
///   different place remains (`canGoBack(from:)`). So a jump that did not move, or a run that came
///   back to where it began, leaves no Back that does nothing.
/// - Places on the same line less than `offsetTolerance` apart are the same place; a heading or edge
///   kept while a move was going to it becomes the position the page then reported (`resolve`).
///
/// It is a value with no knowledge of the page; the session drives it. It lives as long as the window
/// and is never saved.
struct JumpHistory: Sendable {
    /// A place to return to.
    enum Place: Equatable, Sendable {
        /// Where the page reported it stood.
        case position(SavedPosition)
        /// A heading a move is still going to.
        case heading(Int)
        /// The top or the bottom, which a move is still going to.
        case edge(bottom: Bool)

        /// Equal, or two positions on the same line whose offsets differ by less than `offsetTolerance`.
        func isSame(as other: Place) -> Bool {
            switch (self, other) {
            case let (.position(a), .position(b)): a.isSame(as: b)
            default: self == other
            }
        }
    }

    /// What kind of jump is starting: a leap (a link, a click in the sidebar, Top, Bottom) or a step,
    /// which runs together with the steps of its own kind that directly follow it.
    enum Kind: Equatable, Sendable {
        case leap
        /// The sidebar's selection moved with the keyboard (arrow keys, typing a heading's name).
        case sidebarKeys
        /// Go ▸ Next Heading or Previous Heading.
        case headingCommand
    }

    /// The most places kept, Back's and Forward's together; the oldest go first.
    static let limit = 100
    /// How far apart, in points, two offsets on the same line may be and still be the same place:
    /// the page reports fractional offsets, which a scroll back to a place does not always repeat.
    static let offsetTolerance = 1.0

    private struct Stacks: Sendable {
        /// Places to go back to, oldest first.
        var earlier: [Place] = []
        /// Places to go forward to, the furthest first.
        var later: [Place] = []
        /// The kind of step whose run the last entry belongs to, while the run lasts.
        var run: Kind?
    }

    private var stacks = Stacks()

    /// Whether Back from `current` goes somewhere else: some place to go back to is not `current`.
    func canGoBack(from current: Place) -> Bool { stacks.earlier.contains { !$0.isSame(as: current) } }

    /// Whether Forward from `current` goes somewhere else.
    func canGoForward(from current: Place) -> Bool { stacks.later.contains { !$0.isSame(as: current) } }

    /// A jump of `kind` is starting from `place`. A step that continues a run changes nothing;
    /// anything else clears Forward and keeps `place`, unless it is the place kept last.
    mutating func record(from place: Place, kind: Kind) {
        if kind != .leap && stacks.run == kind { return }
        stacks.later.removeAll()
        if !(stacks.earlier.last?.isSame(as: place) ?? false) { stacks.earlier.append(place) }
        if stacks.earlier.count > Self.limit { stacks.earlier.removeFirst(stacks.earlier.count - Self.limit) }
        stacks.run = kind == .leap ? nil : kind
    }

    /// Where Back goes from `current`, which Forward then returns to; nil when there is nowhere else.
    /// Places on top that are `current` are skipped and forgotten.
    mutating func back(from current: Place) -> Place? {
        while let last = stacks.earlier.last, last.isSame(as: current) { stacks.earlier.removeLast() }
        guard let place = stacks.earlier.popLast() else { return nil }
        breakRun()
        stacks.later.append(current)
        return place
    }

    /// Where Forward goes from `current`, which Back then returns to; nil when there is nowhere else.
    /// Places on top that are `current` are skipped and forgotten.
    mutating func forward(from current: Place) -> Place? {
        while let last = stacks.later.last, last.isSame(as: current) { stacks.later.removeLast() }
        guard let place = stacks.later.popLast() else { return nil }
        breakRun()
        stacks.earlier.append(current)
        return place
    }

    /// The page reported landing at `position` for a move to `target` (a heading or an edge): every
    /// place kept as that target becomes the position, so it compares with where the reader is.
    mutating func resolve(_ target: Place, to position: SavedPosition) {
        for index in stacks.earlier.indices where stacks.earlier[index] == target {
            stacks.earlier[index] = .position(position)
        }
        for index in stacks.later.indices where stacks.later[index] == target {
            stacks.later[index] = .position(position)
        }
    }

    /// Ends a run of steps, so the next step is an entry of its own: the reader scrolled, or the
    /// window's page was rebuilt and its new session took the history over.
    mutating func breakRun() {
        stacks.run = nil
    }
}

extension SavedPosition {
    /// The same line, and offsets less than `JumpHistory.offsetTolerance` apart.
    func isSame(as other: SavedPosition) -> Bool {
        line == other.line && abs(offset - other.offset) < JumpHistory.offsetTolerance
    }
}
