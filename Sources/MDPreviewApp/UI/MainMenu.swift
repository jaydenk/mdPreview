import AppKit
import UniformTypeIdentifiers

/// The app's menu bar, built in code.
///
/// Building is pure: no item has a target, so each action travels the responder chain (the key
/// window's views, the window, its `DocumentWindowController`, the document, the application, its
/// delegate and the document controller) and is enabled by whichever of them answers it. The
/// delegate that rebuilds Theme before it opens is attached by `AppDelegate`, which finds that
/// submenu by its identifier.
///
/// Undo and Redo send the window controller's `undoTick:` and `redoTick:`, never `undo:` and
/// `redo:`, which a focused web view would answer with its own undo. Find, zoom, scrolling, Back and
/// Forward use actions of the app's own for the same reason.
@MainActor enum MainMenu {
    static let windowMenu = NSUserInterfaceItemIdentifier("mdPreview.menu.window")
    static let helpMenu = NSUserInterfaceItemIdentifier("mdPreview.menu.help")
    static let servicesMenu = NSUserInterfaceItemIdentifier("mdPreview.menu.services")
    static let themeMenu = NSUserInterfaceItemIdentifier("mdPreview.menu.theme")
    static let editMenu = NSUserInterfaceItemIdentifier("mdPreview.menu.edit")

    /// What the system adds to Edit as launching finishes and is taken out again: Start Dictation
    /// (`startDictation:`, an action no header declares, answered by `NSApplication`). Emoji & Symbols
    /// (`orderFrontCharacterPalette:`) stays: the Find field takes typing, and a reader may want an
    /// emoji or an accented letter there (the item also carries Control-Command-Space).
    static let textInputActions: Set<Selector> = [Selector(("startDictation:"))]

    /// `shareItem` is the document controller's Share item (`NSDocumentController.standardShareMenuItem()`),
    /// placed in File; nil leaves File without one. `checksForUpdates` adds Check for Updates… after
    /// About: the app built by Xcode has an updater (Sparkle); the package alone, as under `swift test`,
    /// has none.
    static func build(themes: [Theme], selectedThemeID: String, editorName: String?,
                      shareItem: NSMenuItem? = nil, checksForUpdates: Bool = false) -> NSMenu
    {
        let main = NSMenu(title: "Main Menu")
        for menu in [
            applicationMenu(checksForUpdates: checksForUpdates), fileMenu(editorName: editorName, shareItem: shareItem), editMenuItems(),
            viewMenu(themes: themes, selectedThemeID: selectedThemeID), goMenu(), windowMenuItems(), helpMenuItems(),
        ] {
            let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
            item.submenu = menu
            main.addItem(item)
        }
        return main
    }

    /// Takes the text-input items (`textInputActions`) out of `menu` and its submenus, found by their
    /// actions rather than titles, which follow the system language; then any separator they leave
    /// at an end of a menu or beside another separator. Called once launching has finished, after
    /// the system has added them. (The defaults key said to stop it adding Start Dictation,
    /// `NSDisabledDictationMenuItem`, is undocumented, so it is not used.)
    static func removeTextInputItems(from menu: NSMenu) {
        for item in menu.items {
            if let action = item.action, textInputActions.contains(action) {
                menu.removeItem(item)
            } else if let submenu = item.submenu {
                removeTextInputItems(from: submenu)
            }
        }
        var previousIsSeparator = true
        for item in menu.items {
            if item.isSeparatorItem && previousIsSeparator { menu.removeItem(item) } else {
                previousIsSeparator = item.isSeparatorItem
            }
        }
        if let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
    }

    /// The title of the File menu's editor item.
    static func editorTitle(_ editorName: String?) -> String { "Open in \(editorName ?? "Editor")" }

