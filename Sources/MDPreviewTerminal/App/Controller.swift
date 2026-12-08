import Foundation
import MDPreviewCore
import os

/// The running viewer: wires the document, its layout, the view state, the terminal, the file
/// watcher, the highlighter, the position store and the clipboard together. Everything runs on
/// the main actor; the terminal, the watcher and the highlighter all call back there.
///
/// The only write it ever makes to the document is a tick through `TaskToggler.toggle`, and
/// only for a task the reader asked to tick.
///
/// Following a link to another Markdown file shows that file in place: the file, its name and
/// the watcher move to it, and Backspace comes back (`history`).
@MainActor
final class Controller {
    /// How long a notice stays when no key is pressed.
    static let noticeDuration = Duration.seconds(4)

    private static let log = Logger(subsystem: "mdpreview.terminal", category: "Controller")

    /// The most documents Backspace can go back through.
    static let historyLimit = 50

    private let terminal: Terminal
    /// The document's source. Replaced as a whole when a link is followed in place.
    private var shown: Shown
    /// The file shown; nil for standard input.
    private var file: URL? { shown.file }
    /// The name shown in the status bar: the file's name, or `standard input`.
    private var title: String { shown.title }
    /// The working directory when the viewer started, where standard input's relative links point.
    private let workingDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    /// `--width`: the most columns text may take, gutter included.
    private let width: Int?
    private let positions: PositionStore
    private let clipboard: Clipboard
    /// Where `c` sends code: the pasteboard, or the terminal over SSH (`Clipboard.route`).
    private let copyRoute: CopyRoute
    private let encoder: ANSIEncoder
    /// Code is highlighted only when the screen shows colour.
    private let usesColour: Bool
    private let highlights = HighlightStore()
    /// Starts a program (its path, then its arguments), waits for it to end and returns its exit
    /// status: the editor, `open` for the app, for Finder and for followed links. Injectable;
    /// `HandOff.run` by default.
    private let runChild: @MainActor ([String]) -> Int32

    private var document: Document
    /// The documents left by following links, the latest last; Backspace returns to it.
    private var history: [Visit] = []
    private var layout = LaidOutDocument(lines: [], codeBlocks: [], widestTableOverflow: 0)
    private var state: ViewState
    private var watcher: FileWatcher?
    private var noticeTimer: Task<Void, Never>?
    /// Set while a redraw for newly highlighted code is scheduled, so blocks that finish close
    /// together cause one new layout rather than one each.
    private var highlightRedrawScheduled = false
    private var finish: CheckedContinuation<Int32, Never>?
    private var hasQuit = false

    init(input: OpenedInput, terminal: Terminal, colour: ColourChoice, width: Int? = nil,
         positions: PositionStore = PositionStore(), clipboard: Clipboard = .system,
         runChild: @escaping @MainActor ([String]) -> Int32 = { HandOff.run($0) }) {
        self.terminal = terminal
        self.runChild = runChild
        let folder = input.file.map { $0.absoluteURL.standardizedFileURL.deletingLastPathComponent().path }
        self.shown = Shown(file: input.file, title: input.file?.lastPathComponent ?? "standard input",
                           identity: input.identity, linkFolder: folder.map { FollowedPath.realPath($0) ?? $0 })
        self.width = width
        self.positions = positions
        self.clipboard = clipboard
        self.copyRoute = Clipboard.route(environment: ProcessInfo.processInfo.environment)
        self.document = input.document
        // The viewer always draws on a terminal (`/dev/tty`).
        let usesColour = ColourPolicy.usesColour(
            colour, environment: ProcessInfo.processInfo.environment, outputIsTerminal: true)
        self.usesColour = usesColour
        self.encoder = ANSIEncoder(
            usesColour: usesColour, usesHyperlinks: ProcessInfo.processInfo.environment["TERM"] != "dumb")
        self.state = ViewState(size: terminal.size)
    }

