import AppKit
import MDPreviewCore
import Synchronization
import UniformTypeIdentifiers
import WebKit
import os

/// What the resource server reads from outside the main actor: the document's folder (which
/// changes when the file moves) and whether remote images may load. The window controller keeps
/// them in step with the session on the main actor.
final class PageInputs: Sendable {
    let documentFolder: Mutex<URL>
    let allowsRemoteImages = Mutex(false)

    init(documentFolder: URL) {
        self.documentFolder = Mutex(documentFolder)
    }
}

/// One document window: the headings sidebar and the page, split; the toolbar; and the page,
/// resource server and session behind them, all wired together.
///
/// It owns the window's undo manager, which the session registers ticks with; it is not the
/// document's, so a tick never touches the document's change count.
@MainActor final class DocumentWindowController: NSWindowController, NSWindowDelegate, NSSearchFieldDelegate,
    NSMenuItemValidation, NSToolbarItemValidation
{
    static let frameAutosaveName = "MarkdownDocument"
    static let sidebarAutosaveName = "MarkdownDocument.sidebar"
    /// The sidebar's width until the reader changes it (then the split view remembers theirs).
    static let initialSidebarWidth: CGFloat = 220
    static let tabbingIdentifier = "mdPreview.document"
    static let toolbarIdentifier = "mdPreview.document"
    static let progressItem = NSToolbarItem.Identifier("mdPreview.progress")
    static let searchItem = NSToolbarItem.Identifier("mdPreview.search")
    static let findStatusItem = NSToolbarItem.Identifier("mdPreview.findStatus")
    static let defaultContentSize = NSSize(width: 900, height: 700)
    static let minimumContentSize = NSSize(width: 480, height: 320)
    static let themeFallbackNotice = "That theme could not be loaded, so the default is in use."

    /// How many times the page may be rebuilt after its web content process ends, within
    /// `rebuildWindow`, before the window stops trying.
    static let rebuildLimit = 3
    private static let rebuildWindow: Duration = .seconds(60)
    private static let log = Logger(subsystem: "mdpreview.app", category: "window")

    private(set) var session: DocumentSession
    private(set) var page: DocumentPage
    /// The text the toolbar's progress item shows; empty when the document has no tasks.
    var progressText: String { documentToolbar.progress?.text ?? "" }

    fileprivate let services: AppServices
    private let environment: DocumentSession.Environment
    /// What the server reads off the main actor; kept in step by `syncInputs()`.
    let inputs: PageInputs
    /// Answers the page's requests. One per window: a rebuilt page is served by the same one.
    let server: ResourceServer
    /// Finds text in the page; tests replace it.
    var findInPage: @MainActor (DocumentPage, String, Bool) async -> Bool = { page, text, backwards in
        await page.find(text, backwards: backwards)
    }
    /// Counts the matches in the page for the count beside the Find field (nil when that is not
    /// known); tests replace it.
    var countInPage: @MainActor (DocumentPage, String) async -> Int? = { page, text in
        await page.countMatches(text)
    }
    /// How long typing must pause before the count is taken.
    static let countDelay: Duration = .milliseconds(200)
    /// Waits `countDelay` before a count; tests replace it, so they need no real time.
    var waitBeforeCount: @MainActor (Duration) async -> Void = { delay in try? await Task.sleep(for: delay) }
    /// The find pasteboard every app shares (`liveFindPasteboard`); a named one of their own in tests.
    let findPasteboard: NSPasteboard
    /// Asks VoiceOver to speak the page's notices (`DocumentPage.liveAnnounce`; a recorder in tests).
    private let announce: @MainActor (String) -> Void
    /// Opens other documents (`DocumentOpener.live`; a recorder in tests).
    private let opener: DocumentOpener
    /// The find pasteboard's `changeCount` when this window last took its search or wrote one, so
    /// the same search is not put back over what the reader has typed since.
    private var seenFindPasteboardChange: Int?
    /// The count waiting or running for the field's search; cancelled by the next one.
    private var countTask: Task<Void, Never>?
    /// The search the status beside the field is about.
    private var statusQuery = ""
    /// The find pasteboard's search as of its `changeCount`, so validating a menu does not copy the
    /// pasteboard's whole string each time.
    private var findPasteboardSearchCache: (change: Int, search: String?)?
    /// How many times this window has shown the theme fallback notice.
    private(set) var themeFallbackNotices = 0
    /// The chosen theme that could not be loaded and has been reported, while that lasts.
    private var reportedThemeFallback: String?
    fileprivate var printCompletion: ((Bool) -> Void)?
    fileprivate let ticksUndoManager = UndoManager()

    fileprivate let splitViewController = NSSplitViewController()
    let sidebar = SidebarViewController()
    private let content = PageContainerViewController()
    /// The toolbar and the views of its items (`DocumentToolbar.swift`).
    private let documentToolbar: DocumentToolbar
    private var settingsObserver: (any NSObjectProtocol)?
    private var rebuilds: [ContinuousClock.Instant] = []
    /// Whether the reader allowed remote images for this document only (not everywhere, as the
    /// setting does), kept from a page that ended for the page that replaces it.
    private var remoteImagesAllowedHere = false
    private var isStopped = false
    /// This is the document window that takes the saved frame and saves its own (when autosaving
    /// is on): decided once, when it is made, and given up when it stops.
    private(set) var holdsFrameAutosave = false

    /// `autosaves` is false only in tests, which must not write the window frame or the sidebar
    /// width to any defaults. `otherWindows` gives the document windows on screen, front to back,
    /// which the new window cascades from; `documentWindows` gives every open document window,
    /// whatever its state, which decides whether it takes the saved frame.
    ///
    /// `findPasteboard` is `liveFindPasteboard` in the app, `announce` is `DocumentPage.liveAnnounce`
    /// and `opener` is `DocumentOpener.live`; none has a default, so nothing (a test least of all)
    /// reaches the find pasteboard every app shares, the accessibility system, an Open panel or the
    /// document controller without saying so.
    init(url: URL, loaded: LoadedDocument, services: AppServices,
         environment: DocumentSession.Environment = DocumentWindowController.liveEnvironment,
         findPasteboard: NSPasteboard,
         announce: @escaping @MainActor (String) -> Void,
         opener: DocumentOpener,
         autosaves: Bool = true,
         otherWindows: @MainActor () -> [NSWindow] = AppDelegate.visibleDocumentWindows,
         documentWindows: @MainActor () -> [DocumentWindowController] = AppDelegate.openDocumentWindows)
    {
        self.services = services
        self.environment = environment
        self.findPasteboard = findPasteboard
        self.announce = announce
        self.opener = opener
        let inputs = PageInputs(documentFolder: url.deletingLastPathComponent())
        self.inputs = inputs
        let server = Self.makeServer(inputs: inputs, themes: services.themes)
        self.server = server
        let page = Self.makePage(server: server, announce: announce)
        self.page = page
        self.session = DocumentSession(
            url: url, loaded: loaded, page: page, settings: services.settings, positions: services.positions,
            highlights: services.highlights, undoManager: ticksUndoManager, environment: environment,
            resolveTheme: Self.themeResolver(services.themes))

        documentToolbar = DocumentToolbar(autosaves: autosaves)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultContentSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: true)
        window.contentMinSize = Self.minimumContentSize
        window.tabbingIdentifier = Self.tabbingIdentifier
        // A document inside the app's bundle (the Help, the notices) is not reopened at the next
        // launch: by then the app may have been moved or updated, and the restored window could show
        // the old app's copy. Choosing it again opens the current one.
        window.isRestorable = !environment.isInsideAppBundle(url)
        window.toolbarStyle = .unified
        window.titleVisibility = .visible
        super.init(window: window)
        window.delegate = self

        buildSplitView(autosaves: autosaves)
        window.contentViewController = splitViewController
        window.setContentSize(Self.defaultContentSize)
        documentToolbar.searchDelegate = self
        documentToolbar.shareItems = { [weak self] in
            guard let document = self?.document as? NSDocument, document.fileURL != nil else { return [] }
            return [document]
        }
        window.toolbar = documentToolbar.toolbar
        if !(autosaves && Self.hasSavedSidebarWidth) {
            window.layoutIfNeeded()
            splitViewController.splitView.setPosition(Self.initialSidebarWidth, ofDividerAt: 0)
        }
        place(window, autosaves: autosaves, otherWindows: otherWindows(), documentWindows: documentWindows())

        sidebar.onSelectHeading = { [weak self] index, byClick in self?.headingPicked(index, byClick: byClick) }
        settingsObserver = NotificationCenter.default.addObserver(
            forName: AppSettings.didChange, object: services.settings, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingsChanged() }
        }
        applyAppearance()
        attach(page: page, session: session)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Writes to the real clipboard, opens links through `LinkOpener` and follows the system's
    /// Reduce Motion setting (`NSWorkspace.accessibilityDisplayShouldReduceMotion`, `NSAccessibility.h`).
    static var liveEnvironment: DocumentSession.Environment {
        let opener = LinkOpener.live
        return DocumentSession.Environment(
            writeClipboard: { text in
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
            },
            open: { target in opener.open(target) },
            reducesMotion: { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion })
    }

    /// The find pasteboard shared by every app (`NSPasteboardNameFind`, `NSPasteboard.h`).
    static var liveFindPasteboard: NSPasteboard { NSPasteboard(name: .find) }

    override var undoManager: UndoManager? { ticksUndoManager }

    // MARK: - Page and session

    /// The theme a choice is shown as (the default while the chosen one cannot be loaded), with the
    /// revision of its stylesheet, which changes when its file is edited.
    private static func themeResolver(_ themes: ThemeCatalog) -> (String) -> (id: String, revision: String) {
        { id in
            let theme = themes.resolve(id: id).theme
            return (theme.id, themes.revision(of: theme))
        }
    }

    private static func makeServer(inputs: PageInputs, themes: ThemeCatalog) -> ResourceServer {
        // The server holds its fetcher, so the fetcher's one session goes when the server does.
        let fetcher = RemoteImageFetcher()
        return ResourceServer(
            documentFolder: { inputs.documentFolder.withLock { $0 } },
            // An unknown, deleted or broken theme still gets the default stylesheet.
            themeCSS: { id in themes.css(for: themes.resolve(id: id).theme) },
            allowRemoteImages: { inputs.allowsRemoteImages.withLock { $0 } },
            fetch: { try await fetcher.fetch($0) })
    }

    private static func makePage(server: ResourceServer, announce: @escaping @MainActor (String) -> Void) -> DocumentPage {
        let page = DocumentPage(server: server, announce: announce)
        // Shown once it has drawn its first content, so no empty white page flashes in dark mode.
        page.webView.alphaValue = 0
        return page
    }

    /// Shows `page` in the window and starts `session` on it.
    private func attach(page: DocumentPage, session: DocumentSession) {
        page.onMessage = { [weak self, weak page] message in
            guard let self, let page, page === self.page else { return }
            if case .hover(let href) = message {
                self.showLinkStatus(for: href)
                return
            }
            self.session.handle(message)
            // A tick, a scroll or a remote-image allowance may have changed what the server allows.
            self.syncInputs()
            if message == .ready { self.reveal(page) }
        }
        page.onLink = { [weak self, weak page] href in
            guard let self, let page, page === self.page else { return }
            self.session.handleLink(href)
        }
        page.onCopyLink = { [weak self, weak page] href in
            guard let self, let page, page === self.page else { return }
            self.session.copyLink(href)
        }
        page.onTerminate = { [weak self, weak page] in
            guard let self, let page, page === self.page else { return }
            self.pageEnded()
        }
        page.onDropFiles = { [weak self, weak page] files in
            guard let self, let page, page === self.page else { return }
            self.openDropped(files)
        }
        // New content (the first render, a reload from disk, a rebuilt page's render) changes
        // what the search matches.
        page.onApply = { [weak self, weak page] in
            guard let self, let page, page === self.page else { return }
            self.linkStatus.hide()
            self.updateMatchCount()
        }
        session.onChange = { [weak self, weak session] in
            guard let self, let session, session === self.session else { return }
            self.refresh()
        }
        page.webView.pageZoom = services.settings.zoom
        linkStatus.onHide = { [weak self, weak page] in
            guard let self, let page, page === self.page else { return }
            page.forgetLinkStatus()
        }
        content.show(page.webView)
        window?.initialFirstResponder = page.webView
        syncInputs()
        refresh()
        page.load()
        session.start()
    }

    private func reveal(_ page: DocumentPage) {
        Self.log.debug("Page reported ready; first render sent")
        let started = ContinuousClock.now
        Task { @MainActor [weak self, weak page] in
            guard let page else { return }
            await page.waitUntilDrawn()
            guard let self, page === self.page else { return }
            Self.log.debug("Page drawn after \(String(describing: ContinuousClock.now - started), privacy: .public)")
            if let report = self.services.onFirstDraw {
                self.services.onFirstDraw = nil
                report(self)
            }
            let duration = self.revealDuration
            guard duration > 0 else {
                page.webView.alphaValue = 1
                return
            }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = duration
                page.webView.animator().alphaValue = 1
            }, completionHandler: nil)
        }
    }

    /// How long the page takes to fade in once drawn: no fade at all with Reduce Motion on.
    static func revealDuration(reduceMotion: Bool) -> TimeInterval { reduceMotion ? 0 : 0.12 }

    /// The fade for this window, from the setting as it is now.
    var revealDuration: TimeInterval { Self.revealDuration(reduceMotion: environment.reducesMotion()) }

    /// The web content process ended, leaving the page blank: retire the page and its session (which
    /// saves the position as it stops) and build new ones for the same file, which restore it. After
    /// `rebuildLimit` rebuilds in `rebuildWindow`, the window shows a failure with Try Again instead.
    private func pageEnded() {
        guard !isStopped else { return }
        let wasFocused = window?.firstResponder === page.webView
        retirePage()
        let now = ContinuousClock.now
        rebuilds = rebuilds.filter { now - $0 < Self.rebuildWindow } + [now]
        guard rebuilds.count <= Self.rebuildLimit else {
            Self.log.fault("The page ended \(Self.rebuildLimit + 1, privacy: .public) times in a minute; showing the failure")
            content.showFailure { [weak self] in self?.rebuildPage(focus: true) }
            return
        }
        Self.log.error("Rebuilding the page after its web content process ended")
        rebuildPage(focus: wasFocused)
    }

    private func retirePage() {
        stopCounting()
        linkStatus.hide()
        remoteImagesAllowedHere = session.allowsRemoteImages && !services.settings.alwaysLoadRemoteImages
        session.onChange = nil
        session.stop()
        page.onMessage = nil
        page.onLink = nil
        page.onCopyLink = nil
        page.onTerminate = nil
        page.onApply = nil
        page.onDropFiles = nil
    }

    /// Builds a page and session for the file the retired session last showed.
    private func rebuildPage(focus: Bool) {
        guard !isStopped else { return }
        let url = session.url
        let loaded: LoadedDocument
        do {
            loaded = try DocumentLoader.load(url)
        } catch {
            // What the retired session last showed, and the identity it last saw; the new session
            // notices any difference from the file and says what happened.
            loaded = session.current
        }
        let newPage = Self.makePage(server: server, announce: announce)
        let newSession = DocumentSession(
            url: url, loaded: loaded, page: newPage, settings: services.settings, positions: services.positions,
            highlights: services.highlights, undoManager: ticksUndoManager, environment: environment,
            resolveTheme: Self.themeResolver(services.themes))
        // Before the page is ready this only sets the allowance; the first render uses it.
        if remoteImagesAllowedHere { newSession.handle(.loadRemoteImages) }
        // The same document in the same window: Back and Forward go where they went before.
        newSession.carryJumps(from: session)
        page = newPage
        session = newSession
        attach(page: newPage, session: newSession)
        if focus { window?.makeFirstResponder(newPage.webView) }
    }

    /// The file was moved or renamed while open.
    func fileMoved(to url: URL) {
        guard !isStopped else { return }
        inputs.documentFolder.withLock { $0 = url.deletingLastPathComponent() }
        session.fileMoved(to: url)
    }

    /// Saves the document's position now. Called as the app quits, when AppKit closes no documents.
    func savePositionNow() {
        guard !isStopped else { return }
        session.savePositionNow()
    }

    /// Stops the session and every observer. Called when the document closes.
    func stop() {
        guard !isStopped else { return }
        isStopped = true
        holdsFrameAutosave = false
        stopCounting()
        linkStatus.hide()
        session.stop()
        page.onMessage = nil
        page.onLink = nil
        page.onCopyLink = nil
        page.onTerminate = nil
        page.onApply = nil
        page.onDropFiles = nil
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        settingsObserver = nil
    }

    // MARK: - Keeping the window in step

    /// Copies the session's state into what the server reads. Called when it can change: after
    /// every page message (a remote-image allowance arrives as one), on every settings change and
    /// when a page is attached; a moved file updates the folder in `fileMoved(to:)`. Each call runs
    /// in the same main-actor turn as the patch it concerns, so it lands before the page can ask
    /// for what the patch shows.
    fileprivate func syncInputs() {
        let allows = session.allowsRemoteImages
        inputs.allowsRemoteImages.withLock { $0 = allows }
    }

    private func refresh() {
        sidebar.update(rows: SidebarModel.rows(for: session.document), selectedHeading: session.currentHeading)
        let (done, total) = session.document.progress
        documentToolbar.showProgress(SidebarModel.toolbarProgress(for: session.document),
                                     accessibilityLabel: "\(done) of \(total) tasks done")
        window?.subtitle = WindowSubtitle.text(
            isMissing: session.isFileMissing, isReadOnly: session.isReadOnly,
            isValidUTF8: session.document.isValidUTF8, isInsideAppBundle: environment.isInsideAppBundle(session.url))
    }

    private func settingsChanged() {
        applyAppearance()
        page.webView.pageZoom = services.settings.zoom
        syncInputs()
    }

    /// The window wears the theme's appearance, so the title bar and sidebar match the page. When
    /// the chosen theme cannot be loaded, the page shows the default (the server falls back) and
    /// says so, once for each time that happens; the setting keeps the reader's choice, so the theme
    /// returns if its file does.
    private func applyAppearance() {
        let themeID = services.settings.themeID
        let (theme, fellBack) = services.themes.resolve(id: themeID)
        window?.appearance = switch theme.appearance {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        case .auto: nil
        }
        if fellBack, reportedThemeFallback != themeID {
            themeFallbackNotices += 1
            page.showNotice(Self.themeFallbackNotice)
        }
        reportedThemeFallback = fellBack ? themeID : nil
        session.refreshTheme()
    }

    /// A theme file may have gone or come back while the window was in the background, and
    /// another app (or window) may have made a search since, which this window then offers. The
    /// window becomes key again when the app is activated, so this covers switching apps too.
    func windowDidBecomeKey(_ notification: Notification) {
        applyAppearance()
        takeFindPasteboard()
    }

    /// The link status belongs to the pointer in the key window; it goes when the window stops being
    /// key, and the page is told, so the same link shows again once pointed at.
    func windowDidResignKey(_ notification: Notification) {
        linkStatus.hide()
        page.forgetLinkStatus()
    }

    // MARK: - Link status

    /// The overlay showing where the link under the pointer goes (`LinkStatusOverlay`).
    var linkStatus: LinkStatusOverlay { content.linkStatus }

    /// Whether the window is key; tests replace it (their windows never are).
    lazy var windowIsKey: @MainActor () -> Bool = { [weak self] in self?.window?.isKeyWindow ?? false }

    /// Shows what following `href` (raw, from the page) would do, worded by `LinkStatus` against
    /// this document; hides the status for nil. A report while the window is not key (WebKit can
    /// track the pointer over a window in the background) shows nothing.
    private func showLinkStatus(for href: String?) {
        guard let href else {
            linkStatus.hide()
            return
        }
        guard windowIsKey() else {
            linkStatus.hide()
            // So the page reports this link again when it is next pointed at in the key window.
            page.forgetLinkStatus()
            return
        }
        linkStatus.show(LinkStatus.display(for: href, document: session.url, home: NSHomeDirectory()))
    }

    /// A click in the sidebar is a jump of its own; moving the selection with the keyboard is a step,
    /// and a run of such steps is one jump for Back (`JumpHistory`).
    func headingPicked(_ index: Int, byClick: Bool) {
        session.scrollToHeading(index, as: byClick ? .leap : .sidebarKeys)
        // A click hands the keyboard back to the document; arrow keys stay in the sidebar.
        if byClick { window?.makeFirstResponder(page.webView) }
    }

    // MARK: - Window

    /// Places a new window, once it has its content.
    ///
    /// Where it goes: with a document window on screen, one cascade step down and to the right of
    /// the key (or frontmost) one, on that window's screen; with none, centred. A window the system
    /// will put in a tab group when it is shown (`joinsTabGroup`) is not cascaded but given the
    /// frame of the window it cascades from, which is the frame the group has; the system tabs it
    /// "when a window is being shown" (`NSWindow.h`, `tabbingIdentifier`), after this.
    ///
    /// Which window saves its frame: only one that no other open document window holds the name
    /// for, whether that holder is on screen, minimised, hidden or on another Space. AppKit accepts
    /// one autosave name on two windows, and then both write to one saved frame. The holder takes
    /// the saved frame (if any) as it gets the name. A window already open never takes the name
    /// later; a new one does once the holder has closed.
    ///
    /// Restoration at launch: the document controller adds a document before making its windows
    /// (`openDocument(withContentsOf:display:completionHandler:)` docs, whose reopening counterpart
    /// they say to customise alike), so each restored window sees the windows restored before it,
    /// and only the first made takes the name. Every
    /// restored window still ends where it was: AppKit restores its state, frame included, once the
    /// window is handed to restoration's completion handler, which is after this.
    private func place(_ window: NSWindow, autosaves: Bool, otherWindows: [NSWindow],
                       documentWindows: [DocumentWindowController])
    {
        // Placed here, once: whatever AppKit's own cascading does, it does not move it again.
        shouldCascadeWindows = false
        if let reference = Self.cascadeReference(among: otherWindows, keyWindow: NSApp?.keyWindow) {
            let joinsTabs = Self.joinsTabGroup(
                mode: window.tabbingMode, preference: NSWindow.userTabbingPreference,
                referenceIsFullScreen: reference.styleMask.contains(.fullScreen))
            if joinsTabs {
                window.setFrame(reference.frame, display: false)
            } else {
                let visible = (reference.screen ?? NSScreen.main)?.visibleFrame
                window.setFrame(WindowCascade.frame(after: reference.cascadingReferenceFrame, in: visible,
                                                    step: Self.cascadeStep(of: window)), display: false)
            }
        } else {
            window.center()
        }
        holdsFrameAutosave = Self.takesFrameAutosave(among: documentWindows)
        if autosaves && holdsFrameAutosave { windowFrameAutosaveName = Self.frameAutosaveName }
    }

    /// Whether a new window takes the saved frame: none of the open document windows holds it.
    static func takesFrameAutosave(among documentWindows: [DocumentWindowController]) -> Bool {
        !documentWindows.contains { $0.holdsFrameAutosave }
    }

    /// Whether the system will add a window to a tab group when it is shown. The header says the
    /// user's preference "should be queried anytime a new window is made to see if the user wants
    /// to automatically show it in tabs", and that an automatic window follows it (`NSWindow.h`,
    /// `userTabbingPreference`, `tabbingMode`). In full screen only, a window joins when the window
    /// it would join is in full screen.
    static func joinsTabGroup(mode: NSWindow.TabbingMode, preference: NSWindow.UserTabbingPreference,
                              referenceIsFullScreen: Bool) -> Bool
    {
        switch mode {
        case .preferred: true
        case .disallowed: false
        case .automatic: preference == .always || (preference == .inFullScreen && referenceIsFullScreen)
        @unknown default: false
        }
    }

    /// The cascade step for `window`: how far AppKit's own `cascadeTopLeft(from:)` moves the next
    /// window's top-left from this one's. Asked with the zero point on the new window before it is
    /// shown; this orders it nowhere, and its frame is set straight afterwards, so wherever the call
    /// leaves it does not matter. If AppKit gives no step, the height of the title bar is used.
    static func cascadeStep(of window: NSWindow) -> CGFloat {
        let next = window.cascadeTopLeft(from: .zero)
        let step = next.x - window.frame.minX
        return step > 0 ? step : max(window.frame.height - window.contentLayoutRect.height, 1)
    }

    /// The window a new one cascades from: the key window if it is one of `windows` (front to
    /// back), otherwise the frontmost.
    static func cascadeReference(among windows: [NSWindow], keyWindow: NSWindow?) -> NSWindow? {
        windows.first { $0 === keyWindow } ?? windows.first
    }

    /// Whether the split view has a sidebar width saved from an earlier launch.
    private static var hasSavedSidebarWidth: Bool {
        UserDefaults.standard.object(forKey: "NSSplitView Subview Frames \(sidebarAutosaveName)") != nil
    }

    private func buildSplitView(autosaves: Bool) {
        // Named before the items are added, so a saved width is what they start from.
        if autosaves { splitViewController.splitView.autosaveName = Self.sidebarAutosaveName }
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 160
        sidebarItem.maximumThickness = 360
        sidebarItem.canCollapse = true
        splitViewController.addSplitViewItem(sidebarItem)
        let contentItem = NSSplitViewItem(viewController: content)
        contentItem.minimumThickness = 300
        splitViewController.addSplitViewItem(contentItem)
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { ticksUndoManager }

    // MARK: - Search

    var searchField: NSSearchField? { documentToolbar.searchItem?.searchField }
    /// What the search field holds: what Find Next and Find Previous look for.
    var searchText: String { searchField?.stringValue ?? "" }
    /// The words beside the search field: how many matches, or "Not found"; empty with no search.
    var findStatusText: String { documentToolbar.findStatus }

    /// Find… also offers a search made elsewhere since this window last looked. A hidden toolbar
    /// (View ▸ Hide Toolbar) is shown, and a Find field the reader took out of it is put back, so the
    /// field can take the keyboard.
    @objc func focusSearch(_ sender: Any?) {
        // A field just put back is in the window only once the toolbar is laid out again, which
        // would otherwise wait for the next display pass; until then it cannot take the keyboard.
        if documentToolbar.revealSearchField() { window?.layoutIfNeeded() }
        takeFindPasteboard()
        documentToolbar.searchItem?.beginSearchInteraction()
    }

    /// Return finds the next match, Shift-Return the previous one.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        searchCommand(commandSelector, text: control.stringValue, modifiers: NSApp.currentEvent?.modifierFlags ?? [])
    }

    /// The count follows the field as the reader types.
    func controlTextDidChange(_ notification: Notification) {
        updateMatchCount()
    }

    /// Handles a command from the search field: Return finds forwards, Shift-Return backwards.
    /// True when the command was handled.
    func searchCommand(_ command: Selector, text: String, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard command == #selector(NSResponder.insertNewline(_:)) else { return false }
        find(text, backwards: modifiers.contains(.shift))
        return true
    }

    /// Finds `text`, shares it on the find pasteboard (a committed search, as other apps do), and
    /// counts again at once.
    fileprivate func find(_ text: String, backwards: Bool) {
        guard !text.isEmpty else { return }
        shareSearch(text)
        updateMatchCount(immediately: true)
        let page = page
        let findInPage = findInPage
        Task { @MainActor in
            if await !findInPage(page, text, backwards) { NSSound.beep() }
        }
    }

    /// Puts the find pasteboard's search in the field, if it has one this window has not taken
    /// (or written) yet; with `evenIfSeen`, whenever it has one.
    @discardableResult
    fileprivate func takeFindPasteboard(evenIfSeen: Bool = false) -> Bool {
        let change = findPasteboard.changeCount
        guard let searchField, evenIfSeen || change != seenFindPasteboardChange else { return false }
        seenFindPasteboardChange = change
        guard let text = findPasteboardSearch else { return false }
        if searchField.stringValue != text {
            searchField.stringValue = text
            updateMatchCount(immediately: true)
        }
        return true
    }

    /// The find pasteboard's search (`FindPasteboard.searchString(from:)`), read again only when
    /// the pasteboard has changed.
    var findPasteboardSearch: String? {
        let change = findPasteboard.changeCount
        if let cache = findPasteboardSearchCache, cache.change == change { return cache.search }
        let search = FindPasteboard.searchString(from: findPasteboard)
        findPasteboardSearchCache = (change, search)
        return search
    }

    /// Writes `text` to the find pasteboard unless it already holds that search.
    fileprivate func shareSearch(_ text: String) {
        if findPasteboardSearch != text { FindPasteboard.write(text, to: findPasteboard) }
        seenFindPasteboardChange = findPasteboard.changeCount
    }

    /// Counts the field's search in the page and shows the result beside the field: after
    /// `countDelay` without another change (typing), or `immediately` (a committed search). A newer
    /// count cancels this one, and the page stops a superseded count of its own. Until the page is
    /// ready nothing is shown; its first render counts again. While a new search waits, the old
    /// search's count is not left beside it.
    fileprivate func updateMatchCount(immediately: Bool = false) {
        countTask?.cancel()
        countTask = nil
        let query = searchText
        if query != statusQuery { showFindStatus("", for: query) }
        if query.isEmpty {
            // Nothing to count for: the page may let go of the text it folded.
            let page = page
            Task { await page.releaseCount() }
        }
        guard !query.isEmpty, page.isReady, !isStopped else {
            showFindStatus("", for: query)
            return
        }
        let page = page
        let countInPage = countInPage
        let wait = waitBeforeCount
        countTask = Task { @MainActor [weak self] in
            if !immediately {
                await wait(Self.countDelay)
                guard !Task.isCancelled else { return }
            }
            let count = await countInPage(page, query)
            guard !Task.isCancelled, let self, page === self.page, self.searchText == query else { return }
            self.showFindStatus(FindStatus.text(count: count, query: query), for: query)
        }
    }

    /// Cancels any count waiting or running, and lets the page drop what it keeps for counting
    /// (stopping a count still running there). Called as the window closes and as a page is
    /// retired, so neither starts a count nor keeps a page alive for one.
    private func stopCounting() {
        countTask?.cancel()
        countTask = nil
        let page = page
        Task { await page.releaseCount() }
    }

    private func showFindStatus(_ text: String, for query: String) {
        statusQuery = query
        documentToolbar.showFindStatus(text)
    }
}

