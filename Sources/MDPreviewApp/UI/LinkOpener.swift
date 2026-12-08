import AppKit
import MDPreviewCore

/// Acts on a clicked link: the real `DocumentSession.Environment.open`.
///
/// Web and mail links go to the system; another Markdown file opens in mdPreview (and scrolls to
/// its anchor); any other local file is only revealed in Finder, never opened or run. Anchors in the
/// same document and refused schemes are the session's to handle and reach nothing here.
struct LinkOpener {
    var openURL: (URL) -> Void
    var openDocument: (URL, String?) -> Void
    var reveal: (URL) -> Void

    func open(_ target: LinkTarget) {
        switch target {
        case .web(let url), .mail(let url):
            openURL(url)
        case .markdownFile(let url, let anchor):
            openDocument(url, anchor)
        case .otherFile(let url):
            reveal(url)
        case .anchor, .refused:
            break
        }
    }

    /// Opens through `NSWorkspace` and `NSDocumentController`.
    @MainActor static var live: LinkOpener {
        LinkOpener(
            openURL: { url in NSWorkspace.shared.open(url) },
            openDocument: { url, anchor in openMarkdown(url, anchor: anchor) },
            reveal: { url in NSWorkspace.shared.activateFileViewerSelecting([url]) })
    }

    /// Opens the file (or brings its window forward) and then scrolls it to `anchor`, which the
    /// session does once its page has rendered.
    @MainActor private static func openMarkdown(_ url: URL, anchor: String?) {
        let controller = NSDocumentController.shared
        controller.openDocument(withContentsOf: url, display: true) { document, _, error in
            MainActor.assumeIsolated {
                if let error {
                    let cocoa = error as NSError
                    if !(cocoa.domain == NSCocoaErrorDomain && cocoa.code == NSUserCancelledError) {
                        _ = controller.presentError(error)
                    }
                    return
                }
                guard let anchor, let document else { return }
                let windows = document.windowControllers.compactMap { $0 as? DocumentWindowController }
                windows.first?.session.scrollToAnchor(anchor)
            }
        }
    }
}