    /// Runs until the reader quits; returns the exit status. A termination signal or a lost
    /// terminal (such as a closed pane) ends the process from inside `Terminal` instead, after
    /// `terminated` has saved the position and the terminal has been restored.
    func run() async -> Int32 {
        terminal.enter()
        state.size = terminal.size
        layout = layOutNewDocument()
        restorePosition()
        // Only once the saved position has been applied, so an early end cannot overwrite it.
        terminal.onTerminate = { [weak self] in self?.terminated() }
        requestHighlights()
        draw()
        startWatching()
        terminal.start(onKey: { [weak self] in self?.handle($0) }, onResize: { [weak self] in self?.resized() })
        // A size change between `enter` and `start` had no callback to report it.
        if terminal.size != state.size { resized() }
        return await withCheckedContinuation { finish = $0 }
    }

    // MARK: - Pure pieces

    /// The width text is laid out at: the pane, or `width` when narrower, less the gutter.
    nonisolated static func contentWidth(columns: Int, width: Int?) -> Int {
        max(1, min(columns, width ?? columns) - LayoutOptions.gutterWidth)
    }

    /// The notice after copying `text`: its number of lines, a final line break not starting
    /// another, and, through the terminal, that it went that way. A terminal cannot report
    /// whether it put the text on its clipboard, so that notice says only where the text went.
    nonisolated static func copiedNotice(for text: String, route: CopyRoute = .pasteboard) -> String {
        let scalars = text.unicodeScalars
        let lines = scalars.isEmpty ? 0 : scalars.count { $0 == "\n" } + (scalars.last == "\n" ? 0 : 1)
        let notice = lines == 1 ? "Copied 1 line" : "Copied \(lines) lines"
        return route == .terminal ? notice + " through the terminal" : notice
    }

    // MARK: - Events

    private func handle(_ key: Key) {
        guard !hasQuit else { return }
        // With reporting off a terminal sends no mouse reports; one that arrives anyway was sent
        // before reporting was turned off, and must not tick anything.
        if case .mouseDown = key, !state.isMouseOn { return }
        cancelNoticeTimer()
        for effect in state.handle(key, document: document, layout: layout) {
            perform(effect)
            if hasQuit { return }
        }
        draw()
        if state.notice != nil { startNoticeTimer() }
    }

    /// The window size changed, or the terminal was taken again (after a stop): lay out for the
    /// new width when it changed, keep the reader's place and focus, and redraw.
    private func resized() {
        guard !hasQuit else { return }
        let anchor = state.anchor(in: layout)
        let previous = previousFocus()
        let oldWidth = contentWidth
        state.size = terminal.size
        if contentWidth != oldWidth { layout = layOutCurrentDocument() }
        state.adopt(layout: layout, document: document, keeping: anchor, previousFocus: previous)
        draw()
    }

    private func fileEvent(_ event: FileWatcher.Event) {
        guard !hasQuit else { return }
        switch event {
        case .changed: reload()
        case .removed: setNotice("File removed")
        }
        draw()
    }

    // MARK: - Effects

    private func perform(_ effect: Effect) {
        switch effect {
        case .toggle(let index): toggle(index)
        case .copyCodeBlock(let index): copy(index)
        case .setMouseReporting(let on): terminal.setMouseReporting(on)
        case .repaint: terminal.repaint()  // The caller then draws, from a cleared screen.
        case .edit(let line): edit(at: line)  // The terminal, taken again, has redrawn.
        case .openInApp: openInApp()
        case .revealInFinder: revealInFinder()
        case .followLink(let destination): follow(destination)
        case .goBack: goBack()
        case .suspend: terminal.suspend()  // The caller redraws once it is back.
        case .quit: quit()
        }
    }