// MARK: - Commands

extension DocumentWindowController {
    @objc func undoTick(_ sender: Any?) { session.undoTick() }
    @objc func redoTick(_ sender: Any?) { session.redoTick() }

    @objc func revealInFinder(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting([session.url])
    }

    /// Copy Path (Reveal in Finder with Option held): the document's path as plain text, the same
    /// file Reveal in Finder selects. It is the path the document has now (AppKit follows a move or
    /// rename), not resolved any further, so a document opened through a symbolic link in a folder
    /// copies the path it was opened by.
    @objc func copyPath(_ sender: Any?) {
        environment.writeClipboard(session.url.path)
    }

    /// The tab bar's + (`NSResponder.h`: AppKit shows the button only when something in the
    /// responder chain answers this, and tabs the next window shown). Asks for files with the Open
    /// panel as a sheet, opens each as File ▸ Open does, and puts each new window in this window's
    /// tab group if AppKit has not already.
    @objc override func newWindowForTab(_ sender: Any?) {
        guard let window else { return }
        opener.presentOpenPanel(window) { [weak self] urls in
            for url in urls { self?.openAsTab(url) }
        }
    }

    /// A document this opened joins the group; one that was open already is only brought forward
    /// (the document controller does that), wherever it is, and never moved into this group.
    private func openAsTab(_ url: URL) {
        opener.open(url) { [weak self] opened, wasAlreadyOpen in
            guard let self, !wasAlreadyOpen, let window = self.window, let opened, opened !== window,
                  !(window.tabbedWindows ?? []).contains(where: { $0 === opened })
            else { return }
            self.opener.addTab(window, opened)
        }
    }

