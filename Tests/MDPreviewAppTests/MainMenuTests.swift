import AppKit
import Foundation
import PDFKit
import Testing
import WebKit

@testable import MDPreviewApp

@MainActor @Suite(.webPages) struct MainMenuTests {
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
        #expect(titles(2) == ["Undo Tick", "Redo Tick", "Cut", "Copy", "Paste", "Select All", "Find", "Speech"])
        #expect(titles(3) == ["Show Toolbar", "Customise Toolbar…", "Show Sidebar", "Theme", "Actual Size", "Zoom In", "Zoom Out", "Load Remote Images",
                              "Enter Full Screen"])
        #expect(titles(4) == ["Back", "Forward", "Next Heading", "Previous Heading", "Top", "Bottom"])
        #expect(titles(5) == ["Minimise", "Zoom", "Bring All to Front"])
        #expect(titles(6) == ["mdPreview Help"])
        let find = menu.items[2].submenu?.items.first { $0.title == "Find" }?.submenu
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
        #expect(shortcut(#selector(NSWindow.toggleToolbarShown(_:))) == "⌥⌘t")
        #expect(shortcut(#selector(AppDelegate.actualSize(_:))) == "⌘0")
        #expect(shortcut(#selector(AppDelegate.zoomIn(_:))) == "⌘+")
        #expect(shortcut(#selector(AppDelegate.zoomOut(_:))) == "⌘-")
        #expect(shortcut(#selector(NSWindow.toggleFullScreen(_:))) == "⌃⌘f")
        #expect(shortcut(#selector(DocumentWindowController.nextHeading(_:))) == "⌥⌘" + down)
        #expect(shortcut(#selector(DocumentWindowController.previousHeading(_:))) == "⌥⌘" + up)
        #expect(shortcut(#selector(DocumentWindowController.scrollToTop(_:))) == "⌘" + up)
        #expect(shortcut(#selector(DocumentWindowController.scrollToBottom(_:))) == "⌘" + down)
        #expect(shortcut(#selector(NSWindow.performMiniaturize(_:))) == "⌘m")
        #expect(shortcut(#selector(DocumentWindowController.goBackInDocument(_:))) == "⌘[")
        #expect(shortcut(#selector(DocumentWindowController.goForwardInDocument(_:))) == "⌘]")
    }

    /// Back and Forward are Go's first items, titled and keyed as in Safari and Finder (Command-[ and
    /// Command-]), and send the window controller's own actions: `WKWebView` answers `goBack:` and
    /// `goForward:` itself (`WKWebView.h`), and would grey them out for want of a web history.
    @Test func backAndForwardAreCommandBrackets() throws {
        let menu = build()
        let go = try #require(menu.items[4].submenu)
        let back = try #require(item(menu, action: #selector(DocumentWindowController.goBackInDocument(_:))))
        let forward = try #require(item(menu, action: #selector(DocumentWindowController.goForwardInDocument(_:))))
        #expect(go.items.first === back)
        #expect(go.items.dropFirst().first === forward)
        #expect(go.items.dropFirst(2).first?.isSeparatorItem == true)
        #expect((back.title, back.keyEquivalent, back.keyEquivalentModifierMask) == ("Back", "[", .command))
        #expect((forward.title, forward.keyEquivalent, forward.keyEquivalentModifierMask) == ("Forward", "]", .command))
        #expect(item(menu, action: #selector(WKWebView.goBack(_:))) == nil)
        #expect(item(menu, action: #selector(WKWebView.goForward(_:))) == nil)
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

    /// View ▸ Show Toolbar and Customise Toolbar… are the window's own actions (`NSWindow.h`). AppKit
    /// titles Show Toolbar itself, Show or Hide in the system's words, once the item carries one of
    /// its own titles; it leaves Customise Toolbar… as the app titles it.
    @Test func viewMenuHasShowToolbarAndCustomise() throws {
        let menu = build()
        let view = try #require(menu.items[3].submenu)
        let show = try #require(item(menu, action: #selector(NSWindow.toggleToolbarShown(_:))))
        let customise = try #require(item(menu, action: #selector(NSWindow.runToolbarCustomizationPalette(_:))))
        #expect(show.menu === view)
        #expect(customise.menu === view)
        #expect(show.title == "Show Toolbar")
        #expect(show.keyEquivalent == "t")
        #expect(show.keyEquivalentModifierMask == [.command, .option])
        #expect(customise.title == "Customise Toolbar…")
        #expect(customise.keyEquivalent.isEmpty)

        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let window = try #require(controller.window)
        #expect(window.validateMenuItem(show))
        #expect(show.title == "Hide Toolbar", "AppKit's own title while the toolbar shows")
        #expect(window.validateMenuItem(customise))
        #expect(customise.title == "Customise Toolbar…")
    }

    /// Edit ▸ Speech has the standard Start Speaking and Stop Speaking (`NSTextView.h`), last.
    @Test func editMenuHasSpeech() throws {
        let edit = try #require(build().items[2].submenu)
        let speech = try #require(edit.items.last?.submenu)
        #expect(edit.items.last?.title == "Speech")
        #expect(speech.items.map(\.title) == ["Start Speaking", "Stop Speaking"])
        #expect(speech.items.map(\.action) == [#selector(NSTextView.startSpeaking(_:)),
                                                #selector(NSTextView.stopSpeaking(_:))])
        #expect(speech.items.allSatisfy { $0.keyEquivalent.isEmpty })
    }

    /// The system adds Start Dictation and Emoji & Symbols to Edit as launching finishes; Start
    /// Dictation is taken out again by its action (`startDictation:`, which no header declares), with
    /// any separator left dangling. Every other item stays, Emoji & Symbols included, in submenus too.
    @Test func textInputItemsAreRemoved() throws {
        let edit = try #require(build().items[2].submenu)
        let before = edit.items.map(\.title)
        edit.addItem(.separator())
        edit.addItem(NSMenuItem(title: "AutoFill", action: nil, keyEquivalent: ""))
        edit.addItem(NSMenuItem(title: "Start Dictation…", action: Selector(("startDictation:")), keyEquivalent: ""))
        edit.addItem(NSMenuItem(title: "Emoji & Symbols",
                                action: #selector(NSApplication.orderFrontCharacterPalette(_:)), keyEquivalent: " "))
        let find = try #require(edit.items.first { $0.title == "Find" }?.submenu)
        find.addItem(NSMenuItem(title: "Start Dictation…", action: Selector(("startDictation:")), keyEquivalent: ""))
        MainMenu.removeTextInputItems(from: edit)
        // Emoji & Symbols stays: the Find field takes typing, emoji and accented letters included.
        #expect(edit.items.map(\.title) == before + ["", "AutoFill", "Emoji & Symbols"])
        #expect(!find.items.contains { $0.title == "Start Dictation…" })

        let only = NSMenu(title: "Edit")
        only.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        only.addItem(.separator())
        only.addItem(NSMenuItem(title: "Start Dictation…", action: Selector(("startDictation:")), keyEquivalent: ""))
        MainMenu.removeTextInputItems(from: only)
        #expect(only.items.map(\.title) == ["Copy"], "no separator is left at the end")
    }

    /// The app finds its Edit menu by identifier once launching has finished.
    @Test func theEditMenuIsMarked() {
        #expect(build().items[2].submenu?.identifier == MainMenu.editMenu)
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

@MainActor @Suite(.webPages) struct MenuCommandTests {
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
        #selector(DocumentWindowController.goBackInDocument(_:)),
        #selector(DocumentWindowController.goForwardInDocument(_:)),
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

    /// Start Speaking and Stop Speaking reach something that answers them from the page: the web view
    /// itself (WebKit's `WKWebView` speaks the selection, or the whole page without one, through
    /// `NSApplication`'s speech; `WebViewImpl::startSpeaking`), and from the Find field's editor too.
    @Test func pagesAnswerSpeech() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        for action in [#selector(NSTextView.startSpeaking(_:)), #selector(NSTextView.stopSpeaking(_:))] {
            for start in [controller.page.webView as NSResponder, NSTextView()] {
                var responder: NSResponder? = start
                while let current = responder, !current.responds(to: action) { responder = current.nextResponder }
                #expect(responder != nil, "nothing answers \(action) from \(type(of: start))")
            }
        }
    }

    /// Speech works whichever view has the keyboard: from the sidebar (whose chain never reaches the
    /// page) Start and Stop Speaking reach the window controller, which hands them to the page's web
    /// view and validates them as the web view does (Stop only while speaking).
    @Test func speechReachesThePageFromTheSidebar() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let table = try #require((controller.sidebar.view as? NSScrollView)?.documentView)
        for action in [#selector(NSTextView.startSpeaking(_:)), #selector(NSTextView.stopSpeaking(_:))] {
            var responder: NSResponder? = table
            while let current = responder, !current.responds(to: action) { responder = current.nextResponder }
            #expect(responder === controller, "\(action)")
        }
        let start = NSMenuItem(title: "Start Speaking", action: #selector(NSTextView.startSpeaking(_:)), keyEquivalent: "")
        let stop = NSMenuItem(title: "Stop Speaking", action: #selector(NSTextView.stopSpeaking(_:)), keyEquivalent: "")
        #expect(controller.validateMenuItem(start) == controller.page.webView.validateUserInterfaceItem(start))
        #expect(controller.validateMenuItem(start))
        #expect(!controller.validateMenuItem(stop), "nothing is being spoken")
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

    /// Use Selection for Find with the Find field removed from the toolbar puts it back, holding the
    /// selection.
    @Test func useSelectionForFindPutsBackARemovedFindField() async throws {
        let fixture = try WindowFixture("# Title\n\nSome selectable words here.\n")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        let toolbar = try #require(controller.window?.toolbar)
        toolbar.removeItem(at: try #require(toolbar.items.firstIndex { $0.itemIdentifier == DocumentWindowController.searchItem }))
        _ = try await controller.page.evaluateForTesting("""
            const p = document.querySelector('#doc p');
            const range = document.createRange();
            range.setStart(p.firstChild, 5);
            range.setEnd(p.firstChild, 15);
            getSelection().removeAllRanges();
            getSelection().addRange(range);
            """)
        controller.useSelectionForFind(nil)
        #expect(await eventually { controller.searchText == "selectable" })
        #expect(toolbar.items.contains { $0.itemIdentifier == DocumentWindowController.searchItem })
        let shown = toolbar.items.first { $0.itemIdentifier == DocumentWindowController.searchItem } as? NSSearchToolbarItem
        #expect(shown?.searchField.stringValue == "selectable")
    }

    @Test func nextAndPreviousHeadingFollowTheScroll() async throws {
        let fixture = try WindowFixture("# A\n\none\n\n# B\n\ntwo\n\n# C\n\nthree\n")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        // Both are off until the page has rendered (`pageCommandsAreEnabledOnlyWithALivePage`).
        #expect(await eventually { controller.session.hasRendered })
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

    /// Paragraphs enough to scroll, under several headings.
    private static let sections = (0..<6).map { section in
        "# Section \(section)\n\n" + (0..<40).map { "Paragraph \(section).\($0) with enough words to fill a line or so." }
            .joined(separator: "\n\n")
    }.joined(separator: "\n\n") + "\n"

    private static let backItem = NSMenuItem(
        title: "Back", action: #selector(DocumentWindowController.goBackInDocument(_:)), keyEquivalent: "[")
    private static let forwardItem = NSMenuItem(
        title: "Forward", action: #selector(DocumentWindowController.goForwardInDocument(_:)), keyEquivalent: "]")

    /// Command-[ and Command-] reach the window controller from the focused page (whose web view
    /// answers WebKit's `goBack:` and `goForward:`, not these) and from the sidebar.
    ///
    /// The chain is walked here as AppKit walks it for a menu item with no target: from the key
    /// window's first responder along `nextResponder`, taking the first responder that responds to the
    /// action or offers a `supplementalTarget(forAction:sender:)` (`NSResponder.h`).
    /// `NSApp.target(forAction:to:from:)` (pre-flight ruling 2) cannot be used for it in a test: with
    /// a nil target it starts from the key window, and no test window is ever key; with the web view
    /// as the target it returns the web view itself without searching (seen when this test was first
    /// written that way).
    @Test func backAndForwardReachTheWindowControllerFromThePageAndTheSidebar() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let table = try #require((controller.sidebar.view as? NSScrollView)?.documentView)
        func answering(_ action: Selector, from start: NSResponder) -> AnyObject? {
            for responder in sequence(first: start, next: \.nextResponder) {
                if responder.responds(to: action) { return responder }
                if let supplemental = responder.supplementalTarget(forAction: action, sender: nil) {
                    return supplemental as AnyObject
                }
            }
            return nil
        }
        for action in [#selector(DocumentWindowController.goBackInDocument(_:)),
                       #selector(DocumentWindowController.goForwardInDocument(_:))]
        {
            for start in [controller.page.webView as NSResponder, table] {
                #expect(answering(action, from: start) === controller, "\(action) from \(type(of: start))")
            }
        }
        // WebKit's own actions stop at the web view, which is why the menu does not use them.
        #expect(answering(#selector(WKWebView.goBack(_:)), from: controller.page.webView) === controller.page.webView)
    }

    /// Picking a heading in the sidebar, then Back, puts the real page back where it was; Forward
    /// returns to the heading. The items are enabled only when there is somewhere to go.
    @Test func backAndForwardMoveThePageThroughTheHistory() async throws {
        let fixture = try WindowFixture(Self.sections)
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        #expect(await eventually { controller.session.currentHeading == 0 })
        #expect(!controller.validateMenuItem(Self.backItem))
        #expect(!controller.validateMenuItem(Self.forwardItem))

        controller.headingPicked(4, byClick: false)
        #expect(await eventually { controller.session.currentHeading == 4 })
        let atHeading = try await controller.page.evaluateForTesting("return scrollY") as? Double ?? 0
        #expect(atHeading > 1000)
        #expect(controller.validateMenuItem(Self.backItem))
        #expect(!controller.validateMenuItem(Self.forwardItem))

        controller.goBackInDocument(nil)
        #expect(await eventually { controller.session.currentHeading == 0 })
        let back = try await controller.page.evaluateForTesting("return scrollY") as? Double ?? -1
        #expect(abs(back) < 2, "back at \(back)")
        #expect(!controller.validateMenuItem(Self.backItem))
        #expect(controller.validateMenuItem(Self.forwardItem))

        controller.goForwardInDocument(nil)
        #expect(await eventually { controller.session.currentHeading == 4 })
        let forward = try await controller.page.evaluateForTesting("return scrollY") as? Double ?? 0
        #expect(abs(forward - atHeading) < 2, "forward at \(forward), heading at \(atHeading)")
        #expect(controller.validateMenuItem(Self.backItem))
        #expect(!controller.validateMenuItem(Self.forwardItem))
    }

    /// Go ▸ Top and Bottom are jumps too.
    @Test func topAndBottomCanBeGoneBackOver() async throws {
        let fixture = try WindowFixture(Self.sections)
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        #expect(await eventually { controller.session.currentHeading == 0 })
        controller.scrollToBottom(nil)
        #expect(await eventually { controller.session.currentHeading == 5 })
        #expect(controller.validateMenuItem(Self.backItem))
        controller.goBackInDocument(nil)
        #expect(await eventually { controller.session.currentHeading == 0 })
    }

    /// Next Heading pressed five times, or the sidebar's selection moved by five rows with the
    /// keyboard, then Back: the real page returns to where it was before the first step, at once.
    @Test func aRunOfStepsGoesBackInOneStepOnTheRealPage() async throws {
        let fixture = try WindowFixture(Self.sections)
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        #expect(await eventually { controller.session.currentHeading == 0 })
        for heading in 1...5 {
            controller.nextHeading(nil)
            #expect(await eventually { controller.session.currentHeading == heading })
        }
        controller.goBackInDocument(nil)
        #expect(await eventually { controller.session.currentHeading == 0 })
        #expect(!controller.validateMenuItem(Self.backItem))

        for heading in 1...5 {
            controller.headingPicked(heading, byClick: false)
            #expect(await eventually { controller.session.currentHeading == heading })
        }
        controller.goBackInDocument(nil)
        #expect(await eventually { controller.session.currentHeading == 0 })
        #expect(!controller.validateMenuItem(Self.backItem))
    }

    /// Top at the top of the real page moves nothing, so there is nothing to go back to.
    @Test func topAtTheTopLeavesNoEntryOnTheRealPage() async throws {
        let fixture = try WindowFixture(Self.sections)
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        #expect(await eventually { controller.session.currentHeading == 0 })
        var pageReports = 0
        let forward = controller.page.onMessage
        controller.page.onMessage = { message in
            forward?(message)
            if case .scroll(_, _, true) = message { pageReports += 1 }
        }
        controller.scrollToTop(nil)
        #expect(await eventually { pageReports >= 1 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(!controller.validateMenuItem(Self.backItem))
    }

    /// Click Section 2 in the sidebar, then Next Heading and Previous Heading, each landing: Back is
    /// enabled because it goes somewhere else, and it goes to where the reader was before the click.
    @Test func backAfterARunThatReturnedGoesToBeforeTheClickOnTheRealPage() async throws {
        let fixture = try WindowFixture(Self.sections)
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        #expect(await eventually { controller.session.currentHeading == 0 })
        controller.headingPicked(2, byClick: true)
        #expect(await eventually { controller.session.currentHeading == 2 })
        controller.nextHeading(nil)
        #expect(await eventually { controller.session.currentHeading == 3 })
        controller.previousHeading(nil)
        #expect(await eventually { controller.session.currentHeading == 2 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(controller.validateMenuItem(Self.backItem))
        controller.goBackInDocument(nil)
        #expect(await eventually { controller.session.currentHeading == 0 })
        let back = try await controller.page.evaluateForTesting("return scrollY") as? Double ?? -1
        #expect(abs(back) < 2, "back at \(back)")
        #expect(!controller.validateMenuItem(Self.backItem))
    }

    /// A page rebuilt after its web content process ended is the same document in the same window,
    /// so the window's history carries over to it.
    @Test func aRebuiltPageKeepsTheWindowsHistory() async throws {
        let fixture = try WindowFixture(Self.sections)
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        #expect(await eventually { controller.session.currentHeading == 0 })
        controller.headingPicked(3, byClick: false)
        #expect(await eventually { controller.session.currentHeading == 3 })

        let oldPage = controller.page
        oldPage.onTerminate?()
        #expect(controller.page !== oldPage)
        #expect(await eventually { controller.page.webView.alphaValue == 1 })
        #expect(await eventually { controller.session.currentHeading == 3 })
        #expect(controller.validateMenuItem(Self.backItem))
        controller.goBackInDocument(nil)
        #expect(await eventually { controller.session.currentHeading == 0 })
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
    /// (seen: only the header and footer came out). The page is printed at normal size and stays
    /// there; pinch and smart zoom are refused only while the export runs.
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
        // While it runs: no pinch or smart zoom, and no second print or export.
        #expect(!controller.page.webView.allowsMagnification)
        let print = NSMenuItem(title: "Print…", action: #selector(DocumentWindowController.printDocument(_:)),
                               keyEquivalent: "p")
        #expect(!controller.validateMenuItem(print))
        #expect(await eventually { result != nil })
        #expect(result == true)
        let text = PDFDocument(url: pdf)?.string ?? ""
        #expect(text.contains("Exported") && text.contains("A paragraph to print."), "\(text)")
        // Left at normal size, and pinch and smart zoom allowed again.
        #expect(controller.page.webView.magnification == 1)
        #expect(controller.page.webView.allowsMagnification)
    }

    /// Printed and exported pages carry no header or footer. Asked for, macOS's standard header (the
    /// title and the date) and footer ("Page 1 of 2") were drawn a fixed distance from the paper's
    /// edge, where WebKit's print view can put the page's own first lines (seen in the print panel:
    /// the title ran into the first heading). Two pages, so a footer would have a page count.
    @Test func exportedPagesCarryNoHeaderOrFooter() async throws {
        let text = "# Exported\n\n" + (0..<60).map { "Paragraph \($0) of the export." }.joined(separator: "\n\n") + "\n"
        let fixture = try WindowFixture(text, name: "Weekly notes.md")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        let pdf = fixture.folder.appending(path: "out.pdf")
        var result: Bool?
        controller.exportPDF(to: pdf) { result = $0 }
        #expect(await eventually { result != nil })
        #expect(result == true)
        let document = try #require(PDFDocument(url: pdf))
        #expect(document.pageCount >= 2)
        for index in 0..<document.pageCount {
            let page = try #require(document.page(at: index))
            let pageText = page.string ?? ""
            #expect(pageText.contains("Paragraph"), "page \(index + 1): \(pageText)")
            #expect(!pageText.contains("Weekly notes"), "page \(index + 1) has a header: \(pageText)")
            #expect(!pageText.contains("Page \(index + 1) of"), "page \(index + 1) has a footer: \(pageText)")
        }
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
final class FakeApps {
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

/// Printing a magnified page puts it at normal size (a magnified page prints blank) and leaves it
/// there. From then on the page reports its true place like after any scroll, so whatever happens
/// while the print panel is up (an edit, a theme change) is saved as it really is. Pinch and smart
/// zoom are refused only while a print or export runs.
@MainActor @Suite(.webPages) struct MagnifiedPrintingTests {
    static let document = (0..<6).map { section in
        "# Section \(section)\n\n" + (0..<40).map { "Paragraph \(section).\($0) with enough words to fill a line or so." }
            .joined(separator: "\n\n")
    }.joined(separator: "\n\n") + "\n"

    @MainActor final class ScrollLog {
        var positions: [SavedPosition] = []
    }

    /// Logs every scroll report that reaches the session from now on.
    static func logScrolls(_ controller: DocumentWindowController) -> ScrollLog {
        let log = ScrollLog()
        let forward = controller.page.onMessage
        controller.page.onMessage = { message in
            if case .scroll(let position, _, _) = message { log.positions.append(position) }
            forward?(message)
        }
        return log
    }

    /// A long document shown off screen, magnified (after it has loaded: WebKit puts a page loading
    /// in its main frame back at normal size), scrolled partway and settled (its place saved).
    static func scrolledPartway(_ controller: DocumentWindowController, fixture: WindowFixture,
                                magnification: CGFloat = 1) async throws
    {
        #expect(await showOffScreen(controller))
        controller.page.webView.magnification = magnification
        #expect(controller.page.webView.magnification == magnification)
        _ = try await controller.page.evaluateForTesting("scrollTo(0, 3000); return scrollY")
        let file = fixture.file
        #expect(await eventually { (fixture.services.positions.position(for: file)?.line ?? 0) > 1 })
        try await Task.sleep(for: .milliseconds(1_200))
        controller.savePositionNow()
    }

    /// The page's true place now: a scroll event makes the page report it (as any scroll does);
    /// returns that report once it has reached the session.
    static func truePlace(_ controller: DocumentWindowController, log: ScrollLog) async throws -> SavedPosition? {
        let count = log.positions.count
        _ = try await controller.page.evaluateForTesting("dispatchEvent(new Event('scroll'))")
        #expect(await eventually { log.positions.count > count })
        return log.positions.last
    }

    /// A cancelled or failed print ends as any print does, in `printOperationDidRun` with `success`
    /// false. No test may show the print panel or make a print fail (AppKit then shows a real
    /// alert), so the two steps around the print operation are run directly.
    @Test func aCancelledOrFailedPrintLeavesThePageAtNormalSize() async throws {
        let fixture = try WindowFixture(Self.document)
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        controller.page.webView.magnification = 2

        controller.prepareForPrinting()
        #expect(controller.page.webView.magnification == 1)
        #expect(!controller.page.webView.allowsMagnification)
        controller.finishPrinting()
        #expect(controller.page.webView.magnification == 1)
        #expect(controller.page.webView.allowsMagnification)
    }

    /// A theme change while the print panel is up is saved where the page really is afterwards.
    @Test func aThemeChangeWhilePrintingSavesTheTruePlace() async throws {
        let fixture = try WindowFixture(Self.document)
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        try await Self.scrolledPartway(controller, fixture: fixture, magnification: 2)
        let log = Self.logScrolls(controller)

        controller.prepareForPrinting()
        fixture.services.settings.themeID = "builtin:reading"
        #expect(await eventually { controller.session.shownThemeID == "builtin:reading" })
        try await Task.sleep(for: .milliseconds(800))
        let placeWhilePrinting = try await Self.truePlace(controller, log: log)
        controller.finishPrinting()
        try await Task.sleep(for: .milliseconds(800))

        controller.savePositionNow()
        let saved = fixture.services.positions.position(for: fixture.file)
        let place = try await Self.truePlace(controller, log: log)
        #expect(saved == place, "saved \(String(describing: saved)), page at \(String(describing: place))")
        // Printing ending does not move the page: no magnification or scroll position is put back.
        #expect(place == placeWhilePrinting, "moved from \(String(describing: placeWhilePrinting)) to \(String(describing: place))")
        #expect(controller.page.webView.magnification == 1)
    }

    /// An edit while the print panel is up (the page is patched) is saved where the page really is.
    @Test func anEditWhilePrintingSavesTheTruePlace() async throws {
        let fixture = try WindowFixture(Self.document)
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        try await Self.scrolledPartway(controller, fixture: fixture, magnification: 2)
        let log = Self.logScrolls(controller)

        controller.prepareForPrinting()
        try Data(("# Added\n\nA paragraph added while printing.\n\n" + Self.document).utf8).write(to: fixture.file)
        #expect(await eventually { controller.session.document.headings.first?.text == "Added" })
        try await Task.sleep(for: .milliseconds(800))
        let placeWhilePrinting = try await Self.truePlace(controller, log: log)
        controller.finishPrinting()
        try await Task.sleep(for: .milliseconds(800))

        controller.savePositionNow()
        let saved = fixture.services.positions.position(for: fixture.file)
        let place = try await Self.truePlace(controller, log: log)
        #expect(saved == place, "saved \(String(describing: saved)), page at \(String(describing: place))")
        // Printing ending does not move the page: no magnification or scroll position is put back.
        #expect(place == placeWhilePrinting, "moved from \(String(describing: placeWhilePrinting)) to \(String(describing: place))")
        #expect(controller.page.webView.magnification == 1)
    }

    /// Printing a page at normal size changes nothing: it does not move, and nothing is reported.
    @Test func anUnmagnifiedPrintChangesNothing() async throws {
        let fixture = try WindowFixture(Self.document)
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        try await Self.scrolledPartway(controller, fixture: fixture)
        let log = Self.logScrolls(controller)
        let before = try await controller.page.evaluateForTesting("return [scrollX, scrollY]") as? [Double]

        controller.prepareForPrinting()
        #expect(!controller.page.webView.allowsMagnification)
        controller.finishPrinting()
        try await Task.sleep(for: .milliseconds(500))
        #expect(controller.page.webView.magnification == 1)
        #expect(controller.page.webView.allowsMagnification)
        #expect(try await controller.page.evaluateForTesting("return [scrollX, scrollY]") as? [Double] == before)
        #expect(log.positions.isEmpty, "reported \(log.positions)")
    }
}
