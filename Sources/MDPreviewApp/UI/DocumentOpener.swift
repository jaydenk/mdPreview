import AppKit
import UniformTypeIdentifiers

/// How a document window opens other documents: the Open panel for the tab bar's +, the document
/// controller for what that panel chose and for files dropped on the page, and the window's tab
/// group. All are passed in, so a test shows no panel, opens nothing and moves no window.
@MainActor struct DocumentOpener {
    /// Asks for files on `window` and calls back with those chosen (none if cancelled).
    var presentOpenPanel: (NSWindow, @escaping @MainActor ([URL]) -> Void) -> Void
    /// Opens `url` as a document, as File ▸ Open does, and calls back with its window (nil if it
    /// could not be opened; the error has been shown by then) and whether it was open already.
    var open: (URL, @escaping @MainActor (NSWindow?, Bool) -> Void) -> Void
    /// Puts the second window in the first one's tab group and brings it to the front.
    var addTab: (NSWindow, NSWindow) -> Void

    /// The Open panel as a sheet and `NSDocumentController.shared`.
    static let live = DocumentOpener(
        presentOpenPanel: { window, done in
            let panel = makeOpenPanel()
            panel.beginSheetModal(for: window) { response in
                MainActor.assumeIsolated { done(response == .OK ? panel.urls : []) }
            }
        },
        open: { url, done in
            // What File ▸ Open does with each file its panel returns (`openDocument(_:)`,
            // `NSDocumentController.h`): the same reading, size limit, error alert and Open Recent
            // entry, and a file already open comes forward.
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, wasOpen, error in
                MainActor.assumeIsolated {
                    if let error { _ = NSDocumentController.shared.presentError(error) }
                    done(document?.windowControllers.first?.window, wasOpen)
                }
            }
        },
        addTab: { group, added in
            group.addTabbedWindow(added, ordered: .above)
            added.makeKeyAndOrderFront(nil)
        })

    /// The Open panel for the tab bar's +, not yet shown: Markdown files (`UTTypeMarkdown`,
    /// `UTCoreTypes.h`), several at once, no folders.
    static func makeOpenPanel() -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.markdown]
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        return panel
    }
}
