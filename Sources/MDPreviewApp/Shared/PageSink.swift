import Foundation

public enum PageMessage: Equatable, Sendable {
    case ready
    /// `revision` is that of the last patch the page applied before the click.
    case toggle(task: Int, revision: Int)
    case copy(String)
    case scroll(position: SavedPosition, heading: Int?)
    case loadRemoteImages
    /// The raw `href` of the link the pointer is now over, as written in the document, or nil when it
    /// is over none (or the href is too long to show).
    case hover(String?)
}

@MainActor public protocol PageSink: AnyObject {
    func apply(_ patch: PagePatch)
    func setChecked(task: Int, _ isChecked: Bool)
    func scroll(to position: SavedPosition)
    func scrollToHeading(_ index: Int)
    func setTheme(id: String, revision: String)
    func showNotice(_ text: String)
    func setRemoteImageNotice(count: Int)
}
