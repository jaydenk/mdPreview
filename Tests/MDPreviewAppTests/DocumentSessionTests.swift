import Foundation
import Synchronization
import Testing

@testable import MDPreviewApp
@testable import MDPreviewCore

// MARK: - A stand-in for the page

/// Records everything the session sends, and keeps the page's chunks as HTML strings by applying
/// each patch (and each `setChecked`) the way the real page would, so a test can compare them with
/// a fresh render of the file.
@MainActor final class RecordingPage: PageSink {
    enum Event: Equatable {
        case patch(PagePatch)
        case checked(task: Int, Bool)
        case scroll(SavedPosition)
        case heading(Int)
        case edge(bottom: Bool)
        case theme(String, revision: String = "")
        case notice(String)
        case remoteImages(Int)
    }

    private(set) var events: [Event] = []
    private(set) var chunks: [String] = []
    private(set) var firstTasks: [Int] = []
    /// The revision of the last patch applied, which the page sends back with each click.
    private(set) var revision = 0
    let conditions = Conditions()

    func apply(_ patch: PagePatch) {
        guard patch.keep >= 0, patch.remove >= 0, patch.keep + patch.remove <= chunks.count else {
            Issue.record("patch \(patch.keep)+\(patch.remove) does not fit \(chunks.count) chunks")
            return
        }
        chunks.replaceSubrange(patch.keep..<(patch.keep + patch.remove), with: patch.insert)
        #expect(chunks.count == patch.lines.count)
        #expect(chunks.count == patch.firstTasks.count)
        #expect(chunks.count == patch.firstHeadings.count)
        firstTasks = patch.firstTasks
        #expect(patch.revision > revision, "patch revision \(patch.revision) after \(revision)")
        revision = patch.revision
        record(.patch(patch))
    }

    /// Flips the `checked` attribute of the task's box in the chunk that holds it, which is what
    /// the real page's checkbox shows after `setChecked`.
    func setChecked(task: Int, _ isChecked: Bool) {
        if let index = chunkHolding(task: task) {
            let marker = "data-t=\"\(task - firstTasks[index])\" data-stop aria-label=\""
            var html = chunks[index]
            if let start = html.range(of: marker),
               let close = html[start.upperBound...].firstIndex(of: "\"")
            {
                let after = html.index(after: close)
                let hasChecked = html[after...].hasPrefix(" checked")
                if isChecked && !hasChecked {
                    html.insert(contentsOf: " checked", at: after)
                } else if !isChecked && hasChecked {
                    html.removeSubrange(after..<html.index(after, offsetBy: 8))
                }
                chunks[index] = html
            } else {
                Issue.record("setChecked for task \(task), which the page does not show")
            }
        } else {
            Issue.record("setChecked for task \(task), which no chunk holds")
        }
        record(.checked(task: task, isChecked))
    }

    func scroll(to position: SavedPosition) { record(.scroll(position)) }
    func scrollToHeading(_ index: Int) { record(.heading(index)) }
    func scrollToEdge(bottom: Bool) { record(.edge(bottom: bottom)) }
    func setTheme(id: String, revision: String) { record(.theme(id, revision: revision)) }
    func showNotice(_ text: String) { record(.notice(text)) }
    func setRemoteImageNotice(count: Int) { record(.remoteImages(count)) }

    private func record(_ event: Event) {
        events.append(event)
        conditions.changed()
    }

    private func chunkHolding(task: Int) -> Int? {
        for index in firstTasks.indices {
            let end = index + 1 < firstTasks.count ? firstTasks[index + 1] : Int.max
            if firstTasks[index] <= task && task < end { return index }
        }
        return nil
    }

    // MARK: Reading what was recorded

    /// The number of events so far, to look at only what comes after.
    var mark: Int { events.count }

    func events(since mark: Int) -> [Event] { Array(events[mark...]) }

    func patches(since mark: Int = 0) -> [PagePatch] {
        events(since: mark).compactMap { if case .patch(let patch) = $0 { patch } else { nil } }
    }

    func notices(since mark: Int = 0) -> [String] {
        events(since: mark).compactMap { if case .notice(let text) = $0 { text } else { nil } }
    }

    func remoteImageCounts(since mark: Int = 0) -> [Int] {
        events(since: mark).compactMap { if case .remoteImages(let count) = $0 { count } else { nil } }
    }

    /// Waits until an event after `mark` matches.
    func waitForEvent(since mark: Int, _ matches: @escaping (Event) -> Bool) async -> Bool {
        await conditions.wait { self.events(since: mark).contains(where: matches) }
    }

    func waitForPatch(since mark: Int) async -> Bool {
        await waitForEvent(since: mark) { if case .patch = $0 { true } else { false } }
    }

    func waitForNotice(_ text: String, since mark: Int) async -> Bool {
        await waitForEvent(since: mark) { $0 == .notice(text) }
    }
}

// MARK: - A session over a real temporary file

private let sharedHighlighter = Highlighter()

/// Counts the requests a stand-in highlighter serves.
private final class HighlightCalls: Sendable {
    private let count = Mutex(0)
    func record() { count.withLock { $0 += 1 } }
    var total: Int { count.withLock { $0 } }
}

@MainActor private final class Harness {
    let folder: URL
    let file: URL
    let suiteName = "mdpreview.tests.session.\(UUID().uuidString)"
    let defaults: UserDefaults
    let settings: AppSettings
    let positions: PositionStore
    let highlights: HighlightCache
    let undoManager = UndoManager()
    let page = RecordingPage()
    private(set) var session: DocumentSession!

    private(set) var clipboard: [String] = []
    private(set) var opened: [LinkTarget] = []
    private(set) var loads = 0
    private(set) var toggles = 0
    var failLoads = false
    /// Whether the stand-in link opener reports that it could not open what it was given.
    var failOpens = false
    /// Runs straight after a successful tick, before the session reads the file back.
    var afterToggle: (() -> Void)?
    private(set) var changes = 0
    /// What a chosen theme resolves to, and its revision; a test changes it to stand for a theme file
    /// going, returning or being edited.
    var resolveTheme: (String) -> (id: String, revision: String) = { ($0, "") }

    init(_ bytes: Data, name: String = "doc.md", highlighter: Highlighter = sharedHighlighter,
         documentByteLimit: Int = HighlightCache.maximumDocumentBytes, highlightTimeout: Duration = .seconds(30),
         highlightRefreshInterval: Duration = .milliseconds(150),
         positionSaveInterval: Duration = .seconds(1), savedPosition: SavedPosition? = nil) throws
    {
        folder = FileManager.default.temporaryDirectory
            .appending(path: "mdpreview-session-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appending(path: name)
        try bytes.write(to: file)
        defaults = UserDefaults(suiteName: suiteName)!
        settings = AppSettings(defaults: defaults)
        positions = PositionStore(fileURL: folder.appending(path: "support/positions.json"))
        if let savedPosition { positions.save(savedPosition, for: file) }
        highlights = HighlightCache(
            highlighter: highlighter, documentByteLimit: documentByteLimit, timeout: highlightTimeout)

        let environment = DocumentSession.Environment(
            load: { [unowned self] url throws(LoadError) -> LoadedDocument in
                loads += 1
                page.conditions.changed()
                if failLoads { throw LoadError.unreadable }
                return try DocumentLoader.load(url)
            },
            toggle: { [unowned self] task, url throws(ToggleError) -> ToggleResult in
                toggles += 1
                let result = try TaskToggler.toggle(task, at: url)
                afterToggle?()
                return result
            },
            writeClipboard: { [unowned self] in clipboard.append($0) },
            open: { [unowned self] target, failed in
                opened.append(target)
                if failOpens { failed() }
            })
        let loaded = try DocumentLoader.load(file)
        session = DocumentSession(
            url: file, loaded: loaded, page: page, settings: settings, positions: positions,
            highlights: highlights, undoManager: undoManager, environment: environment,
            resolveTheme: { [unowned self] in resolveTheme($0) },
            positionSaveInterval: positionSaveInterval, highlightRefreshInterval: highlightRefreshInterval)
        session.onChange = { [unowned self] in
            changes += 1
            page.conditions.changed()
        }
    }

    convenience init(_ text: String, name: String = "doc.md", highlighter: Highlighter = sharedHighlighter,
                     documentByteLimit: Int = HighlightCache.maximumDocumentBytes,
                     highlightTimeout: Duration = .seconds(30), highlightRefreshInterval: Duration = .milliseconds(150),
                     positionSaveInterval: Duration = .seconds(1), savedPosition: SavedPosition? = nil) throws
    {
        try self.init(Data(text.utf8), name: name, highlighter: highlighter, documentByteLimit: documentByteLimit,
                      highlightTimeout: highlightTimeout, highlightRefreshInterval: highlightRefreshInterval,
                      positionSaveInterval: positionSaveInterval, savedPosition: savedPosition)
    }

    /// The reader clicks a task's box on the page as it stands.
    func click(_ task: Int) {
        session.handle(.toggle(task: task, revision: page.revision))
    }

    /// A click as its own event: in the app each click arrives in its own pass of the run loop, so
    /// its tick is its own undo group. A test makes no run loop pass between clicks, so without
    /// this the undo manager's automatic group would hold several ticks, undone together. (A group
    /// begun while grouping by event nests inside the automatic one, so automatic grouping is
    /// turned off and each group closed here, as the header asks before an undo.)
    func clickAsOneEvent(_ task: Int) {
        undoManager.groupsByEvent = false
        undoManager.beginUndoGrouping()
        click(task)
        undoManager.endUndoGrouping()
    }

    /// Starts the session and lets the page report ready.
    func open() {
        session.start()
        session.handle(.ready)
    }

    func cleanUp() {
        session.stop()
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        try? FileManager.default.removeItem(at: folder)
        defaults.removePersistentDomain(forName: suiteName)
    }

    /// Rewrites the file in place (same inode), as an outside editor might.
    func write(_ text: String) throws { try Data(text.utf8).write(to: file) }

    func bytes() throws -> Data { try Data(contentsOf: file) }

    /// Waits until the session has loaded the file more than `count` times.
    func waitForLoads(after count: Int) async -> Bool {
        await page.conditions.wait { self.loads > count }
    }

    /// The HTML of rendering `document` from scratch with the session's current options.
    func freshChunks(of document: Document) -> [Chunk] {
        HTMLRenderer.render(document, options: RenderOptions(
            allowRemoteImages: session.allowsRemoteImages,
            tasksEnabled: !session.isFileMissing && document.isValidUTF8,
            highlights: { [highlights] key in MainActor.assumeIsolated { highlights.tokens(for: key) } })).chunks
    }

    /// The page shows exactly what a fresh render of the file on disk gives.
    func expectPageMatchesFile(sourceLocation: SourceLocation = #_sourceLocation) throws {
        let document = try DocumentLoader.load(file).document
        #expect(session.document == document, sourceLocation: sourceLocation)
        expectPageMatches(document, sourceLocation: sourceLocation)
    }

    func expectPageMatches(_ document: Document, sourceLocation: SourceLocation = #_sourceLocation) {
        let fresh = freshChunks(of: document)
        #expect(page.chunks == fresh.map(\.html), sourceLocation: sourceLocation)
        #expect(page.firstTasks == fresh.map(\.firstTask), sourceLocation: sourceLocation)
    }

    /// Polls until `condition` holds, for state nothing announces (the position store's file).
    func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}

private let tasksText = """
    # Tasks

    Some text.

    - [ ] one
    - [ ] two
    - [x] three

    After.

    """

// MARK: - Tests

@MainActor
@Suite struct DocumentSessionTests {
    // MARK: First render and reloads

