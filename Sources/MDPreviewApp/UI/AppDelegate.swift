import AppKit
import MDPreviewCore
import os

/// What every document window shares. One per app, made by `AppDelegate`.
@MainActor final class AppServices {
    let settings: AppSettings
    let positions: PositionStore
    let themes: ThemeCatalog
    let highlights: HighlightCache
    /// Where user themes go; made when the reader first asks to open it.
    let themesFolder: URL
    /// Set only by the smoke test (`MDPREVIEW_APP_SMOKE=1`); called once, when the first document
    /// window's page has drawn its first render. Nil otherwise, so normal use never reaches it.
    var onFirstDraw: (@MainActor (DocumentWindowController) -> Void)?

    /// `supportFolder` holds the Themes folder and the positions file; `defaults` holds the settings.
    init(supportFolder: URL, defaults: UserDefaults, highlighter: Highlighter = Highlighter()) {
        settings = AppSettings(defaults: defaults)
        positions = PositionStore(fileURL: AppPaths.positionsFile(in: supportFolder))
        themesFolder = AppPaths.themesFolder(in: supportFolder)
        themes = ThemeCatalog(userFolder: themesFolder)
        highlights = HighlightCache(highlighter: highlighter)
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    let services: AppServices
    /// The bundled licence notices; nil when they are not bundled (as under `swift test`).
    let acknowledgementsURL: URL?
    /// The Help document (`bundledHelpURL`); nil when it is not bundled.
    let helpDocumentURL: URL?
    /// Opens a file as a document window, as File ▸ Open does (`liveOpenDocument`); a recorder in tests.
    private let openDocument: @MainActor (URL) -> Void
    /// Shows the Open panel when there is nothing to open (`liveOpenPanel`); a recorder in tests.
    private let presentOpenPanel: @MainActor () -> Void
    private var settingsWindow: SettingsWindowController?
    /// The smoke test is running: nothing is asked of the reader, and the app quits after reporting.
    private let isSmokeRun: Bool
    /// The open document windows; tests pass their own.
    private let documentWindows: @MainActor () -> [DocumentWindowController]
    /// Sparkle, in the app Xcode builds (`SparkleUpdates`); nil in the package alone, as under
    /// `swift test`, which leaves out Check for Updates… and Settings' update controls.
    let updates: (any UpdateChecking)?
    private static let log = Logger(subsystem: "mdpreview.app", category: "app")

    init(services: AppServices,
         acknowledgementsURL: URL? = Bundle.main.url(forResource: "THIRD-PARTY-NOTICES", withExtension: "md"),
         helpDocumentURL: URL? = AppDelegate.bundledHelpURL,
         environment: [String: String] = [:],
         documentWindows: @escaping @MainActor () -> [DocumentWindowController] = AppDelegate.openDocumentWindows,
         openDocument: @escaping @MainActor (URL) -> Void = AppDelegate.liveOpenDocument,
         presentOpenPanel: @escaping @MainActor () -> Void = AppDelegate.liveOpenPanel,
         updates: (any UpdateChecking)? = nil)
    {
        self.services = services
        self.updates = updates
        self.acknowledgementsURL = acknowledgementsURL
        self.helpDocumentURL = helpDocumentURL
        self.documentWindows = documentWindows
        self.openDocument = openDocument
        self.presentOpenPanel = presentOpenPanel
        isSmokeRun = SmokeReport.isEnabled(environment: environment)
        super.init()
        // The smoke test opens one document and reports on it: windows from an earlier run must
        // not be restored around it. Restoration runs after launching begins, so this is in time.
        DocumentController.restoresWindows = !isSmokeRun
        if isSmokeRun {
            services.onFirstDraw = { [weak self] controller in self?.reportSmoke(controller) }
        }
    }

    // MARK: - Launching

    /// The menu bar is installed before launching finishes, so the system adds its own items to it
    /// once: Open Recent and Close All, AutoFill, dictation (taken out again when launching has
    /// finished) and emoji, the tab bar, the window list and tiling items, and Help search.
    func applicationWillFinishLaunching(_ notification: Notification) {
        let menu = makeMainMenu()
        NSApp.mainMenu = menu
        let submenus = Self.submenus(of: menu)
        NSApp.servicesMenu = submenus.first { $0.identifier == MainMenu.servicesMenu }
        NSApp.windowsMenu = submenus.first { $0.identifier == MainMenu.windowMenu }
        NSApp.helpMenu = submenus.first { $0.identifier == MainMenu.helpMenu }
    }

    /// By now the system has added its items to the menu bar. Start Dictation comes out of Edit
    /// again (`MainMenu.removeTextInputItems(from:)`): this is the hook that runs
    /// after the system adds them, as Apple's Developer Forums advise (thread 768960).
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let edit = NSApp.mainMenu.map(Self.submenus(of:))?.first(where: { $0.identifier == MainMenu.editMenu })
        else { return }
        MainMenu.removeTextInputItems(from: edit)
    }

