import AppKit
import Foundation
import Testing
import WebKit

@testable import MDPreviewApp
@testable import MDPreviewCore

@MainActor @Suite struct DocumentWindowControllerTests {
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

    @Test func toolbarHoldsTheItemsInOrder() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let toolbar = try #require(controller.window?.toolbar)
        #expect(toolbar.items.map(\.itemIdentifier) == [
            .toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace,
            DocumentWindowController.progressItem, DocumentWindowController.searchItem,
        ])
        #expect(!toolbar.allowsUserCustomization)
        #expect(controller.progressText == "1 / 2 ✓")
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
}