    /// The theme goes before the position, so the page restores the position against the theme's
    /// metrics (it places it again once the theme's stylesheet has loaded).
    @Test func firstRenderAppliesEverythingThenTheThemeThenRestoresThePosition() throws {
        let saved = SavedPosition(line: 5, offset: 12)
        let harness = try Harness(tasksText, savedPosition: saved)
        defer { harness.cleanUp() }
        harness.open()

        let fresh = harness.freshChunks(of: harness.session.document)
        let expectedPatch = PagePatch(
            keep: 0, remove: 0, insert: fresh.map(\.html), lines: fresh.map(\.line),
            firstTasks: fresh.map(\.firstTask), firstHeadings: fresh.map(\.firstHeading), revision: 1)
        #expect(harness.page.events == [
            .patch(expectedPatch), .theme(AppSettings.defaultThemeID), .scroll(saved), .remoteImages(0),
        ])
        try harness.expectPageMatchesFile()
    }

    @Test func firstRenderWithoutASavedPositionDoesNotScroll() throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        #expect(harness.page.events.count == 3)
        #expect(!harness.page.events.contains { if case .scroll = $0 { true } else { false } })
        try harness.expectPageMatchesFile()
    }

    @Test func externalEditPatchesOnlyWhatChanged() async throws {
        let paragraphs = (1...50).map { "Paragraph \($0)." }
        let harness = try Harness(paragraphs.joined(separator: "\n\n") + "\n")
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark

        var edited = paragraphs
        edited[24] = "Paragraph twenty-five, rewritten."
        try harness.write(edited.joined(separator: "\n\n") + "\n")

        #expect(await harness.page.waitForPatch(since: mark))
        let patches = harness.page.patches(since: mark)
        #expect(patches.count == 1)
        #expect(patches.first?.keep == 24)
        #expect(patches.first?.remove == 1)
        #expect(patches.first?.insert.count == 1)
        #expect(harness.changes >= 1)
        try harness.expectPageMatchesFile()
    }

    @Test func equalDocumentIsANoOp() async throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark
        let loads = harness.loads

        // Rewriting the same bytes changes the file's times but not the document.
        try harness.write(tasksText)
        #expect(await harness.waitForLoads(after: loads))
        #expect(harness.page.events(since: mark).isEmpty)
        #expect(harness.changes == 0)
        try harness.expectPageMatchesFile()
    }

    @Test func rapidEditsEndWithThePageMatchingTheFile() async throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()

        var last = tasksText
        for round in 1...6 {
            last = tasksText + "\nRound \(round).\n"
            try harness.write(last)
            await Task.yield()
        }
        let expected = try DocumentLoader.load(harness.file).document
        #expect(await harness.page.conditions.wait {
            harness.page.chunks == harness.freshChunks(of: expected).map(\.html)
        })
        try harness.expectPageMatchesFile()
    }

    @Test func unreadableReloadKeepsThePageAndShowsANotice() async throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        let shown = harness.session.document
        let mark = harness.page.mark

        harness.failLoads = true
        try harness.write(tasksText + "\nMore.\n")
        #expect(await harness.page.waitForNotice("Could not read the file.", since: mark))
        #expect(harness.page.patches(since: mark).isEmpty)
        #expect(harness.session.document == shown)
        harness.expectPageMatches(shown)
    }

    @Test func removedThenRestoredFile() async throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        let shown = harness.session.document
        var mark = harness.page.mark

        try FileManager.default.removeItem(at: harness.file)
        #expect(await harness.page.waitForNotice("The file was removed. Showing the last version.", since: mark))
        #expect(harness.session.isFileMissing)
        #expect(harness.changes >= 1)
        #expect(harness.page.chunks.joined().contains("disabled"))
        harness.expectPageMatches(shown)

        mark = harness.page.mark
        try harness.write(tasksText)
        #expect(await harness.page.conditions.wait { !harness.session.isFileMissing })
        #expect(!harness.page.patches(since: mark).isEmpty)
        #expect(!harness.page.chunks.joined().contains("disabled"))
        try harness.expectPageMatchesFile()
    }

    @Test func replaceByRenameIsSeen() async throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark

        let replacement = harness.folder.appending(path: ".doc.md.tmp")
        try Data((tasksText + "\nReplaced.\n").utf8).write(to: replacement)
        #expect(rename(replacement.path, harness.file.path) == 0)

        #expect(await harness.page.waitForPatch(since: mark))
        try harness.expectPageMatchesFile()
    }

    @Test func invalidUTF8DisablesTicking() throws {
        var bytes = Data("- [ ] a\n\nBad: ".utf8)
        bytes.append(0xFF)
        bytes.append(contentsOf: Array("\n".utf8))
        let harness = try Harness(bytes)
        defer { harness.cleanUp() }
        harness.open()

        #expect(harness.page.notices() == ["This file is not valid UTF-8, so ticking is turned off."])
        #expect(harness.page.chunks.joined().contains("disabled"))
        try harness.expectPageMatchesFile()

        harness.click(0)
        #expect(try harness.bytes() == bytes)
    }

    // MARK: Ticks

    @Test func tickWritesOneByteAndUpdatesThePage() async throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        let original = try harness.bytes()
        let mark = harness.page.mark

        harness.click(1)

        let ticked = try harness.bytes()
        #expect(ticked.count == original.count)
        #expect(zip(original, ticked).count { $0 != $1 } == 1)
        #expect(String(decoding: ticked, as: UTF8.self).contains("- [x] two"))
        #expect(harness.page.events(since: mark) == [.checked(task: 1, true)])
        #expect(harness.session.document.tasks[1].isChecked)
        #expect(harness.changes == 1)
        try harness.expectPageMatchesFile()

        // The watcher must not bring the tick back as a change. This can only show that nothing
        // arrived within 300 ms, not that nothing ever would.
        try await Task.sleep(for: .milliseconds(300))
        #expect(harness.page.patches(since: mark).isEmpty)
        try harness.expectPageMatchesFile()
    }

    @Test func tickAfterAnOutsideEditTicksNothingAndReloads() throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark

        // Both happen in one turn of the main actor, so the watcher cannot deliver in between.
        let outside = tasksText.replacingOccurrences(of: "- [ ] one", with: "- [ ] one, edited")
        try harness.write(outside)
        harness.click(0)

        #expect(try harness.bytes() == Data(outside.utf8))
        #expect(harness.page.notices(since: mark) == ["The file changed, so nothing was ticked. Try again."])
        #expect(harness.page.patches(since: mark).count == 1)
        #expect(!harness.page.events(since: mark).contains { if case .checked = $0 { true } else { false } })
        #expect(!harness.undoManager.canUndo)
        try harness.expectPageMatchesFile()
    }

    @Test func tickOnAReadOnlyFileShowsANotice() throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: harness.file.path)

        harness.click(0)
        #expect(harness.page.events(since: mark) == [.notice("This file is read-only.")])
        #expect(try harness.bytes() == Data(tasksText.utf8))
        #expect(!harness.undoManager.canUndo)
    }

    @Test func aReadOnlyFileIsReadOnlyFromTheStart() throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        #expect(!harness.session.isReadOnly)

        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: harness.file.path)
        // A session made for the file now reads that when it loads.
        let session = DocumentSession(
            url: harness.file, loaded: try DocumentLoader.load(harness.file), page: harness.page,
            settings: harness.settings, positions: harness.positions, highlights: harness.highlights,
            undoManager: UndoManager(),
            environment: DocumentSession.Environment(writeClipboard: { _ in }, open: { _, _ in }))
        #expect(session.isReadOnly)
    }

    /// A tick refused because the file has become read-only says so in `isReadOnly`, and reports
    /// the change.
    @Test func aRefusedTickRefreshesReadOnly() throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        let changes = harness.changes
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: harness.file.path)

        harness.click(0)
        #expect(harness.session.isReadOnly)
        #expect(harness.changes > changes)
    }

    /// Permissions changed while the file is open are noticed by the next reload.
    @Test func aReloadRefreshesReadOnly() async throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: harness.file.path)
        #expect(await harness.page.conditions.wait { harness.session.isReadOnly })

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: harness.file.path)
        #expect(await harness.page.conditions.wait { !harness.session.isReadOnly })
    }

    /// A removed file is shown as removed, not as read-only.
    @Test func aRemovedFileIsNotReadOnly() async throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: harness.file.path)
        harness.click(0)
        #expect(harness.session.isReadOnly)

        try FileManager.default.removeItem(at: harness.file)
        #expect(await harness.page.conditions.wait { harness.session.isFileMissing })
        #expect(!harness.session.isReadOnly)
    }

    @Test func tickOnAMissingFileShowsANotice() throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark
        try FileManager.default.removeItem(at: harness.file)

        harness.click(0)
        #expect(harness.page.events(since: mark) == [.notice("The file is missing.")])
        #expect(!harness.undoManager.canUndo)
    }

    @Test func tickWithAStaleIndexIsIgnored() throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark

        harness.session.toggle(task: 3)
        harness.session.toggle(task: -1)
        harness.click(99)
        #expect(harness.page.events(since: mark).isEmpty)
        #expect(harness.toggles == 0)
        #expect(try harness.bytes() == Data(tasksText.utf8))
    }

    @Test func tickThroughAPageMessage() throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        harness.session.handle(.toggle(task: 2, revision: harness.page.revision))
        #expect(String(decoding: try harness.bytes(), as: UTF8.self).contains("- [ ] three"))
        try harness.expectPageMatchesFile()
    }

    @Test func tickWithAnOutsideEditElsewherePatchesThePage() throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark

        // The tick succeeds, then a paragraph changes before the session reads the file back.
        harness.afterToggle = { [file = harness.file] in
            let text = String(decoding: try! Data(contentsOf: file), as: UTF8.self)
            try! Data(text.replacingOccurrences(of: "After.", with: "After, edited.").utf8).write(to: file)
        }
        harness.click(0)

        let text = String(decoding: try harness.bytes(), as: UTF8.self)
        #expect(text.contains("- [x] one"))
        #expect(text.contains("After, edited."))
        #expect(harness.page.patches(since: mark).count == 1)
        #expect(!harness.page.events(since: mark).contains { if case .checked = $0 { true } else { false } })
        #expect(harness.undoManager.canUndo)
        try harness.expectPageMatchesFile()
    }

    @Test func failedReadAfterATickShowsTheBoxAndReadsAgain() async throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark
        harness.afterToggle = { [unowned harness] in harness.failLoads = true }

        harness.click(0)
        #expect(harness.page.events(since: mark) == [.notice("Could not read the file."), .checked(task: 0, true)])
        #expect(!harness.undoManager.canUndo)

        // The retry reads the file once it can be read again.
        harness.failLoads = false
        let expected = try DocumentLoader.load(harness.file).document
        #expect(await harness.page.conditions.wait { harness.session.document == expected })
        try harness.expectPageMatchesFile()
    }

    @Test func staleRevisionToggleIsIgnored() async throws {
        let harness = try Harness("- [ ] a\n- [ ] b\n")
        defer { harness.cleanUp() }
        harness.open()
        let old = harness.page.revision

        // A task inserted above: the reload's patch makes a new revision, and index 0 is now "new".
        let outside = "- [ ] new\n- [ ] a\n- [ ] b\n"
        let mark = harness.page.mark
        try harness.write(outside)
        #expect(await harness.page.waitForPatch(since: mark))
        #expect(harness.page.revision > old)

        // A click made on the old page content raced the update: nothing at all happens.
        let afterReload = harness.page.mark
        harness.session.handle(.toggle(task: 0, revision: old))
        #expect(try harness.bytes() == Data(outside.utf8))
        #expect(harness.page.events(since: afterReload).isEmpty)
        #expect(harness.toggles == 0)

        harness.click(0)
        #expect(try harness.bytes() == Data("- [x] new\n- [ ] a\n- [ ] b\n".utf8))
        try harness.expectPageMatchesFile()
    }

    @Test func tickAdoptionKeepsTheRevision() throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        let revision = harness.page.revision

        harness.session.handle(.toggle(task: 0, revision: revision))
        #expect(harness.page.patches().count == 1)
        // No patch was sent, so the page's revision still stands and a second click with it counts.
        harness.session.handle(.toggle(task: 1, revision: revision))
        let text = String(decoding: try harness.bytes(), as: UTF8.self)
        #expect(text.contains("- [x] one"))
        #expect(text.contains("- [x] two"))
        #expect(harness.page.revision == revision)
        try harness.expectPageMatchesFile()
    }

    // MARK: Undo

    @Test func undoReversesATickThroughTheCheckedWrite() throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark

        harness.click(0)
        #expect(harness.undoManager.canUndo)
        #expect(harness.undoManager.undoActionName == "Tick")
        harness.session.undoTick()

        #expect(try harness.bytes() == Data(tasksText.utf8))
        #expect(harness.toggles == 2)
        #expect(harness.page.events(since: mark) == [.checked(task: 0, true), .checked(task: 0, false)])
        #expect(harness.undoManager.redoActionName == "Tick")
        try harness.expectPageMatchesFile()
    }

    @Test func undoOfAnUntickIsNamedUntick() throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        harness.click(2)
        #expect(harness.undoManager.undoActionName == "Untick")
        harness.session.undoTick()
        #expect(harness.undoManager.redoActionName == "Untick")
        #expect(try harness.bytes() == Data(tasksText.utf8))
    }

    @Test func redoReappliesIt() throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()

        harness.click(0)
        let ticked = try harness.bytes()
        harness.session.undoTick()
        #expect(harness.undoManager.canRedo)
        harness.session.redoTick()

        #expect(try harness.bytes() == ticked)
        #expect(harness.toggles == 3)
        #expect(harness.undoManager.canUndo)
        #expect(!harness.undoManager.canRedo)
        #expect(harness.undoManager.undoActionName == "Tick")
        try harness.expectPageMatchesFile()
    }

    @Test func undoAfterLinesWereInsertedAboveStillFindsTheTask() async throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        harness.click(1)

        // A new task and lines above: the ticked task's index and line both move.
        let ticked = String(decoding: try harness.bytes(), as: UTF8.self)
        let moved = ticked.replacingOccurrences(of: "Some text.\n", with: "Some text.\n\n- [ ] zero\n\nMore text.\n")
        let mark = harness.page.mark
        try harness.write(moved)
        #expect(await harness.page.waitForPatch(since: mark))
        #expect(harness.session.document.tasks[2].lineText == "- [x] two")

        harness.session.undoTick()
        #expect(try harness.bytes() == Data(moved.replacingOccurrences(of: "- [x] two", with: "- [ ] two").utf8))
        try harness.expectPageMatchesFile()
    }

    @Test func undoWithoutWaitingForTheWatcherStillFindsTheTask() throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        harness.click(1)

        let ticked = String(decoding: try harness.bytes(), as: UTF8.self)
        let moved = "Inserted.\n\n- [ ] new\n\n" + ticked
        try harness.write(moved)
        harness.session.undoTick()
        #expect(try harness.bytes() == Data(moved.replacingOccurrences(of: "- [x] two", with: "- [ ] two").utf8))
        try harness.expectPageMatchesFile()
    }

    @Test func undoWithIdenticalLinesAndNoOutsideChangeUnticksTheRightOne() throws {
        let harness = try Harness("- [x] same\n- [ ] same\n")
        defer { harness.cleanUp() }
        harness.open()
        harness.click(1)
        #expect(try harness.bytes() == Data("- [x] same\n- [x] same\n".utf8))

        harness.session.undoTick()
        #expect(try harness.bytes() == Data("- [x] same\n- [ ] same\n".utf8))
        try harness.expectPageMatchesFile()
    }

    /// The app's own ticks never move task indexes, so an older tick's undo still takes the index
    /// path even though a later tick changed the document, and another identical line does not
    /// make it ambiguous.
    @Test func secondUndoWithAnotherIdenticalTickedLineUnticksTheRightOne() throws {
        let original = "- [x] same\n- [ ] same\n- [ ] other\n"
        let harness = try Harness(original)
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark

        harness.clickAsOneEvent(1)
        harness.clickAsOneEvent(2)
        #expect(try harness.bytes() == Data("- [x] same\n- [x] same\n- [x] other\n".utf8))
        harness.session.undoTick()
        #expect(try harness.bytes() == Data("- [x] same\n- [x] same\n- [ ] other\n".utf8))
        harness.session.undoTick()

        #expect(try harness.bytes() == Data(original.utf8))
        #expect(harness.page.notices(since: mark).isEmpty)
        #expect(!harness.undoManager.canUndo)
        try harness.expectPageMatchesFile()
    }

    @Test func threeDeepUndoAndRedoOverIdenticalLinesEndsWithTheOriginalBytes() throws {
        let original = "- [ ] same\n- [ ] same\n- [ ] same\n"
        let harness = try Harness(original)
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark
        let states = [
            original, "- [x] same\n- [ ] same\n- [ ] same\n", "- [x] same\n- [x] same\n- [ ] same\n",
            "- [x] same\n- [x] same\n- [x] same\n",
        ].map { Data($0.utf8) }

        for task in 0..<3 {
            harness.clickAsOneEvent(task)
            #expect(try harness.bytes() == states[task + 1], "tick \(task)")
        }
        for step in (0..<3).reversed() {
            harness.session.undoTick()
            #expect(try harness.bytes() == states[step], "undo to \(step)")
            try harness.expectPageMatchesFile()
        }
        for step in 1...3 {
            harness.session.redoTick()
            #expect(try harness.bytes() == states[step], "redo to \(step)")
            try harness.expectPageMatchesFile()
        }
        for step in (0..<3).reversed() {
            harness.session.undoTick()
            #expect(try harness.bytes() == states[step], "undo again to \(step)")
        }
        #expect(try harness.bytes() == Data(original.utf8))
        #expect(harness.page.notices(since: mark).isEmpty)
        #expect(!harness.undoManager.canUndo)
        #expect(harness.undoManager.canRedo)
        try harness.expectPageMatchesFile()
    }

    /// A tick whose read-back also holds someone else's edit adopts an outside change: older
    /// entries then fall to the one-matching-line rule, and two identical lines refuse.
    @Test func aTickReadBackWithAnOutsideEditCountsAsAnOutsideChange() throws {
        let harness = try Harness("- [x] same\n- [ ] same\n- [ ] other\n\nText.\n")
        defer { harness.cleanUp() }
        harness.open()
        harness.clickAsOneEvent(1)
        harness.afterToggle = { [file = harness.file] in
            let text = String(decoding: try! Data(contentsOf: file), as: UTF8.self)
            try! Data(text.replacingOccurrences(of: "Text.", with: "Text, edited.").utf8).write(to: file)
        }
        harness.clickAsOneEvent(2)
        harness.afterToggle = nil
        let edited = "- [x] same\n- [x] same\n- [x] other\n\nText, edited.\n"
        #expect(try harness.bytes() == Data(edited.utf8))

        // "other" is the one line reading "- [x] other": undone.
        harness.session.undoTick()
        let undone = "- [x] same\n- [x] same\n- [ ] other\n\nText, edited.\n"
        #expect(try harness.bytes() == Data(undone.utf8))
        // Two lines read "- [x] same" in a document changed from outside: refused.
        let mark = harness.page.mark
        harness.session.undoTick()
        #expect(harness.page.notices(since: mark) == ["Could not undo: the file changed."])
        #expect(try harness.bytes() == Data(undone.utf8))
        try harness.expectPageMatchesFile()
    }

    @Test func undoWithIdenticalLinesAfterAnOutsideChangeRefuses() throws {
        let harness = try Harness("- [x] same\n- [ ] same\n")
        defer { harness.cleanUp() }
        harness.open()
        harness.click(1)

        // Two lines now read "- [x] same" in a changed document: they cannot be told apart.
        let changed = "- [ ] new\n- [x] same\n- [x] same\n"
        try harness.write(changed)
        let mark = harness.page.mark
        let toggles = harness.toggles
        harness.session.undoTick()

        #expect(harness.page.notices(since: mark) == ["Could not undo: the file changed."])
        #expect(try harness.bytes() == Data(changed.utf8))
        #expect(harness.toggles == toggles)
        #expect(!harness.undoManager.canUndo)
        #expect(!harness.undoManager.canRedo)
        try harness.expectPageMatchesFile()
    }

    @Test func undoWhenTheTaskLineWasRewrittenShowsANoticeAndWritesNothing() async throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        harness.click(0)

        let rewritten = String(decoding: try harness.bytes(), as: UTF8.self)
            .replacingOccurrences(of: "- [x] one", with: "- [x] one, rewritten")
        try harness.write(rewritten)
        let mark = harness.page.mark
        let toggles = harness.toggles
        harness.session.undoTick()

        #expect(harness.page.notices(since: mark) == ["Could not undo: the file changed."])
        #expect(try harness.bytes() == Data(rewritten.utf8))
        #expect(harness.toggles == toggles)
        try harness.expectPageMatchesFile()
    }

    @Test func undoStackEmptiesCleanly() throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        #expect(!harness.undoManager.canUndo)

        harness.click(0)
        #expect(harness.undoManager.canUndo)
        harness.session.undoTick()
        #expect(harness.undoManager.canRedo)
        #expect(!harness.undoManager.canUndo)
        harness.session.redoTick()
        #expect(harness.undoManager.canUndo)

        let rewritten = String(decoding: try harness.bytes(), as: UTF8.self)
            .replacingOccurrences(of: "- [x] one", with: "- [x] uno")
        try harness.write(rewritten)
        harness.session.undoTick()
        #expect(!harness.undoManager.canUndo)
        #expect(!harness.undoManager.canRedo)
        #expect(try harness.bytes() == Data(rewritten.utf8))
    }

    @Test func stopRemovesTheUndoEntries() throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        harness.click(0)
        let ticked = try harness.bytes()
        #expect(harness.undoManager.canUndo)
        harness.session.stop()

        // The automatic undo group is still open here (no run loop pass has closed it), so the
        // manager may still say it can undo; undoing must reach nothing of this document.
        harness.undoManager.undo()
        #expect(harness.toggles == 1)
        #expect(try harness.bytes() == ticked)
        #expect(!harness.undoManager.canUndo)
        #expect(!harness.undoManager.canRedo)
    }

    // MARK: Remote images, settings

    @Test func remoteImagesStayBlockedUntilAllowed() throws {
        let harness = try Harness("Look: ![pic](https://example.com/a.png)\n")
        defer { harness.cleanUp() }
        harness.open()

        #expect(harness.page.remoteImageCounts() == [1])
        #expect(!harness.session.allowsRemoteImages)
        #expect(!harness.page.chunks.joined().contains("image/remote"))

        let mark = harness.page.mark
        harness.session.handle(.loadRemoteImages)
        #expect(harness.session.allowsRemoteImages)
        #expect(harness.page.patches(since: mark).count == 1)
        #expect(harness.page.chunks.joined().contains("mdpreview-app://doc/image/remote?u=https%3A%2F%2Fexample.com%2Fa.png"))
        #expect(harness.page.remoteImageCounts(since: mark) == [0])
        try harness.expectPageMatchesFile()
    }

    @Test func alwaysLoadSettingAllowsThem() async throws {
        let harness = try Harness("Look: ![pic](https://example.com/a.png)\n")
        defer { harness.cleanUp() }
        harness.open()
        var mark = harness.page.mark

        harness.settings.alwaysLoadRemoteImages = true
        #expect(await harness.page.waitForEvent(since: mark) { $0 == .remoteImages(0) })
        #expect(harness.session.allowsRemoteImages)
        #expect(harness.page.chunks.joined().contains("image/remote?u="))
        try harness.expectPageMatchesFile()

        mark = harness.page.mark
        harness.settings.themeID = "builtin:github"
        #expect(await harness.page.waitForEvent(since: mark) { $0 == .theme("builtin:github") })
        #expect(harness.page.patches(since: mark).isEmpty)
    }

    @Test func theShownThemeFollowsWhatTheChoiceResolvesTo() async throws {
        let harness = try Harness("# Title\n")
        defer { harness.cleanUp() }
        var available = true
        harness.resolveTheme = { (available ? $0 : AppSettings.defaultThemeID, "") }
        harness.settings.themeID = "user:night.css"
        harness.open()
        #expect(harness.page.events.contains(.theme("user:night.css")))

        // The theme's file goes: the choice is unchanged, but the page must be given the default.
        var mark = harness.page.mark
        available = false
        harness.session.refreshTheme()
        #expect(harness.page.events[mark...] == [.theme(AppSettings.defaultThemeID)])
        harness.session.refreshTheme()
        #expect(harness.page.events.count == mark + 1, "nothing is sent while nothing changes")

        // It comes back.
        mark = harness.page.mark
        available = true
        harness.session.refreshTheme()
        #expect(harness.page.events[mark...] == [.theme("user:night.css")])
    }

    @Test func refreshThemeResendsWhenOnlyTheRevisionChanged() async throws {
        let harness = try Harness("# Title\n")
        defer { harness.cleanUp() }
        var revision = "1000.0-34"
        harness.resolveTheme = { ($0, revision) }
        harness.settings.themeID = "user:night.css"
        harness.open()
        #expect(harness.page.events.contains(.theme("user:night.css", revision: "1000.0-34")))

        // The theme's file is edited in another app: the same theme, a new revision.
        let mark = harness.page.mark
        revision = "1060.0-61"
        harness.session.refreshTheme()
        #expect(harness.page.events[mark...] == [.theme("user:night.css", revision: "1060.0-61")])
        harness.session.refreshTheme()
        #expect(harness.page.events.count == mark + 1, "nothing is sent while nothing changes")
        let ids = harness.page.events.compactMap { if case .theme(let id, _) = $0 { id } else { nil } }
        #expect(ids == ["user:night.css", "user:night.css"])
    }

    @Test func settingsOfAnotherInstanceAreIgnored() async throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark

        // Another instance posts with itself as the object. This can only show that nothing
        // arrived within 300 ms.
        let other = AppSettings(defaults: harness.defaults)
        other.themeID = "builtin:github"
        try await Task.sleep(for: .milliseconds(300))
        #expect(harness.page.events(since: mark).isEmpty)
    }

    // MARK: Highlighting

    @Test func highlightArrivalPatchesTheCodeChunk() async throws {
        let harness = try Harness("Intro.\n\n```swift\nlet answer = 42\n```\n\nOutro.\n")
        defer { harness.cleanUp() }
        harness.open()
        #expect(!harness.page.chunks[1].contains("tok-"))
        let mark = harness.page.mark

        #expect(await harness.page.waitForPatch(since: mark))
        let patch = try #require(harness.page.patches(since: mark).first)
        #expect(patch.keep == 1)
        #expect(patch.remove == 1)
        #expect(patch.insert.count == 1)
        #expect(patch.insert.first?.contains("tok-") == true)
        try harness.expectPageMatchesFile()
    }

    @Test func settlementsInOneTurnCauseOneRerender() async throws {
        let calls = HighlightCalls()
        let highlighter = Highlighter(makePerformer: {
            { request in
                calls.record()
                return [HighlightToken(kind: "keyword", text: request.code)]
            }
        })
        let text = "```swift\nlet a = 1\n```\n\n```swift\nlet b = 2\n```\n\n```swift\nlet c = 3\n```\n"
        // The limit stops the session asking itself, so the test decides when tokens arrive.
        let harness = try Harness(text, highlighter: highlighter, documentByteLimit: 1)
        defer { harness.cleanUp() }
        harness.open()
        let keys = ["let a = 1\n", "let b = 2\n", "let c = 3\n"].map { CodeKey(language: "swift", text: $0) }
        var settled = 0
        harness.highlights.request(keys) { _, _ in settled += 1; harness.page.conditions.changed() }
        #expect(await harness.page.conditions.wait { settled == 3 })
        #expect(calls.total == 3)

        let mark = harness.page.mark
        let renders = harness.session.renderCount
        for key in keys { harness.session.highlightSettled(key, .highlighted) }
        #expect(harness.page.events(since: mark).isEmpty)

        #expect(await harness.page.waitForPatch(since: mark))
        #expect(harness.page.patches(since: mark).count == 1)
        #expect(harness.session.renderCount == renders + 1)
        try harness.expectPageMatchesFile()
    }

    /// Fifty code blocks, whose tokens arrive one turn after another: the page is re-rendered and
    /// patched a bounded number of times, not once per block.
    static func codeBlocks(_ count: Int) -> String {
        (0..<count).map { "```swift\nlet value\($0) = \($0)\n```" }.joined(separator: "\n\n") + "\n"
    }

    @Test func manyArrivalsCauseABoundedNumberOfPatches() async throws {
        let calls = HighlightCalls()
        let highlighter = Highlighter(makePerformer: {
            { request in
                calls.record()
                return [HighlightToken(kind: "keyword", text: request.code)]
            }
        })
        // A long interval: everything arrives within it, so only the first arrival and the
        // last can cause a refresh.
        let harness = try Harness(Self.codeBlocks(50), highlighter: highlighter, highlightRefreshInterval: .seconds(60))
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark
        let renders = harness.session.renderCount

        #expect(await harness.page.conditions.wait { harness.page.chunks.allSatisfy { $0.contains("tok-") } })
        #expect(calls.total == 50)
        let patches = harness.page.patches(since: mark).count
        #expect(patches <= 3, "\(patches) patches")
        #expect(harness.session.renderCount - renders <= 3)
        try harness.expectPageMatchesFile()
    }

    /// The cache holds every block of a document it is asked to highlight, however many there are.
    @Test func everyBlockOfALongDocumentIsHighlighted() async throws {
        let highlighter = Highlighter(makePerformer: {
            { request in [HighlightToken(kind: "keyword", text: request.code)] }
        })
        let harness = try Harness(Self.codeBlocks(600), highlighter: highlighter, highlightRefreshInterval: .seconds(60))
        defer { harness.cleanUp() }
        harness.open()
        let last = CodeKey(language: "swift", text: "let value599 = 599\n")
        #expect(await eventually { harness.highlights.tokens(for: last) != nil && harness.highlights.pendingCallbackCount == 0 })
        #expect(await harness.page.conditions.wait { harness.page.chunks.last?.contains("tok-") == true })
        let plain = harness.page.chunks.count { !$0.contains("tok-") }
        #expect(plain == 0, "\(plain) blocks without colour")
        try harness.expectPageMatchesFile()
    }

    /// Arrivals while others are still on their way are shown within the interval, not only once
    /// the last block is done.
    @Test func arrivalsAreShownWithinTheIntervalWhileOthersAreStillComing() async throws {
        let gate = EngineGate()
        let highlighter = Highlighter(makePerformer: {
            { request in
                if request.code.contains("value49 ") { gate.wait() }
                return [HighlightToken(kind: "keyword", text: request.code)]
            }
        })
        let harness = try Harness(Self.codeBlocks(50), highlighter: highlighter,
                                  highlightRefreshInterval: .milliseconds(200))
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark

        // All but the last are shown while the last is held back.
        #expect(await harness.page.conditions.wait {
            harness.page.chunks.dropLast().allSatisfy { $0.contains("tok-") }
        })
        #expect(harness.page.chunks.last?.contains("tok-") == false)
        gate.open()
        #expect(await harness.page.conditions.wait { harness.page.chunks.last?.contains("tok-") == true })
        #expect(harness.page.patches(since: mark).count < 50)
        try harness.expectPageMatchesFile()
    }

    @Test func aPendingHighlightRefreshDoesNotFireAfterStop() async throws {
        let gate = EngineGate()
        let highlighter = Highlighter(makePerformer: {
            { request in
                if request.code.contains("value2 ") { gate.wait() }
                return [HighlightToken(kind: "keyword", text: request.code)]
            }
        })
        let harness = try Harness(Self.codeBlocks(3), highlighter: highlighter, highlightRefreshInterval: .seconds(60))
        defer { harness.cleanUp() }
        harness.open()
        // The first arrival is shown at once; the second waits for the interval.
        #expect(await harness.page.conditions.wait { harness.page.chunks[0].contains("tok-") })
        #expect(await eventually {
            harness.highlights.tokens(for: CodeKey(language: "swift", text: "let value1 = 1\n")) != nil
        })
        harness.session.stop()
        let mark = harness.page.mark
        gate.open()
        #expect(await eventually {
            harness.highlights.tokens(for: CodeKey(language: "swift", text: "let value2 = 2\n")) != nil
        })
        // This can only show that nothing arrived within 500 ms.
        try await Task.sleep(for: .milliseconds(500))
        #expect(harness.page.events(since: mark).isEmpty)
    }

    /// A block refused while the highlighter was unavailable is asked for again by a later render.
    @Test func aBlockRefusedWhileTheHighlighterWasUnavailableIsAskedForAgain() async throws {
        let gate = EngineGate()
        let highlighter = Highlighter(makePerformer: {
            { request in
                if request.code.hasPrefix("slow") { gate.wait() }
                return [HighlightToken(kind: "keyword", text: request.code)]
            }
        })
        let text = "```swift\nslow()\n```\n\n```swift\nlater()\n```\n\n![pic](https://example.com/a.png)\n"
        let harness = try Harness(text, highlighter: highlighter, highlightTimeout: .milliseconds(200))
        defer { harness.cleanUp() }
        harness.open()
        // "slow" overruns, so "later" is dropped while the highlighter is unavailable.
        #expect(await eventually { !highlighter.isAvailable && harness.highlights.pendingCallbackCount == 0 })
        gate.open()
        #expect(await eventually { highlighter.isAvailable })
        #expect(!harness.page.chunks[1].contains("tok-"))

        // Any later render asks again.
        harness.session.handle(.loadRemoteImages)
        #expect(await harness.page.conditions.wait { harness.page.chunks[1].contains("tok-") })
        #expect(!harness.page.chunks[0].contains("tok-"))
        try harness.expectPageMatchesFile()
    }

    @Test func everyPatchCarriesAStrictlyLargerRevision() async throws {
        let harness = try Harness(
            "Look: ![pic](https://example.com/rev.png)\n\n```swift\nlet revision = 1\n```\n\nEnd.\n")
        defer { harness.cleanUp() }
        harness.open()
        // First render, then the highlight arrival.
        #expect(await harness.page.conditions.wait { harness.page.patches().count >= 2 })
        #expect(harness.page.chunks[1].contains("tok-"))

        // A reload.
        var mark = harness.page.mark
        try harness.write("Look: ![pic](https://example.com/rev.png)\n\n```swift\nlet revision = 1\n```\n\nThe end.\n")
        #expect(await harness.page.waitForPatch(since: mark))

        // A remote-image re-render.
        mark = harness.page.mark
        harness.session.handle(.loadRemoteImages)
        #expect(harness.page.patches(since: mark).count == 1)

        let revisions = harness.page.patches().map(\.revision)
        #expect(revisions.count == 4)
        #expect(revisions.first.map { $0 > 0 } == true)
        #expect(zip(revisions, revisions.dropFirst()).allSatisfy { $0 < $1 })
        try harness.expectPageMatchesFile()
    }

    @Test func largeDocumentIsNotHighlighted() async throws {
        let calls = HighlightCalls()
        let highlighter = Highlighter(makePerformer: {
            { request in
                calls.record()
                return [HighlightToken(kind: "keyword", text: request.code)]
            }
        })
        let harness = try Harness(
            "Intro.\n\n```swift\nlet answer = 42\n```\n", highlighter: highlighter, documentByteLimit: 10)
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark

        // This can only show that nothing was asked for within 300 ms.
        try await Task.sleep(for: .milliseconds(300))
        #expect(calls.total == 0)
        #expect(harness.page.events(since: mark).isEmpty)
        try harness.expectPageMatchesFile()
    }

    // MARK: Scrolling and positions

    @Test func scrollMessagesUpdateTheCurrentHeadingAndSaveThePosition() async throws {
        let harness = try Harness("# One\n\nText.\n\n# Two\n\nText.\n", positionSaveInterval: .milliseconds(400))
        defer { harness.cleanUp() }
        harness.open()
        #expect(harness.session.currentHeading == nil)

        let first = SavedPosition(line: 3, offset: 1)
        harness.session.handle(.scroll(position: first, heading: 0))
        #expect(harness.session.currentHeading == 0)
        #expect(harness.changes == 1)
        #expect(harness.positions.position(for: harness.file) == first)

        // Within the interval: remembered, saved once the interval has passed.
        let second = SavedPosition(line: 4, offset: 2)
        harness.session.handle(.scroll(position: second, heading: 0))
        #expect(harness.changes == 1)
        #expect(harness.positions.position(for: harness.file) == first)
        #expect(await harness.eventually { harness.positions.position(for: harness.file) == second })

        harness.session.handle(.scroll(position: SavedPosition(line: 7, offset: 0), heading: 1))
        #expect(harness.session.currentHeading == 1)
        #expect(harness.changes == 2)
    }

    @Test func stopSavesThePosition() throws {
        let harness = try Harness(tasksText, positionSaveInterval: .seconds(60))
        defer { harness.cleanUp() }
        harness.open()
        harness.session.handle(.scroll(position: SavedPosition(line: 2, offset: 0), heading: nil))
        let last = SavedPosition(line: 9, offset: 3.5)
        harness.session.handle(.scroll(position: last, heading: 0))
        #expect(harness.positions.position(for: harness.file) == SavedPosition(line: 2, offset: 0))

        harness.session.stop()
        #expect(harness.positions.position(for: harness.file) == last)
    }

    /// The first render's patch makes the page report the top before the restore moves it: that
    /// report must not replace the stored position, even when the session stops straight away.
    @Test func thePatchReportBeforeTheRestoreIsNeverSaved() throws {
        let saved = SavedPosition(line: 5, offset: 12)
        let harness = try Harness(tasksText, positionSaveInterval: .seconds(60), savedPosition: saved)
        defer { harness.cleanUp() }
        harness.open()
        harness.session.handle(.scroll(position: SavedPosition(line: 0, offset: 0), heading: nil))
        #expect(harness.positions.position(for: harness.file) == saved)
        harness.session.stop()
        #expect(harness.positions.position(for: harness.file) == saved)
    }

    @Test func reportsAfterTheRestoreAreSaved() throws {
        let saved = SavedPosition(line: 5, offset: 12)
        let harness = try Harness(tasksText, positionSaveInterval: .seconds(60), savedPosition: saved)
        defer { harness.cleanUp() }
        harness.open()
        harness.session.handle(.scroll(position: SavedPosition(line: 0, offset: 0), heading: nil))
        harness.session.handle(.scroll(position: saved, heading: 0))
        #expect(harness.session.currentHeading == 0)
        let moved = SavedPosition(line: 9, offset: 2)
        harness.session.handle(.scroll(position: moved, heading: 0))
        harness.session.stop()
        #expect(harness.positions.position(for: harness.file) == moved)
    }

    @Test func savePositionNowWritesThePendingPosition() throws {
        let harness = try Harness(tasksText, positionSaveInterval: .seconds(60))
        defer { harness.cleanUp() }
        harness.open()
        harness.session.handle(.scroll(position: SavedPosition(line: 2, offset: 0), heading: nil))
        let last = SavedPosition(line: 9, offset: 3.5)
        harness.session.handle(.scroll(position: last, heading: 0))
        #expect(harness.positions.position(for: harness.file) == SavedPosition(line: 2, offset: 0))

        harness.session.savePositionNow()
        #expect(harness.positions.position(for: harness.file) == last)
        #expect(!harness.session.isStopped)
    }

    @Test func noPositionIsSavedBeforeTheFirstRender() throws {
        let saved = SavedPosition(line: 6, offset: 1)
        let harness = try Harness(tasksText, savedPosition: saved)
        defer { harness.cleanUp() }
        harness.session.start()
        harness.session.handle(.scroll(position: SavedPosition(line: 1, offset: 0), heading: nil))
        harness.session.stop()
        #expect(harness.positions.position(for: harness.file) == saved)
    }

    @Test func scrollToHeadingGoesToThePage() throws {
        let harness = try Harness("# One\n\n# Two\n")
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark
        harness.session.scrollToHeading(1)
        harness.session.scrollToHeading(2)
        #expect(harness.page.events(since: mark) == [.heading(1)])
    }

    // MARK: Back and Forward

    private static let threeSections = "# One\n\nText.\n\n# Two\n\nText.\n\n# Three\n\nText.\n"
    private static let sixSections = (0..<6).map { "# Part \($0)\n\nText.\n" }.joined(separator: "\n")

    /// The page reports where the reader has scrolled to.
    private func report(_ harness: Harness, _ line: Int, heading: Int? = nil) {
        harness.session.handle(.scroll(position: SavedPosition(line: line, offset: 0), heading: heading))
    }

    /// The page reports where a scroll of its own left it: where one of the app's moves landed, or
    /// a placement after a patch or a theme settling.
    private func land(_ harness: Harness, _ line: Int, heading: Int? = nil) {
        harness.session.handle(.scroll(position: SavedPosition(line: line, offset: 0), heading: heading, byPage: true))
    }

    private func place(_ line: Int) -> RecordingPage.Event { .scroll(SavedPosition(line: line, offset: 0)) }

    @Test func sidebarPickRecordsAJump() throws {
        let harness = try Harness(Self.threeSections)
        defer { harness.cleanUp() }
        harness.open()
        report(harness, 2, heading: 0)
        #expect(!harness.session.canGoBack)

        harness.session.scrollToHeading(1)
        land(harness, 4, heading: 1)
        #expect(harness.session.canGoBack)
        #expect(!harness.session.canGoForward)

        harness.session.goBack()
        #expect(harness.page.events.last == place(2))
        #expect(!harness.session.canGoBack)
        #expect(harness.session.canGoForward)
        land(harness, 2, heading: 0)

        harness.session.goForward()
        #expect(harness.page.events.last == place(4))
        #expect(harness.session.canGoBack)
        #expect(!harness.session.canGoForward)
    }

    /// Anchor links, heading picks and commands, and Top and Bottom are all jumps; Back undoes them
    /// one at a time, latest first.
    @Test func everyKindOfJumpIsRecorded() throws {
        let harness = try Harness(Self.threeSections)
        defer { harness.cleanUp() }
        harness.open()
        report(harness, 0)
        harness.session.handleLink("#two")
        land(harness, 4, heading: 1)
        harness.session.scrollToEdge(bottom: true)
        land(harness, 10, heading: 2)
        harness.session.scrollToEdge(bottom: false)
        land(harness, 0)
        harness.session.scrollToHeading(2, as: .headingCommand)
        land(harness, 8, heading: 2)
        harness.session.scrollToHeading(0, as: .sidebarKeys)
        land(harness, 1, heading: 0)

        let mark = harness.page.mark
        for line in [8, 0, 10, 4, 0] {
            harness.session.goBack()
            land(harness, line)
        }
        #expect(!harness.session.canGoBack)
        #expect(harness.page.events(since: mark) == [place(8), place(0), place(10), place(4), place(0)])
    }

    @Test func topAndBottomGoToThePage() throws {
        let harness = try Harness(Self.threeSections)
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark
        harness.session.scrollToEdge(bottom: true)
        harness.session.scrollToEdge(bottom: false)
        #expect(harness.page.events(since: mark) == [.edge(bottom: true), .edge(bottom: false)])
    }

    /// Scrolling, a link that leaves the document (another Markdown file opens in its own window, a
    /// web page in the browser) and a link to no heading are not jumps within it.
    @Test func plainScrollingAndOtherLinksRecordNothing() throws {
        let harness = try Harness(Self.threeSections)
        defer { harness.cleanUp() }
        harness.open()
        report(harness, 0)
        report(harness, 4, heading: 1)
        report(harness, 8, heading: 2)
        harness.session.handleLink("other.md#part")
        harness.session.handleLink("https://example.com/")
        harness.session.handleLink("#nowhere")
        #expect(!harness.session.canGoBack)
        let mark = harness.page.mark
        harness.session.goBack()
        harness.session.goForward()
        #expect(harness.page.events(since: mark).isEmpty)
    }

    /// Before the page has reported where it stands there is no place to come back to.
    @Test func aJumpBeforeAnyReportRecordsNothing() throws {
        let harness = try Harness(Self.threeSections)
        defer { harness.cleanUp() }
        harness.open()
        harness.session.scrollToHeading(1)
        #expect(!harness.session.canGoBack)
    }

    /// A link from another document opens this one at a heading straight after its first render:
    /// the restored place was never seen, so there is nothing to go back to. Once the document is
    /// showing, such a link is a jump like any other.
    @Test func anAnchorGivenBeforeTheFirstRenderIsNotAJump() throws {
        let harness = try Harness(Self.threeSections, savedPosition: SavedPosition(line: 6, offset: 0))
        defer { harness.cleanUp() }
        harness.session.start()
        harness.session.scrollToAnchor("three")
        harness.session.handle(.ready)
        #expect(harness.page.events.last == .heading(2))
        #expect(!harness.session.canGoBack)

        land(harness, 8, heading: 2)
        harness.session.scrollToAnchor("one")
        #expect(harness.session.canGoBack)
    }

    /// Back pressed twice before the page reports the first still steps back twice, and Forward
    /// then retraces both steps.
    @Test func backTwiceWithoutWaitingStepsBackTwice() throws {
        let harness = try Harness(Self.threeSections)
        defer { harness.cleanUp() }
        harness.open()
        report(harness, 0)
        harness.session.scrollToHeading(1)
        land(harness, 4, heading: 1)
        harness.session.scrollToHeading(2)
        land(harness, 8, heading: 2)

        let mark = harness.page.mark
        harness.session.goBack()
        harness.session.goBack()
        harness.session.goForward()
        harness.session.goForward()
        #expect(harness.page.events(since: mark) == [place(4), place(0), place(4), place(8)])
    }

    // Without the page reporting between steps, each move starts from where the last one was going.

    /// Command-Down, then Command-[ before the page has reported: Back returns to the start, and
    /// Forward goes to the bottom.
    @Test func aJumpThenBackThenForwardWithoutReportsReturnsToTheJumpsTarget() throws {
        let harness = try Harness(Self.threeSections)
        defer { harness.cleanUp() }
        harness.open()
        report(harness, 4, heading: 1)
        let mark = harness.page.mark
        harness.session.scrollToEdge(bottom: true)
        harness.session.goBack()
        #expect(harness.session.canGoForward)
        harness.session.goForward()
        #expect(harness.page.events(since: mark) == [.edge(bottom: true), place(4), .edge(bottom: true)])
        #expect(harness.session.canGoBack)
        #expect(!harness.session.canGoForward)
    }

    @Test func twoPicksWithoutReportsThenBackLandsOnTheFirstThenTheStart() throws {
        let harness = try Harness(Self.threeSections)
        defer { harness.cleanUp() }
        harness.open()
        report(harness, 0)
        harness.session.scrollToHeading(1)
        harness.session.scrollToHeading(2)
        let mark = harness.page.mark
        harness.session.goBack()
        harness.session.goBack()
        #expect(harness.page.events(since: mark) == [.heading(1), place(0)])
        #expect(!harness.session.canGoBack)
    }

    @Test func aPickThenTopThenBackTwiceWithoutReports() throws {
        let harness = try Harness(Self.threeSections)
        defer { harness.cleanUp() }
        harness.open()
        report(harness, 4, heading: 1)
        harness.session.scrollToHeading(2)
        harness.session.scrollToEdge(bottom: false)
        let mark = harness.page.mark
        harness.session.goBack()
        harness.session.goBack()
        #expect(harness.page.events(since: mark) == [.heading(2), place(4)])
        #expect(!harness.session.canGoBack)
        harness.session.goForward()
        harness.session.goForward()
        #expect(harness.page.events(since: mark).suffix(2) == [.heading(2), .edge(bottom: false)])
    }

    // Jumps that do not move, and runs of steps.

    @Test func topAtTheTopLeavesNothingToGoBackTo() throws {
        let harness = try Harness(Self.threeSections)
        defer { harness.cleanUp() }
        harness.open()
        // Straight after opening: the page's first report is of its own placement.
        harness.session.handle(.scroll(position: SavedPosition(line: 0, offset: -16), heading: nil, byPage: true))
        harness.session.scrollToEdge(bottom: false)
        harness.session.handle(.scroll(position: SavedPosition(line: 0, offset: -16.4), heading: nil, byPage: true))
        #expect(!harness.session.canGoBack)
        let mark = harness.page.mark
        harness.session.goBack()
        #expect(harness.page.events(since: mark).isEmpty)
    }

    /// Arrowing through the sidebar, or Next Heading again and again, is one step back.
    @Test func aRunOfStepsGoesBackInOneStep() throws {
        for kind in [JumpHistory.Kind.sidebarKeys, .headingCommand] {
            let harness = try Harness(Self.sixSections)
            defer { harness.cleanUp() }
            harness.open()
            report(harness, 0)
            for heading in 1...5 {
                harness.session.scrollToHeading(heading, as: kind)
                land(harness, heading * 4, heading: heading)
                // The scroll event's own report of the same landing, which the page also made.
                land(harness, heading * 4, heading: heading)
            }
            harness.session.goBack()
            #expect(harness.page.events.last == place(0), "\(kind)")
            #expect(!harness.session.canGoBack, "\(kind)")
        }
    }

    /// The reader's own scrolling between two steps ends the run: two entries.
    @Test func stepScrollStepIsTwoEntries() throws {
        let harness = try Harness(Self.sixSections)
        defer { harness.cleanUp() }
        harness.open()
        report(harness, 0)
        harness.session.scrollToHeading(1, as: .headingCommand)
        land(harness, 4, heading: 1)
        report(harness, 6, heading: 1)
        harness.session.scrollToHeading(2, as: .headingCommand)
        land(harness, 8, heading: 2)
        let mark = harness.page.mark
        harness.session.goBack()
        land(harness, 6, heading: 1)
        harness.session.goBack()
        #expect(harness.page.events(since: mark) == [place(6), place(0)])
    }

    /// Click H2, then Next Heading and Previous Heading, each landing reported: the run brought the
    /// reader back to H2, so Back skips H2 and goes to where the reader was before the click.
    @Test func backSkipsTheHeadingARunReturnedTo() throws {
        let harness = try Harness(Self.sixSections)
        defer { harness.cleanUp() }
        harness.open()
        report(harness, 1, heading: 0)
        harness.session.scrollToHeading(2)
        land(harness, 7, heading: 2)
        harness.session.scrollToHeading(3, as: .headingCommand)
        land(harness, 11, heading: 3)
        harness.session.scrollToHeading(2, as: .headingCommand)
        land(harness, 7, heading: 2)
        #expect(harness.session.canGoBack)
        let mark = harness.page.mark
        harness.session.goBack()
        #expect(harness.page.events(since: mark) == [place(1)])
        #expect(!harness.session.canGoBack)
    }

    /// The restore at opening, and its pending anchor, report landing after a jump made at once:
    /// neither takes the jump's place.
    @Test func theOpeningScrollsDoNotDisturbAJumpMadeAtOnce() throws {
        let harness = try Harness(Self.sixSections, savedPosition: SavedPosition(line: 9, offset: 0))
        defer { harness.cleanUp() }
        harness.session.start()
        harness.session.scrollToAnchor("part-1")
        harness.session.handle(.ready)
        harness.session.scrollToHeading(4)
        // The page's reports arrive now: the first render's patch, the restore, the anchor, the jump.
        land(harness, 0)
        land(harness, 9, heading: 2)
        land(harness, 3, heading: 1)
        #expect(harness.session.canGoBack)
        land(harness, 15, heading: 4)
        let mark = harness.page.mark
        harness.session.goBack()
        // Back to the heading the document was opened at (kept as that heading).
        #expect(harness.page.events(since: mark) == [.heading(1)])
    }

    /// A placement the page makes itself between two steps (a patch landing, a theme settling)
    /// is not the reader scrolling: the steps stay one entry.
    @Test func aPagePlacementBetweenTwoStepsKeepsTheRun() throws {
        let harness = try Harness(Self.sixSections)
        defer { harness.cleanUp() }
        harness.open()
        report(harness, 0)
        harness.session.scrollToHeading(1, as: .headingCommand)
        land(harness, 4, heading: 1)
        land(harness, 5, heading: 1)
        harness.session.scrollToHeading(2, as: .headingCommand)
        land(harness, 8, heading: 2)
        let mark = harness.page.mark
        harness.session.goBack()
        #expect(harness.page.events(since: mark) == [place(0)])
        #expect(!harness.session.canGoBack)
    }

    /// The history belongs to the window while it is open: a stopped session has none, and the same
    /// file opened again (with the same position store) starts with none, at its last place.
    @Test func theHistoryIsNotSaved() throws {
        let harness = try Harness(Self.threeSections)
        defer { harness.cleanUp() }
        harness.open()
        report(harness, 0)
        harness.session.scrollToHeading(2)
        land(harness, 8, heading: 2)
        harness.session.stop()
        #expect(!harness.session.canGoBack)

        let page = RecordingPage()
        let reopened = DocumentSession(
            url: harness.file, loaded: try DocumentLoader.load(harness.file), page: page, settings: harness.settings,
            positions: harness.positions, highlights: harness.highlights, undoManager: UndoManager(),
            environment: DocumentSession.Environment(writeClipboard: { _ in }, open: { _, _ in }))
        defer { reopened.stop() }
        reopened.start()
        reopened.handle(.ready)
        #expect(page.events.contains(place(8)))
        #expect(!reopened.canGoBack)
        #expect(!reopened.canGoForward)
    }

    /// A rebuilt page's session takes the window's history over, with any run ended.
    @Test func carriedJumpsGoBackFromTheNewSession() throws {
        let harness = try Harness(Self.threeSections)
        defer { harness.cleanUp() }
        harness.open()
        report(harness, 0)
        harness.session.scrollToHeading(2, as: .headingCommand)
        land(harness, 8, heading: 2)
        harness.session.stop()

        let page = RecordingPage()
        let rebuilt = DocumentSession(
            url: harness.file, loaded: try DocumentLoader.load(harness.file), page: page, settings: harness.settings,
            positions: harness.positions, highlights: harness.highlights, undoManager: UndoManager(),
            environment: DocumentSession.Environment(writeClipboard: { _ in }, open: { _, _ in }))
        defer { rebuilt.stop() }
        rebuilt.carryJumps(from: harness.session)
        rebuilt.start()
        rebuilt.handle(.ready)
        #expect(rebuilt.canGoBack)
        rebuilt.scrollToHeading(1, as: .headingCommand)
        rebuilt.handle(.scroll(position: SavedPosition(line: 4, offset: 0), heading: 1, byPage: true))
        rebuilt.goBack()
        #expect(page.events.last == place(8), "the carried run is over: the new step is its own entry")
    }

    // MARK: Links and copying

    @Test func linkToARefusedSchemeIsNotOpened() throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark
        harness.session.handleLink("x-apple.systempreferences:com.apple.preference.security")
        #expect(harness.page.events(since: mark) == [.notice("That kind of link is not opened: x-apple.systempreferences")])
        #expect(harness.opened.isEmpty)
    }

    /// A mail link opens with only the addressee and the header fields the core keeps
    /// (`LinkTarget.mailAddress`): some mail apps attach the local file an `attach` field names.
    /// One whose field names cannot be judged is refused; Copy Link follows the same rule.
    @Test func mailLinksOpenAndCopyOnlyTheFieldsKept() throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark
        harness.session.handleLink("mailto:a@b.example?subject=Hi&attach=/etc/passwd#x")
        harness.session.handleLink("mailto:a@b.example?%ZZ=x")
        harness.session.copyLink("mailto:a@b.example?ATTACH=x&body=B")
        #expect(harness.opened == [.mail(URL(string: "mailto:a@b.example?subject=Hi")!)])
        #expect(harness.clipboard == ["mailto:a@b.example?body=B"])
        #expect(harness.page.events(since: mark) == [
            .notice("That kind of link is not opened: mailto"), .notice("Copied."),
        ])
    }

    /// A linked document that cannot be opened is reported by the page's notice in fixed words that
    /// name no file: the name came from the document, which could make an alert say anything.
    @Test func aLinkedDocumentThatCannotBeOpenedGivesAFixedNotice() throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        harness.failOpens = true
        let mark = harness.page.mark
        harness.session.handleLink("%E2%80%AEtxt.exe%20missing.md")
        #expect(harness.opened.count == 1)
        #expect(harness.page.events(since: mark) == [.notice("That linked document could not be opened.")])
    }

    /// A web address without `//` and a host is refused by the link policy, so it is not opened.
    @Test func badlyFormedWebLinksAreNotOpened() throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark
        harness.session.handleLink("https:apple.com@evil.example/")
        harness.session.copyLink("https:/x")
        harness.session.handleLink("https://apple.com%e3%80%82evil.example/")
        harness.session.copyLink("https://apple.com%e3%80%82evil.example/")
        #expect(harness.opened.isEmpty)
        #expect(harness.clipboard.isEmpty)
        #expect(harness.page.events(since: mark) == [
            .notice("That web address is badly formed, so it is not opened."),
            .notice("That web address is badly formed, so it is not copied."),
            .notice("That web address is badly formed, so it is not opened."),
            .notice("That web address is badly formed, so it is not copied."),
        ])
    }

    /// A destination over `LinkLimit.maximumLength` is neither followed nor copied.
    @Test func aLinkTooLongIsNotFollowed() throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark
        let long = "https://example.com/" + String(repeating: "a", count: LinkLimit.maximumLength)
        harness.session.handleLink(long)
        harness.session.copyLink(long)
        #expect(harness.opened.isEmpty)
        #expect(harness.clipboard.isEmpty)
        #expect(harness.page.events(since: mark) == [
            .notice("That link is too long, so it is not opened."), .notice("That link is too long, so it is not copied."),
        ])
    }

    @Test func linkToAnAnchorScrolls() throws {
        let harness = try Harness("# Intro\n\n## Second Part\n\nText.\n")
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark
        harness.session.handleLink("#second-part")
        harness.session.handleLink("#Second-Part")
        #expect(harness.page.events(since: mark) == [.heading(1), .heading(1)])
        #expect(harness.opened.isEmpty)
    }

    /// A link to a heading the document does not have says so, whether it was followed in this
    /// document or from another one, before or after the first render.
    @Test func aLinkToAMissingHeadingShowsANotice() throws {
        let notice = RecordingPage.Event.notice("This document has no heading for that link.")
        let harness = try Harness("# Intro\n\nText.\n")
        defer { harness.cleanUp() }
        harness.session.start()
        harness.session.scrollToAnchor("nowhere")
        harness.session.handle(.ready)
        #expect(harness.page.events.last == notice)

        let mark = harness.page.mark
        harness.session.handleLink("#nowhere")
        harness.session.scrollToAnchor("nowhere")
        #expect(harness.page.events(since: mark) == [notice, notice])
    }

    /// As in a browser, `#` and `#top` (in any letter case) go to the top of the document: a jump,
    /// so Back returns from it.
    @Test(arguments: ["#", "#top", "#TOP"])
    func aLinkToTheTopGoesThere(href: String) throws {
        let harness = try Harness(Self.threeSections)
        defer { harness.cleanUp() }
        harness.open()
        report(harness, 8, heading: 2)
        let mark = harness.page.mark
        harness.session.handleLink(href)
        #expect(harness.page.events(since: mark) == [.edge(bottom: false)])
        #expect(harness.session.canGoBack)
    }

    /// The same from another document's link, over the place this one was left at.
    @Test func aLinkFromAnotherDocumentToTheTopGoesThere() throws {
        let harness = try Harness(Self.threeSections, savedPosition: SavedPosition(line: 6, offset: 0))
        defer { harness.cleanUp() }
        harness.session.start()
        harness.session.scrollToAnchor("top")
        harness.session.handle(.ready)
        #expect(harness.page.events.last == .edge(bottom: false))
        #expect(!harness.session.canGoBack)
    }

    @Test func aHeadingNamedTopComesBeforeTheTopOfTheDocument() throws {
        let harness = try Harness("# Intro\n\n## Top\n")
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark
        harness.session.handleLink("#top")
        #expect(harness.page.events(since: mark) == [.heading(1)])
    }

    /// The page shows one notice at a time, and one about the file itself matters more.
    @Test func aMissingHeadingDoesNotHideTheNoticeAboutTheFile() throws {
        let harness = try Harness(Data([0x23, 0x20, 0xFF, 0x0A]))
        defer { harness.cleanUp() }
        harness.session.start()
        harness.session.scrollToAnchor("nowhere")
        harness.session.handle(.ready)
        #expect(harness.page.events.last == .notice("This file is not valid UTF-8, so ticking is turned off."))
    }

    @Test func linkToAMarkdownFileGoesToOpen() throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark
        harness.session.handleLink("other.md#part")
        harness.session.handleLink("https://example.com/")
        let other = harness.folder.appending(path: "other.md").standardizedFileURL
        #expect(harness.opened == [.markdownFile(other, anchor: "part"), .web(URL(string: "https://example.com/")!)])
        #expect(harness.page.events(since: mark).isEmpty)
    }

    @Test func copyWritesTheInjectedClipboard() throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark
        harness.session.handle(.copy("let a = 1\n"))
        #expect(harness.clipboard == ["let a = 1\n"])
        #expect(harness.page.events(since: mark) == [.notice("Copied.")])
    }

    /// Copy Link copies what following the link would open, under the same rules: a relative link
    /// as the file it names, an anchor as this document at that heading, and nothing for a refused one.
    @Test func copyLinkCopiesWhatTheLinkOpens() throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        let mark = harness.page.mark
        harness.session.copyLink("https://example.com/a?b=c#d")
        harness.session.copyLink("mailto:someone@example.com")
        harness.session.copyLink("other notes.md#part two")
        harness.session.copyLink("run-me.command")
        harness.session.copyLink("#second-part")
        harness.session.copyLink("javascript:alert(1)")
        harness.session.copyLink("")
        let folder = harness.folder.standardizedFileURL
        #expect(harness.clipboard == [
            "https://example.com/a?b=c#d",
            "mailto:someone@example.com",
            folder.appending(path: "other notes.md").absoluteString + "#part%20two",
            folder.appending(path: "run-me.command").absoluteString,
            harness.file.absoluteString + "#second-part",
        ])
        #expect(harness.page.events(since: mark) == Array(repeating: .notice("Copied."), count: 5)
            + [.notice("That kind of link is not copied: javascript")])
        #expect(harness.opened.isEmpty)
    }

    // MARK: Moving and stopping

    @Test func fileMovedKeepsWatchingAndKeepsThePosition() async throws {
        let harness = try Harness(tasksText)
        defer { harness.cleanUp() }
        harness.open()
        let position = SavedPosition(line: 5, offset: 2)
        harness.session.handle(.scroll(position: position, heading: 0))

        let moved = harness.folder.appending(path: "renamed.md")
        try FileManager.default.moveItem(at: harness.file, to: moved)
        harness.session.fileMoved(to: moved)
        #expect(harness.session.url == moved)
        #expect(harness.positions.position(for: moved) == position)

        let mark = harness.page.mark
        try Data((tasksText + "\nAfter the move.\n").utf8).write(to: moved)
        #expect(await harness.page.waitForPatch(since: mark))
        #expect(!harness.session.isFileMissing)
        #expect(harness.session.document == (try DocumentLoader.load(moved).document))
        #expect(!harness.page.notices(since: mark).contains("The file was removed. Showing the last version."))

        // Ticks go to the new path.
        harness.click(0)
        #expect(String(decoding: try Data(contentsOf: moved), as: UTF8.self).contains("- [x] one"))
    }

    @Test func nothingArrivesAfterStop() async throws {
        let calls = HighlightCalls()
        let gate = EngineGate()
        let highlighter = Highlighter(makePerformer: {
            { request in
                calls.record()
                gate.wait()
                return [HighlightToken(kind: "keyword", text: request.code)]
            }
        })
        let harness = try Harness("Intro.\n\n```swift\nlet late = true\n```\n", highlighter: highlighter)
        defer { harness.cleanUp() }
        harness.open()
        // The block is with the engine, so its arrival is pending when the session stops.
        #expect(await eventually { calls.total == 1 })
        harness.session.stop()
        let mark = harness.page.mark

        gate.open()
        let key = CodeKey(language: "swift", text: "let late = true\n")
        #expect(await eventually { harness.highlights.tokens(for: key) != nil })
        try harness.write("Changed after stop.\n")
        harness.settings.themeID = "builtin:github"
        harness.session.handle(.ready)
        // This can only show that nothing arrived within 500 ms.
        try await Task.sleep(for: .milliseconds(500))
        #expect(harness.page.events(since: mark).isEmpty)
    }
}