    /// Markdown files dropped on the page open as dropping them on the Dock icon does: each in its
    /// own window (a tab, if the reader prefers tabs), or brought forward if already open.
    private func openDropped(_ files: [URL]) {
        for file in files { opener.open(file) { _, _ in } }
    }

    /// Opens the file in the reader's editor, or the default application for plain text. A
    /// failure (the application would not open, say) is shown as a sheet on the window.
    @objc func openInEditor(_ sender: Any?) {
        guard let editor = Editor.current(chosen: services.settings.editorURL) else { return }
        NSWorkspace.shared.open([session.url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration()) {
            [weak self] _, error in
            guard let error else { return }
            Task { @MainActor in self?.presentOnWindow(error) }
        }
    }

    func presentOnWindow(_ error: any Error) {
        guard let window else { return }
        presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil)
    }

    @objc func toggleSidebar(_ sender: Any?) {
        splitViewController.toggleSidebar(sender)
    }

    /// Allows remote images for this document only, as the page's own button does.
    @objc func loadRemoteImages(_ sender: Any?) {
        session.handle(.loadRemoteImages)
        // In the same turn as the patch, so the server allows what the page then asks for.
        syncInputs()
    }

    /// With an empty field, Find Next and Find Previous look for the find pasteboard's search.
    /// Each puts the Find field back in view first (`DocumentToolbar.revealSearchField()`): the
    /// reader sees what is being searched for.
    @objc func findNextMatch(_ sender: Any?) {
        documentToolbar.revealSearchField()
        if searchText.isEmpty { takeFindPasteboard(evenIfSeen: true) }
        find(searchText, backwards: false)
    }

