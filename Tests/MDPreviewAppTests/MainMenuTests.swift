import AppKit
import Foundation
import PDFKit
import Testing

@testable import MDPreviewApp

@MainActor @Suite struct MainMenuTests {
    let themes = [
        Theme(id: "builtin:system", name: "System", appearance: .auto, isBuiltIn: true),
        Theme(id: "builtin:github", name: "GitHub", appearance: .auto, isBuiltIn: true),
        Theme(id: "user:night.css", name: "Night", appearance: .dark, isBuiltIn: false),
    ]

    /// Stands in for the document controller's Share item, which the app passes in.
    private static func shareItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Share", action: nil, keyEquivalent: "")
        item.submenu = NSMenu(title: "Share")
        return item
    }

    private func build(editorName: String? = "BBEdit", selected: String = "builtin:github",
                       shareItem: NSMenuItem? = MainMenuTests.shareItem()) -> NSMenu
    {
        MainMenu.build(themes: themes, selectedThemeID: selected, editorName: editorName, shareItem: shareItem)
    }

    /// Every item of `menu` and its submenus, depth first.
    private func allItems(_ menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { [$0] + ($0.submenu.map(allItems) ?? []) }
    }

    private func item(_ menu: NSMenu, action: Selector) -> NSMenuItem? {
        allItems(menu).first { $0.action == action }
    }

    @Test func everyTopLevelMenuIsPresentInOrder() {
        let menu = build()
        #expect(menu.items.map(\.title) == ["mdPreview", "File", "Edit", "View", "Go", "Window", "Help"])
        #expect(menu.items.map { $0.submenu?.title } == ["mdPreview", "File", "Edit", "View", "Go", "Window", "Help"])
    }

    @Test func eachMenuHoldsItsItemsInOrder() {
        let menu = build()
        func titles(_ index: Int) -> [String] {
            (menu.items[index].submenu?.items ?? []).filter { !$0.isSeparatorItem && !$0.isHidden }.map(\.title)
        }
        #expect(titles(0) == ["About mdPreview", "Acknowledgements", "Settings…", "Services", "Hide mdPreview",
                              "Hide Others", "Show All", "Quit mdPreview"])
        #expect(titles(1) == ["Open…", "Close", "Reveal in Finder", "Copy Path", "Open in BBEdit", "Share",
                              "Export as PDF…", "Page Setup…", "Print…"])
        #expect(titles(2) == ["Undo Tick", "Redo Tick", "Cut", "Copy", "Paste", "Select All", "Find"])
        #expect(titles(3) == ["Show Sidebar", "Theme", "Actual Size", "Zoom In", "Zoom Out", "Load Remote Images",
                              "Enter Full Screen"])
        #expect(titles(4) == ["Next Heading", "Previous Heading", "Top", "Bottom"])
        #expect(titles(5) == ["Minimise", "Zoom", "Bring All to Front"])
        #expect(titles(6) == ["mdPreview Help"])
        let find = menu.items[2].submenu?.items.last?.submenu
        #expect(find?.items.map(\.title) == ["Find…", "Find Next", "Find Previous", "Use Selection for Find",
                                             "Jump to Selection"])
    }

    @Test func keyEquivalentsAreTheStandardOnes() {
        let menu = build()
        func shortcut(_ action: Selector) -> String? {
            guard let item = item(menu, action: action) else { return nil }
            var text = ""
            let mask = item.keyEquivalentModifierMask
            if mask.contains(.control) { text += "⌃" }
            if mask.contains(.option) { text += "⌥" }
            if mask.contains(.shift) { text += "⇧" }
            if mask.contains(.command) { text += "⌘" }
            return text + item.keyEquivalent
        }
        let up = String(UnicodeScalar(NSUpArrowFunctionKey)!)
        let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        #expect(shortcut(#selector(AppDelegate.showSettings(_:))) == "⌘,")
        #expect(shortcut(#selector(NSApplication.hide(_:))) == "⌘h")
        #expect(shortcut(#selector(NSApplication.hideOtherApplications(_:))) == "⌥⌘h")
        #expect(shortcut(#selector(NSApplication.terminate(_:))) == "⌘q")
        #expect(shortcut(#selector(NSDocumentController.openDocument(_:))) == "⌘o")
        #expect(shortcut(#selector(NSWindow.performClose(_:))) == "⌘w")
        #expect(shortcut(#selector(DocumentWindowController.revealInFinder(_:))) == "⇧⌘r")
        #expect(shortcut(#selector(DocumentWindowController.copyPath(_:))) == "⌥⇧⌘r")
        #expect(shortcut(#selector(DocumentWindowController.openInEditor(_:))) == "⇧⌘e")
        #expect(shortcut(#selector(NSDocument.runPageLayout(_:))) == "⇧⌘p")
        #expect(shortcut(#selector(DocumentWindowController.printDocument(_:))) == "⌘p")
        #expect(shortcut(#selector(DocumentWindowController.undoTick(_:))) == "⌘z")
        #expect(shortcut(#selector(DocumentWindowController.redoTick(_:))) == "⇧⌘z")
        #expect(shortcut(#selector(NSText.cut(_:))) == "⌘x")
        #expect(shortcut(#selector(NSText.copy(_:))) == "⌘c")
        #expect(shortcut(#selector(NSText.paste(_:))) == "⌘v")
        #expect(shortcut(#selector(NSText.selectAll(_:))) == "⌘a")
        #expect(shortcut(#selector(DocumentWindowController.focusSearch(_:))) == "⌘f")
        #expect(shortcut(#selector(DocumentWindowController.findNextMatch(_:))) == "⌘g")
        #expect(shortcut(#selector(DocumentWindowController.findPreviousMatch(_:))) == "⇧⌘g")
        #expect(shortcut(#selector(DocumentWindowController.useSelectionForFind(_:))) == "⌘e")
        #expect(shortcut(#selector(NSResponder.centerSelectionInVisibleArea(_:))) == "⌘j")
        #expect(shortcut(#selector(DocumentWindowController.toggleSidebar(_:))) == "⌃⌘s")
        #expect(shortcut(#selector(AppDelegate.actualSize(_:))) == "⌘0")
        #expect(shortcut(#selector(AppDelegate.zoomIn(_:))) == "⌘+")
        #expect(shortcut(#selector(AppDelegate.zoomOut(_:))) == "⌘-")
        #expect(shortcut(#selector(NSWindow.toggleFullScreen(_:))) == "⌃⌘f")
        #expect(shortcut(#selector(DocumentWindowController.nextHeading(_:))) == "⌥⌘" + down)
        #expect(shortcut(#selector(DocumentWindowController.previousHeading(_:))) == "⌥⌘" + up)
        #expect(shortcut(#selector(DocumentWindowController.scrollToTop(_:))) == "⌘" + up)
        #expect(shortcut(#selector(DocumentWindowController.scrollToBottom(_:))) == "⌘" + down)
        #expect(shortcut(#selector(NSWindow.performMiniaturize(_:))) == "⌘m")
    }

    /// Jump to Selection is the standard action (`NSResponder.h`) on Command-J, in Edit ▸ Find.
    @Test func jumpToSelectionIsCommandJ() throws {
        let menu = build()
        let jump = try #require(item(menu, action: #selector(NSResponder.centerSelectionInVisibleArea(_:))))
        #expect(jump.title == "Jump to Selection")
        #expect(jump.keyEquivalent == "j")
        #expect(jump.keyEquivalentModifierMask == .command)
        #expect(jump.menu?.title == "Find")
    }

    /// Command-+ and Command-= both zoom in; Command-- zooms out.
    @Test func zoomKeysReachTheZoomActions() throws {
        _ = NSApplication.shared
        let menu = build()
        let recorder = ZoomRecorder()
        for item in allItems(menu) where [#selector(AppDelegate.zoomIn(_:)), #selector(AppDelegate.zoomOut(_:))]
            .contains(item.action)
        {
            item.target = recorder
        }
        func press(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags) throws -> Bool {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            return menu.performKeyEquivalent(with: event)
        }
        #expect(try press("+", 24, [.command, .shift]))
        #expect(try press("=", 24, .command))
        #expect(try press("-", 27, .command))
        #expect(recorder.calls == ["in", "in", "out"])
    }

    /// Share is the document controller's own item, after the editor; Copy Path is Reveal in
    /// Finder's alternate, shown in its place while Option is held: the same key with Option added,
    /// marked alternate and directly after it (`NSMenuItem.isAlternate`: "an alternate to the
    /// previous menu item").
    @Test func fileMenuHasShareAndCopyPathAlternate() throws {
        let share = Self.shareItem()
        let menu = build(shareItem: share)
        let file = try #require(menu.items[1].submenu)
        #expect(file.items.contains { $0 === share })
        let reveal = try #require(file.items.firstIndex { $0.action == #selector(DocumentWindowController.revealInFinder(_:)) })
        let copy = file.items[reveal + 1]
        #expect(copy.title == "Copy Path")
        #expect(copy.action == #selector(DocumentWindowController.copyPath(_:)))
        #expect(copy.isAlternate)
        #expect(!file.items[reveal].isAlternate)
        #expect(copy.keyEquivalent == file.items[reveal].keyEquivalent)
        #expect(copy.keyEquivalentModifierMask == file.items[reveal].keyEquivalentModifierMask.union(.option))
        #expect(!copy.isHidden)
        // Without a Share item (nothing to pass in), the menu has none.
        let without = try #require(build(shareItem: nil).items[1].submenu)
        #expect(!without.items.contains { $0.title == "Share" })
    }

    /// Shift-Command-R reveals the file; with Option added it copies the path.
    @Test func optionTurnsRevealIntoCopyPath() throws {
        _ = NSApplication.shared
        let menu = build()
        let recorder = FileCommandRecorder()
        for item in allItems(menu) where [#selector(DocumentWindowController.revealInFinder(_:)),
                                          #selector(DocumentWindowController.copyPath(_:))].contains(item.action)
        {
            item.target = recorder
        }
        func press(_ flags: NSEvent.ModifierFlags) throws -> Bool {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                // The menu matches a lowercase key and the Shift flag; a made-up event carries no
                // layout for AppKit to work "R" back to "r" from, so it is given "r" as typed.
                characters: "r", charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15))
            return menu.performKeyEquivalent(with: event)
        }
        #expect(try press([.command, .shift]))
        #expect(try press([.command, .shift, .option]))
        #expect(recorder.calls == ["reveal", "copyPath"])
    }

    /// The app's menu bar carries the document controller's Share item in File.
    @Test func theAppsFileMenuHasTheDocumentControllersShareItem() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let delegate = AppDelegate(services: fixture.services, acknowledgementsURL: nil, documentWindows: { [] })
        let file = try #require(delegate.makeMainMenu().items[1].submenu)
        let share = try #require(file.items.first { $0.title == "Share" })
        #expect(share.submenu != nil)
    }

    @Test func everyItemHasAnActionOrASubmenu() {
        for item in allItems(build()) where !item.isSeparatorItem {
            #expect(item.action != nil || item.submenu != nil, "\(item.title)")
        }
    }

    @Test func noTwoItemsShareAKeyEquivalent() {
        var seen: [String: String] = [:]
        for item in allItems(build()) where !item.keyEquivalent.isEmpty {
            let mask = item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control])
            let key = "\(mask.rawValue)-\(item.keyEquivalent.lowercased())"
            #expect(seen[key] == nil, "\(item.title) and \(seen[key] ?? "") share \(item.keyEquivalent)")
            seen[key] = item.title
        }
        #expect(seen.count > 20)
    }

    @Test func thereIsNoSaveRevertOrDuplicateItem() {
        let refused: Set<Selector> = [
            #selector(NSDocument.save(_:)), #selector(NSDocument.saveAs(_:)),
            #selector(NSDocument.revertToSaved(_:)), #selector(NSDocument.duplicate(_:)),
        ]
        for item in allItems(build()) {
            if let action = item.action { #expect(!refused.contains(action), "\(item.title)") }
        }
    }

    @Test func undoItemsUseTheTickActions() {
        let menu = build()
        #expect(item(menu, action: #selector(DocumentWindowController.undoTick(_:)))?.title == "Undo Tick")
        #expect(item(menu, action: #selector(DocumentWindowController.redoTick(_:)))?.title == "Redo Tick")
        #expect(item(menu, action: Selector(("undo:"))) == nil)
        #expect(item(menu, action: Selector(("redo:"))) == nil)
    }

    @Test func themeMenuTicksTheSelectedTheme() throws {
        let menu = build(selected: "user:night.css")
        let theme = try #require(allItems(menu).first { $0.identifier == MainMenu.themeMenu }?.submenu)
        let choices = theme.items.filter { $0.action == #selector(AppDelegate.chooseTheme(_:)) }
        #expect(choices.map(\.title) == ["System", "GitHub", "Night"])
        #expect(choices.map { $0.representedObject as? String } == themes.map(\.id))
        #expect(choices.map(\.state) == [.off, .off, .on])
        #expect(theme.items.last?.title == "Open Themes Folder")
        #expect(theme.items.last?.action == #selector(AppDelegate.openThemesFolder(_:)))

        // Rebuilt in place, as the menu's delegate does before it opens.
        MainMenu.fillThemeMenu(theme, themes: Array(themes.prefix(2)), selectedThemeID: "builtin:system")
        let rebuilt = theme.items.filter { $0.action == #selector(AppDelegate.chooseTheme(_:)) }
        #expect(rebuilt.map(\.title) == ["System", "GitHub"])
        #expect(rebuilt.map(\.state) == [.on, .off])
    }

    @Test func editorItemIsNamedAfterTheEditor() {
        let action = #selector(DocumentWindowController.openInEditor(_:))
        #expect(item(build(editorName: "BBEdit"), action: action)?.title == "Open in BBEdit")
        #expect(item(build(editorName: nil), action: action)?.title == "Open in Editor")
    }

    @Test func titlesUseAustralianSpelling() {
        let titles = allItems(build()).map(\.title)
        #expect(titles.contains("Minimise"))
        for title in titles {
            #expect(!title.contains("Customize") && !title.contains("Color") && !title.contains("Minimize"), "\(title)")
        }
    }

    @Test func standardMenusAreMarkedForTheSystem() throws {
        let menu = build()
        #expect(menu.items[5].submenu?.identifier == MainMenu.windowMenu)
        #expect(menu.items[6].submenu?.identifier == MainMenu.helpMenu)
        #expect(allItems(menu).first { $0.title == "Services" }?.submenu?.identifier == MainMenu.servicesMenu)
        // The document controller inserts and fills Open Recent itself; a second one is never built.
        #expect(!allItems(menu).contains { $0.title == "Open Recent" })
        #expect(item(menu, action: #selector(NSDocumentController.clearRecentDocuments(_:))) == nil)
    }

    // MARK: Editor

    @Test func editorIsTheChosenAppOrThePlainTextDefaultButNeverThisApp() throws {
        let apps = try FakeApps()
        defer { apps.cleanUp() }
        let bbedit = try apps.app("BBEdit", id: "com.barebones.bbedit")
        let textEdit = try apps.app("TextEdit", id: "com.apple.TextEdit")
        let own = try apps.app("mdPreview", id: "io.github.jaydenk.mdPreview")
        let ownCopy = try apps.app("mdPreview copy", id: "io.github.jaydenk.mdPreview")
        func resolve(_ chosen: URL?, _ fallback: URL?) -> URL? {
            Editor.resolve(chosen: chosen, plainTextDefault: { fallback }, ownBundleID: "io.github.jaydenk.mdPreview")
        }
        #expect(resolve(bbedit, textEdit) == bbedit)
        #expect(resolve(nil, textEdit) == textEdit)
        #expect(resolve(nil, own) == nil)
        #expect(resolve(nil, ownCopy) == nil, "another copy of mdPreview is mdPreview too")
        #expect(resolve(own, textEdit) == textEdit)
        #expect(resolve(nil, nil) == nil)
        #expect(Editor.displayName(of: bbedit) == "BBEdit")
    }

    @Test func aChosenEditorThatIsNoLongerAnApplicationIsIgnored() throws {
        let apps = try FakeApps()
        defer { apps.cleanUp() }
        let textEdit = try apps.app("TextEdit", id: "com.apple.TextEdit")
        let missing = apps.folder.appending(path: "Gone.app", directoryHint: .isDirectory)
        let plainFolder = apps.folder.appending(path: "Folder", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plainFolder, withIntermediateDirectories: true)
        let plainFile = apps.folder.appending(path: "notes.txt")
        try Data("x".utf8).write(to: plainFile)
        for chosen in [missing, plainFolder, plainFile] {
            #expect(Editor.usableApplication(chosen, ownBundleID: "own") == nil, "\(chosen.lastPathComponent)")
            #expect(Editor.resolve(chosen: chosen, plainTextDefault: { textEdit }, ownBundleID: "own") == textEdit)
            #expect(Editor.resolve(chosen: chosen, plainTextDefault: { nil }, ownBundleID: "own") == nil)
        }
    }

    @Test func settingsShowTheFallbackEditorWhenTheChosenOneIsGone() throws {
        let apps = try FakeApps()
        defer { apps.cleanUp() }
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let textEdit = try apps.app("TextEdit", id: "com.apple.TextEdit")
        let bbedit = try apps.app("BBEdit", id: "com.barebones.bbedit")
        let model = SettingsModel(settings: fixture.services.settings, catalog: fixture.services.themes,
                                  resolveEditor: { chosen in
                                      Editor.resolve(chosen: chosen, plainTextDefault: { textEdit }, ownBundleID: "own")
                                  }, usableChoice: { Editor.usableApplication($0, ownBundleID: "own") })
        model.chooseEditor(bbedit)
        #expect(model.editorName == "BBEdit")
        #expect(model.isUsingChosenEditor)
        try FileManager.default.removeItem(at: bbedit)
        model.refresh()
        #expect(model.editorName == "TextEdit")
        #expect(!model.isUsingChosenEditor)
        #expect(model.hasStoredChoice, "Use Default stays available to clear the stale choice")
    }
}

@MainActor private final class FileCommandRecorder: NSObject {
    private(set) var calls: [String] = []
    @objc func revealInFinder(_ sender: Any?) { calls.append("reveal") }
    @objc func copyPath(_ sender: Any?) { calls.append("copyPath") }
}

@MainActor private final class ZoomRecorder: NSObject {
    private(set) var calls: [String] = []
    @objc func zoomIn(_ sender: Any?) { calls.append("in") }
    @objc func zoomOut(_ sender: Any?) { calls.append("out") }
}

// MARK: - The commands behind the menus

@MainActor @Suite struct MenuCommandTests {
    /// The window's own actions, which no focused view may answer first.
    static let windowActions: [Selector] = [
        #selector(DocumentWindowController.undoTick(_:)), #selector(DocumentWindowController.redoTick(_:)),
        #selector(DocumentWindowController.revealInFinder(_:)), #selector(DocumentWindowController.openInEditor(_:)),
        #selector(DocumentWindowController.copyPath(_:)), #selector(NSResponder.newWindowForTab(_:)),
        #selector(DocumentWindowController.exportAsPDF(_:)), #selector(DocumentWindowController.printDocument(_:)),
        #selector(DocumentWindowController.focusSearch(_:)), #selector(DocumentWindowController.findNextMatch(_:)),
        #selector(DocumentWindowController.findPreviousMatch(_:)),
        #selector(DocumentWindowController.useSelectionForFind(_:)),
        #selector(DocumentWindowController.loadRemoteImages(_:)), #selector(DocumentWindowController.nextHeading(_:)),
        #selector(DocumentWindowController.previousHeading(_:)), #selector(DocumentWindowController.scrollToTop(_:)),
        #selector(DocumentWindowController.scrollToBottom(_:)),
        #selector(AppDelegate.actualSize(_:)), #selector(AppDelegate.zoomIn(_:)), #selector(AppDelegate.zoomOut(_:)),
        #selector(AppDelegate.chooseTheme(_:)), #selector(AppDelegate.openThemesFolder(_:)),
        #selector(AppDelegate.showSettings(_:)), #selector(AppDelegate.showAcknowledgements(_:)),
        #selector(AppDelegate.openHelp(_:)),
    ]

    @Test func noFocusedViewAnswersTheAppsOwnActions() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let views: [NSResponder] = [controller.page.webView, NSOutlineView(), NSTextView(), NSSearchField(),
                                    NSApplication.shared]
        for action in Self.windowActions {
            for view in views {
                #expect(!view.responds(to: action), "\(type(of: view)) answers \(action)")
            }
        }
    }

    /// Whatever is focused, an action that no view answers reaches the window controller.
    @Test func theWindowControllerFollowsTheWindowInTheResponderChain() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        #expect(controller.window?.nextResponder === controller)
    }

    @Test func undoAndRedoTakeTheirTitlesFromTheWindowsUndoManager() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let undo = NSMenuItem(title: "Undo Tick", action: #selector(DocumentWindowController.undoTick(_:)), keyEquivalent: "z")
        let redo = NSMenuItem(title: "Redo Tick", action: #selector(DocumentWindowController.redoTick(_:)), keyEquivalent: "z")
        #expect(!controller.validateMenuItem(undo))
        #expect(!controller.validateMenuItem(redo))

        let manager = try #require(controller.undoManager)
        manager.registerUndo(withTarget: controller) { _ in }
        manager.setActionName("Tick")
        #expect(controller.validateMenuItem(undo))
        #expect(undo.title == "Undo Tick")
        manager.removeAllActions()
    }

    @Test func zoomAppliesToTheWindowsPage() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let delegate = AppDelegate(services: fixture.services, acknowledgementsURL: nil)
        delegate.zoomIn(nil)
        delegate.zoomIn(nil)
        #expect(controller.page.webView.pageZoom == 1.2)
        let actual = NSMenuItem(title: "Actual Size", action: #selector(AppDelegate.actualSize(_:)), keyEquivalent: "0")
        #expect(delegate.validateMenuItem(actual))
        delegate.actualSize(nil)
        #expect(controller.page.webView.pageZoom == 1)
        #expect(!delegate.validateMenuItem(actual))
    }

    /// Pinch and smart zoom magnify the page (`WKWebView.allowsMagnification`, off by default). A new
    /// window, a restored one included, starts at normal size: magnification is not saved.
    @Test func pagesAllowMagnification() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        #expect(controller.page.webView.allowsMagnification)
        #expect(controller.page.webView.magnification == 1)
    }

    /// Actual Size undoes both zooms for the window it is chosen in: its own magnification and the
    /// app-wide page zoom. Another window's magnification is its own and stays.
    @Test func actualSizeResetsMagnificationAndZoom() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let other = try fixture.makeController()
        defer { other.stop() }
        fixture.services.settings.zoom = 1.5
        controller.page.webView.magnification = 2
        other.page.webView.magnification = 1.5
        #expect(controller.page.webView.pageZoom == 1.5)

        controller.actualSize(nil)
        #expect(controller.page.webView.magnification == 1)
        #expect(controller.page.webView.pageZoom == 1)
        #expect(fixture.services.settings.zoom == 1)
        #expect(other.page.webView.magnification == 1.5)
        #expect(other.page.webView.pageZoom == 1)
    }

    /// Actual Size is enabled while either zoom is off normal size, a magnified page alone included,
    /// and Command-0 reaches the window controller (not the app delegate) from the focused page.
    @Test func actualSizeIsEnabledWhenOnlyMagnified() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let actual = NSMenuItem(title: "Actual Size", action: #selector(AppDelegate.actualSize(_:)), keyEquivalent: "0")
        // The chain AppKit follows from the focused page (`NSApp.target(forAction:to:from:)` starts
        // from the key window's first responder, and no test window is ever key).
        let answering = sequence(first: controller.page.webView as NSResponder, next: \.nextResponder)
            .first { $0.responds(to: #selector(AppDelegate.actualSize(_:))) }
        #expect(answering === controller)
        #expect(!controller.validateMenuItem(actual))

        controller.page.webView.magnification = 2
        #expect(controller.validateMenuItem(actual))
        controller.page.webView.magnification = 1
        #expect(!controller.validateMenuItem(actual))

        fixture.services.settings.zoom = 1.2
        #expect(controller.validateMenuItem(actual))
    }

    @Test func acknowledgementsAreDisabledWhenTheNoticesAreNotBundled() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let item = NSMenuItem(title: "Acknowledgements", action: #selector(AppDelegate.showAcknowledgements(_:)),
                              keyEquivalent: "")
        #expect(!AppDelegate(services: fixture.services, acknowledgementsURL: nil).validateMenuItem(item))
        let missing = fixture.folder.appending(path: "THIRD-PARTY-NOTICES.md")
        #expect(!AppDelegate(services: fixture.services, acknowledgementsURL: missing).validateMenuItem(item))
        #expect(AppDelegate(services: fixture.services, acknowledgementsURL: fixture.file).validateMenuItem(item))
    }

    /// AppKit does not close clean documents when the app quits, so the delegate saves every open
    /// window's position as it terminates.
    @Test func quittingSavesEveryOpenWindowsPosition() throws {
        let fixture = try WindowFixture("# One\n\nText.\n\n# Two\n\nMore text.\n")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let session = controller.session
        session.handle(.ready)
        session.handle(.scroll(position: SavedPosition(line: 1, offset: 0), heading: 0))
        let last = SavedPosition(line: 5, offset: 7)
        // Within the save interval: held back until later.
        session.handle(.scroll(position: last, heading: 1))
        #expect(fixture.services.positions.position(for: fixture.file) != last)

        let delegate = AppDelegate(services: fixture.services, acknowledgementsURL: nil,
                                   documentWindows: { [controller] })
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        #expect(fixture.services.positions.position(for: fixture.file) == last)
    }

    /// Under the smoke test the app restores no windows of its own accord: the document controller,
    /// the restoration class AppKit asks for each document window, answers with no window.
    @Test func aSmokeRunRestoresNoWindows() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        defer { DocumentController.restoresWindows = true }
        _ = AppDelegate(services: fixture.services, acknowledgementsURL: nil,
                        environment: [SmokeReport.variable: "1"])
        #expect(!DocumentController.restoresWindows)

        let state = try NSKeyedUnarchiver(forReadingFrom: try NSKeyedArchiver.archivedData(
            withRootObject: NSDictionary(), requiringSecureCoding: true))
        var answers: [(window: NSWindow?, error: (any Error)?)] = []
        DocumentController.restoreWindow(withIdentifier: NSUserInterfaceItemIdentifier("document"), state: state) {
            answers.append(($0, $1))
        }
        #expect(answers.count == 1)
        #expect(answers.first?.window == nil)
        #expect((answers.first?.error as? CocoaError)?.code == .userCancelled)

        // An ordinary run restores them.
        _ = AppDelegate(services: fixture.services, acknowledgementsURL: nil, environment: [:])
        #expect(DocumentController.restoresWindows)
    }

    @Test func choosingAThemeSetsTheSetting() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let delegate = AppDelegate(services: fixture.services, acknowledgementsURL: nil)
        let item = NSMenuItem(title: "GitHub", action: #selector(AppDelegate.chooseTheme(_:)), keyEquivalent: "")
        item.representedObject = "builtin:github"
        delegate.chooseTheme(item)
        #expect(fixture.services.settings.themeID == "builtin:github")
        #expect(delegate.validateMenuItem(item))
        #expect(item.state == .on)
    }

    @Test func aThemeThatCannotLoadIsReportedOnceEachTime() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let themes = fixture.services.themesFolder
        try FileManager.default.createDirectory(at: themes, withIntermediateDirectories: true)
        let night = themes.appending(path: "night.css")
        try Data(":root { --mdp-color-background: #000; }\n".utf8).write(to: night)
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let settings = fixture.services.settings
        // The page has drawn, so it has a theme to change.
        controller.session.handle(.ready)

        settings.themeID = "user:night.css"
        #expect(controller.themeFallbackNotices == 0)
        #expect(controller.session.shownThemeID == "user:night.css")

        try FileManager.default.removeItem(at: night)
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        #expect(controller.themeFallbackNotices == 1)
        #expect(controller.session.shownThemeID == AppSettings.defaultThemeID, "the page is given the default")
        #expect(settings.themeID == "user:night.css", "the reader's choice is kept")
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        settings.alwaysLoadRemoteImages = true
        #expect(controller.themeFallbackNotices == 1, "once per occurrence")

        // The file comes back, then goes again: a new occurrence.
        try Data(":root { --mdp-color-background: #000; }\n".utf8).write(to: night)
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        #expect(controller.session.shownThemeID == "user:night.css", "and the theme again when it returns")
        try FileManager.default.removeItem(at: night)
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        #expect(controller.themeFallbackNotices == 2)
    }

    @Test func loadRemoteImagesIsEnabledOnlyWhileSomeAreBlocked() async throws {
        let fixture = try WindowFixture("# Pictures\n\n![a](https://example.com/a.png)\n")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        let item = NSMenuItem(title: "Load Remote Images",
                              action: #selector(DocumentWindowController.loadRemoteImages(_:)), keyEquivalent: "")
        #expect(controller.validateMenuItem(item))
        controller.loadRemoteImages(nil)
        #expect(controller.session.allowsRemoteImages)
        #expect(controller.inputs.allowsRemoteImages.withLock { $0 })
        #expect(!controller.validateMenuItem(item))
    }

    @Test func useSelectionForFindCopiesThePageSelectionIntoTheSearchField() async throws {
        let fixture = try WindowFixture("# Title\n\nSome selectable words here.\n")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        _ = try await controller.page.evaluateForTesting("""
            const p = document.querySelector('#doc p');
            const range = document.createRange();
            range.setStart(p.firstChild, 5);
            range.setEnd(p.firstChild, 15);
            getSelection().removeAllRanges();
            getSelection().addRange(range);
            """)
        #expect(await controller.page.selectedText() == "selectable")
        let findNext = NSMenuItem(title: "Find Next", action: #selector(DocumentWindowController.findNextMatch(_:)),
                                  keyEquivalent: "g")
        #expect(!controller.validateMenuItem(findNext))
        controller.useSelectionForFind(nil)
        #expect(await eventually { controller.searchText == "selectable" })
        #expect(controller.validateMenuItem(findNext))
    }

    @Test func nextAndPreviousHeadingFollowTheScroll() async throws {
        let fixture = try WindowFixture("# A\n\none\n\n# B\n\ntwo\n\n# C\n\nthree\n")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let next = NSMenuItem(title: "Next Heading", action: #selector(DocumentWindowController.nextHeading(_:)),
                              keyEquivalent: "")
        let previous = NSMenuItem(title: "Previous Heading",
                                  action: #selector(DocumentWindowController.previousHeading(_:)), keyEquivalent: "")
        controller.page.onMessage?(.scroll(position: SavedPosition(line: 5, offset: 0), heading: 1))
        #expect(controller.validateMenuItem(next))
        #expect(controller.validateMenuItem(previous))
        controller.page.onMessage?(.scroll(position: SavedPosition(line: 9, offset: 0), heading: 2))
        #expect(!controller.validateMenuItem(next))
    }

    @Test func exportWritesAPDFOfThePage() async throws {
        let fixture = try WindowFixture("# Exported\n\nA paragraph to print.\n")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        let pdf = fixture.folder.appending(path: "out.pdf")
        var result: Bool?
        controller.exportPDF(to: pdf) { result = $0 }
        #expect(await eventually { result != nil })
        #expect(result == true)
        let data = try Data(contentsOf: pdf)
        #expect(data.starts(with: Data("%PDF".utf8)))
        let text = PDFDocument(data: data)?.string ?? ""
        #expect(text.contains("Exported") && text.contains("A paragraph to print."), "\(text)")
    }

    /// WebKit draws a magnified page magnified when it prints, which leaves the printed page blank
    /// (seen: only the header and footer came out). The page is printed at normal size, and the
    /// window's magnification is given back afterwards.
    @Test func exportWhileMagnifiedPrintsAtNormalSize() async throws {
        let fixture = try WindowFixture("# Exported\n\nA paragraph to print.\n")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        controller.page.webView.magnification = 2.5
        let pdf = fixture.folder.appending(path: "out.pdf")
        var result: Bool?
        controller.exportPDF(to: pdf) { result = $0 }
        #expect(await eventually { result != nil })
        #expect(result == true)
        let text = PDFDocument(url: pdf)?.string ?? ""
        #expect(text.contains("Exported") && text.contains("A paragraph to print."), "\(text)")
        #expect(controller.page.webView.magnification == 2.5)
    }

    @Test func settingsWindowIsOneFixedSizeForm() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = SettingsWindowController(
            settings: fixture.services.settings, catalog: fixture.services.themes, openThemesFolder: {})
        let window = try #require(controller.window)
        #expect(window.title == "mdPreview Settings")
        #expect(!window.isRestorable)
        #expect(!window.styleMask.contains(.resizable))
        let size = window.contentLayoutRect.size
        #expect(size.width == 460)
        #expect(size.height > 150 && size.height < 700, "\(size)")

        controller.model.selectTheme("builtin:reading")
        #expect(fixture.services.settings.themeID == "builtin:reading")
        #expect(controller.model.shownThemeID == "builtin:reading")
        fixture.services.settings.alwaysLoadRemoteImages = true
        #expect(controller.model.alwaysLoadRemoteImages)
        fixture.services.settings.themeID = "user:gone.css"
        #expect(controller.model.shownThemeID == ThemeCatalog.defaultID)
        controller.close()
    }
}

