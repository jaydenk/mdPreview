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
    static let tabbingIdentifier = "mdPreview.document"
    static let toolbarIdentifier = "mdPreview.document"
    static let progressItem = NSToolbarItem.Identifier("mdPreview.progress")
    static let searchItem = NSToolbarItem.Identifier("mdPreview.search")
    static let defaultContentSize = NSSize(width: 900, height: 700)
    static let minimumContentSize = NSSize(width: 480, height: 320)

    /// How many times the page may be rebuilt after its web content process ends, within
    /// `rebuildWindow`, before the window stops trying.
    private static let rebuildLimit = 3
    private static let rebuildWindow: Duration = .seconds(60)
    private static let log = Logger(subsystem: "mdpreview.app", category: "window")

    private(set) var session: DocumentSession
    private(set) var page: DocumentPage
    /// The text the toolbar's progress item shows; empty when the document has no tasks.
    var progressText: String { progressLabel.stringValue }

    private let services: AppServices
    private let environment: DocumentSession.Environment
    private let inputs: PageInputs
    private let ticksUndoManager = UndoManager()
    /// The file as first opened: what a rebuilt session starts from if the file cannot be read then.
    private let openedDocument: LoadedDocument

    private let splitViewController = NSSplitViewController()
    private let sidebar = SidebarViewController()
    private let content = PageContainerViewController()
    private let progressLabel = NSTextField(labelWithString: "")
    private var searchToolbarItem: NSSearchToolbarItem?
    private var settingsObserver: (any NSObjectProtocol)?
    private var rebuilds: [ContinuousClock.Instant] = []
    private var isStopped = false

    /// `frameAutosaveName` is nil only in tests, which must not write the frame to any defaults.
    init(url: URL, loaded: LoadedDocument, services: AppServices,
         environment: DocumentSession.Environment = DocumentWindowController.liveEnvironment,
         frameAutosaveName: NSWindow.FrameAutosaveName? = DocumentWindowController.frameAutosaveName)
    {
        self.services = services
        self.environment = environment
        self.openedDocument = loaded
        let inputs = PageInputs(documentFolder: url.deletingLastPathComponent())
        self.inputs = inputs
        let page = Self.makePage(inputs: inputs, themes: services.themes)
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

        buildSplitView()
        window.contentViewController = splitViewController
        window.setContentSize(Self.defaultContentSize)
        window.toolbar = makeToolbar()
        // Set once the window has its content, so a saved frame is applied to the finished window.
        if let frameAutosaveName { windowFrameAutosaveName = frameAutosaveName }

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

    private static func makePage(inputs: PageInputs, themes: ThemeCatalog) -> DocumentPage {
        let server = ResourceServer(
            documentFolder: { inputs.documentFolder.withLock { $0 } },
            // An unknown, deleted or broken theme still gets the default stylesheet.
            themeCSS: { id in themes.css(for: themes.resolve(id: id).theme) },
            allowRemoteImages: { inputs.allowsRemoteImages.withLock { $0 } },
            fetch: ResourceServer.liveFetch)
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

    /// The web content process ended, leaving the page blank: build a new page and session for
    /// the same file. The old session saves the position as it stops and the new one restores it.
    private func pageEnded() {
        guard !isStopped else { return }
        let now = ContinuousClock.now
        rebuilds = rebuilds.filter { now - $0 < Self.rebuildWindow } + [now]
        guard rebuilds.count <= Self.rebuildLimit else {
            Self.log.fault("The page ended \(Self.rebuildLimit + 1, privacy: .public) times in a minute; not rebuilding it again")
            return
        }
        Self.log.error("Rebuilding the page after its web content process ended")

        let oldPage = page
        let oldSession = session
        let wasFocused = window?.firstResponder === oldPage.webView
        // Allowed for this document only, as opposed to everywhere by the setting.
        let remoteImagesAllowedHere = oldSession.allowsRemoteImages && !services.settings.alwaysLoadRemoteImages
        oldSession.onChange = nil
        oldSession.stop()
        oldPage.onMessage = nil
        oldPage.onLink = nil
        oldPage.onTerminate = nil

        let url = oldSession.url
        let loaded: LoadedDocument
        do {
            loaded = try DocumentLoader.load(url)
        } catch {
            // The new session notices the difference from the file and says what happened.
            loaded = openedDocument
        }
        let newPage = Self.makePage(inputs: inputs, themes: services.themes)
        let newSession = DocumentSession(
            url: url, loaded: loaded, page: newPage, settings: services.settings, positions: services.positions,
            highlights: services.highlights, undoManager: ticksUndoManager, environment: environment)
        if remoteImagesAllowedHere { newSession.handle(.loadRemoteImages) }
        page = newPage
        session = newSession
        attach(page: newPage, session: newSession)
        if wasFocused { window?.makeFirstResponder(newPage.webView) }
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

    private func syncInputs() {
        let allows = session.allowsRemoteImages
        inputs.allowsRemoteImages.withLock { $0 = allows }
    }

    private func refresh() {
        sidebar.update(rows: SidebarModel.rows(for: session.document), selectedHeading: session.currentHeading)
        let progress = SidebarModel.toolbarProgress(for: session.document)
        progressLabel.stringValue = progress ?? ""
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

    private func headingPicked(_ index: Int, byClick: Bool) {
        session.scrollToHeading(index)
        // A click hands the keyboard back to the document; arrow keys stay in the sidebar.
        if byClick { window?.makeFirstResponder(page.webView) }
    }

    // MARK: - Window

    private func buildSplitView() {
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
        guard commandSelector == #selector(NSResponder.insertNewline(_:)) else { return false }
        let backwards = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
        find(control.stringValue, backwards: backwards)
        return true
    }

    private func find(_ text: String, backwards: Bool) {
        guard !text.isEmpty else { return }
        let page = page
        Task { @MainActor in
            if await !page.find(text, backwards: backwards) { NSSound.beep() }
        }
    }
}

/// Holds the web view below the toolbar, so a rebuilt page can replace it in place.
@MainActor final class PageContainerViewController: NSViewController {
    override func loadView() {
        view = NSView()
    }

    func show(_ webView: WKWebView) {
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
}
