import AppKit
import MDPreviewCore

/// What every document window shares. One per app, made by `AppDelegate`.
@MainActor final class AppServices {
    let settings: AppSettings
    let positions: PositionStore
    let themes: ThemeCatalog
    let highlights: HighlightCache

    /// `supportFolder` holds the Themes folder and the positions file; `defaults` holds the settings.
    init(supportFolder: URL, defaults: UserDefaults, highlighter: Highlighter = Highlighter()) {
        settings = AppSettings(defaults: defaults)
        positions = PositionStore(fileURL: AppPaths.positionsFile(in: supportFolder))
        themes = ThemeCatalog(userFolder: AppPaths.themesFolder(in: supportFolder))
        highlights = HighlightCache(highlighter: highlighter)
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let services: AppServices

    init(services: AppServices) {
        self.services = services
    }

    /// AppKit asks this only when nothing was opened or restored at launch, or when the Dock icon
    /// is clicked with no window open. A viewer has nothing to show untitled, so the Open panel is
    /// shown instead (on the next turn, once AppKit has finished asking).
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        Task { @MainActor in NSDocumentController.shared.openDocument(nil) }
        return false
    }

    /// Document windows are restored by `NSDocument`'s own restoration, which is secure-coding ready.
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}

@MainActor public enum MDPreviewApplication {
    public static func run() -> Never {
        let application = NSApplication.shared
        let services = AppServices(
            supportFolder: AppPaths.supportFolder(environment: ProcessInfo.processInfo.environment),
            defaults: .standard)
        let delegate = AppDelegate(services: services)
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        application.run()
        exit(0)
    }
}
