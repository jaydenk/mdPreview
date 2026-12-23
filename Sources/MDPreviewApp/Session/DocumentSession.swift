import Foundation
import MDPreviewCore
import os

/// One open document: loads the file, watches it, renders it to chunks, sends the page only what
/// changed, ticks through the core's checked one-byte write, and undoes ticks.
///
/// It has no interface of its own. The page reports through `handle(_:)` and `handleLink(_:)`, and
/// the session answers through `PageSink`. Nothing is sent to the page before it reports ready,
/// and nothing at all once `stop()` has been called: late watcher events, highlight arrivals and
/// the delayed position save all check for that.
@MainActor public final class DocumentSession {
    /// Everything the session does to the world outside the page, so tests can stand in for it.
    public struct Environment {
        var load: (URL) throws(LoadError) -> LoadedDocument
        var toggle: (TaskReference, URL) throws(ToggleError) -> ToggleResult
        /// Makes a watcher whose events arrive on the main queue.
        var makeWatcher: (URL, @escaping @Sendable (FileWatcher.Event) -> Void) -> FileWatcher
        var writeClipboard: (String) -> Void
        /// Acts on a link; calls the closure, on the main actor, if a linked document cannot be opened.
        var open: (LinkTarget, _ failed: @escaping () -> Void) -> Void
        /// Whether a file lies inside the app's own bundle (the bundled notices). Such a file is
        /// shown with its boxes disabled and never written, so nothing inside a signed bundle changes.
        var isInsideAppBundle: (URL) -> Bool
        /// Whether the reader has asked for less motion (System Settings › Accessibility › Display ›
        /// Reduce Motion). Off unless given, so nothing (a test least of all) reads the real setting
        /// without saying so; the app's live environment reads it.
        var reducesMotion: () -> Bool

        /// The clipboard and opening links have no defaults, so nothing (a test least of all)
        /// reaches the real ones without saying so.
        init(
            load: @escaping (URL) throws(LoadError) -> LoadedDocument = DocumentLoader.load,
            toggle: @escaping (TaskReference, URL) throws(ToggleError) -> ToggleResult = { task, url throws(ToggleError) in
                try TaskToggler.toggle(task, at: url)
            },
            makeWatcher: @escaping (URL, @escaping @Sendable (FileWatcher.Event) -> Void) -> FileWatcher = { url, onEvent in
                FileWatcher(url: url, queue: .main, onEvent: onEvent)
            },
            writeClipboard: @escaping (String) -> Void,
            open: @escaping (LinkTarget, _ failed: @escaping () -> Void) -> Void,
            isInsideAppBundle: @escaping (URL) -> Bool = Environment.isInsideAppBundle,
            reducesMotion: @escaping () -> Bool = { false }
        ) {
            self.load = load
            self.toggle = toggle
            self.makeWatcher = makeWatcher
            self.writeClipboard = writeClipboard
            self.open = open
            self.isInsideAppBundle = isInsideAppBundle
            self.reducesMotion = reducesMotion
        }

        /// Whether `url`, symbolic links resolved, is inside `Bundle.main`'s bundle.
        static func isInsideAppBundle(_ url: URL) -> Bool {
            BundlePath.isInside(url, bundle: Bundle.main.bundleURL)
        }
    }

    /// The texts the session shows on the page.
    enum Notice {
        static let couldNotRead = "Could not read the file."
        static let removed = "The file was removed. Showing the last version."
        static let changedNothingTicked = "The file changed, so nothing was ticked. Try again."
        static let missing = "The file is missing."
        static let readOnly = "This file is read-only."
        static let cannotTick = "This file cannot be ticked."
        static let couldNotUndo = "Could not undo: the file changed."
        static let copied = "Copied."
        static let notUTF8 = "This file is not valid UTF-8, so ticking is turned off."
        static func refusedLink(_ scheme: String) -> String { "That kind of link is not opened: \(scheme)" }
        static func refusedLinkCopy(_ scheme: String) -> String { "That kind of link is not copied: \(scheme)" }
        static let badWebLink = "That web address is badly formed, so it is not opened."
        static let badWebLinkCopy = "That web address is badly formed, so it is not copied."
        static let longLink = "That link is too long, so it is not opened."
        static let longLinkCopy = "That link is too long, so it is not copied."
        /// Fixed words: the anchor, like the file's name below, came from the document, so it is not
        /// repeated.
        static let noSuchHeading = "This document has no heading for that link."
        static let linkedDocumentNotOpened = "That linked document could not be opened."
    }

    private static let log = Logger(subsystem: "mdpreview.app", category: "session")

