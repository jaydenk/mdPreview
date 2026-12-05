import AppKit
import MDPreviewCore
import Synchronization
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
@MainActor final class DocumentWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate,
    NSSearchFieldDelegate
{
    static let frameAutosaveName = "MarkdownDocument"
    static let sidebarAutosaveName = "MarkdownDocument.sidebar"
    /// The sidebar's width until the reader changes it (then the split view remembers theirs).
    static let initialSidebarWidth: CGFloat = 220
    static let tabbingIdentifier = "mdPreview.document"
    static let toolbarIdentifier = "mdPreview.document"
    static let progressItem = NSToolbarItem.Identifier("mdPreview.progress")
    static let searchItem = NSToolbarItem.Identifier("mdPreview.search")
    static let defaultContentSize = NSSize(width: 900, height: 700)
    static let minimumContentSize = NSSize(width: 480, height: 320)

    /// How many times the page may be rebuilt after its web content process ends, within
    /// `rebuildWindow`, before the window stops trying.
    static let rebuildLimit = 3
    private static let rebuildWindow: Duration = .seconds(60)
    private static let log = Logger(subsystem: "mdpreview.app", category: "window")

    private(set) var session: DocumentSession
    private(set) var page: DocumentPage
    /// The text the toolbar's progress item shows; empty when the document has no tasks.
    var progressText: String { progressLabel.stringValue }

    private let services: AppServices
    private let environment: DocumentSession.Environment
    /// What the server reads off the main actor; kept in step by `syncInputs()`.
    let inputs: PageInputs
    /// Answers the page's requests. One per window: a rebuilt page is served by the same one.
    let server: ResourceServer
    /// Finds text in the page; tests replace it.
    var findInPage: @MainActor (DocumentPage, String, Bool) async -> Bool = { page, text, backwards in
        await page.find(text, backwards: backwards)
    }
    private let ticksUndoManager = UndoManager()
    /// The file as first opened: what a rebuilt session starts from if the file cannot be read then.
    private let openedDocument: LoadedDocument

    private let splitViewController = NSSplitViewController()
    let sidebar = SidebarViewController()
    private let content = PageContainerViewController()
    private let progressLabel = NSTextField(labelWithString: "")
    private var searchToolbarItem: NSSearchToolbarItem?
    private var settingsObserver: (any NSObjectProtocol)?
    private var rebuilds: [ContinuousClock.Instant] = []
    /// Whether the reader allowed remote images for this document only (not everywhere, as the
    /// setting does), kept from a page that ended for the page that replaces it.
    private var remoteImagesAllowedHere = false
    private var isStopped = false

    /// `autosaves` is false only in tests, which must not write the window frame or the sidebar
    /// width to any defaults.
    init(url: URL, loaded: LoadedDocument, services: AppServices,
         environment: DocumentSession.Environment = DocumentWindowController.liveEnvironment,
         autosaves: Bool = true)
    {
        self.services = services
        self.environment = environment
        self.openedDocument = loaded
        let inputs = PageInputs(documentFolder: url.deletingLastPathComponent())
        self.inputs = inputs
        let server = Self.makeServer(inputs: inputs, themes: services.themes)
        self.server = server
        let page = Self.makePage(server: server)
        self.page = page
        self.session = DocumentSession(
            url: url, loaded: loaded, page: page, settings: services.settings, positions: services.positions,
            highlights: services.highlights, undoManager: ticksUndoManager, environment: environment)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultContentSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: true)
        window.contentMinSize = Self.minimumContentSize
        window.tabbingIdentifier = Self.tabbingIdentifier
        window.isRestorable = true
        window.toolbarStyle = .unified
        window.titleVisibility = .visible
        super.init(window: window)
        window.delegate = self

        buildSplitView(autosaves: autosaves)
        window.contentViewController = splitViewController
        window.setContentSize(Self.defaultContentSize)
        window.toolbar = makeToolbar()
        if !(autosaves && Self.hasSavedSidebarWidth) {
            window.layoutIfNeeded()
            splitViewController.splitView.setPosition(Self.initialSidebarWidth, ofDividerAt: 0)
        }
        // Centred for a first launch; then, once the window has its content, a saved frame (if
        // any) replaces that.
        window.center()
        if autosaves { windowFrameAutosaveName = Self.frameAutosaveName }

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

    /// Writes to the real clipboard; opening links is Task 11's and only logged for now.
    static var liveEnvironment: DocumentSession.Environment {
        DocumentSession.Environment(
            writeClipboard: { text in
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
            },
            open: { target in
                log.notice("Opening links is not wired up yet: \(String(describing: target), privacy: .private)")
            })
    }

    override var undoManager: UndoManager? { ticksUndoManager }

    // MARK: - Page and session

    private static func makeServer(inputs: PageInputs, themes: ThemeCatalog) -> ResourceServer {
        ResourceServer(
            documentFolder: { inputs.documentFolder.withLock { $0 } },
            // An unknown, deleted or broken theme still gets the default stylesheet.
            themeCSS: { id in themes.css(for: themes.resolve(id: id).theme) },
            allowRemoteImages: { inputs.allowsRemoteImages.withLock { $0 } },
            fetch: ResourceServer.liveFetch)
    }

    private static func makePage(server: ResourceServer) -> DocumentPage {
        let page = DocumentPage(server: server)
        // Shown once it has drawn its first content, so no empty white page flashes in dark mode.
        page.webView.alphaValue = 0
        return page
    }

    /// Shows `page` in the window and starts `session` on it.
    private func attach(page: DocumentPage, session: DocumentSession) {
        page.onMessage = { [weak self, weak page] message in
            guard let self, let page, page === self.page else { return }
            self.session.handle(message)
            // A tick, a scroll or a remote-image allowance may have changed what the server allows.
            self.syncInputs()
            if message == .ready { self.reveal(page) }
        }
        page.onLink = { [weak self, weak page] href in
            guard let self, let page, page === self.page else { return }
            self.session.handleLink(href)
        }
        page.onTerminate = { [weak self, weak page] in
            guard let self, let page, page === self.page else { return }
            self.pageEnded()
        }
        session.onChange = { [weak self, weak session] in
            guard let self, let session, session === self.session else { return }
            self.refresh()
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
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.12
                page.webView.animator().alphaValue = 1
            }, completionHandler: nil)
        }
    }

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
        remoteImagesAllowedHere = session.allowsRemoteImages && !services.settings.alwaysLoadRemoteImages
        session.onChange = nil
        session.stop()
        page.onMessage = nil
        page.onLink = nil
        page.onTerminate = nil
    }

    /// Builds a page and session for the file the retired session last showed.
    private func rebuildPage(focus: Bool) {
        guard !isStopped else { return }
        let url = session.url
        let loaded: LoadedDocument
        do {
            loaded = try DocumentLoader.load(url)
        } catch {
            // The new session notices the difference from the file and says what happened.
            loaded = openedDocument
        }
        let newPage = Self.makePage(server: server)
        let newSession = DocumentSession(
            url: url, loaded: loaded, page: newPage, settings: services.settings, positions: services.positions,
            highlights: services.highlights, undoManager: ticksUndoManager, environment: environment)
        // Before the page is ready this only sets the allowance; the first render uses it.
        if remoteImagesAllowedHere { newSession.handle(.loadRemoteImages) }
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

    /// Stops the session and every observer. Called when the document closes.
    func stop() {
        guard !isStopped else { return }
        isStopped = true
        session.stop()
        page.onMessage = nil
        page.onLink = nil
        page.onTerminate = nil
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        settingsObserver = nil
    }

    // MARK: - Keeping the window in step

    /// Copies the session's state into what the server reads. Called when it can change: after
    /// every page message (a remote-image allowance arrives as one), on every settings change and
    /// when a page is attached; a moved file updates the folder in `fileMoved(to:)`. Each call runs
    /// in the same main-actor turn as the patch it concerns, so it lands before the page can ask
    /// for what the patch shows.
    private func syncInputs() {
        let allows = session.allowsRemoteImages
        inputs.allowsRemoteImages.withLock { $0 = allows }
    }

    private func refresh() {
        sidebar.update(rows: SidebarModel.rows(for: session.document), selectedHeading: session.currentHeading)
        let progress = SidebarModel.toolbarProgress(for: session.document)
        progressLabel.stringValue = progress ?? ""
        // Hidden, not just empty, so VoiceOver finds no blank element.
        progressLabel.isHidden = progress == nil
        progressLabel.setAccessibilityLabel(progress.map { _ in
            let (done, total) = session.document.progress
            return "\(done) of \(total) tasks done"
        })
    }

    private func settingsChanged() {
        applyAppearance()
        syncInputs()
    }

    /// The window wears the theme's appearance, so the title bar and sidebar match the page.
    private func applyAppearance() {
        let theme = services.themes.resolve(id: services.settings.themeID).theme
        window?.appearance = switch theme.appearance {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        case .auto: nil
        }
    }

    func headingPicked(_ index: Int, byClick: Bool) {
        session.scrollToHeading(index)
        // A click hands the keyboard back to the document; arrow keys stay in the sidebar.
        if byClick { window?.makeFirstResponder(page.webView) }
    }

    // MARK: - Window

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

    // MARK: - Toolbar

    private func makeToolbar() -> NSToolbar {
        let toolbar = NSToolbar(identifier: Self.toolbarIdentifier)
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        return toolbar
    }

    private var toolbarItems: [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, Self.progressItem, Self.searchItem]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarItems }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarItems }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem?
    {
        switch itemIdentifier {
        case Self.progressItem:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            progressLabel.textColor = .secondaryLabelColor
            progressLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            progressLabel.isSelectable = false
            progressLabel.alignment = .right
            item.view = progressLabel
            item.label = "Progress"
            item.toolTip = "Tasks done"
            return item
        case Self.searchItem:
            let item = NSSearchToolbarItem(itemIdentifier: itemIdentifier)
            item.searchField.placeholderString = "Find"
            item.searchField.sendsWholeSearchString = true
            item.searchField.delegate = self
            item.searchField.setAccessibilityLabel("Find in document")
            item.label = "Find"
            searchToolbarItem = item
            return item
        default:
            return nil
        }
    }

    // MARK: - Search

    @objc func focusSearch(_ sender: Any?) {
        searchToolbarItem?.beginSearchInteraction()
    }

    /// Return finds the next match, Shift-Return the previous one.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        searchCommand(commandSelector, text: control.stringValue, modifiers: NSApp.currentEvent?.modifierFlags ?? [])
    }

    /// Handles a command from the search field: Return finds forwards, Shift-Return backwards.
    /// True when the command was handled.
    func searchCommand(_ command: Selector, text: String, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard command == #selector(NSResponder.insertNewline(_:)) else { return false }
        find(text, backwards: modifiers.contains(.shift))
        return true
    }

    private func find(_ text: String, backwards: Bool) {
        guard !text.isEmpty else { return }
        let page = page
        let findInPage = findInPage
        Task { @MainActor in
            if await !findInPage(page, text, backwards) { NSSound.beep() }
        }
    }
}

/// Holds the web view below the toolbar, so a rebuilt page can replace it in place.
@MainActor final class PageContainerViewController: NSViewController {
    override func loadView() {
        view = NSView()
    }

    private var onRetry: (() -> Void)?

    func show(_ webView: WKWebView) {
        onRetry = nil
        view.subviews.forEach { $0.removeFromSuperview() }
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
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
        view.subviews.forEach { $0.removeFromSuperview() }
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
        view.addSubview(stack)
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
