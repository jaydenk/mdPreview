import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers
import WebKit

@testable import MDPreviewApp
@testable import MDPreviewCore

@MainActor @Suite(.webPages) struct DocumentWindowControllerTests {
    @Test func windowIsADocumentViewerWindow() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let window = try #require(controller.window)

        // The content runs under the title bar, so the frame is the content size.
        #expect(window.frame.size == NSSize(width: 900, height: 700))
        #expect(window.contentMinSize == NSSize(width: 480, height: 320))
        #expect(window.tabbingIdentifier == "mdPreview.document")
        #expect(window.isRestorable)
        #expect(window.styleMask.contains(.fullSizeContentView))
        #expect(window.toolbarStyle == .unified)
        #expect(controller.windowFrameAutosaveName == "")
        #expect(DocumentWindowController.frameAutosaveName == "MarkdownDocument")
        #expect(window.initialFirstResponder === controller.page.webView)
    }

    /// The page's link and Copy Link reports reach the session, which applies the link rules and
    /// writes through the injected clipboard.
    @Test func pageLinkReportsReachTheSession() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        controller.page.onLink?("other.md#part")
        controller.page.onCopyLink?("other.md")
        controller.page.onCopyLink?("javascript:alert(1)")
        let other = fixture.folder.appending(path: "other.md").standardizedFileURL
        #expect(fixture.opened == [.markdownFile(other, anchor: "part")])
        #expect(fixture.clipboard == [other.absoluteString])
        controller.stop()
        #expect(controller.page.onCopyLink == nil)
    }

    /// Copy Path copies the document's path, as Reveal in Finder finds it, as plain text through the
    /// injected clipboard; never a `file:` or internal address.
    @Test func copyPathWritesThePath() throws {
        let fixture = try WindowFixture(name: "Weekly notes.md")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        controller.copyPath(nil)
        #expect(fixture.clipboard == [fixture.file.path])
        #expect(controller.validateMenuItem(NSMenuItem(
            title: "Copy Path", action: #selector(DocumentWindowController.copyPath(_:)), keyEquivalent: "")))
    }

    /// The tab bar's + sends `newWindowForTab:` up the responder chain, and shows only when something
    /// answers it (`NSResponder.h`): from the page, the window controller does.
    @Test func newWindowForTabIsAnsweredByTheWindowController() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let action = #selector(NSResponder.newWindowForTab(_:))
        // The first responder from the page up that answers it, as when the page has the focus.
        var responder: NSResponder? = controller.page.webView
        while let current = responder, !current.responds(to: action) { responder = current.nextResponder }
        #expect(responder === controller)
    }

    /// The + asks the stand-in Open panel, on this window, and opens each file it chose through the
    /// document controller (here a recorder: no panel shows and nothing opens).
    @Test func newWindowForTabOpensWhatThePanelChose() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let first = fixture.folder.appending(path: "one.md")
        let second = fixture.folder.appending(path: "two.md")
        fixture.openPanelChoice = [first, second]
        controller.newWindowForTab(nil)
        #expect(fixture.openPanels.count == 1)
        #expect(fixture.openPanels.first === controller.window)
        #expect(fixture.openedDocuments == [first, second])

        // Cancelling the panel opens nothing.
        fixture.openPanelChoice = []
        controller.newWindowForTab(nil)
        #expect(fixture.openedDocuments == [first, second])
    }

    /// A document the + newly opened joins this window's tab group; one already open elsewhere is
    /// only brought forward (by the document controller), never moved into this group.
    @Test func newWindowForTabTabsOnlyANewlyOpenedDocument() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let window = try #require(controller.window)
        // Never shown: the stand-in tabbing records it and moves nothing.
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
                             backing: .buffered, defer: true)
        other.isReleasedWhenClosed = false
        fixture.openPanelChoice = [fixture.folder.appending(path: "other.md")]
        fixture.openedWindow = other

        fixture.openedWasAlreadyOpen = true
        controller.newWindowForTab(nil)
        #expect(fixture.tabbed.isEmpty)

        fixture.openedWasAlreadyOpen = false
        controller.newWindowForTab(nil)
        #expect(fixture.tabbed.count == 1)
        #expect(fixture.tabbed.first?.group === window)
        #expect(fixture.tabbed.first?.added === other)

        // A file that could not be opened, or this window's own document, is not tabbed.
        fixture.openedWindow = nil
        controller.newWindowForTab(nil)
        fixture.openedWindow = window
        controller.newWindowForTab(nil)
        #expect(fixture.tabbed.count == 1)
    }

    /// The live panel takes Markdown files only, several at once, and no folders.
    @Test func theTabOpenPanelTakesMarkdownFiles() throws {
        let panel = DocumentOpener.makeOpenPanel()
        #expect(panel.allowedContentTypes == [.markdown])
        #expect(panel.allowsMultipleSelection)
        #expect(panel.canChooseFiles)
        #expect(!panel.canChooseDirectories)
    }

    /// Files dropped on the page are opened through the document controller, as File ▸ Open opens
    /// them; the page itself decides what may be dropped (`PageDropTests`).
    @Test func droppedFilesAreOpenedAsDocuments() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let other = fixture.folder.appending(path: "other.md")
        controller.page.onDropFiles?([fixture.file, other])
        #expect(fixture.openedDocuments == [fixture.file, other])
        #expect(fixture.opened.isEmpty)
        controller.stop()
        #expect(controller.page.onDropFiles == nil)
    }

    @Test func toolbarHoldsTheItemsInOrder() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let toolbar = try #require(controller.window?.toolbar)
        #expect(toolbar.items.map(\.itemIdentifier) == [
            .toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace,
            DocumentWindowController.progressItem, DocumentWindowController.findStatusItem,
            DocumentWindowController.searchItem,
        ])
        #expect(controller.progressText == "1 / 2")
        let progress = try #require(toolbar.items.first { $0.itemIdentifier == DocumentWindowController.progressItem })
        #expect(progress.label == "Progress")
        #expect(progress.paletteLabel == "Task Progress")
        #expect(progress.toolTip == "Tasks done")
        #expect(progress.view?.accessibilityLabel() == "1 of 2 tasks done")
    }

    /// The reader may customise the toolbar: the defaults, plus Share, Open in Editor and Reveal in
    /// Finder, and spaces. Its configuration is saved only when the window autosaves (never in a
    /// test, which must not write the runner's defaults).
    @Test func toolbarIsCustomisableAndOffersShareEditorAndReveal() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let toolbar = try #require(controller.window?.toolbar)
        let delegate = try #require(toolbar.delegate)
        #expect(toolbar.allowsUserCustomization)
        #expect(!toolbar.autosavesConfiguration)
        #expect(toolbar.displayMode == .iconOnly)
        let defaults = delegate.toolbarDefaultItemIdentifiers?(toolbar) ?? []
        let allowed = Set(delegate.toolbarAllowedItemIdentifiers?(toolbar) ?? [])
        let optional: [NSToolbarItem.Identifier] = [
            DocumentWindowController.shareItem, DocumentWindowController.editorItem, DocumentWindowController.revealItem,
        ]
        #expect(allowed.isSuperset(of: defaults + optional + [.space, .flexibleSpace]))
        #expect(!defaults.contains { optional.contains($0) }, "the three are offered, not shown at first")
        #expect(delegate.toolbarImmovableItemIdentifiers?(toolbar) == [.sidebarTrackingSeparator])

        func make(_ identifier: NSToolbarItem.Identifier) throws -> NSToolbarItem {
            try #require(delegate.toolbar?(toolbar, itemForItemIdentifier: identifier, willBeInsertedIntoToolbar: true))
        }
        #expect(try make(DocumentWindowController.shareItem) is NSSharingServicePickerToolbarItem)
        // Open in Editor and Reveal in Finder send the menu items' own actions up the responder
        // chain, so they act on this window's document exactly as File's items do.
        let editor = try make(DocumentWindowController.editorItem)
        let reveal = try make(DocumentWindowController.revealItem)
        #expect(editor.action == #selector(DocumentWindowController.openInEditor(_:)))
        #expect(reveal.action == #selector(DocumentWindowController.revealInFinder(_:)))
        for item in [editor, reveal] {
            #expect(item.target == nil)
            var responder: NSResponder? = controller.page.webView
            while let current = responder, !current.responds(to: item.action!) { responder = current.nextResponder }
            #expect(responder === controller)
        }
        for item in try optional.map(make) {
            #expect(!item.label.isEmpty)
            #expect(!item.paletteLabel.isEmpty)
            #expect(!(item.toolTip ?? "").isEmpty)
            #expect(item.image != nil)
        }
        #expect(editor.paletteLabel == "Open in Editor")
        #expect(reveal.paletteLabel == "Reveal in Finder")
        #expect(editor.image?.accessibilityDescription == "Open in Editor")
        #expect(reveal.image?.accessibilityDescription == "Reveal in Finder")
    }

    /// The toolbar's items are enabled as File's items are: not while the file is missing.
    @Test func toolbarEditorAndRevealFollowTheMenuItems() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        let reveal = NSToolbarItem(itemIdentifier: DocumentWindowController.revealItem)
        reveal.action = #selector(DocumentWindowController.revealInFinder(_:))
        #expect(controller.validateToolbarItem(reveal))
        try FileManager.default.removeItem(at: fixture.file)
        #expect(await eventually { controller.session.isFileMissing })
        #expect(!controller.validateToolbarItem(reveal))
        let editor = NSToolbarItem(itemIdentifier: DocumentWindowController.editorItem)
        editor.action = #selector(DocumentWindowController.openInEditor(_:))
        #expect(!controller.validateToolbarItem(editor))
    }

    /// The toolbar's Share hands AppKit the window's document, which then shares through its own
    /// `share(with:)` (`NSDocument.h`: with an NSDocument the only item, the picker calls it instead of
    /// performing the service itself): the file, never the page or an internal address. Without a
    /// document there is nothing to share.
    @Test func toolbarShareSharesTheDocument() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let toolbar = try #require(controller.window?.toolbar)
        let item = try #require(toolbar.delegate?.toolbar?(
            toolbar, itemForItemIdentifier: DocumentWindowController.shareItem, willBeInsertedIntoToolbar: true)
            as? NSSharingServicePickerToolbarItem)
        let picker = try #require(item.delegate)
        #expect(picker.items(for: item).isEmpty)

        let document = MarkdownDocument()
        try document.read(from: fixture.file, ofType: WindowFixture.markdownType)
        document.fileURL = fixture.file
        document.addWindowController(controller)
        defer { document.removeWindowController(controller) }
        let items = picker.items(for: item)
        #expect(items.count == 1)
        let shared = try #require(items.first as? MarkdownDocument)
        #expect(shared === document)
        let service = RecordingSharingService()
        shared.share(with: service)
        #expect((service.shared.first?.first as? URL) == fixture.file)
    }

    /// The customisation palette asks for items of its own: they take nothing from the toolbar's
    /// (its Find field, counter and count stay the ones in the window).
    @Test func thePalettesItemsLeaveTheToolbarsAlone() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        let toolbar = try #require(controller.window?.toolbar)
        let field = try #require(controller.searchField)
        field.stringValue = "kept"
        let liveProgress = toolbar.items.first { $0.itemIdentifier == DocumentWindowController.progressItem }?.view
        for identifier in toolbar.delegate?.toolbarAllowedItemIdentifiers?(toolbar) ?? [] {
            _ = toolbar.delegate?.toolbar?(toolbar, itemForItemIdentifier: identifier, willBeInsertedIntoToolbar: false)
        }
        #expect(controller.searchField === field)
        #expect(controller.searchText == "kept")
        #expect(controller.progressText == "1 / 2")
        let progress = toolbar.items.first { $0.itemIdentifier == DocumentWindowController.progressItem }
        #expect(progress?.view === liveProgress)
        #expect(liveProgress?.window === controller.window, "the toolbar's counter is still the one shown")
    }

    /// Removing the Find field and putting it back (as the customisation palette does) keeps the
    /// search and the field's delegate; the counter put back shows the document's progress again.
    @Test func itemsTakenOutAndPutBackKeepTheirState() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        let toolbar = try #require(controller.window?.toolbar)
        func index(_ identifier: NSToolbarItem.Identifier) -> Int? {
            toolbar.items.firstIndex { $0.itemIdentifier == identifier }
        }
        let oldField = try #require(controller.searchField)
        oldField.stringValue = "kept"
        toolbar.removeItem(at: try #require(index(DocumentWindowController.searchItem)))
        #expect(index(DocumentWindowController.searchItem) == nil)
        toolbar.insertItem(withItemIdentifier: DocumentWindowController.searchItem, at: toolbar.items.count)
        let newField = try #require(controller.searchField)
        #expect(newField !== oldField)
        #expect(newField.stringValue == "kept")
        #expect(newField.delegate === controller)
        #expect(newField is FindField)

        let oldCounter = toolbar.items[try #require(index(DocumentWindowController.progressItem))].view
        toolbar.removeItem(at: try #require(index(DocumentWindowController.progressItem)))
        toolbar.insertItem(withItemIdentifier: DocumentWindowController.progressItem, at: 0)
        let counter = try #require(toolbar.items[0].view as? NSTextField)
        #expect(counter !== oldCounter)
        #expect(counter.stringValue == "1 / 2")
        #expect(counter.accessibilityLabel() == "1 of 2 tasks done")
        // The removed counter is no longer written to: a change to the file updates only the one shown.
        (oldCounter as? NSTextField)?.stringValue = "stale"
        try Data("# Title\n\n- [x] one\n- [x] two\n".utf8).write(to: fixture.file)
        #expect(await eventually { counter.stringValue == "2 / 2" })
        #expect((oldCounter as? NSTextField)?.stringValue == "stale")
    }

    /// Find… with the Find field taken out of the toolbar puts it back (at the end) and gives it the
    /// keyboard, so the reader sees what is searched for. The match count is not forced back.
    @Test func findPutsBackARemovedFindField() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        let window = try #require(controller.window)
        let toolbar = try #require(window.toolbar)
        for identifier in [DocumentWindowController.searchItem, DocumentWindowController.findStatusItem] {
            toolbar.removeItem(at: try #require(toolbar.items.firstIndex { $0.itemIdentifier == identifier }))
        }
        controller.focusSearch(nil)
        #expect(toolbar.items.last?.itemIdentifier == DocumentWindowController.searchItem)
        #expect(!toolbar.items.contains { $0.itemIdentifier == DocumentWindowController.findStatusItem })
        let field = try #require(controller.searchField)
        #expect(await eventually { field.currentEditor() != nil && window.firstResponder === field.currentEditor() })
    }

    /// Find… with the toolbar hidden shows it; with it hidden and the field removed, does both.
    @Test func findShowsAHiddenToolbar() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        let toolbar = try #require(controller.window?.toolbar)
        toolbar.isVisible = false
        controller.focusSearch(nil)
        #expect(toolbar.isVisible)

        toolbar.isVisible = false
        toolbar.removeItem(at: try #require(toolbar.items.firstIndex { $0.itemIdentifier == DocumentWindowController.searchItem }))
        controller.focusSearch(nil)
        #expect(toolbar.isVisible)
        #expect(toolbar.items.contains { $0.itemIdentifier == DocumentWindowController.searchItem })
    }

    /// Find Next with the field removed puts it back, holding what is searched for.
    @Test func findNextPutsBackARemovedFindField() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        controller.findInPage = { _, _, _ in true }
        let toolbar = try #require(controller.window?.toolbar)
        controller.searchField?.stringValue = "one"
        toolbar.removeItem(at: try #require(toolbar.items.firstIndex { $0.itemIdentifier == DocumentWindowController.searchItem }))
        controller.findNextMatch(nil)
        #expect(toolbar.items.contains { $0.itemIdentifier == DocumentWindowController.searchItem })
        #expect(controller.searchText == "one")
        toolbar.removeItem(at: try #require(toolbar.items.firstIndex { $0.itemIdentifier == DocumentWindowController.searchItem }))
        controller.findPreviousMatch(nil)
        #expect(toolbar.items.contains { $0.itemIdentifier == DocumentWindowController.searchItem })
    }

    /// The Find field is a `FindField`, so Command-Up and Command-Down move its caret.
    @Test func theSearchFieldIsAFindField() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        #expect(controller.searchField is FindField)
        #expect(controller.searchField?.delegate === controller)
        #expect(controller.searchField?.accessibilityLabel() == "Find in document")
    }

    @Test func splitViewHasACollapsibleSidebar() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let split = try #require(controller.window?.contentViewController as? NSSplitViewController)
        #expect(split.splitViewItems.count == 2)
        let sidebar = split.splitViewItems[0]
        #expect(sidebar.behavior == .sidebar)
        #expect(sidebar.minimumThickness == 160)
        #expect(sidebar.maximumThickness == 360)
        #expect(sidebar.canCollapse)
        #expect(split.splitViewItems[1].viewController.view === controller.page.webView
            || controller.page.webView.isDescendant(of: split.splitViewItems[1].viewController.view))
    }

    @Test func undoManagerBelongsToTheWindow() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let document = MarkdownDocument()
        try document.read(from: fixture.file, ofType: WindowFixture.markdownType)
        let controller = try fixture.makeController()
        document.addWindowController(controller)
        defer { document.close() }
        let window = try #require(controller.window)
        #expect(window.undoManager === controller.undoManager)
        #expect(document.undoManager == nil)
    }

    @Test func appearanceFollowsTheTheme() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let themes = fixture.folder.appending(path: "support/Themes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: themes, withIntermediateDirectories: true)
        try Data("/* @appearance dark */\n:root { --mdp-color-background: #000; }\n".utf8)
            .write(to: themes.appending(path: "night.css"))
        try Data("/* @appearance light */\n:root { --mdp-color-background: #fff; }\n".utf8)
            .write(to: themes.appending(path: "day.css"))
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let window = try #require(controller.window)

        #expect(window.appearance == nil)
        fixture.services.settings.themeID = "user:night.css"
        #expect(window.appearance?.name == .darkAqua)
        fixture.services.settings.themeID = "user:day.css"
        #expect(window.appearance?.name == .aqua)
        fixture.services.settings.themeID = "user:deleted.css"
        #expect(window.appearance == nil)
    }

    @Test func recoversWhenTheWebContentProcessEnds() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let undoManager = controller.undoManager
        let oldPage = controller.page
        let oldSession = controller.session
        let window = try #require(controller.window)

        oldPage.onTerminate?()

        #expect(controller.page !== oldPage)
        #expect(controller.session !== oldSession)
        #expect(oldSession.isStopped)
        #expect(!controller.session.isStopped)
        #expect(controller.session.url == fixture.file)
        #expect(controller.undoManager === undoManager)
        #expect(window.undoManager === undoManager)
        #expect(!oldPage.webView.isDescendant(of: window.contentView!))
        #expect(controller.page.webView.isDescendant(of: window.contentView!))
        #expect(window.initialFirstResponder === controller.page.webView)
    }

    /// A page rebuilt while the file cannot be read starts from what the session last showed, not
    /// from the file as first opened.
    @Test func aRebuildWhenTheFileCannotBeReadStartsFromTheCurrentDocument() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let opened = controller.session.document

        controller.session.toggle(task: 0)
        let ticked = controller.session.document
        #expect(ticked != opened)
        #expect(ticked.tasks[0].isChecked)
        try FileManager.default.removeItem(at: fixture.file)

        controller.page.onTerminate?()
        #expect(controller.session.document == ticked)
    }

    // MARK: Placement

    /// A window opened while another document window is open is placed down and to the right of
    /// it, at its size, rather than centred on top of it. Neither window is ever shown.
    @Test func aSecondWindowCascadesFromTheFirst() throws {
        let firstFixture = try WindowFixture()
        defer { firstFixture.cleanUp() }
        let secondFixture = try WindowFixture()
        defer { secondFixture.cleanUp() }
        let first = try firstFixture.makeController()
        defer { first.stop() }
        let firstWindow = try #require(first.window)
        // A known place well inside the screen's visible frame, so the cascade has room.
        let visible = try #require((firstWindow.screen ?? NSScreen.main)?.visibleFrame)
        firstWindow.setFrame(NSRect(x: visible.minX + 40, y: visible.maxY - 40 - 400, width: 600, height: 400),
                             display: false)

        let second = try secondFixture.makeController(otherWindows: { [firstWindow] })
        defer { second.stop() }
        let secondWindow = try #require(second.window)

        // One step right and the same step down, the step AppKit's cascade gives this window.
        let step = secondWindow.frame.minX - firstWindow.frame.minX
        #expect(step > 0)
        #expect(secondWindow.frame.maxY == firstWindow.frame.maxY - step)
        #expect(secondWindow.frame != firstWindow.frame)
        #expect(secondWindow.frame.size == firstWindow.frame.size)
        #expect(second.windowFrameAutosaveName == "")
        // Placed here, once: AppKit must not move it again when it is shown.
        #expect(!second.shouldCascadeWindows)
    }

    /// Only a window opened with no other document window open takes the saved frame and saves
    /// its own; the others would otherwise land on it and overwrite it.
    @Test func onlyTheFirstWindowSavesItsFrame() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let first = try fixture.makeController()
        defer { first.stop() }
        let firstWindow = try #require(first.window)
        #expect(first.holdsFrameAutosave)
        #expect(DocumentWindowController.takesFrameAutosave(among: []))
        #expect(!DocumentWindowController.takesFrameAutosave(among: [first]))

        let second = try fixture.makeController(otherWindows: { [firstWindow] }, documentWindows: { [first] })
        defer { second.stop() }
        #expect(!second.holdsFrameAutosave)
        #expect(DocumentWindowController.takesFrameAutosave(among: [second]))
    }

    /// The window holding the saved frame keeps it while it is minimised or the app is hidden (it
    /// is then not on screen, so nothing cascades from it): a window opened then must not take the
    /// name as well, or both would write to one saved frame. The first window here is never shown,
    /// which is how a minimised one looks to the list of windows on screen.
    @Test func aWindowOpenedWhileTheHolderIsOffScreenDoesNotTakeTheName() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let first = try fixture.makeController()
        defer { first.stop() }
        let firstWindow = try #require(first.window)
        #expect(!firstWindow.isVisible)
        let onScreen = [firstWindow].filter(\.isVisible)

        let second = try fixture.makeController(otherWindows: { onScreen }, documentWindows: { [first] })
        defer { second.stop() }
        #expect(!second.holdsFrameAutosave)
    }

    /// Closing the window that held the name lets the next new window take it; a window already
    /// open keeps saving nothing.
    @Test func closingTheHolderLetsTheNextNewWindowTakeTheName() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let first = try fixture.makeController()
        let firstWindow = try #require(first.window)
        let second = try fixture.makeController(otherWindows: { [firstWindow] }, documentWindows: { [first] })
        defer { second.stop() }
        let secondWindow = try #require(second.window)
        #expect(first.holdsFrameAutosave)
        #expect(!second.holdsFrameAutosave)

        first.stop()
        #expect(!first.holdsFrameAutosave)
        let third = try fixture.makeController(otherWindows: { [secondWindow] }, documentWindows: { [second] })
        defer { third.stop() }
        #expect(third.holdsFrameAutosave)
        #expect(!second.holdsFrameAutosave)
    }

    /// The step is the one AppKit's own cascade gives the window, not a fixed number.
    @Test func cascadeStepComesFromAppKit() {
        func plainWindow() -> NSWindow {
            NSWindow(contentRect: NSRect(x: 100, y: 100, width: 400, height: 300), styleMask: [.titled],
                     backing: .buffered, defer: true)
        }
        let probe = plainWindow()
        let expected = probe.cascadeTopLeft(from: .zero).x - probe.frame.minX
        #expect(expected > 0)
        #expect(DocumentWindowController.cascadeStep(of: plainWindow()) == expected)
    }

    /// A window the system will put in a tab group (the reader prefers tabs, or the window asks for
    /// them) is not cascaded: it takes the group's frame.
    @Test(arguments: [
        (NSWindow.TabbingMode.automatic, NSWindow.UserTabbingPreference.manual, false, false),
        (.automatic, .always, false, true),
        (.automatic, .inFullScreen, false, false),
        (.automatic, .inFullScreen, true, true),
        (.preferred, .manual, false, true),
        (.disallowed, .always, true, false),
    ])
    func windowsJoiningATabGroupAreNotCascaded(
        _ mode: NSWindow.TabbingMode, _ preference: NSWindow.UserTabbingPreference, _ fullScreen: Bool, _ joins: Bool
    ) {
        #expect(DocumentWindowController.joinsTabGroup(mode: mode, preference: preference,
                                                       referenceIsFullScreen: fullScreen) == joins)
    }

    /// The window cascaded from is the key one when it is among the others, else the frontmost.
    @Test func cascadesFromTheKeyWindowElseTheFrontmost() {
        let front = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
                             backing: .buffered, defer: true)
        let behind = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
                              backing: .buffered, defer: true)
        #expect(DocumentWindowController.cascadeReference(among: [front, behind], keyWindow: behind) === behind)
        #expect(DocumentWindowController.cascadeReference(among: [front, behind], keyWindow: nil) === front)
        #expect(DocumentWindowController.cascadeReference(among: [], keyWindow: nil) == nil)
        // The Settings window (or any other that is not a document window) is key: the frontmost
        // document window is used.
        let settings = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
                                backing: .buffered, defer: true)
        #expect(DocumentWindowController.cascadeReference(among: [front, behind], keyWindow: settings) === front)
    }

    /// The frame arithmetic, with the reference frame and the screen's visible frame as plain values.
    @Test func cascadeStaysOnTheVisibleFrame() {
        let visible = NSRect(x: 0, y: 40, width: 1000, height: 800)  // top edge at 840
        let step: CGFloat = 29
        func frame(after reference: NSRect, in visible: NSRect?) -> NSRect {
            WindowCascade.frame(after: reference, in: visible, step: step)
        }

        // Room to spare: one step right and one step down, the same size.
        let middle = NSRect(x: 100, y: 300, width: 500, height: 400)
        #expect(frame(after: middle, in: visible)
            == NSRect(x: 100 + step, y: 300 - step, width: 500, height: 400))

        // Would run off the bottom: starts again at the visible frame's top-left.
        let low = NSRect(x: 100, y: 50, width: 500, height: 400)
        #expect(frame(after: low, in: visible) == NSRect(x: 0, y: 440, width: 500, height: 400))

        // Would run off the right: the same.
        let right = NSRect(x: 490, y: 300, width: 500, height: 400)
        #expect(frame(after: right, in: visible) == NSRect(x: 0, y: 440, width: 500, height: 400))

        // Larger than the visible frame (a full-screen window, say): as large as fits, at the top-left.
        let huge = NSRect(x: 0, y: 0, width: 1200, height: 900)
        #expect(frame(after: huge, in: visible) == visible)

        // Top edge above the visible frame (under the menu bar): the cascade starts below its top.
        let high = NSRect(x: 100, y: 500, width: 500, height: 400)  // top edge at 900
        #expect(frame(after: high, in: visible)
            == NSRect(x: 100 + step, y: 840 - step - 400, width: 500, height: 400))

        // Left of the visible frame: moved in to its left edge.
        let left = NSRect(x: -200, y: 300, width: 500, height: 400)
        #expect(frame(after: left, in: visible)
            == NSRect(x: 0, y: 300 - step, width: 500, height: 400))

        // No screen known: one step, unconstrained.
        #expect(frame(after: low, in: nil) == NSRect(x: 100 + step, y: 50 - step, width: 500, height: 400))

        // Zero size: a point one step on. A negative size is read as the same rectangle drawn the
        // other way (CGRect's standardised form).
        #expect(frame(after: NSRect(x: 100, y: 300, width: 0, height: 0), in: visible)
            == NSRect(x: 100 + step, y: 300 - step, width: 0, height: 0))
        #expect(frame(after: NSRect(x: 600, y: 700, width: -500, height: -400), in: visible)
            == NSRect(x: 100 + step, y: 300 - step, width: 500, height: 400))

        // A display to the right (positive origin), to the left and below (negative origins).
        let right2 = NSRect(x: 2560, y: 0, width: 1920, height: 1080)
        #expect(frame(after: NSRect(x: 2600, y: 400, width: 800, height: 600), in: right2)
            == NSRect(x: 2600 + step, y: 400 - step, width: 800, height: 600))
        #expect(frame(after: NSRect(x: 3700, y: 400, width: 800, height: 600), in: right2)
            == NSRect(x: 2560, y: 480, width: 800, height: 600))
        let left2 = NSRect(x: -1920, y: 0, width: 1920, height: 1080)
        #expect(frame(after: NSRect(x: -1800, y: 300, width: 800, height: 600), in: left2)
            == NSRect(x: -1800 + step, y: 300 - step, width: 800, height: 600))
        #expect(frame(after: NSRect(x: -700, y: 300, width: 800, height: 600), in: left2)
            == NSRect(x: -1920, y: 480, width: 800, height: 600))
        let below = NSRect(x: 0, y: -1080, width: 1920, height: 1050)  // top edge at -30
        #expect(frame(after: NSRect(x: 100, y: -800, width: 800, height: 600), in: below)
            == NSRect(x: 100 + step, y: -800 - step, width: 800, height: 600))
        #expect(frame(after: NSRect(x: 100, y: -1060, width: 800, height: 600), in: below)
            == NSRect(x: 0, y: -630, width: 800, height: 600))

        // A reference partly off the screen: past the right edge it starts again at the top-left;
        // below the bottom edge likewise.
        #expect(frame(after: NSRect(x: 800, y: 300, width: 500, height: 400), in: visible)
            == NSRect(x: 0, y: 440, width: 500, height: 400))
        #expect(frame(after: NSRect(x: 100, y: -100, width: 500, height: 400), in: visible)
            == NSRect(x: 0, y: 440, width: 500, height: 400))

        // A reference filling the visible frame: no step fits, so it starts again at the top-left,
        // which is the reference's own frame. The two windows then coincide; that is the
        // deliberate result for a window as large as the screen (a tab or full screen is the way
        // to have more than one).
        #expect(frame(after: visible, in: visible) == visible)
    }

    // MARK: Subtitle

    @Test(arguments: [
        (false, false, true, false, ""),
        (true, false, true, false, "File removed"),
        (false, true, true, false, "Read-only"),
        (false, false, false, false, "Not valid UTF-8"),
        (true, false, false, false, "File removed · Not valid UTF-8"),
        (false, true, false, false, "Read-only · Not valid UTF-8"),
        (true, true, false, false, "File removed · Read-only · Not valid UTF-8"),
        (true, true, false, true, ""),
        (true, true, true, false, "File removed · Read-only"),
    ])
    func subtitleNamesEveryLastingState(
        _ isMissing: Bool, _ isReadOnly: Bool, _ isValidUTF8: Bool, _ isInsideAppBundle: Bool, _ expected: String
    ) {
        #expect(WindowSubtitle.text(isMissing: isMissing, isReadOnly: isReadOnly, isValidUTF8: isValidUTF8,
                                    isInsideAppBundle: isInsideAppBundle) == expected)
    }

    @Test func readOnlyFileShowsReadOnly() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: fixture.file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fixture.file.path) }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        #expect(controller.window?.subtitle == "Read-only")
    }

    @Test func aWritableFileShowsNoSubtitle() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        #expect(controller.window?.subtitle == "")
    }

    /// A tick refused because the file became read-only after it opened updates the subtitle.
    @Test func aRefusedTickUpdatesTheSubtitle() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: fixture.file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fixture.file.path) }
        controller.session.toggle(task: 0)
        #expect(controller.window?.subtitle == "Read-only")
    }
}

