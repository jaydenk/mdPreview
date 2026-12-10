import Foundation
import Testing

@testable import MDPreviewApp
@testable import MDPreviewCore

/// Records which of the opener's closures a target reaches.
@MainActor private final class Calls {
    enum Call: Equatable {
        case openURL(URL)
        case openDocument(URL, String?)
        case reveal(URL)
    }

    private(set) var calls: [Call] = []
    /// Whether opening a document fails.
    var failsToOpen = false

    var opener: LinkOpener {
        LinkOpener(
            openURL: { [unowned self] in calls.append(.openURL($0)) },
            openDocument: { [unowned self] url, anchor, failed in
                calls.append(.openDocument(url, anchor))
                if failsToOpen { failed() }
            },
            reveal: { [unowned self] in calls.append(.reveal($0)) })
    }
}

@MainActor @Suite struct LinkOpenerTests {
    let document = URL(fileURLWithPath: "/Users/u/docs/plan.md")

    private func calls(for target: LinkTarget) -> [Calls.Call] {
        let calls = Calls()
        calls.opener.open(target) { Issue.record("no failure expected") }
        return calls.calls
    }

    /// A Markdown file that cannot be opened is reported to the caller, which shows a notice of
    /// fixed words: the opener presents no alert (AppKit's would name the file the document chose).
    @Test func aDocumentThatCannotBeOpenedIsReportedToTheCaller() {
        let calls = Calls()
        calls.failsToOpen = true
        var failures = 0
        let other = URL(fileURLWithPath: "/Users/u/docs/\u{202E}txt.exe missing.md")
        calls.opener.open(.markdownFile(other, anchor: nil)) { failures += 1 }
        #expect(calls.calls == [.openDocument(other, nil)])
        #expect(failures == 1)
    }

    @Test func webLinksGoToOpenURL() throws {
        let url = try #require(URL(string: "https://example.com/a"))
        #expect(calls(for: .web(url)) == [.openURL(url)])
    }

    @Test func mailLinksGoToOpenURL() throws {
        let url = try #require(URL(string: "mailto:a@example.com"))
        #expect(calls(for: .mail(url)) == [.openURL(url)])
    }

    @Test func markdownFilesOpenAsDocumentsWithTheirAnchor() {
        let other = URL(fileURLWithPath: "/Users/u/docs/other.md")
        #expect(calls(for: .markdownFile(other, anchor: "setup")) == [.openDocument(other, "setup")])
        #expect(calls(for: .markdownFile(other, anchor: nil)) == [.openDocument(other, nil)])
    }

    @Test func otherFilesAreRevealedAndNeverOpened() {
        for href in ["run.command", "/Applications/Safari.app", "notes.txt"] {
            let target = LinkTarget.classify(href, relativeTo: document)
            guard case .otherFile(let url) = target else {
                Issue.record("\(href) classified as \(target)")
                continue
            }
            #expect(calls(for: target) == [.reveal(url)], "\(href)")
        }
    }

    @Test func refusedAndAnchorLinksReachNothing() {
        #expect(calls(for: .refused("javascript")).isEmpty)
        #expect(calls(for: .refused("")).isEmpty)
        #expect(calls(for: .anchor("top")).isEmpty)
    }

    // MARK: Scrolling an opened document to its anchor

    @Test func anchorWaitsForTheFirstRenderThenScrolls() throws {
        let fixture = try SessionFixture("# One\n\ntext\n\n## Set Up\n\nmore\n")
        defer { fixture.cleanUp() }
        fixture.session.start()
        fixture.session.scrollToAnchor("set-up")
        #expect(fixture.page.headings.isEmpty, "nothing is sent before the page is ready")
        fixture.session.handle(.ready)
        #expect(fixture.page.headings == [1])
    }

    @Test func anchorOnAReadyDocumentScrollsAtOnceIgnoringCase() throws {
        let fixture = try SessionFixture("# One\n\n## Set Up\n")
        defer { fixture.cleanUp() }
        fixture.session.start()
        fixture.session.handle(.ready)
        fixture.session.scrollToAnchor("Set-Up")
        #expect(fixture.page.headings == [1])
        fixture.session.scrollToAnchor("nowhere")
        #expect(fixture.page.headings == [1])
    }