extension MenuCommandTests {
    /// Page Setup is the document's own command, reached through its window controller.
    @Test func pageSetupReachesTheDocument() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let document = MarkdownDocument()
        try document.read(from: fixture.file, ofType: WindowFixture.markdownType)
        let controller = try fixture.makeController()
        document.addWindowController(controller)
        defer { document.close() }
        let action = #selector(NSDocument.runPageLayout(_:))
        #expect(controller.supplementalTarget(forAction: action, sender: nil) as? MarkdownDocument === document)
        let item = NSMenuItem(title: "Page Setup…", action: action, keyEquivalent: "p")
        #expect(document.validateUserInterfaceItem(item))
    }
}

/// Application bundles made in a temporary folder: just enough Info.plist for `Bundle` to read.
private final class FakeApps {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appending(path: "mdpreview-apps-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func app(_ name: String, id: String) throws -> URL {
        let app = folder.appending(path: "\(name).app", directoryHint: .isDirectory)
        let contents = app.appending(path: "Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": id, "CFBundlePackageType": "APPL", "CFBundleName": name]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appending(path: "Info.plist"))
        return app
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: folder)
    }
}

extension MenuCommandTests {
    @Test func loadRemoteImagesIsDisabledWithoutRemoteImages() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        let item = NSMenuItem(title: "Load Remote Images",
                              action: #selector(DocumentWindowController.loadRemoteImages(_:)), keyEquivalent: "")
        #expect(!controller.validateMenuItem(item))
    }