// MARK: - Notices from the first render

@MainActor @Suite(.webPages) struct DocumentWindowFirstNoticeTests {
    /// Whether the page's notice can be seen once its entrance has run (displayed, inside the page,
    /// with a size, fully opaque), and the words it draws.
    static func shownNotice(_ controller: DocumentWindowController) async throws -> (visible: Bool, words: String) {
        let result = try await controller.page.evaluateForTesting("""
            const notice = document.getElementById('mdp-notice');
            await Promise.race([Promise.all(notice.getAnimations().map((animation) => animation.finished)),
                                new Promise((resolve) => setTimeout(resolve, 1000))]);
            const style = getComputedStyle(notice);
            const box = notice.getBoundingClientRect();
            return [!notice.hidden && style.display !== 'none' && style.visibility !== 'hidden'
                        && Number(style.opacity) === 1 && box.width > 0 && box.height > 0 && box.top >= 0,
                    getComputedStyle(notice, '::before').content];
            """) as? [Any]
        let parts = try #require(result)
        return (try #require(parts[0] as? Bool), try #require(parts[1] as? String))
    }

    /// A document that is not valid UTF-8 says so on the page when its window shows it, as well as
    /// in the subtitle.
    @Test func aDocumentThatIsNotUTF8ShowsItsNoticeWhenTheWindowShows() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        try Data(Array("# Not UTF-8\n\n".utf8) + [0xFF] + Array("\n".utf8)).write(to: fixture.file)
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        try drawAsIfOnScreen(controller.page.webView)
        #expect(await showOffScreen(controller))
        #expect(controller.window?.subtitle == "Not valid UTF-8")
        let notice = try await Self.shownNotice(controller)
        #expect(notice.visible)
        #expect(notice.words == "\"\(DocumentSession.Notice.notUTF8)\"")
        #expect(fixture.announced.items == [DocumentSession.Notice.notUTF8])
    }

