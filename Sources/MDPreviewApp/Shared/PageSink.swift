import Foundation

public enum PageMessage: Equatable, Sendable {
    case ready
    case toggle(task: Int)
    case copy(String)
    case scroll(position: SavedPosition, heading: Int?)
    case loadRemoteImages
}

@MainActor public protocol PageSink: AnyObject {
    func apply(_ patch: PagePatch)
    func setChecked(task: Int, _ isChecked: Bool)
    func scroll(to position: SavedPosition)
    func scrollToHeading(_ index: Int)
    func scrollToAnchor(_ anchor: String)
    func setTheme(id: String)
    func showNotice(_ text: String)
    func setRemoteImageNotice(count: Int)
}