    private func toggle(_ index: Int) {
        guard let file else {
            setNotice("Cannot tick: reading from standard input")
            return
        }
        guard document.isValidUTF8 else {
            setNotice("Cannot tick: file is not valid UTF-8")
            return
        }
        guard document.tasks.indices.contains(index) else { return }
        do {
            let result = try TaskToggler.toggle(document.tasks[index].reference, at: file)
            // Seen first, then reloaded: a change by someone else in between is still reported.
            watcher?.markSeen(result.identity)
            reload()
        } catch {
            Self.log.notice("Tick refused (\(String(describing: error), privacy: .public)) for \(file.path, privacy: .private)")
            switch error {
            case .fileChanged:
                // A failed reload has said so already: keep that notice.
                if reload() { setNotice("File changed — try again") }
            case .notWritable: setNotice("Cannot tick: file is read-only")
            case .fileMissing: setNotice("File removed")
            case .notUTF8: setNotice("Cannot tick: file is not valid UTF-8")
            case .notAFile: setNotice("Cannot tick: not a file")
            }
        }
    }

    private func copy(_ index: Int) {
        guard layout.codeBlocks.indices.contains(index) else { return }
        let text = layout.codeBlocks[index].text
        if copyRoute == .terminal {
            // Over SSH this Mac's pasteboard is not the reader's, so it is left alone.
            guard let sequence = Clipboard.osc52Sequence(for: text) else {
                setNotice("Too long to copy through the terminal")
                return
            }
            terminal.writeControl(sequence)
            setNotice(Self.copiedNotice(for: text, route: .terminal))
            return
        }
        guard clipboard.copy(text) else {
            Self.log.error("Copying a code block to the clipboard failed")
            setNotice("Could not copy")
            return
        }
        setNotice(Self.copiedNotice(for: text))
    }

    // MARK: - Handing off

    /// Runs the reader's editor on the file at `line`, with the terminal given up (the normal
    /// screen, the original settings) until it ends; then takes the terminal again and redraws.
    /// The watcher shows whatever the editor saved. Through `Terminal.whileChildRuns`, so Ctrl-Z in
    /// the editor stops the viewer with it and `fg` brings both back, and Ctrl-C ends only the editor.
    private func edit(at line: Int) {
        guard let file else {
            setNotice("Cannot edit standard input")
            return
        }
        guard let command = HandOff.editorCommand(
            environment: ProcessInfo.processInfo.environment, file: file, line: line) else {
            setNotice("Set VISUAL or EDITOR to edit")
            return
        }
        var status: Int32 = 0
        terminal.whileChildRuns { status = runChild(command) }
        if let notice = Self.editorNotice(status: status) {
            Self.log.notice("The editor ended with status \(status, privacy: .public)")
            setNotice(notice)
        }
    }

    /// What to say after the editor ends with `status` (from `runChild`), or nil for nothing.
    ///
    /// The editor's own exit status is its business (`:cq` in vim). 126 and 127 are what `sh`
    /// exits with when it cannot run the command (not executable, not found), and its message was
    /// on the screen the viewer has just covered again, so they are reported. The wait status
    /// cannot tell that from an editor that itself exits 126 or 127, so the notice gives the
    /// status and is true either way. -1: the program could not be started at all.
    nonisolated static func editorNotice(status: Int32) -> String? {
        switch status {
        case ..<0: "Could not start the editor"
        case 126, 127: "Editor ended with status \(status) — check VISUAL or EDITOR"
        default: nil
        }
    }

    /// `open -b io.github.jaydenk.mdPreview` on the file. `open` fails when no application has
    /// that bundle identifier.
    private func openInApp() {
        guard let file else {
            setNotice("Cannot open standard input in the app")
            return
        }
        if runChild(HandOff.openInAppCommand(file: file)) != 0 { setNotice("The mdPreview app is not installed") }
    }

    /// `open -R` on the file: Finder selects it and opens nothing.
    private func revealInFinder() {
        guard let file else {
            setNotice("Cannot reveal standard input in Finder")
            return
        }
        if runChild(HandOff.revealCommand(file: file)) != 0 { setNotice("Could not reveal the file in Finder") }
    }

    /// Saves the position (not for standard input), stops watching, restores the terminal and
    /// ends `run` with status 0.
    private func quit() {
        guard !hasQuit else { return }
        cancelNoticeTimer()
        savePosition()
        hasQuit = true
        watcher?.stop()
        terminal.leave()
        finish?.resume(returning: 0)
        finish = nil
    }

