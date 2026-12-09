import Foundation

public enum PageMessage: Equatable, Sendable {
    case ready
    /// `revision` is that of the last patch the page applied before the click.
    case toggle(task: Int, revision: Int)
    case copy(String)
    case scroll(position: SavedPosition, heading: Int?)
    case loadRemoteImages
    /// The raw `href` of the link the pointer is now over (or, with the pointer on none, the link
    /// with keyboard focus), as written in the document, or nil when there is none.
    case hover(String?)
    /// The page has carried out one of the app's scrolls (`scroll(to:)`, `scrollToHeading`,
    /// `scrollToEdge`); the scroll report just before it is where that scroll landed.
    case moved
}

/// The one limit on a link destination's length in the app: a destination longer than this is not
/// followed, copied or shown (`DocumentSession.handleLink`, `copyLink`, `LinkStatus`).
public enum LinkLimit {
    /// In UTF-16 units, as the page's script counts.
    public static let maximumLength = 4_096

    public static func isTooLong(_ href: String) -> Bool { href.utf16.count > maximumLength }
}

@MainActor public protocol PageSink: AnyObject {
    func apply(_ patch: PagePatch)
    func setChecked(task: Int, _ isChecked: Bool)
    func scroll(to position: SavedPosition)
    func scrollToHeading(_ index: Int)
    func scrollToEdge(bottom: Bool)
    func setTheme(id: String, revision: String)
    func showNotice(_ text: String)
    func setRemoteImageNotice(count: Int)
}
