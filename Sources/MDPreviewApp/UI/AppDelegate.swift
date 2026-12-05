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
    static let helpURL = URL(string: "https://github.com/jaydenk/mdPreview#readme")!

    let services: AppServices
    /// The bundled licence notices; nil when they are not bundled (as under `swift test`).
    let acknowledgementsURL: URL?
    private var settingsWindow: SettingsWindowController?
    private static let log = Logger(subsystem: "mdpreview.app", category: "app")

    init(services: AppServices,
         acknowledgementsURL: URL? = Bundle.main.url(forResource: "THIRD-PARTY-NOTICES", withExtension: "md"))
    {
        self.services = services
        self.acknowledgementsURL = acknowledgementsURL
    }

    // MARK: - Launching

    /// The menu bar is installed before launching finishes, so the system adds its own items to it
    /// once: Open Recent and Close All, AutoFill, dictation and emoji, the tab bar, the window
    /// list and tiling items, and Help search.
    func applicationWillFinishLaunching(_ notification: Notification) {
        let menu = makeMainMenu()
        NSApp.mainMenu = menu
        let submenus = Self.submenus(of: menu)
        NSApp.servicesMenu = submenus.first { $0.identifier == MainMenu.servicesMenu }
        NSApp.windowsMenu = submenus.first { $0.identifier == MainMenu.windowMenu }
        NSApp.helpMenu = submenus.first { $0.identifier == MainMenu.helpMenu }
    }

    /// The menu bar with its delegates attached.
    func makeMainMenu() -> NSMenu {
        let menu = MainMenu.build(
            themes: services.themes.themes(), selectedThemeID: services.settings.themeID,
            editorName: Editor.current(chosen: services.settings.editorURL).map(Editor.displayName(of:)))
        Self.items(of: menu).first { $0.identifier == MainMenu.themeMenu }?.submenu?.delegate = self
        return menu
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        logMenuBar()
        #endif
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

    // MARK: - Commands

    @objc func showSettings(_ sender: Any?) {
        let controller = settingsWindow ?? SettingsWindowController(
            settings: services.settings, catalog: services.themes,
            openThemesFolder: { [weak self] in self?.openThemesFolder(nil) })
        settingsWindow = controller
        controller.showWindow(sender)
    }

    /// Opens the licence notices as an ordinary document window.
    @objc func showAcknowledgements(_ sender: Any?) {
        guard let url = acknowledgementsURL else { return }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
            guard let error else { return }
            MainActor.assumeIsolated { _ = NSDocumentController.shared.presentError(error) }
        }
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

    @objc func actualSize(_ sender: Any?) { services.settings.resetZoom() }
    @objc func zoomIn(_ sender: Any?) { services.settings.zoomIn() }
    @objc func zoomOut(_ sender: Any?) { services.settings.zoomOut() }

    @objc func openHelp(_ sender: Any?) {
        NSWorkspace.shared.open(Self.helpURL)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let zoom = services.settings.zoom
        switch menuItem.action {
        case #selector(showAcknowledgements(_:)):
            return acknowledgementsURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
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

    #if DEBUG
    /// Logs the menu bar as the system left it, once it has added its own items, so a launch can be
    /// checked without reading the menu bar through Accessibility. Debug builds only.
    private func logMenuBar() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard let menu = NSApp.mainMenu else { return }
            for top in menu.items {
                guard let submenu = top.submenu else { continue }
                submenu.delegate?.menuNeedsUpdate?(submenu)
                submenu.update()
                Self.log.notice("Menu \(top.title, privacy: .public): \(Self.describe(submenu), privacy: .public)")
            }
        }
    }

    private static func describe(_ menu: NSMenu) -> String {
        menu.items.filter { !$0.isSeparatorItem && !$0.isHidden }.map { item in
            var text = item.isEnabled ? item.title : "(\(item.title))"
            if let submenu = item.submenu {
                submenu.delegate?.menuNeedsUpdate?(submenu)
                submenu.update()
                text += " [" + describe(submenu) + "]"
            }
            return text
        }.joined(separator: " | ")
    }
    #endif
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