    /// A file removed before the page is first shown: the window shows the last version read and
    /// says on the page that the file was removed.
    @Test func aFileRemovedBeforeTheFirstRenderShowsItsNoticeWhenTheWindowShows() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let loaded = try DocumentLoader.load(fixture.file)
        try FileManager.default.removeItem(at: fixture.file)
        // The watcher reports the removal as soon as it starts, so the session knows of it before
        // the page reports ready (a turn of the main actor against a round trip to a new process).
        var environment = fixture.environment
        environment.makeWatcher = { url, onEvent in
            onEvent(.removed)
            return FileWatcher(url: url, queue: .main, onEvent: onEvent)
        }
        requirePageSlot()
        let controller = DocumentWindowController(
            url: fixture.file, loaded: loaded, services: fixture.services, environment: environment,
            findPasteboard: fixture.findPasteboard, announce: { _ in }, beep: {}, opener: fixture.opener,
            autosaves: false, otherWindows: { [] }, documentWindows: { [] })
        defer { controller.stop(); controller.window?.orderOut(nil) }
        try drawAsIfOnScreen(controller.page.webView)
        #expect(await eventually { controller.session.isFileMissing })
        #expect(!controller.session.hasRendered)
        #expect(await showOffScreen(controller))
        #expect(controller.session.isFileMissing)
        let notice = try await Self.shownNotice(controller)
        #expect(notice.visible)
        #expect(notice.words == "\"\(DocumentSession.Notice.removed)\"")
    }
}