    @Test func revealAndEditorAreDisabledWhenTheFileIsMissing() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        let reveal = NSMenuItem(title: "Reveal in Finder",
                                action: #selector(DocumentWindowController.revealInFinder(_:)), keyEquivalent: "")
        let editor = NSMenuItem(title: "Open in Editor",
                                action: #selector(DocumentWindowController.openInEditor(_:)), keyEquivalent: "")
        #expect(controller.validateMenuItem(reveal))
        try FileManager.default.removeItem(at: fixture.file)
        #expect(await eventually { controller.session.isFileMissing })
        #expect(!controller.validateMenuItem(reveal))
        #expect(!controller.validateMenuItem(editor))
    }

    /// The notices inside the app bundle never join Open Recent; every other file does.
    @Test func filesInsideTheAppBundleAreNotRecent() {
        let bundle = URL(fileURLWithPath: "/Applications/mdPreview.app", isDirectory: true)
        let notices = bundle.appending(path: "Contents/Resources/THIRD-PARTY-NOTICES.md")
        #expect(!DocumentController.isRecent(notices, appBundle: bundle))
        #expect(DocumentController.isRecent(URL(fileURLWithPath: "/Users/u/plan.md"), appBundle: bundle))
        #expect(DocumentController.isRecent(URL(fileURLWithPath: "/Applications/mdPreview.app.md"), appBundle: bundle))
    }

    /// Open Recent and ticking ask the same question the same way: symbolic links resolved, a file
    /// reached through a link into the bundle is inside it, and a link to the bundle is the bundle.
    @Test func openRecentAndTickingAgreeOnWhatIsInsideTheBundle() throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "mdpreview-bundle-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bundle = folder.appending(path: "mdPreview.app", directoryHint: .isDirectory)
        let resources = bundle.appending(path: "Contents/Resources", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try Data("# Notices\n".utf8).write(to: resources.appending(path: "NOTICES.md"))
        // A link beside the bundle into its resources, and a link standing for the bundle itself.
        let link = folder.appending(path: "notices-link.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: resources.appending(path: "NOTICES.md"))
        let bundleLink = folder.appending(path: "Linked.app", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: bundleLink, withDestinationURL: bundle)

        for (url, bundleURL, inside) in [
            (resources.appending(path: "NOTICES.md"), bundle, true),
            (link, bundle, true),
            (resources.appending(path: "NOTICES.md"), bundleLink, true),
            (folder.appending(path: "other.md"), bundle, false),
        ] {
            #expect(BundlePath.isInside(url, bundle: bundleURL) == inside, "\(url.path) in \(bundleURL.path)")
            #expect(DocumentController.isRecent(url, appBundle: bundleURL) == !inside, "\(url.path) in \(bundleURL.path)")
        }
    }
}

// MARK: - Printing a magnified page

/// Printing puts a magnified page at normal size and back. These check that the round trip leaves
/// the reader where they were: the same visible origin (not one WebKit clamped on the way, as it
/// does near the top of a document or after magnifying off centre), the same saved place, and no
/// scroll report from the round trip reaching the session.
@MainActor @Suite struct MagnifiedPrintingTests {
    static let document = (0..<6).map { section in
        "# Section \(section)\n\n" + (0..<40).map { "Paragraph \(section).\($0) with enough words to fill a line or so." }
            .joined(separator: "\n\n")
    }.joined(separator: "\n\n") + "\n"

    /// The top-left of what is shown, in page coordinates.
    static func origin(_ controller: DocumentWindowController) async throws -> CGPoint {
        let values = try await controller.page.evaluateForTesting(
            "return [visualViewport.pageLeft, visualViewport.pageTop]") as? [Double]
        return CGPoint(x: values?.first ?? .nan, y: values?.last ?? .nan)
    }

    /// One device pixel in page coordinates: scroll positions are kept in whole device pixels.
    static func devicePixel(_ controller: DocumentWindowController) -> CGFloat {
        1 / (controller.page.webView.magnification * (controller.window?.backingScaleFactor ?? 2))
    }

    /// A window magnified to 2 near the top-left of a long document (as after smart zoom on a
    /// left-hand paragraph near the top): a magnification about the centre and back would be clamped.
    /// Returns the scroll reports that reach the session from then on.
    static func magnifiedNearTheTopLeft(_ controller: DocumentWindowController, fixture: WindowFixture)
        async throws -> ScrollLog
    {
        #expect(await showOffScreen(controller))
        controller.page.webView.setMagnification(2, centeredAt: .zero)
        _ = try await controller.page.evaluateForTesting("scrollTo(40, 60); return scrollY")
        let file = fixture.file
        #expect(await eventually { fixture.services.positions.position(for: file) != nil })
        // Let the reports from setting up settle and be saved.
        try await Task.sleep(for: .milliseconds(1_200))
        controller.savePositionNow()
        let log = ScrollLog()
        let forward = controller.page.onMessage
        controller.page.onMessage = { message in
            if case .scroll(let position, _) = message { log.positions.append(position) }
            forward?(message)
        }
        return log
    }

    /// Runs the main run loop briefly (synchronously: `RunLoop.run` is not for async code).
    static func runMainRunLoop(for seconds: TimeInterval) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }

    @MainActor final class ScrollLog {
        var positions: [SavedPosition] = []
    }

    /// Checks the window is back where it was: magnification, origin, saved place and heading, and
    /// that any scroll report since names that same place.
    static func expectUnmoved(_ controller: DocumentWindowController, fixture: WindowFixture, log: ScrollLog,
                              origin before: CGPoint, saved: SavedPosition?, heading: Int?) async throws
    {
        // WebKit ends printing from a timer on the main run loop, which the test runner does not run
        // (the app does); run it here, as the app would. Reports from the round trip, if any were
        // sent, have arrived by the end.
        for _ in 0..<8 {
            runMainRunLoop(for: 0.05)
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(controller.page.webView.magnification == 2)
        let after = try await origin(controller)
        let pixel = devicePixel(controller)
        #expect(abs(after.x - before.x) <= pixel && abs(after.y - before.y) <= pixel,
                "origin was \(before), now \(after)")
        controller.savePositionNow()
        #expect(fixture.services.positions.position(for: fixture.file) == saved)
        #expect(controller.session.currentHeading == heading)
        #expect(log.positions.allSatisfy { $0 == saved }, "reports \(log.positions), saved \(String(describing: saved))")
        #expect(controller.page.webView.allowsMagnification)
    }

    @Test func exportKeepsTheReadersPlace() async throws {
        let fixture = try WindowFixture(Self.document)
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        let log = try await Self.magnifiedNearTheTopLeft(controller, fixture: fixture)
        let before = try await Self.origin(controller)
        let saved = fixture.services.positions.position(for: fixture.file)
        let heading = controller.session.currentHeading

        var result: Bool?
        controller.exportPDF(to: fixture.folder.appending(path: "out.pdf")) { result = $0 }
        // No pinch can change the page while it prints, nor Actual Size.
        #expect(!controller.page.webView.allowsMagnification)
        let actual = NSMenuItem(title: "Actual Size", action: #selector(AppDelegate.actualSize(_:)), keyEquivalent: "0")
        #expect(!controller.validateMenuItem(actual))
        #expect(await eventually { result != nil })
        #expect(result == true)
        try await Self.expectUnmoved(controller, fixture: fixture, log: log, origin: before, saved: saved,
                                     heading: heading)
    }

    /// A print cancelled in its panel, or one that fails, ends as any print does: AppKit calls
    /// `printOperationDidRun` (with `success` false) and the round trip is finished there. No test
    /// may show the print panel, nor make a print fail: AppKit then shows an app-modal alert, which
    /// would appear on screen and block other tests' menu actions. So the round trip is run directly.
    @Test func aCancelledOrFailedPrintKeepsTheReadersPlace() async throws {
        let fixture = try WindowFixture(Self.document)
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        let log = try await Self.magnifiedNearTheTopLeft(controller, fixture: fixture)
        let before = try await Self.origin(controller)
        let saved = fixture.services.positions.position(for: fixture.file)
        let heading = controller.session.currentHeading

        controller.prepareForPrinting()
        #expect(controller.page.webView.magnification == 1)
        #expect(!controller.page.webView.allowsMagnification)
        try await Task.sleep(for: .milliseconds(500))
        controller.finishPrinting()
        try await Self.expectUnmoved(controller, fixture: fixture, log: log, origin: before, saved: saved,
                                     heading: heading)
    }

    /// WebKit leaves its print layout (the paper's width, where the reader's place may not exist)
    /// from a timer on the run loop, which can fire after printing is reported done. Until the page
    /// has left it (`afterprint`), the place is not scrolled back to and nothing is reported. The
    /// page's own print events stand in for WebKit's here (DOM events only; nothing is printed).
    @Test func thePlaceReturnsOnlyOncePrintingHasEnded() async throws {
        let fixture = try WindowFixture(Self.document)
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        let log = try await Self.magnifiedNearTheTopLeft(controller, fixture: fixture)
        let before = try await Self.origin(controller)
        let saved = fixture.services.positions.position(for: fixture.file)
        let heading = controller.session.currentHeading

        controller.prepareForPrinting()
        _ = try await controller.page.evaluateForTesting("dispatchEvent(new Event('beforeprint'))")
        controller.finishPrinting()
        try await Task.sleep(for: .milliseconds(400))
        let waiting = try await Self.origin(controller)
        #expect(waiting != before, "scrolled back before printing ended: \(waiting)")
        #expect(log.positions.isEmpty, "reported \(log.positions)")

        _ = try await controller.page.evaluateForTesting("dispatchEvent(new Event('afterprint'))")
        try await Self.expectUnmoved(controller, fixture: fixture, log: log, origin: before, saved: saved,
                                     heading: heading)
    }
}
