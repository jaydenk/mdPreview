import Foundation

/// Where Back and Forward go in one document window: the places the reader jumped from, kept by
/// the app (the page has no history of its own, and the web view never navigates).
///
/// A place is a `SavedPosition`, the same anchor the app keeps a document's place by: the source
/// line of the element at the top of the view and how far it is scrolled past. The page finds that
/// line again however the layout has changed (another theme, a zoom, a resized window), and after
/// an edit from outside it finds the same source line, as it does when the document is reopened.
///
/// It is a value with no knowledge of the page: the session records a place as each jump starts,
/// and asks where Back or Forward go from the place the reader is at now, which it then scrolls to.
/// It lives as long as the window and is never saved.
struct JumpHistory: Equatable, Sendable {
    /// The most places kept, Back's and Forward's together; the oldest go first.
    static let limit = 100

    /// Places to go back to, oldest first.
    private var earlier: [SavedPosition] = []
    /// Places to go forward to, the furthest first.
    private var later: [SavedPosition] = []

    var canGoBack: Bool { !earlier.isEmpty }
    var canGoForward: Bool { !later.isEmpty }

    /// A jump is starting from `place`. Whatever Forward held goes, as after following a new link in
    /// a browser. A jump from the very place the last one started from (made before the page had
    /// reported where the last one landed) is not kept twice, so Back never stops twice in one spot.
    mutating func record(from place: SavedPosition) {
        later.removeAll()
        if earlier.last != place { earlier.append(place) }
        if earlier.count > Self.limit { earlier.removeFirst(earlier.count - Self.limit) }
    }

    /// Where Back goes from `current`, which Forward then returns to; nil when there is nowhere.
    mutating func back(from current: SavedPosition) -> SavedPosition? {
        guard let place = earlier.popLast() else { return nil }
        later.append(current)
        return place
    }

    /// Where Forward goes from `current`, which Back then returns to; nil when there is nowhere.
    mutating func forward(from current: SavedPosition) -> SavedPosition? {
        guard let place = later.popLast() else { return nil }
        earlier.append(current)
        return place
    }
}