    @objc func findPreviousMatch(_ sender: Any?) {
        documentToolbar.revealSearchField()
        if searchText.isEmpty { takeFindPasteboard(evenIfSeen: true) }
        find(searchText, backwards: true)
    }

    /// Puts the page's selected text (its first line, as for any search) in the search field and
    /// on the find pasteboard, so other apps offer it too.
    @objc func useSelectionForFind(_ sender: Any?) {
        let page = page
        Task { @MainActor [weak self] in
            let selected = await page.selectedText()
            guard let self, let text = FindPasteboard.searchString(in: selected) else {
                NSSound.beep()
                return
            }
            self.documentToolbar.revealSearchField()
            self.searchField?.stringValue = text
            self.shareSearch(text)
            self.updateMatchCount(immediately: true)
        }
    }

    /// Jump to Selection: scrolls the page so its selection is in view, in the middle. With nothing
    /// selected (a caret included) it beeps and does nothing.
    @objc override func centerSelectionInVisibleArea(_ sender: Any?) {
        let page = page
        Task { @MainActor in
            if await !page.revealSelection() { NSSound.beep() }
        }
    }

    /// Start Speaking and Stop Speaking, from wherever the keyboard is: the page's web view answers
    /// them itself when it has the keyboard, but the sidebar's chain never reaches it, so they come
    /// here and go to the web view, which speaks its selection, or the whole page with nothing
    /// selected (`WebViewImpl::startSpeaking`). The Find field's editor still speaks its own text.
    @objc func startSpeaking(_ sender: Any?) {
        NSApp.sendAction(#selector(NSTextView.startSpeaking(_:)), to: page.webView, from: sender)
    }

    @objc func stopSpeaking(_ sender: Any?) {
        NSApp.sendAction(#selector(NSTextView.stopSpeaking(_:)), to: page.webView, from: sender)
    }

    @objc func nextHeading(_ sender: Any?) {
        if let index = session.adjacentHeading(forward: true) { session.scrollToHeading(index, as: .headingCommand) }
    }

    @objc func previousHeading(_ sender: Any?) {
        if let index = session.adjacentHeading(forward: false) { session.scrollToHeading(index, as: .headingCommand) }
    }

    /// Actual Size (Command-0) undoes both zooms: this window's magnification (pinch or smart zoom,
    /// which no other window shares and nothing saves) and the page zoom, which is app-wide and so
    /// returns to normal in every window. It reaches this controller before the app delegate, which
    /// answers it (page zoom only) while no document window is key.
    @objc func actualSize(_ sender: Any?) {
        page.webView.magnification = 1
        services.settings.resetZoom()
    }

    @objc func scrollToTop(_ sender: Any?) { session.scrollToEdge(bottom: false) }
    @objc func scrollToBottom(_ sender: Any?) { session.scrollToEdge(bottom: true) }

    /// Go ▸ Back and Forward, through the places this window's jumps started from (`JumpHistory`).
    /// Actions of the app's own: the focused web view answers WebKit's `goBack:` and `goForward:`
    /// (`WKWebView.h`) and, having no web history, would grey them out before this saw them.
    @objc func goBackInDocument(_ sender: Any?) { session.goBack() }
    @objc func goForwardInDocument(_ sender: Any?) { session.goForward() }

    // MARK: Printing

    /// The print settings for printing this document, asking for the standard page header and
    /// footer (`NSPrintHeaderAndFooter`, `NSPrintInfo.h`: whether `-[NSView pageHeader]` and
    /// `pageFooter` are drawn), which AppKit makes from the job title and the page number. They are
    /// the document's own settings, which Page Setup and the print panel change and keep; a window
    /// without a document (in tests) gets a copy of the app-wide settings, which stay unchanged.
    func makePrintInfo() -> NSPrintInfo {
        let info = (document as? NSDocument)?.printInfo
            ?? (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        info.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] = true
        return info
    }

    /// The title a printed page carries: the file's name without its extension. It comes from a
    /// file name, so its control and bidirectional characters are taken out (`ControlCharacters.neutralised`),
    /// those that separate words becoming a space. It is only ever handed over as plain text (the
    /// job title), never read as markup or a format string. A name with nothing left is "Untitled".
    static func printTitle(for url: URL) -> String {
        let title = ControlCharacters.neutralised(url.deletingPathExtension().lastPathComponent)
        return title.trimmingCharacters(in: .whitespaces).isEmpty ? "Untitled" : title
    }

    @objc func printDocument(_ sender: Any?) {
        runPrintOperation(with: makePrintInfo(), showPanels: true)
    }

    /// Asks where to save, then prints the page to that PDF file.
    @objc func exportAsPDF(_ sender: Any?) {
        guard let window else { return }
        let panel = makeExportPanel()
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { self?.exportPDF(to: url) }
        }
    }

    /// The save panel for Export as PDF, not yet shown: it starts in the document's folder, named
    /// after the document. If that folder is not there any more (moved or deleted while the document
    /// is open), the panel starts where the system would start it.
    func makeExportPanel() -> NSSavePanel {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = session.url.deletingPathExtension().lastPathComponent + ".pdf"
        panel.canCreateDirectories = true
        let folder = session.url.deletingLastPathComponent()
        var isFolder: ObjCBool = false
        if session.url.isFileURL, FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder),
           isFolder.boolValue
        {
            panel.directoryURL = folder
        }
        return panel
    }