// MARK: - Layout, failure and the page behind the window

/// Polls `condition` every 20 ms for up to `timeout`; for state WebKit changes without telling us.
@MainActor func eventually(timeout: Duration = .seconds(15), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return true
}

/// `eventually` for a condition that must itself wait (a script's answer, say); a condition that
/// throws counts as not yet true.
@MainActor func eventuallyAsync(timeout: Duration = .seconds(15), _ condition: () async throws -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while (try? await condition()) != true {
        guard ContinuousClock.now < deadline else { return false }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return true
}

/// Puts the window on screen far away, so WebKit lays the page out and draws it, and waits until
/// the page has been revealed.
@MainActor func showOffScreen(_ controller: DocumentWindowController) async -> Bool {
    guard let window = controller.window else { return false }
    orderInOffScreen(window)
    let page = controller.page
    return await eventually { controller.page === page && page.webView.alphaValue == 1 }
}

@MainActor func subviews(of view: NSView) -> [NSView] {
    view.subviews + view.subviews.flatMap { subviews(of: $0) }
}

/// Paragraphs enough to scroll, under several headings.
private let longDocument = (0..<6).map { section in
    "# Section \(section)\n\n" + (0..<40).map { "Paragraph \(section).\($0) with enough words to fill a line or so." }
        .joined(separator: "\n\n")
}.joined(separator: "\n\n") + "\n"

@MainActor @Suite(.webPages) struct DocumentWindowBehaviourTests {
    @Test func firstLaunchCentresTheWindowAndWidensTheSidebar() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let window = try #require(controller.window)
        if let screen = window.screen ?? NSScreen.main {
            #expect(abs(window.frame.midX - screen.visibleFrame.midX) <= 1)
        }
        window.layoutIfNeeded()
        let split = try #require(window.contentViewController as? NSSplitViewController)
        #expect(split.splitViewItems[0].viewController.view.frame.width == DocumentWindowController.initialSidebarWidth)
        #expect(DocumentWindowController.initialSidebarWidth == 220)
        #expect(DocumentWindowController.sidebarAutosaveName == "MarkdownDocument.sidebar")
    }

    @Test func progressIsHiddenWithoutTasks() throws {
        let fixture = try WindowFixture("# Notes\n\nNo tasks here.\n")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let item = try #require(controller.window?.toolbar?.items.first { $0.itemIdentifier == DocumentWindowController.progressItem })
        #expect(item.view?.isHidden == true)

        let withTasks = try WindowFixture()
        defer { withTasks.cleanUp() }
        let other = try withTasks.makeController()
        defer { other.stop() }
        let shown = try #require(other.window?.toolbar?.items.first { $0.itemIdentifier == DocumentWindowController.progressItem })
        #expect(shown.view?.isHidden == false)
    }

    /// Commands that act on the page do nothing before its first render and on the failure screen,
    /// so they are not enabled then: Next and Previous Heading, Top and Bottom, Find Next and
    /// Previous, Print, Export as PDF and Load Remote Images.
    @Test func pageCommandsAreEnabledOnlyWithALivePage() async throws {
        let fixture = try WindowFixture("# One\n\nsome text\n\n# Two\n\n# Three\n\n![pic](https://example.com/a.png)\n")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        controller.searchField?.stringValue = "text"
        let actions: [Selector] = [
            #selector(DocumentWindowController.nextHeading(_:)), #selector(DocumentWindowController.previousHeading(_:)),
            #selector(DocumentWindowController.scrollToTop(_:)), #selector(DocumentWindowController.scrollToBottom(_:)),
            #selector(DocumentWindowController.findNextMatch(_:)), #selector(DocumentWindowController.findPreviousMatch(_:)),
            #selector(DocumentWindowController.printDocument(_:)), #selector(DocumentWindowController.exportAsPDF(_:)),
            #selector(DocumentWindowController.loadRemoteImages(_:)),
        ]
        func enabled(_ action: Selector) -> Bool {
            controller.validateMenuItem(NSMenuItem(title: "", action: action, keyEquivalent: ""))
        }
        #expect(!controller.session.hasRendered)
        for action in actions { #expect(!enabled(action), "before the first render: \(action)") }

        #expect(await eventually { controller.session.hasRendered })
        // Between headings, so both Next and Previous Heading have somewhere to go.
        controller.page.onMessage?(.scroll(position: SavedPosition(line: 5, offset: 0), heading: 1))
        for action in actions { #expect(enabled(action), "rendered: \(action)") }

        for _ in 0...DocumentWindowController.rebuildLimit { controller.page.onTerminate?() }
        for action in actions { #expect(!enabled(action), "on the failure screen: \(action)") }
    }

    @Test func showsAFailureAfterTheRebuildLimitAndCanTryAgain() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let window = try #require(controller.window)
        let contentView = try #require(window.contentView)

        for _ in 0...DocumentWindowController.rebuildLimit { controller.page.onTerminate?() }

        let labels = subviews(of: contentView).compactMap { $0 as? NSTextField }.map(\.stringValue)
        #expect(labels.contains("This document could not be displayed."))
        let button = try #require(subviews(of: contentView).compactMap { $0 as? NSButton }.first { $0.title == "Try Again" })
        #expect(!controller.page.webView.isDescendant(of: contentView))

        let failedPage = controller.page
        button.performClick(nil)
        #expect(controller.page !== failedPage)
        #expect(controller.page.webView.isDescendant(of: contentView))
        #expect(!subviews(of: contentView).contains { ($0 as? NSButton)?.title == "Try Again" })
    }

    /// Lines that go down: the page refuses such a patch.
    private static let unsoundPatch = PagePatch(
        keep: 0, remove: 0, insert: ["<p>a</p>", "<p>b</p>"], lines: [3, 1], firstTasks: [0, 0], firstHeadings: [0, 0])

    /// A page that refused an update no longer shows what the session thinks it does, so it is
    /// rebuilt from the file, as one whose web content process ended is.
    @Test func aPageThatRefusesAnUpdateIsRebuilt() async throws {
        let fixture = try WindowFixture("Some words\n")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        #expect(await eventually { controller.session.hasRendered })
        let refusing = controller.page
        refusing.apply(Self.unsoundPatch)
        #expect(await eventually { controller.page !== refusing && controller.session.hasRendered })
        let text = try await controller.page.evaluateForTesting("return document.getElementById('doc').textContent") as? String
        #expect(text?.contains("Some words") == true)
    }

    /// A document whose every render is refused ends at the failure message, not at a blank page.
    @Test func refusedUpdatesEndInAFailureThatCanBeTriedAgain() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let contentView = try #require(controller.window?.contentView)
        func showsFailure() -> Bool {
            subviews(of: contentView).contains { ($0 as? NSButton)?.title == "Try Again" }
        }
        for _ in 0..<DocumentWindowController.rebuildLimit {
            try #require(await eventually { controller.session.hasRendered })
            let refusing = controller.page
            refusing.apply(Self.unsoundPatch)
            try #require(await eventually { controller.page !== refusing })
            #expect(!showsFailure())
        }
        try #require(await eventually { controller.session.hasRendered })
        controller.page.apply(Self.unsoundPatch)
        #expect(await eventually { showsFailure() })
    }

    @Test func serverFollowsAMovedFile() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let elsewhere = fixture.folder.appending(path: "elsewhere", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try Data("not really a picture".utf8).write(to: elsewhere.appending(path: "pic.png"))
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let image = try #require(URL(string: "mdpreview-app://doc/image/local?p=pic.png"))

        #expect(await controller.server.respond(to: image).status == 404)
        let moved = elsewhere.appending(path: "doc.md")
        try FileManager.default.moveItem(at: fixture.file, to: moved)
        controller.fileMoved(to: moved)
        #expect(controller.session.url == moved)
        #expect(await controller.server.respond(to: image).status == 200)
    }

    @Test func rebuildKeepsTheRemoteImageAllowanceAndThePosition() async throws {
        let fixture = try WindowFixture(longDocument)
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))

        _ = try await controller.page.evaluateForTesting("scrollTo(0, 3000); return scrollY")
        let file = fixture.file
        #expect(await eventually { (fixture.services.positions.position(for: file)?.line ?? 0) > 1 })
        controller.page.onMessage?(.loadRemoteImages)
        #expect(controller.inputs.allowsRemoteImages.withLock { $0 })

        let oldPage = controller.page
        oldPage.onTerminate?()
        #expect(controller.session.allowsRemoteImages)
        #expect(controller.inputs.allowsRemoteImages.withLock { $0 })
        #expect(controller.page !== oldPage)
        #expect(await eventually { controller.page.webView.alphaValue == 1 })
        let scrolled = try await controller.page.evaluateForTesting("return scrollY") as? Double
        #expect((scrolled ?? 0) > 2000, "restored to \(String(describing: scrolled))")
    }

    @Test func pickingAHeadingScrollsToItAndFocusesThePage() async throws {
        let fixture = try WindowFixture(longDocument)
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        let window = try #require(controller.window)
        window.makeFirstResponder(nil)

        controller.sidebar.onSelectHeading?(3, true)
        #expect(window.firstResponder === controller.page.webView)
        #expect(await eventually { controller.session.currentHeading == 3 })

        // From the keyboard, the sidebar keeps the focus.
        window.makeFirstResponder(nil)
        controller.sidebar.onSelectHeading?(1, false)
        #expect(window.firstResponder !== controller.page.webView)
        #expect(await eventually { controller.session.currentHeading == 1 })
    }

    /// Going to a heading is a jump, so the page's report straight after it already names the new
    /// heading: a second Next Heading pressed as soon as the first has been reported goes on to the
    /// heading after, rather than aiming at the same one again (as it did while the jump scrolled
    /// smoothly and the first report still named the heading it started from).
    @Test func twoNextHeadingsInARowLandOnTheSecondNextHeading() async throws {
        let fixture = try WindowFixture(longDocument)
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        #expect(await eventually { controller.session.currentHeading == 0 })

        var scrollReports = 0
        let forward = controller.page.onMessage
        controller.page.onMessage = { message in
            forward?(message)
            if case .scroll = message { scrollReports += 1 }
        }

        controller.nextHeading(nil)
        #expect(await eventually { scrollReports >= 1 })
        controller.nextHeading(nil)
        #expect(await eventually(timeout: .seconds(5)) { controller.session.currentHeading == 2 })
        try await Task.sleep(for: .milliseconds(500))
        #expect(controller.session.currentHeading == 2)
    }

    @Test func returnAndShiftReturnFindForwardsAndBackwards() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        var calls: [(String, Bool)] = []
        controller.findInPage = { _, text, backwards in
            calls.append((text, backwards))
            return true
        }
        let newline = #selector(NSResponder.insertNewline(_:))
        #expect(controller.searchCommand(newline, text: "task", modifiers: []))
        #expect(controller.searchCommand(newline, text: "task", modifiers: [.shift]))
        #expect(!controller.searchCommand(#selector(NSResponder.insertTab(_:)), text: "task", modifiers: []))
        #expect(controller.searchCommand(newline, text: "", modifiers: []))
        #expect(await eventually { calls.count >= 2 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(calls.map(\.0) == ["task", "task"])
        #expect(calls.map(\.1) == [false, true])
    }

    /// Reopening in a theme whose metrics differ from base.css's fallbacks lands on the paragraph
    /// that was at the top, not wherever the fallback layout put that position.
    @Test func reopeningInAnotherThemeLandsOnTheSameParagraph() async throws {
        // Paragraph k starts on line 2k + 1.
        let text = (0..<600).map { "Paragraph \($0) " + String(repeating: "words ", count: 12) }
            .joined(separator: "\n\n") + "\n"
        let fixture = try WindowFixture(text)
        defer { fixture.cleanUp() }
        fixture.services.settings.themeID = "builtin:reading"
        fixture.services.positions.save(SavedPosition(line: 601, offset: 0), for: fixture.file)

        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        let top = try await controller.page.evaluateForTesting("""
            const p = Array.from(document.querySelectorAll('#doc p')).find(p => p.textContent.startsWith('Paragraph 300 '));
            return p.getBoundingClientRect().top;
            """) as? Double
        #expect(abs(top ?? 1_000) <= 1, "Paragraph 300 at \(String(describing: top))")
    }

    /// A magnified page (pinch or smart zoom) still reports where it is, and keeps its place: the
    /// page's script measures from the top of what is shown (`scrollY` and client rectangles follow
    /// the magnified view), so the session's position and heading follow the scroll, a theme change
    /// keeps the paragraph at the top, and a heading jump is tracked.
    @Test func aMagnifiedPageReportsAndKeepsItsPlace() async throws {
        let fixture = try WindowFixture(longDocument)
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        controller.page.webView.magnification = 2
        let file = fixture.file
        _ = try await controller.page.evaluateForTesting("scrollTo(0, 3000); return scrollY")
        #expect(await eventually { (fixture.services.positions.position(for: file)?.line ?? 0) > 100 })
        #expect(await eventually { controller.session.currentHeading == 1 })

        // The paragraph at the top of what is shown, and how far its top is above it.
        let topParagraph = """
            const p = Array.from(document.querySelectorAll('#doc p')).find(p => p.getBoundingClientRect().bottom > 0);
            return [p.textContent, p.getBoundingClientRect().top];
            """
        let before = try await controller.page.evaluateForTesting(topParagraph) as? [Any]
        let paragraph = before?.first as? String
        let top = before?.last as? Double
        let heightBefore = try await controller.page.evaluateForTesting(
            "return document.documentElement.scrollHeight") as? Double
        fixture.services.settings.themeID = "builtin:reading"
        #expect(await eventually { controller.session.shownThemeID == "builtin:reading" })
        // The new theme has laid the page out afresh (Reading's metrics make it taller).
        #expect(await eventuallyAsync(timeout: .seconds(5)) {
            try await controller.page.evaluateForTesting("return document.documentElement.scrollHeight") as? Double
                != heightBefore
        })
        // Still at that paragraph, within a pixel or two (as unmagnified: the place is kept by line
        // and offset, and the offset is rounded).
        var after: [Any]?
        #expect(await eventuallyAsync(timeout: .seconds(5)) {
            after = try await controller.page.evaluateForTesting(topParagraph) as? [Any]
            guard let now = after?.last as? Double, let top else { return false }
            return after?.first as? String == paragraph && abs(now - top) <= 2
        }, "was \(String(describing: before)), now \(String(describing: after))")
        #expect(controller.page.webView.magnification == 2)

        controller.session.scrollToHeading(3)
        #expect(await eventually { controller.session.currentHeading == 3 })
        // At the top of what is shown, magnified (the session names the heading as it asks for it).
        var headingTop: Double?
        #expect(await eventuallyAsync(timeout: .seconds(5)) {
            headingTop = try await controller.page.evaluateForTesting(
                "return document.querySelectorAll('#doc h1')[3].getBoundingClientRect().top") as? Double
            return (0...60).contains(headingTop ?? -1)
        }, "heading at \(String(describing: headingTop))")
        #expect(controller.page.webView.magnification == 2)
    }

    /// Jump to Selection centres the selection in what is shown, magnified or not.
    @Test func jumpToSelectionCentresInAMagnifiedPage() async throws {
        let fixture = try WindowFixture(longDocument)
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        controller.page.webView.magnification = 2
        _ = try await controller.page.evaluateForTesting("""
            const p = Array.from(document.querySelectorAll('#doc p')).find(p => p.textContent.startsWith('Paragraph 4.20 '));
            const range = document.createRange();
            range.selectNodeContents(p.firstChild);
            getSelection().removeAllRanges();
            getSelection().addRange(range);
            """)
        #expect(await controller.page.revealSelection())
        let offCentre = try await controller.page.evaluateForTesting("""
            const rect = getSelection().getRangeAt(0).getBoundingClientRect();
            return Math.abs((rect.top + rect.bottom) / 2 - innerHeight / 2);
            """) as? Double
        #expect((offCentre ?? 1_000) <= 2, "off centre by \(String(describing: offCentre))")
    }

    /// A document left at the very top reopens at the very top, its top padding intact.
    @Test func aDocumentLeftAtTheTopReopensAtTheTop() async throws {
        let fixture = try WindowFixture(longDocument)
        defer { fixture.cleanUp() }
        let file = fixture.file
        do {
            let controller = try fixture.makeController()
            defer { controller.stop(); controller.window?.orderOut(nil) }
            #expect(await showOffScreen(controller))
            _ = try await controller.page.evaluateForTesting("scrollTo(0, 2000); return scrollY")
            #expect(await eventually { (fixture.services.positions.position(for: file)?.line ?? 0) > 1 })
            _ = try await controller.page.evaluateForTesting("scrollTo(0, 0); return scrollY")
            #expect(await eventually { fixture.services.positions.position(for: file)?.line == 1 })
        }
        let saved = fixture.services.positions.position(for: file)
        #expect((saved?.offset ?? 0) < 0, "saved \(String(describing: saved))")

        let reopened = try fixture.makeController()
        defer { reopened.stop(); reopened.window?.orderOut(nil) }
        #expect(await showOffScreen(reopened))
        let scrolled = try await reopened.page.evaluateForTesting("return scrollY") as? Double
        #expect(scrolled == 0)
    }
}