    public private(set) var url: URL
    /// The document shown and the identity of the file as last loaded or ticked (the watcher's
    /// baseline), together: what a page rebuilt after its web content process ended starts from
    /// when the file cannot be read then.
    public private(set) var current: LoadedDocument
    public private(set) var document: Document {
        get { current.document }
        set { current.document = newValue }
    }
    public private(set) var currentHeading: Int?
    public private(set) var isFileMissing = false
    /// The file is there but cannot be written (its permissions, or a read-only volume). Read when
    /// the session is made, on each reload and after a refused tick; false while the file is missing.
    public private(set) var isReadOnly: Bool
    /// The reader allows remote images everywhere, or has allowed them for this document.
    public var allowsRemoteImages: Bool { settings.alwaysLoadRemoteImages || remoteImagesAllowedHere }
    /// How many chunks the page currently shows.
    var shownChunkCount: Int { shown.count }
    /// Called when the document, its progress, the current heading, the missing state or the
    /// read-only state changed.
    public var onChange: (() -> Void)?

    /// Weak: the page's owner owns the session too.
    private weak var page: (any PageSink)?
    private let settings: AppSettings
    private let positions: PositionStore
    /// The theme a chosen theme is shown as (itself, or the default while its file cannot be loaded)
    /// and the revision of its stylesheet, which changes when the file is edited.
    private let resolveTheme: (String) -> (id: String, revision: String)
    private let highlights: HighlightCache
    private let undoManager: UndoManager
    private let environment: Environment
    private let positionSaveInterval: Duration
    private let highlightRefreshInterval: Duration

    /// The identity of the file as last loaded or ticked: the watcher's baseline.
    private var identity: FileIdentity {
        get { current.identity }
        set { current.identity = newValue }
    }
    private var isStarted = false
    /// Set by `stop()`; nothing is sent to the page after it.
    private(set) var isStopped = false

    // What the page shows. Meaningful once `hasRendered`.
    private(set) var hasRendered = false
    private var shown: [Chunk] = []
    private var shownBlockedImages = 0
    /// The theme the page was last given, and the revision of its stylesheet.
    private var shownTheme = (id: "", revision: "")
    var shownThemeID: String { shownTheme.id }
    private var shownAlwaysLoad = false
    /// The revision of the last patch sent. The page echoes it with each click, so a click made
    /// on content that has since been replaced (whose task indexes may now mean other tasks) can
    /// be recognised and ignored.
    private var pageRevision = 0

    private var remoteImagesAllowedHere = false
    /// A heading anchor to scroll to once the page has rendered (a link from another document).
    private var pendingAnchor: String?
    /// Code already asked for in this version of the document, so that each re-render does not
    /// ask again (and collect another arrival callback) for blocks still on their way. A block the
    /// cache refused because the highlighter was unavailable is taken out, so a later render asks
    /// again.
    private var requestedHighlights: Set<CodeKey> = []
    /// Blocks asked for whose outcome has not been reported yet.
    private var awaitingHighlights: Set<CodeKey> = []
    /// Tokens have arrived that the page does not show yet.
    private var hasUnshownHighlights = false
    /// The refresh scheduled to show newly arrived tokens, and when the last such refresh ran.
    private var highlightRefresh: Task<Void, Never>?
    private var lastHighlightRefresh: ContinuousClock.Instant?

    private var watcher: FileWatcher?
    /// Counts watchers, so an event from one that has since been replaced or stopped is ignored.
    private var watcherGeneration = 0
    private var isReloadScheduled = false
    private var settingsObserver: (any NSObjectProtocol)?

    // Positions. None is saved until the first render has restored the previous one.
    private var hasRestoredPosition = false
    /// Scroll reports the page sends before the restore's own: the first render's patch makes the
    /// page report where it stands (the top) before the restore moves it. Such a report is a place
    /// passed through on the way, and is neither remembered nor saved.
    private var reportsBeforeRestore = 0
    private var latestPosition: SavedPosition?
    private var lastSavedPosition: SavedPosition?
    private var lastSaveTime: ContinuousClock.Instant?
    private var pendingSave: Task<Void, Never>?
    /// The places this document's jumps started from (`JumpHistory`), for Back and Forward. The
    /// window carries it to the session of a page rebuilt after its web content process ended; it is
    /// never saved.
    private(set) var jumps = JumpHistory()
    /// Where the reader is, for Back and Forward: the place the page last reported, or the heading or
    /// edge the latest move is going to, until the page reports landing there. Nil until the page has
    /// reported (or the restore has said) where it stands.
    private var here: JumpHistory.Place?

    /// What an undo (or redo) looks for: the task's line as the tick left it, its index, and how
    /// many outside changes had been adopted when it was made.
    private struct UndoEntry {
        var lineText: String
        var index: Int
        var outsideChanges: Int
    }

    /// Increases each time the session adopts a document that changed for a reason other than its
    /// own tick: an edit by someone else. The session's own ticks never move a task's index, so an
    /// undo whose count still matches can find its task by index, however many ticks came since.
    private var outsideChanges = 0
    /// Counts renders (for tests and diagnostics).
    private(set) var renderCount = 0