    /// The process is about to end from inside `Terminal` (a termination signal or a lost
    /// terminal): save the position, as quitting does. Quick, and never touches the terminal.
    private func terminated() {
        guard !hasQuit else { return }
        cancelNoticeTimer()
        savePosition()
        hasQuit = true
    }

    // MARK: - The document

    /// Reads the file again; false (with the notice `Cannot read file`) when it cannot be read.
    /// On failure the document on screen stays. A document equal to the one shown (a change to
    /// metadata only, or a tick already reflected) changes nothing.
    @discardableResult
    private func reload() -> Bool {
        guard let file else { return false }
        let loaded: LoadedDocument
        do {
            loaded = try DocumentLoader.load(file)
        } catch {
            Self.log.notice("Reload failed (\(String(describing: error), privacy: .public)) for \(file.path, privacy: .private)")
            setNotice("Cannot read file")
            return false
        }
        if loaded.document != document { show(loaded.document) }
        watcher?.markSeen(loaded.identity)
        return true
    }

    /// Shows a new version of the document, keeping the reader's place and focus.
    private func show(_ newDocument: Document) {
        let anchor = state.anchor(in: layout)
        let previous = previousFocus()
        document = newDocument
        layout = layOutNewDocument()
        state.adopt(layout: layout, document: document, keeping: anchor, previousFocus: previous)
        requestHighlights()
    }

    /// Watches the file shown, from the identity it was read with.
    private func startWatching() {
        guard let file, let baseline = shown.identity else { return }
        let watcher = FileWatcher(url: file) { [weak self] event in
            // The watcher's queue is the main queue.
            MainActor.assumeIsolated { self?.fileEvent(event) }
        }
        if !watcher.start(baseline: baseline) {
            Self.log.error("Cannot watch \(file.path, privacy: .private); changes will not be shown")
        }
        self.watcher = watcher
    }

    private var canTick: Bool { file != nil && document.isValidUTF8 }

    // MARK: - Following links

    /// Where the document on screen came from.
    private struct Shown {
        /// Nil for standard input.
        var file: URL?
        /// The name in the status bar and the window title.
        var title: String
        /// The identity of the file as read: the watcher's baseline. Nil for standard input.
        var identity: FileIdentity?
        /// Whether its place is saved and restored. Always for a file named on the command line;
        /// for one reached by a link, only when no symbolic link is involved in its path
        /// (`FollowedPath.remembersPlace`), so the positions file never records where one points.
        var remembersPlace = true
        /// The folder, as text, that the next followed link's path is joined to when deciding
        /// `remembersPlace`: for a file named on the command line, its folder with symbolic links
        /// resolved; for one reached by a link, its folder exactly as the link reached it, so any
        /// symbolic link on the way still counts.
        var linkFolder: String?
    }

    /// A document left by following a link: where to come back to, and how it looked.
    private struct Visit {
        var shown: Shown
        var anchor: ViewAnchor
        var focus: (stop: Stop, text: String)?
        var linkFocus: LinkFocus?
    }

    /// Follows a link: `LinkAction.decide` chooses what happens, from what `LinkResolver.target`
    /// makes of the destination and what is on disk there; this only does it. From standard input
    /// there is no folder for a relative path to mean anything in (`workingDirectory: nil`).
    private func follow(_ destination: String) {
        let target = LinkResolver.target(destination, documentURL: file, workingDirectory: nil)
        let kind = target?.localURL.map(LocalKind.of)
        switch LinkAction.decide(destination: destination, target: target, kind: kind, currentFile: file) {
        case .showHeading(let anchor): showHeading(anchor: anchor)
        case .nothing: break
        case .openInPlace(let url, let anchor):
            let remembers = shown.linkFolder.map { FollowedPath.remembersPlace(destination, inFolder: $0, opened: url) } ?? false
            openInPlace(url, anchor: anchor, remembersPlace: remembers)
        case .reveal(let url): reveal(url)
        case .openAddress(let address):
            if runChild(HandOff.openAddressCommand(address)) != 0 { setNotice("Could not open the link") }
        case .notice(let text): setNotice(text)
        }
    }