    /// Replaces the Theme menu's items: one per theme, the selected one ticked, then Open Themes Folder.
    static func fillThemeMenu(_ menu: NSMenu, themes: [Theme], selectedThemeID: String) {
        menu.removeAllItems()
        for theme in themes {
            let item = NSMenuItem(title: theme.name, action: #selector(AppDelegate.chooseTheme(_:)), keyEquivalent: "")
            item.representedObject = theme.id
            item.state = theme.id == selectedThemeID ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Open Themes Folder", action: #selector(AppDelegate.openThemesFolder(_:)), keyEquivalent: ""))
    }

    // MARK: - Menus

    private static func applicationMenu(checksForUpdates: Bool) -> NSMenu {
        let menu = NSMenu(title: "mdPreview")
        menu.addItem(item("About mdPreview", #selector(NSApplication.orderFrontStandardAboutPanel(_:))))
        // Where Sparkle's documentation and most Mac apps put it.
        if checksForUpdates {
            menu.addItem(item("Check for Updates…", #selector(AppDelegate.checkForUpdates(_:))))
        }
        menu.addItem(item("Acknowledgements", #selector(AppDelegate.showAcknowledgements(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(AppDelegate.showSettings(_:)), ","))
        menu.addItem(.separator())
        let services = NSMenu(title: "Services")
        services.identifier = servicesMenu
        let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        servicesItem.submenu = services
        menu.addItem(servicesItem)
        menu.addItem(.separator())
        menu.addItem(item("Hide mdPreview", #selector(NSApplication.hide(_:)), "h"))
        menu.addItem(item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        menu.addItem(item("Show All", #selector(NSApplication.unhideAllApplications(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Quit mdPreview", #selector(NSApplication.terminate(_:)), "q"))
        return menu
    }

    private static func fileMenu(editorName: String?, shareItem: NSMenuItem?) -> NSMenu {
        let menu = NSMenu(title: "File")
        // No Open Recent here: on macOS 27 the document controller inserts its own after Open… while
        // the app finishes launching, and fills it each time it opens. It recognises an existing
        // one only by a private menu name that a nib sets, so one built here would be a second.
        menu.addItem(item("Open…", #selector(NSDocumentController.openDocument(_:)), "o"))
        menu.addItem(.separator())
        menu.addItem(item("Close", #selector(NSWindow.performClose(_:)), "w"))
        menu.addItem(.separator())
        menu.addItem(item("Reveal in Finder", #selector(DocumentWindowController.revealInFinder(_:)), "r", [.command, .shift]))
        // Shown in Reveal in Finder's place while Option is held: an alternate item has the same key
        // as the item before it with other modifiers, and directly follows it (`NSMenuItem.isAlternate`).
        let copyPath = item("Copy Path", #selector(DocumentWindowController.copyPath(_:)), "r", [.command, .shift, .option])
        copyPath.isAlternate = true
        menu.addItem(copyPath)
        menu.addItem(item(editorTitle(editorName), #selector(DocumentWindowController.openInEditor(_:)), "e", [.command, .shift]))
        menu.addItem(.separator())
        if let shareItem { menu.addItem(shareItem) }
        menu.addItem(item("Export as PDF…", #selector(DocumentWindowController.exportAsPDF(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Page Setup…", #selector(NSDocument.runPageLayout(_:)), "p", [.command, .shift]))
        menu.addItem(item("Print…", #selector(DocumentWindowController.printDocument(_:)), "p"))
        return menu
    }

    private static func editMenuItems() -> NSMenu {
        // AppKit recognises the Edit menu by this title when it adds its own items to it.
        let menu = NSMenu(title: "Edit")
        menu.identifier = editMenu
        menu.addItem(item("Undo Tick", #selector(DocumentWindowController.undoTick(_:)), "z"))
        menu.addItem(item("Redo Tick", #selector(DocumentWindowController.redoTick(_:)), "z", [.command, .shift]))
        menu.addItem(.separator())
        // The page answers Copy only; Cut and Paste are for the Find field.
        menu.addItem(item("Cut", #selector(NSText.cut(_:)), "x"))
        menu.addItem(item("Copy", #selector(NSText.copy(_:)), "c"))
        menu.addItem(item("Paste", #selector(NSText.paste(_:)), "v"))
        menu.addItem(item("Select All", #selector(NSText.selectAll(_:)), "a"))
        menu.addItem(.separator())
        let find = NSMenu(title: "Find")
        find.addItem(item("Find…", #selector(DocumentWindowController.focusSearch(_:)), "f"))
        find.addItem(item("Find Next", #selector(DocumentWindowController.findNextMatch(_:)), "g"))
        find.addItem(item("Find Previous", #selector(DocumentWindowController.findPreviousMatch(_:)), "g", [.command, .shift]))
        find.addItem(item("Use Selection for Find", #selector(DocumentWindowController.useSelectionForFind(_:)), "e"))
        // The standard action (`NSResponder.h`); the page's web view leaves it to the window.
        find.addItem(item("Jump to Selection", #selector(NSResponder.centerSelectionInVisibleArea(_:)), "j"))
        let findItem = NSMenuItem(title: "Find", action: nil, keyEquivalent: "")
        findItem.submenu = find
        menu.addItem(findItem)
        // The standard actions (`NSTextView.h`). The page's web view answers them, speaking its
        // selection, or the whole page with nothing selected; the Find field's editor speaks its own.
        let speech = NSMenu(title: "Speech")
        speech.addItem(item("Start Speaking", #selector(NSTextView.startSpeaking(_:))))
        speech.addItem(item("Stop Speaking", #selector(NSTextView.stopSpeaking(_:))))
        let speechItem = NSMenuItem(title: "Speech", action: nil, keyEquivalent: "")
        speechItem.submenu = speech
        menu.addItem(speechItem)
        return menu
    }

    private static func viewMenu(themes: [Theme], selectedThemeID: String) -> NSMenu {
        let menu = NSMenu(title: "View")
        // The window's own actions (`NSWindow.h`). AppKit retitles Show Toolbar to Show or Hide
        // Toolbar in its own words, because the item starts with one of its titles; it gives
        // Customise Toolbar… no title of its own, so the app's spelling stays.
        menu.addItem(item("Show Toolbar", #selector(NSWindow.toggleToolbarShown(_:)), "t", [.command, .option]))
        menu.addItem(item("Customise Toolbar…", #selector(NSWindow.runToolbarCustomizationPalette(_:))))
        menu.addItem(item("Show Sidebar", #selector(DocumentWindowController.toggleSidebar(_:)), "s", [.command, .control]))
        menu.addItem(.separator())
        let theme = NSMenu(title: "Theme")
        fillThemeMenu(theme, themes: themes, selectedThemeID: selectedThemeID)
        let themeItem = NSMenuItem(title: "Theme", action: nil, keyEquivalent: "")
        themeItem.identifier = themeMenu
        themeItem.submenu = theme
        menu.addItem(themeItem)
        menu.addItem(.separator())
        menu.addItem(item("Actual Size", #selector(AppDelegate.actualSize(_:)), "0"))
        menu.addItem(item("Zoom In", #selector(AppDelegate.zoomIn(_:)), "+"))
        // "+" matches only Shift-Command-= on most layouts; Command-= zooms in as well, as in Safari.
        let zoomInWithoutShift = item("Zoom In", #selector(AppDelegate.zoomIn(_:)), "=")
        zoomInWithoutShift.isHidden = true
        zoomInWithoutShift.allowsKeyEquivalentWhenHidden = true
        menu.addItem(zoomInWithoutShift)
        menu.addItem(item("Zoom Out", #selector(AppDelegate.zoomOut(_:)), "-"))
        menu.addItem(.separator())
        menu.addItem(item("Load Remote Images", #selector(DocumentWindowController.loadRemoteImages(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]))
        return menu
    }

    private static func goMenu() -> NSMenu {
        let up = String(UnicodeScalar(NSUpArrowFunctionKey)!)
        let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        let menu = NSMenu(title: "Go")
        // Titled and keyed as in Safari and Finder.
        menu.addItem(item("Back", #selector(DocumentWindowController.goBackInDocument(_:)), "["))
        menu.addItem(item("Forward", #selector(DocumentWindowController.goForwardInDocument(_:)), "]"))
        menu.addItem(.separator())
        menu.addItem(item("Next Heading", #selector(DocumentWindowController.nextHeading(_:)), down, [.command, .option]))
        menu.addItem(item("Previous Heading", #selector(DocumentWindowController.previousHeading(_:)), up, [.command, .option]))
        menu.addItem(.separator())
        menu.addItem(item("Top", #selector(DocumentWindowController.scrollToTop(_:)), up))
        menu.addItem(item("Bottom", #selector(DocumentWindowController.scrollToBottom(_:)), down))
        return menu
    }

    /// The system adds the tab items and the window list once it is `NSApp.windowsMenu`.
    private static func windowMenuItems() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.identifier = windowMenu
        menu.addItem(item("Minimise", #selector(NSWindow.performMiniaturize(_:)), "m"))
        menu.addItem(item("Zoom", #selector(NSWindow.performZoom(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))))
        return menu
    }

    /// The system adds its Help search field once it is `NSApp.helpMenu`.
    private static func helpMenuItems() -> NSMenu {
        let menu = NSMenu(title: "Help")
        menu.identifier = helpMenu
        menu.addItem(item("mdPreview Help", #selector(AppDelegate.openHelp(_:))))
        return menu
    }

    private static func item(_ title: String, _ action: Selector, _ key: String = "",
                             _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem
    {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if !key.isEmpty { item.keyEquivalentModifierMask = modifiers }
        return item
    }
}

/// Which application "Open in Editor" uses.
enum Editor {
    /// `url` if it is an application bundle that exists now and is not mdPreview (any copy of
    /// it, recognised by bundle identifier); otherwise nil.
    static func usableApplication(_ url: URL?, ownBundleID: String?) -> URL? {
        // `Bundle` caches by path and still answers for a bundle deleted since, so the folder's
        // existence is checked first.
        var isFolder: ObjCBool = false
        guard let url, FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue,
              let bundle = Bundle(url: url),
              bundle.infoDictionary?["CFBundlePackageType"] as? String == "APPL",
              let identifier = bundle.bundleIdentifier
        else { return nil }
        return identifier == ownBundleID ? nil : url
    }

    /// The application the reader chose, if it is still usable, or else the default for plain
    /// text, if that is; nil when neither is.
    static func resolve(chosen: URL?, plainTextDefault: () -> URL?, ownBundleID: String?) -> URL? {
        usableApplication(chosen, ownBundleID: ownBundleID) ?? usableApplication(plainTextDefault(), ownBundleID: ownBundleID)
    }

    /// The live resolution, for `settings.editorURL`.
    @MainActor static func current(chosen: URL?) -> URL? {
        resolve(chosen: chosen, plainTextDefault: { NSWorkspace.shared.urlForApplication(toOpen: .plainText) },
                ownBundleID: Bundle.main.bundleIdentifier)
    }

    /// Whether the reader's own choice is the one in use (live).
    @MainActor static func usableChoice(_ chosen: URL?) -> URL? {
        usableApplication(chosen, ownBundleID: Bundle.main.bundleIdentifier)
    }

    /// The application's name as Finder shows it, without ".app".
    static func displayName(of url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}
