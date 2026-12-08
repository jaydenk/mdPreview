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

        let offset = WindowCascade.offset
        #expect(secondWindow.frame != firstWindow.frame)
        #expect(secondWindow.frame.minX == firstWindow.frame.minX + offset)
        #expect(secondWindow.frame.maxY == firstWindow.frame.maxY - offset)
        #expect(secondWindow.frame.size == firstWindow.frame.size)
        #expect(second.windowFrameAutosaveName == "")
        // Placed here, once: AppKit must not move it again when it is shown.
        #expect(!second.shouldCascadeWindows)
    }

    /// Only a window opened with no other document window open takes the saved frame and saves
    /// its own; the others would otherwise land on it and overwrite it.
    @Test func onlyTheFirstWindowSavesItsFrame() throws {
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
                             backing: .buffered, defer: true)
        #expect(DocumentWindowController.autosaveName(autosaves: true, otherWindows: []) == "MarkdownDocument")
        #expect(DocumentWindowController.autosaveName(autosaves: true, otherWindows: [other]) == "")
        #expect(DocumentWindowController.autosaveName(autosaves: false, otherWindows: []) == "")
        #expect(DocumentWindowController.autosaveName(autosaves: false, otherWindows: [other]) == "")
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
    }

    /// The frame arithmetic, with the reference frame and the screen's visible frame as plain values.
    @Test func cascadeStaysOnTheVisibleFrame() {
        let visible = NSRect(x: 0, y: 40, width: 1000, height: 800)  // top edge at 840
        let step = WindowCascade.offset

        // Room to spare: one step right and one step down, the same size.
        let middle = NSRect(x: 100, y: 300, width: 500, height: 400)
        #expect(WindowCascade.frame(after: middle, in: visible)
            == NSRect(x: 100 + step, y: 300 - step, width: 500, height: 400))

        // Would run off the bottom: starts again at the visible frame's top-left.
        let low = NSRect(x: 100, y: 50, width: 500, height: 400)
        #expect(WindowCascade.frame(after: low, in: visible) == NSRect(x: 0, y: 440, width: 500, height: 400))

        // Would run off the right: the same.
        let right = NSRect(x: 490, y: 300, width: 500, height: 400)
        #expect(WindowCascade.frame(after: right, in: visible) == NSRect(x: 0, y: 440, width: 500, height: 400))

        // Larger than the visible frame (a full-screen window, say): as large as fits, at the top-left.
        let huge = NSRect(x: 0, y: 0, width: 1200, height: 900)
        #expect(WindowCascade.frame(after: huge, in: visible) == visible)

        // Top edge above the visible frame (under the menu bar): the cascade starts below its top.
        let high = NSRect(x: 100, y: 500, width: 500, height: 400)  // top edge at 900
        #expect(WindowCascade.frame(after: high, in: visible)
            == NSRect(x: 100 + step, y: 840 - step - 400, width: 500, height: 400))

        // Left of the visible frame: moved in to its left edge.
        let left = NSRect(x: -200, y: 300, width: 500, height: 400)
        #expect(WindowCascade.frame(after: left, in: visible)
            == NSRect(x: 0, y: 300 - step, width: 500, height: 400))

        // No screen known: one step, unconstrained.
        #expect(WindowCascade.frame(after: low, in: nil) == NSRect(x: 100 + step, y: 50 - step, width: 500, height: 400))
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
        (false, false, true, true, ""),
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

/// Puts the window on screen far away, so WebKit lays the page out and draws it, and waits until
/// the page has been revealed.
@MainActor func showOffScreen(_ controller: DocumentWindowController) async -> Bool {
    guard let window = controller.window else { return false }
    window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
    window.orderFrontRegardless()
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

@MainActor @Suite struct DocumentWindowBehaviourTests {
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