    private func showHeading(anchor: String) {
        if !state.showHeading(anchor: anchor, document: document, layout: layout) {
            setNotice("No heading for #\(anchor)")
        }
    }

    /// Reveals a linked file or folder in Finder (`open -R`), which selects it and runs nothing.
    private func reveal(_ url: URL) {
        if runChild(HandOff.revealCommand(file: url)) != 0 { setNotice("Could not reveal \(url.lastPathComponent) in Finder") }
    }

    /// Shows a linked Markdown file, which `LinkAction` found to be a regular file, in place of
    /// this one, at `anchor` when given, else where it was last left. It is read with the size
    /// limit and UTF-8 handling of a file named on the command line.
    private func openInPlace(_ url: URL, anchor: String?, remembersPlace: Bool) {
        let loaded: LoadedDocument
        do {
            loaded = try DocumentLoader.load(url)
        } catch {
            Self.log.notice("Following a link failed (\(String(describing: error), privacy: .public)) for \(url.path, privacy: .private)")
            setNotice(LinkAction.notice(for: error, name: url.lastPathComponent))
            return
        }
        if file != nil {
            savePosition()
            history.append(Visit(shown: shown, anchor: state.anchor(in: layout), focus: previousFocus(),
                                 linkFocus: state.linkFocus))
            if history.count > Self.historyLimit { history.removeFirst(history.count - Self.historyLimit) }
        }
        showInPlace(Shown(file: url, title: url.lastPathComponent, identity: loaded.identity,
                          remembersPlace: remembersPlace, linkFolder: url.deletingLastPathComponent().path),
                    document: loaded.document)
        if let anchor {
            showHeading(anchor: anchor)
        } else {
            restorePosition()
        }
    }

    /// Backspace: shows the document the last link was followed from, where it was left. One that
    /// cannot be read now stays in the history, so a later Backspace can still go back to it.
    private func goBack() {
        guard let visit = history.last else {
            setNotice("Nothing to go back to")
            return
        }
        guard let file = visit.shown.file, LocalKind.of(file) == .regularFile,
              let loaded = try? DocumentLoader.load(file) else {
            setNotice("Cannot go back: \(visit.shown.title) cannot be read")
            return
        }
        history.removeLast()
        savePosition()
        var shown = visit.shown
        shown.identity = loaded.identity
        showInPlace(shown, document: loaded.document)
        state.linkFocus = visit.linkFocus
        state.adopt(layout: layout, document: document, keeping: visit.anchor, previousFocus: visit.focus)
    }

    /// Makes `shown` the document shown, from the top, with nothing focused: its name in the
    /// status bar and the window title, and the watcher moved to its file.
    private func showInPlace(_ shown: Shown, document: Document) {
        watcher?.stop()
        watcher = nil
        self.shown = shown
        terminal.setTitle(title)
        self.document = document
        var fresh = ViewState(size: state.size)
        fresh.isMouseOn = state.isMouseOn
        state = fresh
        layout = layOutNewDocument()
        state.adopt(layout: layout, document: document, keeping: ViewAnchor(sourceLine: 1, offset: 0, focusRow: nil),
                    previousFocus: nil)
        requestHighlights()
        startWatching()
    }

    // MARK: - Layout

    private var contentWidth: Int { Self.contentWidth(columns: state.size.columns, width: width) }

    private var layoutOptions: LayoutOptions {
        LayoutOptions(width: contentWidth, documentURL: file, workingDirectory: workingDirectory)
    }

    /// A layout of a document just loaded, using whatever highlighting is already known for its code.
    private func layOutNewDocument() -> LaidOutDocument {
        let plain = DocumentLayout.layOut(document, options: layoutOptions)
        guard usesColour else { return plain }
        let known = highlights.known(for: plain.codeBlocks)
        return known.isEmpty ? plain : DocumentLayout.layOut(document, options: layoutOptions, highlights: known)
    }

