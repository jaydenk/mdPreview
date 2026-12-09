import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The one Settings window: the SwiftUI form in a fixed-size, non-restorable window.
///
/// The form sizes itself (fixed width, its own height), and the hosting controller reports that as
/// its preferred content size, which the window adopts; the window cannot be resized.
@MainActor final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static let title = "mdPreview Settings"

    let model: SettingsModel

    /// `openThemesFolder` is the app's own action, so the menu and Settings do the same thing.
    init(settings: AppSettings, catalog: ThemeCatalog, updates: (any UpdateChecking)? = nil,
         openThemesFolder: @escaping () -> Void)
    {
        model = SettingsModel(settings: settings, catalog: catalog, updates: updates)
        let hosting = NSHostingController(rootView: SettingsView(model: model))
        hosting.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable]
        window.title = Self.title
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenNone)
        super.init(window: window)
        window.delegate = self
        // Sized from the form before it is first shown, so it opens at its final size.
        window.setContentSize(hosting.view.fittingSize)
        window.center()
        model.onOpenThemesFolder = openThemesFolder
        model.onChooseEditor = { [weak self] in self?.chooseEditor() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Themes may have been added to or removed from the folder since it was last shown.
    func windowDidBecomeKey(_ notification: Notification) {
        model.refresh()
    }

    private func chooseEditor() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.message = "Choose the application to open documents in."
        panel.prompt = "Choose"
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { self?.model.chooseEditor(url) }
        }
    }
}