    /// Prints the page to a PDF file at `url`, as a sheet on the window, with no panels.
    func exportPDF(to url: URL, completion: ((Bool) -> Void)? = nil) {
        // A copy, so saving to a file is not kept in the document's settings for the next print.
        let info = (makePrintInfo().copy() as? NSPrintInfo) ?? NSPrintInfo()
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        runPrintOperation(with: info, showPanels: false, completion: completion)
    }

    /// WebKit's print operation for the page, titled with the document (`printTitle(for:)`), with
    /// or without panels. Making it prints nothing.
    func makePrintOperation(with info: NSPrintInfo, showPanels: Bool) -> NSPrintOperation {
        let operation = page.webView.printOperation(with: info)
        operation.showsPrintPanel = showPanels
        operation.showsProgressPanel = showPanels
        operation.jobTitle = Self.printTitle(for: session.url)
        return operation
    }

    /// WebKit's operation must run modally for the window (not `run()`), so the page can be drawn
    /// while it waits.
    ///
    /// A magnified page is put back to normal size before it prints, and left there
    /// (`prepareForPrinting()`). WebKit prints the page at its magnification (its scale is a
    /// transform on the whole page, which printing keeps, unlike the page zoom), and a magnified
    /// page came out blank but for the header and footer. The change reaches the web content
    /// process before the print operation's own requests, which follow it on the same connection.
    private func runPrintOperation(with info: NSPrintInfo, showPanels: Bool, completion: ((Bool) -> Void)? = nil) {
        guard let window, printCompletion == nil else {
            completion?(false)
            return
        }
        prepareForPrinting()
        let operation = makePrintOperation(with: info, showPanels: showPanels)
        printCompletion = completion ?? { _ in }
        operation.runModal(for: window, delegate: self,
                           didRun: #selector(printOperationDidRun(_:success:contextInfo:)), contextInfo: nil)
    }

    /// AppKit calls this on the thread the operation finished on, which is a background thread when
    /// WebKit's operation runs without panels.
    @objc private nonisolated func printOperationDidRun(_ operation: NSPrintOperation, success: Bool,
                                                        contextInfo: UnsafeMutableRawPointer?)
    {
        Task { @MainActor in self.printFinished(success: success) }
    }

    private func printFinished(success: Bool) {
        finishPrinting()
        let completion = printCompletion
        printCompletion = nil
        completion?(success)
    }

    /// Before printing: a magnified page goes to normal size and stays there (giving the
    /// magnification back would mean putting back a place worked out before printing, over any edit
    /// or theme change made while the panel was up). The page then reports its place as after any
    /// scroll. No pinch or smart zoom may magnify it again while it prints: Export as PDF shows no
    /// sheet, so the window still takes gestures.
    func prepareForPrinting() {
        page.webView.allowsMagnification = false
        if page.webView.magnification != 1 { page.webView.magnification = 1 }
    }

    /// After printing, whether it was done, failed or cancelled: pinch and smart zoom again.
    func finishPrinting() {
        page.webView.allowsMagnification = true
    }

    // MARK: Validation

    /// A document inside the app's bundle (the Help, the notices) is neither revealed in Finder,
    /// which would open a Finder window inside the app, nor opened in an editor, which must not change
    /// a file in a signed app. Copy Path and Share still work: they only copy.
    private var isInsideAppBundle: Bool { environment.isInsideAppBundle(session.url) }
    private var canRevealInFinder: Bool { !session.isFileMissing && !isInsideAppBundle }
    private func canOpen(in editor: URL?) -> Bool { editor != nil && !session.isFileMissing && !isInsideAppBundle }

    /// The toolbar's Open in Editor and Reveal in Finder are enabled as File's items are; the
    /// editor's tool tip names it, as the menu item's title does.
    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        switch item.action {
        case #selector(revealInFinder(_:)):
            return canRevealInFinder
        case #selector(openInEditor(_:)):
            let editor = Editor.current(chosen: services.settings.editorURL)
            item.toolTip = MainMenu.editorTitle(editor.map(Editor.displayName(of:)))
            return canOpen(in: editor)
        default:
            return true
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(undoTick(_:)):
            menuItem.title = ticksUndoManager.undoMenuItemTitle
            return ticksUndoManager.canUndo
        case #selector(redoTick(_:)):
            menuItem.title = ticksUndoManager.redoMenuItemTitle
            return ticksUndoManager.canRedo
        case #selector(revealInFinder(_:)):
            return canRevealInFinder
        case #selector(openInEditor(_:)):
            let editor = Editor.current(chosen: services.settings.editorURL)
            menuItem.title = MainMenu.editorTitle(editor.map(Editor.displayName(of:)))
            return canOpen(in: editor)
        case #selector(toggleSidebar(_:)):
            let collapsed = splitViewController.splitViewItems.first?.isCollapsed ?? false
            menuItem.title = collapsed ? "Show Sidebar" : "Hide Sidebar"
            return true
        case #selector(loadRemoteImages(_:)):
            return session.blockedRemoteImages > 0 && !session.allowsRemoteImages
        case #selector(findNextMatch(_:)), #selector(findPreviousMatch(_:)):
            return !searchText.isEmpty || findPasteboardSearch != nil
        case #selector(nextHeading(_:)):
            return session.adjacentHeading(forward: true) != nil
        case #selector(previousHeading(_:)):
            return session.adjacentHeading(forward: false) != nil
        case #selector(goBackInDocument(_:)):
            return session.canGoBack
        case #selector(goForwardInDocument(_:)):
            return session.canGoForward
        case #selector(printDocument(_:)), #selector(exportAsPDF(_:)):
            return printCompletion == nil
        case #selector(actualSize(_:)):
            return page.webView.magnification != 1 || services.settings.zoom != 1
        case #selector(startSpeaking(_:)), #selector(stopSpeaking(_:)):
            // As the web view validates them: Stop only while something is being spoken.
            return page.webView.validateUserInterfaceItem(menuItem)
        default:
            return true
        }
    }
}