    /// A new layout of the document on screen, whose code blocks the current layout already lists.
    private func layOutCurrentDocument() -> LaidOutDocument {
        DocumentLayout.layOut(
            document, options: layoutOptions, highlights: usesColour ? highlights.known(for: layout.codeBlocks) : [:])
    }

    /// The focused stop and the text that identifies it, for `ViewState.adopt`.
    private func previousFocus() -> (stop: Stop, text: String)? {
        guard let focus = state.focus, let text = ViewState.focusText(of: focus, in: document) else { return nil }
        return (focus, text)
    }

    // MARK: - Highlighting

    private func requestHighlights() {
        guard usesColour, !layout.codeBlocks.isEmpty else { return }
        highlights.request(layout.codeBlocks) { [weak self] in self?.highlightArrived() }
    }

    private func highlightArrived() {
        guard !highlightRedrawScheduled, !hasQuit else { return }
        highlightRedrawScheduled = true
        Task { [weak self] in self?.applyHighlights() }
    }

    private func applyHighlights() {
        highlightRedrawScheduled = false
        guard !hasQuit else { return }
        let anchor = state.anchor(in: layout)
        let previous = previousFocus()
        layout = layOutCurrentDocument()
        // Same document, same width, only new colours: a copy choice or search stays open.
        state.adopt(layout: layout, document: document, keeping: anchor, previousFocus: previous, keepsMode: true)
        draw()
    }

    // MARK: - Drawing and notices

    private func draw() {
        guard !hasQuit else { return }
        let lines = ScreenFrame.compose(state: state, document: document, layout: layout, title: title, canTick: canTick)
        terminal.draw(lines.map(encoder.encode))
    }

    private func setNotice(_ text: String) {
        state.notice = text
        startNoticeTimer()
    }

    /// Clears the notice after `noticeDuration` unless a key or a newer notice comes first.
    private func startNoticeTimer() {
        cancelNoticeTimer()
        noticeTimer = Task { [weak self] in
            try? await Task.sleep(for: Controller.noticeDuration)
            guard !Task.isCancelled else { return }
            self?.noticeExpired()
        }
    }

    private func cancelNoticeTimer() {
        noticeTimer?.cancel()
        noticeTimer = nil
    }

    private func noticeExpired() {
        noticeTimer = nil
        guard !hasQuit, state.notice != nil else { return }
        state.notice = nil
        draw()
    }

    // MARK: - Position

    private func restorePosition() {
        guard let file, shown.remembersPlace, let saved = positions.position(for: file) else { return }
        var previous: (stop: Stop, text: String)?
        if let kind = saved.focusKind, let index = saved.focusIndex, let text = saved.focusText {
            switch kind {
            case Self.headingKind: previous = (.heading(index), text)
            case Self.taskKind: previous = (.task(index), text)
            default: break
            }
        }
        state.adopt(layout: layout, document: document,
                    keeping: ViewAnchor(sourceLine: saved.sourceLine, offset: 0, focusRow: nil), previousFocus: previous)
    }

    /// Saves the place in the file shown, unless it is standard input or a document whose place
    /// is not remembered (`Shown.remembersPlace`). Every save (quitting, a termination signal,
    /// going back, following a link onwards) comes through here.
    private func savePosition() {
        guard let file, shown.remembersPlace else { return }
        var position = SavedPosition(sourceLine: state.anchor(in: layout).sourceLine)
        if let (stop, text) = previousFocus() {
            switch stop {
            case .heading(let index): (position.focusKind, position.focusIndex) = (Self.headingKind, index)
            case .task(let index): (position.focusKind, position.focusIndex) = (Self.taskKind, index)
            }
            position.focusText = text
        }
        positions.save(position, for: file)
    }

    private static let headingKind = "heading"
    private static let taskKind = "task"
}