    /// The menu bar with its delegates attached. File ▸ Share is the document controller's own item
    /// (`standardShareMenuItem`, `NSDocumentController.h`): it lists the sharing services for the
    /// front document, which shares its file (`MarkdownDocument.share(with:completionHandler:)`).
    func makeMainMenu() -> NSMenu {
        let menu = MainMenu.build(
            themes: services.themes.themes(), selectedThemeID: services.settings.themeID,
            editorName: Editor.current(chosen: services.settings.editorURL).map(Editor.displayName(of:)),
            shareItem: NSDocumentController.shared.standardShareMenuItem(), checksForUpdates: updates != nil)
        Self.items(of: menu).first { $0.identifier == MainMenu.themeMenu }?.submenu?.delegate = self
        return menu
    }

    /// AppKit asks this only when nothing was opened or restored at launch, or when the Dock icon
    /// is clicked with no window open. A viewer has nothing to show untitled, so the Open panel is
    /// shown instead (on the next turn, once AppKit has finished asking).
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        if isSmokeRun { return false }
        let present = presentOpenPanel
        Task { @MainActor in present() }
        return false
    }

    /// The document controller's Open panel, which is non-modal (`beginOpenPanel(_:forTypes:completionHandler:)`,
    /// `NSDocumentController.h`), so the menus, Help among them, still work while it is up.
    static func liveOpenPanel() {
        NSDocumentController.shared.openDocument(nil)
    }

    /// Opens `url` in a document window of its own (or brings it forward if it is open already), by
    /// the path File ▸ Open takes, and presents any error.
    static func liveOpenDocument(_ url: URL) {
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
            guard let error else { return }
            MainActor.assumeIsolated { _ = NSDocumentController.shared.presentError(error) }
        }
    }

    /// The Help document, bundled with the app library (`Resources/Help` in `Package.swift`); nil if
    /// the build left it out.
    nonisolated static var bundledHelpURL: URL? {
        Bundle.module.url(forResource: "mdPreview Help", withExtension: "md", subdirectory: "Help")
    }

    /// Document windows are restored by `NSDocument`'s own restoration, which is secure-coding ready.
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// Every document window the document controller knows of.
    static func openDocumentWindows() -> [DocumentWindowController] {
        NSDocumentController.shared.documents.flatMap(\.windowControllers).compactMap { $0 as? DocumentWindowController }
    }

    /// The document windows on screen, front to back: what a new document window cascades from.
    /// A window minimised to the Dock is not on screen.
    static func visibleDocumentWindows() -> [NSWindow] {
        NSApp.orderedWindows.filter { $0.isVisible && $0.windowController is DocumentWindowController }
    }

    /// AppKit asks open documents only about unsaved changes when the app quits; it does not close
    /// them, so no session stops and saves its position on its own. Each is saved here.
    func applicationWillTerminate(_ notification: Notification) {
        for controller in documentWindows() { controller.savePositionNow() }
    }

    /// The smoke test's report: one line of JSON on standard output, then a normal quit.
    private func reportSmoke(_ controller: DocumentWindowController) {
        let session = controller.session
        let line = SmokeReport.line(
            chunks: session.shownChunkCount, document: session.document, themeID: services.settings.themeID)
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
        NSApp.terminate(nil)
    }

    // MARK: - Commands

    @objc func showSettings(_ sender: Any?) {
        let controller = settingsWindow ?? SettingsWindowController(
            settings: services.settings, catalog: services.themes, updates: updates,
            openThemesFolder: { [weak self] in self?.openThemesFolder(nil) })
        settingsWindow = controller
        controller.showWindow(sender)
    }

    /// Sparkle checks the appcast now and shows what it finds in its own window. Only ever on the
    /// reader's choice: this, or the automatic checks they said yes to.
    @objc func checkForUpdates(_ sender: Any?) {
        guard let updates, updates.isAvailable else { return }
        updates.checkForUpdates()
    }

    /// Opens the licence notices as a document window. Like the Help, they are inside the app's
    /// bundle, so they cannot be ticked or edited and are not reopened at the next launch.
    @objc func showAcknowledgements(_ sender: Any?) {
        guard let url = acknowledgementsURL else { return }
        openDocument(url)
    }

    @objc func chooseTheme(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        services.settings.themeID = id
    }

    @objc func openThemesFolder(_ sender: Any?) {
        do {
            try services.themes.ensureUserFolderExists()
        } catch {
            Self.log.error("Could not make the Themes folder: \(String(describing: error), privacy: .public)")
            NSApp.presentError(error)
            return
        }
        NSWorkspace.shared.open(services.themesFolder)
    }

    /// Page zoom (Command-plus and Command-minus) is one app-wide, saved setting that reflows every
    /// window. Actual Size here resets it only while no document window is key (Settings, say): a
    /// document window's controller answers `actualSize:` first and also resets that window's
    /// magnification (pinch and smart zoom), which is its own.
    @objc func actualSize(_ sender: Any?) { services.settings.resetZoom() }
    @objc func zoomIn(_ sender: Any?) { services.settings.zoomIn() }
    @objc func zoomOut(_ sender: Any?) { services.settings.zoomOut() }

    /// Opens the Help document in mdPreview itself, in a window of its own, whether or not any
    /// window is open (the app delegate answers this from the responder chain's end, and the Open
    /// panel shown at launch is non-modal).
    @objc func openHelp(_ sender: Any?) {
        guard let url = helpDocumentURL else { return }
        openDocument(url)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let zoom = services.settings.zoom
        switch menuItem.action {
        case #selector(showAcknowledgements(_:)):
            return acknowledgementsURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        case #selector(checkForUpdates(_:)):
            return updates.map { $0.isAvailable && $0.canCheckForUpdates } ?? false
        case #selector(openHelp(_:)):
            return helpDocumentURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        case #selector(actualSize(_:)):
            return zoom != 1
        case #selector(zoomIn(_:)):
            return zoom < AppSettings.zoomRange.upperBound
        case #selector(zoomOut(_:)):
            return zoom > AppSettings.zoomRange.lowerBound
        case #selector(chooseTheme(_:)):
            menuItem.state = menuItem.representedObject as? String == services.settings.themeID ? .on : .off
            return true
        default:
            return true
        }
    }

    // MARK: - Theme menu

    /// Rebuilt each time it opens, so themes added to or removed from the folder show.
    func menuNeedsUpdate(_ menu: NSMenu) {
        MainMenu.fillThemeMenu(menu, themes: services.themes.themes(), selectedThemeID: services.settings.themeID)
    }

    // MARK: - Helpers

    private static func items(of menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { [$0] + ($0.submenu.map(items(of:)) ?? []) }
    }

    private static func submenus(of menu: NSMenu) -> [NSMenu] {
        items(of: menu).compactMap(\.submenu)
    }
}