// MARK: - Find: the shared find pasteboard, the match count and Jump to Selection

/// Every pasteboard here is a named one of the test's own, released afterwards: the real find
/// pasteboard is shared with every app on the Mac and is never read or written by a test.
@MainActor @Suite(.webPages) struct DocumentWindowFindTests {
    /// Find Next with no match, Use Selection for Find and Jump to Selection with nothing selected
    /// beep through the window's injected `beep`, which tests record: no test plays a sound.
    @Test func failedSearchesBeepThroughTheInjectedSound() async throws {
        let fixture = try WindowFixture("# Title\n\nSome words here.\n")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        controller.findInPage = { _, _, _ in false }
        controller.searchField?.stringValue = "absent"
        controller.findNextMatch(nil)
        #expect(await eventually { fixture.beeps == 1 })
        controller.useSelectionForFind(nil)
        #expect(await eventually { fixture.beeps == 2 })
        controller.centerSelectionInVisibleArea(nil)
        #expect(await eventually { fixture.beeps == 3 })
    }

    static func withPasteboard(_ body: (NSPasteboard) throws -> Void) rethrows {
        let pasteboard = NSPasteboard(name: .init("mdPreview.test.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        try body(pasteboard)
    }

    static func put(_ text: String, on pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    @Test func findPasteboardTakesTheFirstLineOnly() {
        Self.withPasteboard { pasteboard in
            for text in ["alpha\nbeta", "alpha\r\nbeta", "alpha\rbeta", "alpha\u{2028}beta", "alpha\u{2029}beta",
                         "alpha\u{85}beta"]
            {
                Self.put(text, on: pasteboard)
                #expect(FindPasteboard.searchString(from: pasteboard) == "alpha", "\(text.debugDescription)")
            }
            Self.put("\nbeta", on: pasteboard)
            #expect(FindPasteboard.searchString(from: pasteboard) == nil, "an empty first line is nothing to find")
        }
    }

    @Test func findPasteboardCapsAtOneThousandCharacters() {
        Self.withPasteboard { pasteboard in
            let megabyte = String(repeating: "abcdefgh", count: 131_072)
            Self.put(megabyte, on: pasteboard)
            let taken = FindPasteboard.searchString(from: pasteboard)
            #expect(taken?.count == 1_000)
            #expect(taken.map { megabyte.hasPrefix($0) } == true)
            // Characters, not bytes or code units: an accented letter or an emoji is one.
            Self.put(String(repeating: "é👍🏽", count: 1_000), on: pasteboard)
            #expect(FindPasteboard.searchString(from: pasteboard)?.count == 1_000)
        }
    }

    @Test func findPasteboardWithNoStringGivesNothing() {
        Self.withPasteboard { pasteboard in
            #expect(FindPasteboard.searchString(from: pasteboard) == nil, "an empty pasteboard")
            pasteboard.clearContents()
            pasteboard.setData(HarnessNetwork.png, forType: .png)
            #expect(FindPasteboard.searchString(from: pasteboard) == nil, "only an image")
            Self.put("", on: pasteboard)
            #expect(FindPasteboard.searchString(from: pasteboard) == nil, "an empty string")
        }
    }

    /// Text another app put there is outside text: control and bidirectional characters go before it
    /// reaches the search field.
    @Test func findPasteboardTextIsNeutralised() {
        Self.withPasteboard { pasteboard in
            Self.put("a\u{202E}b\u{7}c\u{1B}[31md\u{200F}", on: pasteboard)
            #expect(FindPasteboard.searchString(from: pasteboard) == "abc[31md")
            Self.put("\u{202E}\u{7}", on: pasteboard)
            #expect(FindPasteboard.searchString(from: pasteboard) == nil)
        }
    }

    @Test func writingTheFindPasteboardLeavesOnlyTheString() {
        Self.withPasteboard { pasteboard in
            pasteboard.clearContents()
            pasteboard.setData(HarnessNetwork.png, forType: .png)
            FindPasteboard.write("needle", to: pasteboard)
            #expect(pasteboard.string(forType: .string) == "needle")
            #expect(pasteboard.data(forType: .png) == nil)
        }
    }

    @Test func findStatusWording() {
        #expect(FindStatus.text(count: 0, query: "") == "")
        #expect(FindStatus.text(count: 3, query: "") == "")
        #expect(FindStatus.text(count: 0, query: "x") == "Not found")
        #expect(FindStatus.text(count: 1, query: "x") == "1 match")
        #expect(FindStatus.text(count: 2, query: "x") == "2 matches")
        #expect(FindStatus.text(count: 12, query: "x") == "12 matches")
        #expect(FindStatus.text(count: 1_000, query: "x") == "1,000 matches")
        #expect(FindStatus.text(count: 1_001, query: "x") == "1,000+ matches", "past the limit counting stops")
        #expect(FindStatus.text(count: nil, query: "x") == "", "a count that could not be made shows nothing")
    }

    @Test func useSelectionForFindWritesTheFindPasteboard() async throws {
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
        controller.useSelectionForFind(nil)
        #expect(await eventually { fixture.findPasteboard.string(forType: .string) == "selectable" })
        #expect(controller.searchText == "selectable")
        #expect(await eventually { controller.findStatusText == "1 match" })
    }

    /// A search made in another app (or another window) is offered when the window becomes key, but
    /// only when the find pasteboard has changed: text typed in the field is not overwritten by
    /// the same old search each time the window comes forward.
    @Test func theWindowTakesANewSearchWhenItBecomesKey() async throws {
        let fixture = try WindowFixture("# Title\n\nalpha beta beta\n")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        let becameKey = Notification(name: NSWindow.didBecomeKeyNotification)

        Self.put("beta\nsecond line", on: fixture.findPasteboard)
        controller.windowDidBecomeKey(becameKey)
        #expect(controller.searchText == "beta")
        #expect(await eventually { controller.findStatusText == "2 matches" })

        controller.searchField?.stringValue = "typed"
        controller.windowDidBecomeKey(becameKey)
        #expect(controller.searchText == "typed", "the same search is not taken twice")

        Self.put("alpha", on: fixture.findPasteboard)
        controller.focusSearch(nil)
        #expect(controller.searchText == "alpha", "Find… takes a new search too")
    }

    @Test func findNextWithAnEmptyFieldUsesTheFindPasteboard() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        var calls: [(String, Bool)] = []
        controller.findInPage = { _, text, backwards in
            calls.append((text, backwards))
            return true
        }
        let findNext = NSMenuItem(title: "Find Next", action: #selector(DocumentWindowController.findNextMatch(_:)),
                                  keyEquivalent: "g")
        #expect(!controller.validateMenuItem(findNext), "nothing to find anywhere")

        Self.put("task", on: fixture.findPasteboard)
        // Seen already (say the window was key when the other app wrote it), then emptied by the reader.
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        controller.searchField?.stringValue = ""
        #expect(controller.validateMenuItem(findNext))
        controller.findNextMatch(nil)
        #expect(controller.searchText == "task")
        #expect(await eventually { calls.count == 1 })
        #expect(calls.first?.0 == "task")
        #expect(calls.first?.1 == false)
    }

    /// Committing a search shares it with other apps, as Safari and TextEdit do.
    @Test func committingASearchWritesTheFindPasteboard() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        controller.findInPage = { _, _, _ in true }
        controller.countInPage = { _, _ in 1 }
        #expect(controller.searchCommand(#selector(NSResponder.insertNewline(_:)), text: "task", modifiers: []))
        #expect(fixture.findPasteboard.string(forType: .string) == "task")
        let change = fixture.findPasteboard.changeCount
        #expect(controller.searchCommand(#selector(NSResponder.insertNewline(_:)), text: "task", modifiers: [.shift]))
        #expect(fixture.findPasteboard.changeCount == change, "the same search is not written again")
    }

    /// The count beside the field follows the field; it is empty when the field is.
    @Test func theMatchCountShowsBesideTheField() async throws {
        let fixture = try WindowFixture("# List\n\n- [ ] one task\n- [x] another Task\n")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        let field = try #require(controller.searchField)
        field.stringValue = "task"
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        #expect(await eventually { controller.findStatusText == "2 matches" })
        field.stringValue = "nowhere"
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        #expect(await eventually { controller.findStatusText == "Not found" })
        field.stringValue = ""
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        #expect(controller.findStatusText == "")
    }

    /// Typing counts once, after the last keystroke, not once per keystroke. The wait is injected,
    /// so the test uses no real time.
    @Test func countingWaitsForTheLastKeystroke() async throws {
        let fixture = try WindowFixture("# List\n\nalpha beta\n")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        var waiting: [CheckedContinuation<Void, Never>] = []
        controller.waitBeforeCount = { delay in
            #expect(delay == DocumentWindowController.countDelay)
            await withCheckedContinuation { waiting.append($0) }
        }
        var counted: [String] = []
        controller.countInPage = { _, text in
            counted.append(text)
            return 1
        }
        let field = try #require(controller.searchField)
        for text in ["b", "be", "bet"] {
            field.stringValue = text
            controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        }
        #expect(await eventually { waiting.count == 3 })
        for continuation in waiting { continuation.resume() }
        #expect(await eventually { controller.findStatusText == "1 match" })
        // The two earlier waits were cancelled before they were released, so they never count.
        #expect(counted == ["bet"])

        // A committed search counts at once, without the wait.
        waiting = []
        #expect(controller.searchCommand(#selector(NSResponder.insertNewline(_:)), text: "bet", modifiers: []))
        #expect(await eventually { counted.count == 2 })
        #expect(waiting.isEmpty)
    }

    /// A search taken before the page has loaded (say from Safari, as the window opens) shows no
    /// count, not "Not found", and the right count once the page has its content.
    @Test func aCountBeforeThePageIsReadyShowsNothingThenTheRightNumber() async throws {
        let fixture = try WindowFixture("# List\n\nbeta and beta\n")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        let field = try #require(controller.searchField)
        field.stringValue = "beta"
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        #expect(controller.findStatusText == "")
        #expect(!controller.page.isReady)
        #expect(await showOffScreen(controller))
        #expect(await eventually { controller.findStatusText == "2 matches" })
    }

    /// A reload from disk that adds a match updates the count, as does a rebuilt page.
    @Test func theCountFollowsTheDocument() async throws {
        let fixture = try WindowFixture("# List\n\nbeta and beta\n")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        let field = try #require(controller.searchField)
        field.stringValue = "beta"
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        #expect(await eventually { controller.findStatusText == "2 matches" })
        try Data("# List\n\nbeta and beta\n\nand beta again\n".utf8).write(to: fixture.file)
        #expect(await eventually { controller.findStatusText == "3 matches" })
    }

    @Test func aFailedCountShowsNothing() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        controller.findInPage = { _, _, _ in true }
        controller.countInPage = { _, _ in 2 }
        controller.searchField?.stringValue = "task"
        #expect(controller.searchCommand(#selector(NSResponder.insertNewline(_:)), text: "task", modifiers: []))
        #expect(await eventually { controller.findStatusText == "2 matches" })
        controller.countInPage = { _, _ in nil }
        #expect(controller.searchCommand(#selector(NSResponder.insertNewline(_:)), text: "task", modifiers: []))
        #expect(await eventually { controller.findStatusText == "" })
    }