    @Test func adjacentHeadingsFollowTheCurrentHeading() throws {
        let fixture = try SessionFixture("intro\n\n# A\n\n# B\n\n# C\n")
        defer { fixture.cleanUp() }
        fixture.session.start()
        fixture.session.handle(.ready)
        // Above the first heading: next is the first, there is no previous.
        #expect(fixture.session.adjacentHeading(forward: true) == 0)
        #expect(fixture.session.adjacentHeading(forward: false) == nil)
        fixture.session.handle(.scroll(position: SavedPosition(line: 5, offset: 0), heading: 1))
        #expect(fixture.session.adjacentHeading(forward: true) == 2)
        #expect(fixture.session.adjacentHeading(forward: false) == 0)
        fixture.session.handle(.scroll(position: SavedPosition(line: 7, offset: 0), heading: 2))
        #expect(fixture.session.adjacentHeading(forward: true) == nil)
    }

    @Test func blockedRemoteImagesAreCountedUntilAllowed() throws {
        let fixture = try SessionFixture("![a](https://example.com/a.png)\n")
        defer { fixture.cleanUp() }
        fixture.session.start()
        fixture.session.handle(.ready)
        #expect(fixture.session.blockedRemoteImages == 1)
        fixture.session.handle(.loadRemoteImages)
        #expect(fixture.session.blockedRemoteImages == 0)
        #expect(fixture.session.allowsRemoteImages)
    }
}

extension LinkOpenerTests {
    /// A document inside the app bundle (the notices) is shown with its boxes disabled and is never written.
    @Test func documentsInsideTheAppBundleCannotBeTicked() throws {
        let fixture = try SessionFixture("- [ ] one\n", insideAppBundle: true)
        defer { fixture.cleanUp() }
        fixture.session.start()
        fixture.session.handle(.ready)
        let before = try Data(contentsOf: fixture.session.url)
        #expect(fixture.page.lastPatch?.insert.joined().contains("disabled") == true)
        fixture.session.handle(.toggle(task: 0, revision: fixture.page.lastPatch?.revision ?? 0))
        #expect(try Data(contentsOf: fixture.session.url) == before)
    }

    @Test func otherDocumentsCanBeTicked() throws {
        let fixture = try SessionFixture("- [ ] one\n")
        defer { fixture.cleanUp() }
        fixture.session.start()
        fixture.session.handle(.ready)
        #expect(fixture.page.lastPatch?.insert.joined().contains("disabled") == false)
        fixture.session.handle(.toggle(task: 0, revision: fixture.page.lastPatch?.revision ?? 0))
        #expect(try String(contentsOf: fixture.session.url, encoding: .utf8) == "- [x] one\n")
    }

    @Test func theLiveCheckKnowsTheAppBundle() {
        let inside = Bundle.main.bundleURL.appending(path: "Contents/Resources/x.md")
        #expect(DocumentSession.Environment.isInsideAppBundle(inside))
        #expect(!DocumentSession.Environment.isInsideAppBundle(URL(fileURLWithPath: "/tmp/x.md")))
    }
}

/// Collects the headings a session scrolls to.
@MainActor private final class HeadingPage: PageSink {
    private(set) var headings: [Int] = []
    private(set) var lastPatch: PagePatch?
    func apply(_ patch: PagePatch) { lastPatch = patch }
    func setChecked(task: Int, _ isChecked: Bool) {}
    func scroll(to position: SavedPosition) {}
    func scrollToHeading(_ index: Int) { headings.append(index) }
    func scrollToEdge(bottom: Bool) {}
    func setTheme(id: String, revision: String) {}
    func showNotice(_ text: String) {}
    func setRemoteImageNotice(count: Int) {}
}

/// A session over a temporary file, with a defaults suite that is removed again.
@MainActor private final class SessionFixture {
    let folder: URL
    let suiteName = "mdpreview.tests.opener.\(UUID().uuidString)"
    let page = HeadingPage()
    let session: DocumentSession

    init(_ text: String, insideAppBundle: Bool = false) throws {
        folder = FileManager.default.temporaryDirectory
            .appending(path: "mdpreview-opener-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "doc.md")
        try Data(text.utf8).write(to: file)
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        session = DocumentSession(
            url: file, loaded: try DocumentLoader.load(file), page: page, settings: AppSettings(defaults: defaults),
            positions: PositionStore(fileURL: folder.appending(path: "positions.json")),
            highlights: HighlightCache(highlighter: Highlighter()), undoManager: UndoManager(),
            environment: DocumentSession.Environment(
                writeClipboard: { _ in }, open: { _, _ in }, isInsideAppBundle: { _ in insideAppBundle }))
    }

    func cleanUp() {
        session.stop()
        UserDefaults().removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: folder)
    }
}
