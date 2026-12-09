import AppKit
import MDPreviewCore
import os

/// Acts on a clicked link: the real `DocumentSession.Environment.open`.
///
/// Web and mail links go to the system; another Markdown file opens in mdPreview (and scrolls to
/// its anchor); any other local file is only revealed in Finder, never opened or run. Anchors in the
/// same document and refused schemes are the session's to handle and reach nothing here.
///
/// A Markdown file that cannot be opened is reported through `failed`, never by an alert: AppKit's
/// own error alert names the file, and the name came from the document (percent-decoded, with any
/// bidirectional characters it chose), so the session shows a notice of fixed words instead.
struct LinkOpener {
    var openURL: (URL) -> Void
    /// Opens the Markdown file at the anchor, calling the closure (on the main actor) if it cannot.
    var openDocument: (URL, String?, @escaping () -> Void) -> Void
    var reveal: (URL) -> Void

    private static let log = Logger(subsystem: "mdpreview.app", category: "links")

    func open(_ target: LinkTarget, failed: @escaping () -> Void) {
        switch target {
        case .web(let url), .mail(let url):
            openURL(url)
        case .markdownFile(let url, let anchor):
            openDocument(url, anchor, failed)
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
            openDocument: { url, anchor, failed in openMarkdown(url, anchor: anchor, failed: failed) },
            reveal: { url in NSWorkspace.shared.activateFileViewerSelecting([url]) })
    }

    /// Opens the file (or brings its window forward) and then scrolls it to `anchor`, which the
    /// session does once its page has rendered. A failure other than a cancellation is logged (the
    /// path private) and reported through `failed`; no alert is shown.
    @MainActor private static func openMarkdown(_ url: URL, anchor: String?, failed: @escaping () -> Void) {
        let controller = NSDocumentController.shared
        controller.openDocument(withContentsOf: url, display: true) { document, _, error in
            MainActor.assumeIsolated {
                if let error {
                    let cocoa = error as NSError
                    if !(cocoa.domain == NSCocoaErrorDomain && cocoa.code == NSUserCancelledError) {
                        log.notice("A linked document could not be opened (\(cocoa.domain, privacy: .public) \(cocoa.code, privacy: .public)): \(url.path, privacy: .private)")
                        failed()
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