    /// Clearing the field lets the page drop the text it folded for counting.
    @Test func clearingTheFieldReleasesTheCountsText() async throws {
        let fixture = try WindowFixture("# List\n\nbeta and beta\n")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        let field = try #require(controller.searchField)
        field.stringValue = "beta"
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        #expect(await eventually { controller.findStatusText == "2 matches" })
        #expect(await controller.page.countCacheSizeForTesting() > 0)
        field.stringValue = ""
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        #expect(await eventuallyAsync { await controller.page.countCacheSizeForTesting() == 0 })
    }

    /// A window closing with a count still waiting never starts it: the page receives no count
    /// and keeps nothing for one. Checked through the real page, after the cancelled wait has
    /// returned, with a page round trip behind it.
    @Test func closingWithACountPendingStartsNoCount() async throws {
        let fixture = try WindowFixture("# List\n\nbeta\n")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        try await controller.page.evaluateInCountWorldForTesting(DocumentPageTests.installCountHooks + "hooks.release();")
        var waiting: [CheckedContinuation<Void, Never>] = []
        var waitsReturned = 0
        controller.waitBeforeCount = { _ in
            await withCheckedContinuation { waiting.append($0) }
            waitsReturned += 1
        }
        let field = try #require(controller.searchField)
        field.stringValue = "beta"
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        #expect(await eventually { waiting.count == 1 })
        controller.stop()
        for continuation in waiting { continuation.resume() }
        // The wait returned, and the count task went on (or not) in the same turn; any count it
        // asked for would reach the page before this script.
        #expect(await eventually { waitsReturned == 1 })
        let arrivals = try await controller.page.evaluateInCountWorldForTesting(
            "return globalThis.mdpFindState.hooks.arrivals") as? Int
        #expect(arrivals == 0)
        #expect(await controller.page.countCacheSizeForTesting() == 0)
        #expect(controller.findStatusText == "")
    }