    /// `positionSaveInterval` is how often, at most, a scroll position is saved, and
    /// `highlightRefreshInterval` how often, at most, the page is re-rendered to show highlighting
    /// that arrived while more is still coming; tests change them.
    init(url: URL, loaded: LoadedDocument, page: any PageSink, settings: AppSettings,
         positions: PositionStore, highlights: HighlightCache, undoManager: UndoManager, environment: Environment,
         resolveTheme: @escaping (String) -> (id: String, revision: String) = { ($0, "") },
         positionSaveInterval: Duration = .seconds(1), highlightRefreshInterval: Duration = .milliseconds(150))
    {
        self.url = url
        self.current = loaded
        self.page = page
        self.settings = settings
        self.positions = positions
        self.highlights = highlights
        self.undoManager = undoManager
        self.environment = environment
        self.resolveTheme = resolveTheme
        self.positionSaveInterval = positionSaveInterval
        self.highlightRefreshInterval = highlightRefreshInterval
        isReadOnly = Self.isReadOnly(url)
    }

    // MARK: - Lifecycle

    /// Begins watching the file and the settings. The page is rendered when it reports ready.
    public func start() {
        guard !isStarted, !isStopped else { return }
        isStarted = true
        settingsObserver = NotificationCenter.default.addObserver(
            forName: AppSettings.didChange, object: settings, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingsChanged() }
        }
        startWatcher()
    }

    /// Stops watching, saves the position and forgets this document's undo entries. Final.
    public func stop() {
        guard !isStopped else { return }
        pendingSave?.cancel()
        pendingSave = nil
        savePosition()
        isStopped = true
        highlightRefresh?.cancel()
        highlightRefresh = nil
        watcher?.stop()
        watcher = nil
        watcherGeneration += 1
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        settingsObserver = nil
        undoManager.removeAllActions(withTarget: self)
    }

    /// Saves the last position the page reported now, rather than when the save interval allows
    /// (the app is quitting, and AppKit does not close documents then).
    public func savePositionNow() {
        guard !isStopped else { return }
        pendingSave?.cancel()
        pendingSave = nil
        savePosition()
    }

    /// The file was moved or renamed (the same file, now at `newURL`).
    public func fileMoved(to newURL: URL) {
        guard !isStopped else { return }
        let oldURL = url
        url = newURL
        if let position = latestPosition ?? positions.position(for: oldURL) {
            positions.save(position, for: newURL)
            lastSavedPosition = position
        }
        guard isStarted else { return }
        watcher?.stop()
        startWatcher()
        // Settles a removal the old watcher may already have reported.
        reload()
    }

    // MARK: - Messages from the page

    public func handle(_ message: PageMessage) {
        guard !isStopped else { return }
        switch message {
        case .ready:
            firstRender()
        case .toggle(let index, let revision):
            // A click that raced a page update is dropped without a word; the reader can click again.
            guard revision == pageRevision else { return }
            toggle(task: index)
        case .copy(let text):
            environment.writeClipboard(text)
            notify(Notice.copied)
        case .scroll(let position, let heading, let byPage):
            scrolled(to: position, heading: heading, byPage: byPage)
        case .loadRemoteImages:
            remoteImagesAllowedHere = true
            refreshPage()
        case .hover:
            // The window shows the link's destination (`LinkStatus`); the document is not involved.
            break
        }
    }

    public func handleLink(_ href: String) {
        guard !isStopped else { return }
        guard !LinkLimit.isTooLong(href) else {
            notify(Notice.longLink)
            return
        }
        switch Self.followable(href, document: url) {
        case .anchor(let anchor):
            scrollToAnchor(anchor)
        case .refused(let scheme):
            // An empty link has no scheme to name and nothing to open.
            if Self.isWebScheme(scheme) {
                notify(Notice.badWebLink)
            } else if !scheme.isEmpty {
                notify(Notice.refusedLink(scheme))
            }
        case let target:
            environment.open(target) { [weak self] in
                MainActor.assumeIsolated { self?.notify(Notice.linkedDocumentNotOpened) }
            }
        }
    }

    /// What following `href` in the document at `document` does, as the app acts on it: classified
    /// by `LinkTarget.classify`, and a mail link keeps only the fields `LinkTarget.mailAddress`
    /// allows, judged from the address as written (as `classify` cleans it), and is refused when
    /// that cannot be judged. Following, Copy Link and the link status all use this.
    nonisolated static func followable(_ href: String, document: URL) -> LinkTarget {
        let target = LinkTarget.classify(href, relativeTo: document)
        guard case .mail = target else { return target }
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: href.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F })
        let written = String(scalars).trimmingCharacters(in: CharacterSet(charactersIn: " "))
        guard let kept = LinkTarget.mailAddress(written), let url = URL(string: kept) else {
            return .refused("mailto")
        }
        return .mail(url)
    }

    /// `http` and `https` are refused only when badly formed (`LinkTarget.classify`).
    nonisolated static func isWebScheme(_ scheme: String) -> Bool { scheme == "http" || scheme == "https" }

    /// Copy Link: copies what following `href` would open, under the same rules. A web or mail
    /// link is copied as its address, a local file (relative ones resolved against the document's
    /// folder) as its `file:` URL, and an anchor as this document at that heading. A refused link
    /// copies nothing.
    public func copyLink(_ href: String) {
        guard !isStopped else { return }
        guard !LinkLimit.isTooLong(href) else {
            notify(Notice.longLinkCopy)
            return
        }
        let text: String
        switch Self.followable(href, document: url) {
        case .web(let link), .mail(let link):
            text = link.absoluteString
        case .markdownFile(let file, let anchor):
            text = Self.address(of: file, anchor: anchor)
        case .otherFile(let file):
            text = file.absoluteString
        case .anchor(let anchor):
            text = Self.address(of: url, anchor: anchor)
        case .refused(let scheme):
            if Self.isWebScheme(scheme) {
                notify(Notice.badWebLinkCopy)
            } else if !scheme.isEmpty {
                notify(Notice.refusedLinkCopy(scheme))
            }
            return
        }
        environment.writeClipboard(text)
        notify(Notice.copied)
    }

    /// `file`'s URL, with `anchor` as its fragment when there is one.
    private static func address(of file: URL, anchor: String?) -> String {
        guard let anchor, var parts = URLComponents(url: file, resolvingAgainstBaseURL: true) else {
            return file.absoluteString
        }
        parts.fragment = anchor
        return parts.url?.absoluteString ?? file.absoluteString
    }

    /// Scrolls to where `anchor` leads (`place(forAnchor:)`): now if the page has rendered, otherwise
    /// straight after the first render (so it wins over the restored position). A notice says when
    /// it leads nowhere.
    public func scrollToAnchor(_ anchor: String) {
        guard !isStopped else { return }
        guard hasRendered else {
            pendingAnchor = anchor
            return
        }
        guard let place = place(forAnchor: anchor) else {
            notify(Notice.noSuchHeading)
            return
        }
        jump(to: place, kind: .leap)
    }

    /// The heading after (or before) `currentHeading`; nil when there is none. Above the first
    /// heading, the next one is the first.
    public func adjacentHeading(forward: Bool) -> Int? {
        let target = forward ? (currentHeading ?? -1) + 1 : (currentHeading ?? 0) - 1
        return document.headings.indices.contains(target) ? target : nil
    }

    /// How many remote images the page shows as blocked.
    public var blockedRemoteImages: Int { hasRendered ? shownBlockedImages : 0 }

    /// Goes to a heading: a jump, which Back undoes. `kind` is `.leap` for a click in the sidebar or
    /// a link to an anchor; a keyboard move in the sidebar or a heading command is a step, and a run
    /// of steps of one kind is one jump (`JumpHistory`).
    func scrollToHeading(_ index: Int, as kind: JumpHistory.Kind = .leap) {
        guard !isStopped, hasRendered, document.headings.indices.contains(index) else { return }
        jump(to: .heading(index), kind: kind)
    }

    /// Go ▸ Top and Bottom: a jump to the start or the end of the document.
    public func scrollToEdge(bottom: Bool) {
        guard !isStopped, hasRendered else { return }
        jump(to: .edge(bottom: bottom), kind: .leap)
    }

    // MARK: - Back and Forward

    /// Whether Back goes somewhere other than where the reader is.
    public var canGoBack: Bool {
        guard canMoveThroughJumps, let here else { return false }
        return jumps.canGoBack(from: here)
    }

    /// Whether Forward goes somewhere other than where the reader is.
    public var canGoForward: Bool {
        guard canMoveThroughJumps, let here else { return false }
        return jumps.canGoForward(from: here)
    }

    /// Back and Forward start from where the reader is, which is known once a jump has been
    /// recorded, unless the page was rebuilt and has not rendered yet.
    private var canMoveThroughJumps: Bool { !isStopped && hasRendered && here != nil }

    /// A page rebuilt after its web content process ended shows the same document in the same window:
    /// its session takes over the retired one's history, with any run of steps ended.
    func carryJumps(from retired: DocumentSession) {
        jumps = retired.jumps
        jumps.breakRun()
    }

    /// Returns to where the last jump started.
    public func goBack() {
        guard canMoveThroughJumps, let here, let place = jumps.back(from: here) else { return }
        move(to: place)
    }

    /// Goes again to where Back was last pressed.
    public func goForward() {
        guard canMoveThroughJumps, let here, let place = jumps.forward(from: here) else { return }
        move(to: place)
    }

    /// Records a jump of `kind` from where the reader is (if that is known yet) and makes it.
    private func jump(to target: JumpHistory.Place, kind: JumpHistory.Kind) {
        if let here { jumps.record(from: here, kind: kind) }
        move(to: target)
    }

    /// Asks the page to go to `place`, which is where the reader is from now on for Back and Forward,
    /// so a command given before the page reports landing goes on from there.
    private func move(to place: JumpHistory.Place) {
        switch place {
        case .position(let position): page?.scroll(to: position)
        case .heading(let index): page?.scrollToHeading(index)
        case .edge(let bottom): page?.scrollToEdge(bottom: bottom)
        }
        here = place
    }

    /// A report of where the page stands, made by the reader's scrolling or by the page's own
    /// (`byPage`: one of the app's moves, a restore, a placement after a patch or a theme settling).
    /// Only the reader's ends a run of steps. Either says where the reader is now, with one exception:
    /// while a move is going to a heading, a report from the page that is not at that heading is an
    /// earlier move's landing or a placement, and the heading stays where the reader is going. A
    /// report from the page landing at the heading or edge being gone to turns that target, wherever
    /// the history keeps it, into the position, so it compares with positions.
    private func noteReport(_ position: SavedPosition, heading: Int?, byPage: Bool) {
        guard byPage else {
            jumps.breakRun()
            here = .position(position)
            return
        }
        switch here {
        case .heading(let index):
            guard heading == index else { return }
            jumps.resolve(.heading(index), to: position)
        case .edge(let bottom):
            jumps.resolve(.edge(bottom: bottom), to: position)
        case .position, nil:
            break
        }
        here = .position(position)
    }

    /// The heading whose anchor is `anchor`, compared exactly, then ignoring case.
    private func headingIndex(forAnchor anchor: String) -> Int? {
        if let exact = document.headings.first(where: { $0.anchor == anchor }) { return exact.index }
        return document.headings.first { $0.anchor.caseInsensitiveCompare(anchor) == .orderedSame }?.index
    }

    /// Where a link to `anchor` leads, as in a browser: the heading with that anchor; failing that,
    /// the top of the document for an empty anchor or `top` in any letter case (HTML Standard,
    /// "Scrolling to a fragment"); otherwise nowhere.
    private func place(forAnchor anchor: String) -> JumpHistory.Place? {
        if let index = headingIndex(forAnchor: anchor) { return .heading(index) }
        return anchor.isEmpty || anchor.lowercased() == "top" ? .edge(bottom: false) : nil
    }

    // MARK: - Rendering

    private func render(_ document: Document) -> RenderedDocument {
        renderCount += 1
        let highlights = highlights
        return HTMLRenderer.render(document, options: RenderOptions(
            allowRemoteImages: allowsRemoteImages,
            tasksEnabled: !isFileMissing && document.isValidUTF8 && !environment.isInsideAppBundle(url),
            // The renderer calls this synchronously, on the caller's actor.
            highlights: { key in MainActor.assumeIsolated { highlights.tokens(for: key) } }))
    }

    /// Renders everything and replaces whatever the page held, then restores the position and
    /// sends the theme and the notices.
    private func firstRender() {
        guard let page else { return }
        let rendered = render(document)
        send(PagePatch(
            keep: 0, remove: 0, insert: rendered.chunks.map(\.html), lines: rendered.chunks.map(\.line),
            firstTasks: rendered.chunks.map(\.firstTask), firstHeadings: rendered.chunks.map(\.firstHeading)),
            to: page)
        shown = rendered.chunks
        hasUnshownHighlights = false
        hasRendered = true
        // The theme first: the page keeps a position restored while the theme's stylesheet loads
        // and places it again once the stylesheet has loaded, so it holds in the theme's metrics.
        shownTheme = resolveTheme(settings.themeID)
        page.setTheme(id: shownTheme.id, revision: shownTheme.revision)
        if let position = latestPosition ?? positions.position(for: url) {
            page.scroll(to: position)
            // The restored position counts as saved just now, so the page's first reports cannot
            // replace it before the reader has moved.
            reportsBeforeRestore = 1
            latestPosition = position
            here = .position(position)
            lastSavedPosition = position
            lastSaveTime = .now
        }
        hasRestoredPosition = true
        shownAlwaysLoad = settings.alwaysLoadRemoteImages
        shownBlockedImages = rendered.blockedRemoteImages
        page.setRemoteImageNotice(count: shownBlockedImages)
        if isFileMissing {
            page.showNotice(Notice.removed)
        } else if !document.isValidUTF8 {
            page.showNotice(Notice.notUTF8)
        }
        requestHighlights(rendered.wantedHighlights)
        if let anchor = pendingAnchor {
            pendingAnchor = nil
            // Not a jump: the place restored just before was never seen, so there is nothing to go
            // back to. The reader is at the anchor's place from now on.
            if let place = place(forAnchor: anchor) {
                move(to: place)
            } else if !isFileMissing, document.isValidUTF8 {
                // The page shows one notice at a time, and those about the file matter more.
                page.showNotice(Notice.noSuchHeading)
            }
        }
    }

    /// Renders the document again and sends the page what differs.
    private func refreshPage() {
        guard hasRendered, !isStopped, let page else { return }
        let rendered = render(document)
        adoptRendered(rendered, on: page)
    }

    private func adoptRendered(_ rendered: RenderedDocument, on page: any PageSink) {
        if let patch = PagePatch.between(shown, rendered.chunks) { send(patch, to: page) }
        shown = rendered.chunks
        // A render uses every token the cache holds.
        hasUnshownHighlights = false
        if rendered.blockedRemoteImages != shownBlockedImages {
            shownBlockedImages = rendered.blockedRemoteImages
            page.setRemoteImageNotice(count: shownBlockedImages)
        }
        requestHighlights(rendered.wantedHighlights)
    }

    /// Every patch makes a new revision, larger than any before it.
    private func send(_ patch: PagePatch, to page: any PageSink) {
        pageRevision += 1
        var patch = patch
        patch.revision = pageRevision
        page.apply(patch)
        Self.log.debug("Sent patch revision \(patch.revision, privacy: .public): keep \(patch.keep, privacy: .public), remove \(patch.remove, privacy: .public), insert \(patch.insert.count, privacy: .public)")
    }

    private func notify(_ text: String) {
        guard hasRendered, !isStopped else { return }
        page?.showNotice(text)
    }

    // MARK: - Highlighting

    private func requestHighlights(_ wanted: [CodeKey]) {
        guard document.byteCount <= highlights.documentByteLimit else { return }
        let new = wanted.filter { requestedHighlights.insert($0).inserted }
        guard !new.isEmpty else { return }
        awaitingHighlights.formUnion(new)
        highlights.request(new) { [weak self] key, outcome in self?.highlightSettled(key, outcome) }
    }

    /// The cache has reported what became of one of this document's code blocks. New tokens are
    /// shown at most once per `highlightRefreshInterval` while more blocks are on their way, and
    /// straight away (on the next turn) once every block asked for has been reported. Each refresh
    /// renders the whole document, so this bounds the renders and patches however many blocks
    /// arrive.
    func highlightSettled(_ key: CodeKey, _ outcome: HighlightCache.Outcome) {
        guard !isStopped else { return }
        awaitingHighlights.remove(key)
        switch outcome {
        case .highlighted: hasUnshownHighlights = true
        case .failed: break
        case .unavailable: requestedHighlights.remove(key)
        }
        guard hasUnshownHighlights else { return }
        let deadline: ContinuousClock.Instant
        if awaitingHighlights.isEmpty {
            highlightRefresh?.cancel()
            deadline = .now
        } else {
            guard highlightRefresh == nil else { return }
            deadline = max(.now, lastHighlightRefresh.map { $0 + highlightRefreshInterval } ?? .now)
        }
        highlightRefresh = Task { @MainActor [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard let self, !Task.isCancelled, !isStopped else { return }
            highlightRefresh = nil
            guard hasUnshownHighlights else { return }
            lastHighlightRefresh = .now
            refreshPage()
        }
    }

    // MARK: - Watching and reloading

    private func startWatcher() {
        watcherGeneration += 1
        let generation = watcherGeneration
        let watcher = environment.makeWatcher(url) { [weak self] event in
            Task { @MainActor in self?.watcherReported(event, generation: generation) }
        }
        if !watcher.start(baseline: identity) {
            Self.log.error("Cannot watch \(self.url.path, privacy: .private); changes will not be shown")
        }
        self.watcher = watcher
    }

    private func watcherReported(_ event: FileWatcher.Event, generation: Int) {
        guard generation == watcherGeneration, !isStopped else { return }
        switch event {
        case .changed: scheduleReload()
        case .removed: fileWentMissing()
        }
    }

    /// Events that arrive close together cause one reload, which reads the file as it is by then.
    private func scheduleReload() {
        guard !isReloadScheduled else { return }
        isReloadScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            isReloadScheduled = false
            guard !isStopped else { return }
            reload()
        }
    }

    /// Reads the file again and shows it. False when it could not be read: a missing file is
    /// shown as removed; any other failure leaves the page as it is, with a notice.
    @discardableResult
    private func reload() -> Bool {
        guard let loaded = loadForReload() else { return false }
        // Whatever differs in a plain reload was changed by someone else. (After a tick whose
        // read-back failed, the retry also holds that tick; counting it as outside is the safe side.)
        adopt(loaded.document, isOutsideChange: true)
        return true
    }

    private func loadForReload() -> LoadedDocument? {
        let loaded: LoadedDocument
        do {
            loaded = try environment.load(url)
        } catch {
            Self.log.notice("Reload failed (\(String(describing: error), privacy: .public)) for \(self.url.path, privacy: .private)")
            if error == .missing {
                fileWentMissing()
            } else {
                notify(Notice.couldNotRead)
            }
            return nil
        }
        identity = loaded.identity
        // What is shown now is what the watcher should compare with.
        watcher?.markSeen(loaded.identity)
        // A change of permissions alone also changes the identity, so it arrives as a reload.
        refreshReadOnly()
        return loaded
    }

    /// Reads whether the file is read-only now, and reports a change.
    private func refreshReadOnly() {
        let now = Self.isReadOnly(url)
        guard now != isReadOnly else { return }
        isReadOnly = now
        onChange?()
    }

    /// Whether the file at `url` exists but this process may not write it: `faccessat(2)` with the
    /// effective IDs refuses with EACCES (permissions or an access control list), EROFS (a
    /// read-only volume) or EPERM. Any other refusal (missing, say) is not read-only.
    static func isReadOnly(_ url: URL) -> Bool {
        guard faccessat(AT_FDCWD, url.path, W_OK, AT_EACCESS) != 0 else { return false }
        let code = errno
        return code == EACCES || code == EROFS || code == EPERM
    }

    /// Shows `newDocument`, which was just read from the file. `isOutsideChange` is false only
    /// when it differs from the shown document by nothing but the session's own tick.
    private func adopt(_ newDocument: Document, isOutsideChange: Bool) {
        let wasMissing = isFileMissing
        let wasValidUTF8 = document.isValidUTF8
        guard newDocument != document || wasMissing else { return }
        if newDocument != document {
            requestedHighlights.removeAll()
            if isOutsideChange { outsideChanges += 1 }
        }
        isFileMissing = false
        document = newDocument
        refreshPage()
        if wasValidUTF8 && !document.isValidUTF8 { notify(Notice.notUTF8) }
        onChange?()
    }

    private func fileWentMissing() {
        guard !isFileMissing else { return }
        isFileMissing = true
        isReadOnly = false
        refreshPage()
        notify(Notice.removed)
        onChange?()
    }

    // MARK: - Settings

    /// Gives the page the theme the chosen one resolves to now, if that is not what it shows, or
    /// its stylesheet has been edited since. The page is told which stylesheet to show, never left
    /// to ask for the choice again: a stylesheet it has already loaded is not fetched a second
    /// time, so a theme whose file went, came back or was edited would otherwise stay as it was.
    public func refreshTheme() {
        guard !isStopped, hasRendered else { return }
        let theme = resolveTheme(settings.themeID)
        guard theme != shownTheme else { return }
        shownTheme = theme
        page?.setTheme(id: theme.id, revision: theme.revision)
    }

    private func settingsChanged() {
        guard !isStopped, hasRendered else { return }
        refreshTheme()
        if settings.alwaysLoadRemoteImages != shownAlwaysLoad {
            shownAlwaysLoad = settings.alwaysLoadRemoteImages
            refreshPage()
        }
    }

    // MARK: - Ticks

    public func toggle(task index: Int) {
        guard !isStopped, document.tasks.indices.contains(index) else { return }
        tick(document.tasks[index])
    }

    /// Ticks `task` as the document last showed it, shows the result and registers its undo.
    private func tick(_ task: TaskItem) {
        guard !environment.isInsideAppBundle(url) else { return }
        let result: ToggleResult
        do {
            result = try environment.toggle(task.reference, url)
        } catch {
            Self.log.notice("Tick refused (\(String(describing: error), privacy: .public)) for \(self.url.path, privacy: .private)")
            tickFailed(error)
            return
        }
        // Seen first, then reloaded: a change by someone else in between is still reported.
        identity = result.identity
        watcher?.markSeen(result.identity)

        guard let loaded = loadForReload() else {
            // The file has changed even though it could not be read back: show the box as the
            // tick left it, and try reading again. No undo is registered without the new line.
            if hasRendered, !isFileMissing { page?.setChecked(task: task.index, result.isChecked) }
            scheduleReload()
            return
        }
        let ticked = loaded.document.tasks.first {
            $0.index == task.index && $0.line == task.line && $0.isChecked == result.isChecked
        }
        showTick(of: task.index, isChecked: result.isChecked, in: loaded.document)
        if let ticked {
            registerUndo(UndoEntry(lineText: ticked.lineText, index: ticked.index, outsideChanges: outsideChanges),
                         isChecked: result.isChecked)
        }
    }

    /// Shows the document as it is after a tick. When that differs from what the page shows only
    /// by the ticked box, the page's box is set and nothing else is sent, so a long list is not
    /// replaced and keyboard focus stays where it is. Anything else is patched as for a reload,
    /// including the case where the page no longer shows a render of the old model (the shared
    /// highlight cache may have dropped tokens it was rendered with).
    ///
    /// Whichever way it is shown, the new document counts as an outside change unless it differs
    /// from the old by the tick alone.
    private func showTick(of index: Int, isChecked: Bool, in newDocument: Document) {
        let isOutsideChange = !Self.differsOnlyByTick(document, newDocument, task: index, isChecked: isChecked)
        guard hasRendered, !isFileMissing, let page, render(document).chunks == shown else {
            adopt(newDocument, isOutsideChange: isOutsideChange)
            return
        }
        var expected = document
        expected.tasks[index].isChecked = isChecked
        let rendered = render(newDocument)
        guard rendered.chunks == render(expected).chunks else {
            adopt(newDocument, isOutsideChange: isOutsideChange)
            return
        }
        document = newDocument
        if isOutsideChange { outsideChanges += 1 }
        shown = rendered.chunks
        hasUnshownHighlights = false
        page.setChecked(task: index, isChecked)
        onChange?()
    }

    /// Whether `new` is `old` with task `index` ticked to `isChecked` and nothing else changed:
    /// that task's line differs by one character (its mark) and every other part is equal.
    static func differsOnlyByTick(_ old: Document, _ new: Document, task index: Int, isChecked: Bool) -> Bool {
        guard old.tasks.indices.contains(index), new.tasks.indices.contains(index) else { return false }
        let before = Array(old.tasks[index].lineText)
        let after = Array(new.tasks[index].lineText)
        guard before.count == after.count, zip(before, after).count(where: { $0 != $1 }) == 1 else { return false }
        var expected = old
        expected.tasks[index].isChecked = isChecked
        expected.tasks[index].lineText = new.tasks[index].lineText
        return expected == new
    }

    private func tickFailed(_ error: ToggleError) {
        // A refusal is news about the file: its permissions may have changed since it was read.
        refreshReadOnly()
        switch error {
        case .fileChanged:
            // A failed reload has said why already.
            if reload() { notify(Notice.changedNothingTicked) }
        case .fileMissing: notify(Notice.missing)
        case .notWritable: notify(Notice.readOnly)
        case .notUTF8, .notAFile: notify(Notice.cannotTick)
        }
    }

    // MARK: - Undo

    public func undoTick() { undoManager.undo() }
    public func redoTick() { undoManager.redo() }

    /// Registers the way back from a tick that left the task `isChecked`. Registered during an
    /// undo it lands on the redo stack, named for the action it redoes.
    private func registerUndo(_ entry: UndoEntry, isChecked: Bool) {
        undoManager.registerUndo(withTarget: self) { session in session.reverse(entry) }
        let isTickAction = undoManager.isUndoing ? !isChecked : isChecked
        undoManager.setActionName(isTickAction ? "Tick" : "Untick")
    }

    /// Finds the task the entry describes in the file as it is now and ticks it back. If it is not
    /// there, nothing is written and the entry is dropped.
    private func reverse(_ entry: UndoEntry) {
        guard !isStopped else { return }
        reload()
        guard let task = task(matching: entry) else {
            notify(Notice.couldNotUndo)
            return
        }
        tick(task)
    }

    /// The task the entry describes. While no outside change has been adopted since the entry was
    /// made, that is the task at its index, if its line still reads the same (later ticks of the
    /// session's own do not change that line, or the line would not match). Once the document has
    /// changed from outside, it is the one task whose line reads exactly as the entry's; none, or
    /// several (identical lines cannot be told apart), is no task.
    private func task(matching entry: UndoEntry) -> TaskItem? {
        if outsideChanges == entry.outsideChanges {
            guard document.tasks.indices.contains(entry.index) else { return nil }
            let task = document.tasks[entry.index]
            return task.lineText == entry.lineText ? task : nil
        }
        let candidates = document.tasks.filter { $0.lineText == entry.lineText }
        return candidates.count == 1 ? candidates[0] : nil
    }

    // MARK: - Scrolling and positions

    private func scrolled(to position: SavedPosition, heading: Int?, byPage: Bool) {
        if heading != currentHeading {
            currentHeading = heading
            onChange?()
        }
        guard hasRestoredPosition else { return }
        guard reportsBeforeRestore == 0 else {
            reportsBeforeRestore -= 1
            return
        }
        latestPosition = position
        noteReport(position, heading: heading, byPage: byPage)
        if let last = lastSaveTime, ContinuousClock.now - last < positionSaveInterval {
            scheduleSave(at: last + positionSaveInterval)
        } else {
            savePosition()
        }
    }

    private func scheduleSave(at deadline: ContinuousClock.Instant) {
        guard pendingSave == nil else { return }
        pendingSave = Task { @MainActor [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard let self, !Task.isCancelled, !isStopped else { return }
            pendingSave = nil
            savePosition()
        }
    }

    /// Saves the last position the page reported, if it has not been saved already.
    private func savePosition() {
        guard !isStopped, hasRestoredPosition, let position = latestPosition else { return }
        lastSaveTime = .now
        guard position != lastSavedPosition else { return }
        positions.save(position, for: url)
        lastSavedPosition = position
    }
}
