import Foundation
import MDPreviewCore
import os

/// The running viewer: wires the document, its layout, the view state, the terminal, the file
/// watcher, the highlighter, the position store and the clipboard together. Everything runs on
/// the main actor; the terminal, the watcher and the highlighter all call back there.
///
/// The only write it ever makes to the document is a tick through `TaskToggler.toggle`, and
/// only for a task the reader asked to tick.
@MainActor
final class Controller {
    /// How long a notice stays when no key is pressed.
    static let noticeDuration = Duration.seconds(4)

    private static let log = Logger(subsystem: "mdpreview.terminal", category: "Controller")

    private let terminal: Terminal
    /// The file shown; nil for standard input.
    private let file: URL?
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
    private let title: String
    private let highlights = HighlightStore()
    /// Starts a program (its path, then its arguments), waits for it to end and returns its exit
    /// status: the editor, `open` for the app and for Finder. Injectable; `HandOff.run` by default.
    private let runChild: @MainActor ([String]) -> Int32

    private var document: Document
    /// The identity of the file as first loaded: the watcher's baseline.
    private let initialIdentity: FileIdentity?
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
        self.file = input.file
        self.width = width
        self.positions = positions
        self.clipboard = clipboard
        self.copyRoute = Clipboard.route(environment: ProcessInfo.processInfo.environment)
        self.document = input.document
        self.initialIdentity = input.identity
        self.title = input.file?.lastPathComponent ?? "standard input"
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
    /// The watcher shows whatever the editor saved. Through `Terminal.whileReleased`, so Ctrl-Z in
    /// the editor stops the viewer with it, and `fg` brings both back.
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
        terminal.whileReleased { status = runChild(command) }
        // The editor's own exit status is its business (`:cq` in vim); only a command the shell
        // could not run (126, 127) or one that could not be started (-1) is reported, since the
        // shell's message was on the screen the viewer has just covered again.
        if status < 0 || status == 126 || status == 127 {
            Self.log.notice("The editor could not run (status \(status, privacy: .public))")
            setNotice("Could not run the editor")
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

    private func startWatching() {
        guard let file, let identity = initialIdentity else { return }
        let watcher = FileWatcher(url: file) { [weak self] event in
            // The watcher's queue is the main queue.
            MainActor.assumeIsolated { self?.fileEvent(event) }
        }
        if !watcher.start(baseline: identity) {
            Self.log.error("Cannot watch \(file.path, privacy: .private); changes will not be shown")
        }
        self.watcher = watcher
    }

    private var canTick: Bool { file != nil && document.isValidUTF8 }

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
        guard let file, let saved = positions.position(for: file) else { return }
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

    private func savePosition() {
        guard let file else { return }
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