    /// Clearing the field while the page is still folding the text for a count leaves nothing
    /// behind: the fold is abandoned and its result is not kept, and no count is shown.
    @Test func clearingTheFieldDuringAFoldKeepsNothing() async throws {
        let text = (0..<400).map { "Paragraph \($0) with several words in it" }.joined(separator: "\n\n")
        let fixture = try WindowFixture("# List\n\n" + text + "\n")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        controller.page.countChunk = 1_000
        try await controller.page.evaluateInCountWorldForTesting(DocumentPageTests.installCountHooks)
        let field = try #require(controller.searchField)
        field.stringValue = "w"
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        #expect(await eventuallyAsync { try await DocumentPageTests.countHook(controller.page, "pauses") >= 1 })
        field.stringValue = ""
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        #expect(await eventuallyAsync {
            try await controller.page.evaluateInCountWorldForTesting("return globalThis.mdpFindState.releases || 0")
                as? Int == 1
        })
        try await controller.page.evaluateInCountWorldForTesting("globalThis.mdpFindState.hooks.release()")
        #expect(await eventuallyAsync { try await DocumentPageTests.countHook(controller.page, "settled") >= 1 })
        #expect(await controller.page.countCacheSizeForTesting() == 0)
        #expect(controller.findStatusText == "")
    }

    /// The remote-images bar is announced when it appears, and a reload from disk that leaves its
    /// count as it was announces nothing.
    @Test func aReloadWithTheSameRemoteImageCountAnnouncesNothing() async throws {
        let fixture = try WindowFixture("# Pictures\n\n![a](https://example.com/a.png)\n")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        #expect(await eventually { fixture.announced.items == [DocumentPage.remoteImageText(count: 1)] })
        try Data("# Pictures\n\n![a](https://example.com/a.png)\n\nMore text\n".utf8).write(to: fixture.file)
        #expect(await eventuallyAsync {
            (try await controller.page.evaluateForTesting("return document.getElementById('doc').innerText") as? String)?
                .contains("More text") == true
        })
        #expect(fixture.announced.items == [DocumentPage.remoteImageText(count: 1)])
    }

    /// Jump to Selection reaches the window controller from the page: the web view's own version
    /// is hidden, so the menu item and Command-J are the controller's (the Find field's editor still
    /// answers for its own text while it has the focus).
    @Test func jumpToSelectionReachesTheWindowControllerFromThePage() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let action = #selector(NSResponder.centerSelectionInVisibleArea(_:))
        #expect(!controller.page.webView.responds(to: action))
        #expect(controller.responds(to: action))
        // The first responder from the page up that answers it, as when the page has the focus.
        var responder: NSResponder? = controller.page.webView
        while let current = responder, !current.responds(to: action) { responder = current.nextResponder }
        #expect(responder === controller)
    }

    @Test func jumpToSelectionBringsTheSelectionBackIntoView() async throws {
        let text = (0..<200).map { "Paragraph \($0) with enough words to fill a line or so." }.joined(separator: "\n\n")
        let fixture = try WindowFixture(text + "\n")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        _ = try await controller.page.evaluateForTesting("""
            const p = Array.from(document.querySelectorAll('#doc p')).find(p => p.textContent.startsWith('Paragraph 100 '));
            const range = document.createRange();
            range.selectNodeContents(p);
            getSelection().removeAllRanges();
            getSelection().addRange(range);
            scrollTo(0, 0);
            """)
        controller.centerSelectionInVisibleArea(nil)
        let middle = """
            const rect = getSelection().getRangeAt(0).getBoundingClientRect();
            return Math.abs((rect.top + rect.bottom) / 2 - innerHeight / 2) < 2;
            """
        var centred = false
        for _ in 0..<250 where !centred {
            centred = try await controller.page.evaluateForTesting(middle) as? Bool ?? false
            if !centred { try await Task.sleep(for: .milliseconds(20)) }
        }
        #expect(centred)
    }
}

// MARK: - Printing, export and Reduce Motion