/// The app's document controller: the standard one, except that files inside the app's own bundle
/// (the notices Acknowledgements opens) are never added to Open Recent, that it restores no
/// windows while `restoresWindows` is false, and that it inserts no Share menu of its own (the
/// menu bar places `standardShareMenuItem()` itself, as `NSDocumentController.h` advises).
@MainActor final class DocumentController: NSDocumentController {
    override var allowsAutomaticShareMenu: Bool { false }

    /// False only under the smoke test; the app delegate sets it. AppKit asks the document
    /// controller class, document windows' restoration class, to restore each document window.
    static var restoresWindows = true

    /// Answers every request with no window (and a cancellation, which AppKit does not present)
    /// while `restoresWindows` is false. The completion handler is always called, as AppKit needs.
    override class func restoreWindow(
        withIdentifier identifier: NSUserInterfaceItemIdentifier, state: NSCoder,
        completionHandler: @escaping (NSWindow?, (any Error)?) -> Void
    ) {
        guard restoresWindows else {
            completionHandler(nil, CocoaError(.userCancelled))
            return
        }
        super.restoreWindow(withIdentifier: identifier, state: state, completionHandler: completionHandler)
    }

    /// Whether `url` belongs in Open Recent: anywhere but inside the app's bundle (symbolic links
    /// resolved, as for ticking).
    static func isRecent(_ url: URL, appBundle: URL) -> Bool {
        !BundlePath.isInside(url, bundle: appBundle)
    }

    override func noteNewRecentDocumentURL(_ url: URL) {
        guard Self.isRecent(url, appBundle: Bundle.main.bundleURL) else { return }
        super.noteNewRecentDocumentURL(url)
    }
}

@MainActor public enum MDPreviewApplication {
    /// `updates` is the app target's Sparkle (`Updates.make`); nil for none.
    public static func run(updates: (any UpdateChecking)? = nil) -> Never {
        let application = NSApplication.shared
        // The first document controller made becomes the shared one, so this must come before
        // anything asks for `NSDocumentController.shared`.
        _ = DocumentController()
        let services = AppServices(
            supportFolder: AppPaths.supportFolder(environment: ProcessInfo.processInfo.environment),
            defaults: .standard)
        let delegate = AppDelegate(services: services, environment: ProcessInfo.processInfo.environment,
                                   updates: updates)
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        application.run()
        exit(0)
    }
}
