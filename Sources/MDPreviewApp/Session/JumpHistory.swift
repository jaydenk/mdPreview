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
/// - A jump that does not move leaves nothing. If the page lands where the jump (or the run, or
///   several jumps made before it reported) started, the history goes back to how it was before,
///   Forward included (`landed(at:)`).
/// - Places on the same line less than `offsetTolerance` apart are the same place.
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
    /// The history as it was before the jumps not yet landed, and the place they started from: what
    /// `landed(at:)` puts back if the page lands there again.
    private var beforeJump: (stacks: Stacks, start: SavedPosition)?

    var canGoBack: Bool { !stacks.earlier.isEmpty }
    var canGoForward: Bool { !stacks.later.isEmpty }

    /// A jump of `kind` is starting from `place`. A step that continues a run changes nothing;
    /// anything else clears Forward and keeps `place`, unless it is the place kept last.
    mutating func record(from place: Place, kind: Kind) {
        if beforeJump == nil, case .position(let start) = place { beforeJump = (stacks, start) }
        if kind != .leap && stacks.run == kind { return }
        stacks.later.removeAll()
        if !(stacks.earlier.last?.isSame(as: place) ?? false) { stacks.earlier.append(place) }
        if stacks.earlier.count > Self.limit { stacks.earlier.removeFirst(stacks.earlier.count - Self.limit) }
        stacks.run = kind == .leap ? nil : kind
    }

    /// Where Back goes from `current`, which Forward then returns to; nil when there is nowhere.
    mutating func back(from current: Place) -> Place? {
        guard let place = stacks.earlier.popLast() else { return nil }
        breakRun()
        stacks.later.append(current)
        return place
    }

    /// Where Forward goes from `current`, which Back then returns to; nil when there is nowhere.
    mutating func forward(from current: Place) -> Place? {
        guard let place = stacks.later.popLast() else { return nil }
        breakRun()
        stacks.earlier.append(current)
        return place
    }

    /// The page has finished the moves asked of it and stands at `place`. If the jumps since it last
    /// stood still started there, they moved nothing, and leave nothing.
    mutating func landed(at place: SavedPosition) {
        if let beforeJump, beforeJump.start.isSame(as: place) { stacks = beforeJump.stacks }
        beforeJump = nil
    }

    /// Ends a run of steps, so the next step is an entry of its own: the reader scrolled, or the
    /// window's page was rebuilt and its new session took the history over.
    mutating func breakRun() {
        stacks.run = nil
        beforeJump = nil
    }
}

extension SavedPosition {
    /// The same line, and offsets less than `JumpHistory.offsetTolerance` apart.
    func isSame(as other: SavedPosition) -> Bool {
        line == other.line && abs(offset - other.offset) < JumpHistory.offsetTolerance
    }
}