/// None of these shows a panel or prints: they build the panel, print info or operation and look
/// at it.
@MainActor @Suite(.webPages) struct DocumentWindowPrintingTests {
    @Test func exportStartsInTheDocumentsFolder() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let panel = controller.makeExportPanel()
        let folder = try #require(panel.directoryURL)
        #expect(folder.resolvingSymlinksInPath().standardizedFileURL.path
            == fixture.folder.resolvingSymlinksInPath().standardizedFileURL.path)
        #expect(panel.nameFieldStringValue == "doc.pdf")
        #expect(panel.allowedContentTypes == [.pdf])
    }

    /// A document whose folder has gone (moved or deleted while open) leaves the panel where the
    /// system would start it, rather than pointing it at a folder that is not there.
    @Test func exportWithoutTheDocumentsFolderStartsWhereTheSystemWould() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let inner = fixture.folder.appending(path: "inner", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        let file = inner.appending(path: "gone.md")
        try Data("# Gone\n".utf8).write(to: file)
        let controller = try fixture.makeController(for: file)
        defer { controller.stop() }
        try FileManager.default.removeItem(at: inner)
        let panel = controller.makeExportPanel()
        #expect(panel.directoryURL?.resolvingSymlinksInPath().standardizedFileURL.path
            != inner.resolvingSymlinksInPath().standardizedFileURL.path)
        #expect(panel.nameFieldStringValue == "gone.pdf")
    }

    /// macOS's standard page header and footer are turned off: WebKit's print view lets the page's
    /// text run into the place AppKit draws them (see `makePrintInfo()`).
    @Test func printInfoTurnsOffTheHeaderAndFooter() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let sharedBefore = NSPrintInfo.shared.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] as? Bool
        let info = controller.makePrintInfo()
        #expect(info.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] as? Bool == false)
        // A copy: the app-wide print info is not changed behind Page Setup's back.
        #expect(info !== NSPrintInfo.shared)
        #expect(NSPrintInfo.shared.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] as? Bool == sharedBefore)
    }

    /// The job title (which the print panel and the print queue show) is the document's name,
    /// without its extension, and without panels when exporting.
    @Test func printOperationIsTitledWithTheDocument() throws {
        let fixture = try WindowFixture(name: "Weekly notes.md")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let operation = controller.makePrintOperation(with: controller.makePrintInfo(), showPanels: false)
        #expect(operation.jobTitle == "Weekly notes")
        #expect(!operation.showsPrintPanel)
        #expect(!operation.showsProgressPanel)
        #expect(operation.printInfo.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] as? Bool == false)
    }

    /// The title comes from a file name: its control and bidirectional characters are taken out
    /// (a tab or line separator becomes a space), and markup or format characters stay plain text.
    @Test(arguments: [
        ("plain.md", "plain"),
        ("tab\there.md", "tab here"),
        ("bell\u{07}ring.md", "bellring"),
        ("rtl\u{202E}gpj.md", "rtlgpj"),
        ("mark\u{200F}ed.md", "marked"),
        ("line\u{2028}break.md", "line break"),
        ("%@ %n <b>bold<\\b>.md", "%@ %n <b>bold<\\b>"),
        ("\u{07}\u{1B}.md", "Untitled"),
    ])
    func printTitleIsNeutralised(name: String, title: String) {
        let url = URL(fileURLWithPath: "/tmp").appending(path: name)
        #expect(DocumentWindowController.printTitle(for: url) == title)
    }

    @Test func revealDurationRespectsReduceMotion() throws {
        #expect(DocumentWindowController.revealDuration(reduceMotion: true) == 0)
        #expect(DocumentWindowController.revealDuration(reduceMotion: false) == 0.12)

        // The window asks the injected setting, never the real one.
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        for reduces in [true, false] {
            requirePageSlot()
            let controller = DocumentWindowController(
                url: fixture.file, loaded: try DocumentLoader.load(fixture.file), services: fixture.services,
                environment: DocumentSession.Environment(
                    writeClipboard: { _ in }, open: { _, _ in }, reducesMotion: { reduces }),
                findPasteboard: fixture.findPasteboard, announce: { _ in }, beep: {}, opener: fixture.opener,
                autosaves: false,
                otherWindows: { [] }, documentWindows: { [] })
            #expect(controller.revealDuration == (reduces ? 0 : 0.12))
            controller.stop()
        }
    }

    /// The default environment never reads the real Reduce Motion setting; only the live one does.
    @Test func reduceMotionDefaultsToOffOutsideTheApp() {
        let environment = DocumentSession.Environment(writeClipboard: { _ in }, open: { _, _ in })
        #expect(environment.reducesMotion() == false)
    }
}

// MARK: - The Find field's caret keys

@MainActor @Suite(.webPages) struct DocumentWindowFindFieldTests {
    static func key(_ arrow: Int, _ flags: NSEvent.ModifierFlags) -> NSEvent {
        let text = String(UnicodeScalar(arrow)!)
        return NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags.union([.numericPad, .function]), timestamp: 0,
            windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false,
            keyCode: arrow == NSUpArrowFunctionKey ? 126 : 125)!
    }

    /// A `FindField` being edited in a borderless window off screen (never key, never on a display).
    static func editingField(_ text: String) throws -> (FindField, NSWindow, NSTextView) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 60), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let field = FindField(frame: NSRect(x: 10, y: 10, width: 200, height: 22))
        field.stringValue = text
        window.contentView?.addSubview(field)
        orderInOffScreen(window)
        #expect(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        return (field, window, editor)
    }

    /// Command-Up and Command-Down move the caret to the start and end of the field, as in any text
    /// field, instead of reaching Go ▸ Top and Bottom: the window's views see a key equivalent before
    /// the menu bar does (Apple's "Handling Key Events": "If no object in the view hierarchy handles
    /// the key equivalent, NSApp then sends performKeyEquivalent: to the menus in the menu bar").
    @Test func commandUpInTheFindFieldMovesTheCaret() throws {
        let (field, window, editor) = try Self.editingField("hello world")
        defer { window.orderOut(nil) }
        editor.setSelectedRange(NSRange(location: 5, length: 0))
        #expect(field.performKeyEquivalent(with: Self.key(NSUpArrowFunctionKey, .command)))
        #expect(editor.selectedRange() == NSRange(location: 0, length: 0))
        #expect(field.performKeyEquivalent(with: Self.key(NSDownArrowFunctionKey, .command)))
        #expect(editor.selectedRange() == NSRange(location: 11, length: 0))
        // Other keys are not the field's to take: Option-Command-Up (Previous Heading) and a plain Up.
        #expect(!field.performKeyEquivalent(with: Self.key(NSUpArrowFunctionKey, [.command, .option])))
        #expect(!field.performKeyEquivalent(with: Self.key(NSUpArrowFunctionKey, [])))
        #expect(editor.selectedRange() == NSRange(location: 11, length: 0))
    }

    /// Not being edited, the field leaves the keys to the menu, so Command-Up still goes to the top.
    @Test func aFindFieldNotBeingEditedLeavesCommandUpToTheMenu() {
        let field = FindField(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
        field.stringValue = "hello"
        #expect(!field.performKeyEquivalent(with: Self.key(NSUpArrowFunctionKey, .command)))
    }

    /// In the document window, Command-Up given to the window (as the application gives it, before
    /// the menu bar) reaches the toolbar's Find field while it is being edited.
    @Test func commandUpReachesTheToolbarsFindFieldThroughTheWindow() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        let window = try #require(controller.window)
        let field = try #require(controller.searchField)
        field.stringValue = "hello world"
        #expect(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.setSelectedRange(NSRange(location: 11, length: 0))
        #expect(window.performKeyEquivalent(with: Self.key(NSUpArrowFunctionKey, .command)))
        #expect(editor.selectedRange() == NSRange(location: 0, length: 0))
    }
}

// MARK: - Top and Bottom by keyboard from the page

@MainActor @Suite(.webPages) struct DocumentWindowEdgeKeyTests {
    /// Gives a key equivalent to the window and then, if nothing in the window took it, to the menu
    /// bar, as the application does (Apple's "Handling Key Events": "If no object in the view
    /// hierarchy handles the key equivalent, NSApp then sends performKeyEquivalent: to the menus in
    /// the menu bar"). The app's own menu bar, with its Go items aimed at `controller` (in the app
    /// they reach it through the key window, which a test's window never is).
    static func press(_ event: NSEvent, in controller: DocumentWindowController, menu: NSMenu) throws {
        let window = try #require(controller.window)
        guard !window.performKeyEquivalent(with: event) else { return }
        _ = menu.performKeyEquivalent(with: event)
    }

    static func goMenu(for controller: DocumentWindowController, services: AppServices) throws -> NSMenu {
        let menu = AppDelegate(services: services, acknowledgementsURL: nil, documentWindows: { [] }).makeMainMenu()
        let go = try #require(menu.items.first { $0.submenu?.title == "Go" }?.submenu)
        for item in go.items where item.action != nil { item.target = controller }
        return menu
    }

    /// Command-Down (Go ▸ Bottom) pressed while the page has the keyboard is a jump, as choosing
    /// Bottom from the menu is: after a click on a heading in the sidebar (which hands the keyboard
    /// to the page), Back returns from the bottom to that heading. Command-Up (Top) likewise.
    @Test(arguments: [(from: 1, bottom: true, lands: 5), (from: 4, bottom: false, lands: 0)])
    func commandArrowFromThePageIsAJumpBackReturnsFrom(from: Int, bottom: Bool, lands: Int) async throws {
        let fixture = try WindowFixture(longDocument)
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        let window = try #require(controller.window)
        let menu = try Self.goMenu(for: controller, services: fixture.services)

        controller.headingPicked(from, byClick: true)
        #expect(window.firstResponder === controller.page.webView)
        #expect(await eventually { controller.session.currentHeading == from })

        let key = DocumentWindowFindFieldTests.key(bottom ? NSDownArrowFunctionKey : NSUpArrowFunctionKey, .command)
        try Self.press(key, in: controller, menu: menu)
        #expect(await eventually { controller.session.currentHeading == lands })
        #expect(controller.session.canGoBack)

        controller.goBackInDocument(nil)
        #expect(await eventually { controller.session.currentHeading == from })
    }
}