/// Holds the web view below the toolbar, so a rebuilt page can replace it in place, and the link
/// status overlay above it.
@MainActor final class PageContainerViewController: NSViewController {
    /// Stays in the container whatever it shows, always in front.
    let linkStatus = LinkStatusOverlay()

    override func loadView() {
        view = NSView()
        linkStatus.attach(to: view)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        linkStatus.maximumWidth = view.bounds.width * 2 / 3
    }

    private var onRetry: (() -> Void)?

    /// Everything shown but the link status.
    private func removeContent() {
        view.subviews.filter { $0 !== linkStatus }.forEach { $0.removeFromSuperview() }
    }

    func show(_ webView: WKWebView) {
        onRetry = nil
        removeContent()
        linkStatus.hide()
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView, positioned: .below, relativeTo: linkStatus)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    /// Shows that the page could not be displayed, with a button that calls `onRetry`.
    func showFailure(onRetry: @escaping () -> Void) {
        self.onRetry = onRetry
        removeContent()
        linkStatus.hide()
        let label = NSTextField(labelWithString: "This document could not be displayed.")
        label.font = .preferredFont(forTextStyle: .title3)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        let button = NSButton(title: "Try Again", target: self, action: #selector(retry(_:)))
        button.bezelStyle = .push
        let stack = NSStackView(views: [label, button])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack, positioned: .below, relativeTo: linkStatus)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -20),
        ])
    }

    @objc private func retry(_ sender: Any?) {
        onRetry?()
    }
}
