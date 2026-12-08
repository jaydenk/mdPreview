import AppKit
import Foundation
import Testing
import WebKit

@testable import MDPreviewApp
@testable import MDPreviewCore

/// A temporary folder holding a document and the app's support folder, with a defaults suite
/// that is removed again, so nothing touches the real ones.
@MainActor final class WindowFixture {
    nonisolated static let markdownType = "net.daringfireball.markdown"

    let folder: URL
    let file: URL
    let suiteName = "mdpreview.tests.window.\(UUID().uuidString)"
    let defaults: UserDefaults
    let services: AppServices
    /// A find pasteboard of the test's own, never the shared one; released by `cleanUp`.
    let findPasteboard = NSPasteboard(name: .init("mdPreview.test.\(UUID().uuidString)"))
    /// What the window would have VoiceOver announce; nothing reaches the real accessibility system.
    let announced = AnnouncementLog()
    private(set) var opened: [LinkTarget] = []
    private(set) var clipboard: [String] = []

    init(_ text: String = "# Title\n\n- [ ] one\n- [x] two\n", name: String = "doc.md") throws {
        folder = FileManager.default.temporaryDirectory
            .appending(path: "mdpreview-window-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appending(path: name)
        try Data(text.utf8).write(to: file)
        defaults = UserDefaults(suiteName: suiteName)!
        services = AppServices(supportFolder: folder.appending(path: "support", directoryHint: .isDirectory),
                               defaults: defaults)
    }

    var environment: DocumentSession.Environment {
        DocumentSession.Environment(
            writeClipboard: { [weak self] in self?.clipboard.append($0) },
            open: { [weak self] in self?.opened.append($0) })
    }

    /// `otherWindows` and `documentWindows` are none unless a test says otherwise, so a window never
    /// cascades from, or defers to, another test's window.
    func makeController(for url: URL? = nil,
                        otherWindows: @MainActor () -> [NSWindow] = { [] },
                        documentWindows: @MainActor () -> [DocumentWindowController] = { [] })
        throws -> DocumentWindowController
    {
        let url = url ?? file
        let controller = DocumentWindowController(
            url: url, loaded: try DocumentLoader.load(url), services: services, environment: environment,
            findPasteboard: findPasteboard, announce: { [announced] in announced.items.append($0) },
            // No frame or sidebar autosave: they would write to the test runner's defaults.
            autosaves: false, otherWindows: otherWindows, documentWindows: documentWindows)
        // Counting follows the Find field at once: no test waits in real time for typing to pause.
        controller.waitBeforeCount = { _ in }
        return controller
    }

    func cleanUp() {
        findPasteboard.releaseGlobally()
        UserDefaults().removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: folder)
    }
}

@MainActor @Suite struct MarkdownDocumentTests {
    /// The `App` folder of the repository, beside this test's package.
    static let appFolder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "App", directoryHint: .isDirectory)

    /// Each open error says what went wrong and suggests a way out; AppKit's alert shows the
    /// suggestion under the message.
    @Test(arguments: [
        (LoadError.tooLarge, "Open it in a text editor instead, or split it into smaller files."),
        (LoadError.missing, "It may have been moved or renamed. Choose File ▸ Open… to find it."),
        (LoadError.unreadable, "Check that you can read it: select it in Finder and choose File ▸ Get Info."),
        (LoadError.notAFile, "Choose a Markdown file instead."),
    ])
    func openErrorsCarryARecoverySuggestion(_ error: LoadError, _ suggestion: String) {
        #expect(MarkdownDocument.recoverySuggestion(for: error) == suggestion)
        let made = MarkdownDocument.error(for: error, url: URL(fileURLWithPath: "/tmp/x.md"))
        #expect(made.userInfo[NSLocalizedRecoverySuggestionErrorKey] as? String == suggestion)
        #expect(made.localizedRecoverySuggestion == suggestion)
    }

    @Test func infoPlistNamesTheMITLicence() throws {
        let data = try Data(contentsOf: Self.appFolder.appending(path: "Info.plist"))
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let copyright = try #require(plist["NSHumanReadableCopyright"] as? String)
        #expect(copyright.hasPrefix("Copyright © 2026 "))
        #expect(copyright.hasSuffix(". Released under the MIT licence."))
    }

    /// The About panel reads `Credits.html` from the app's resources; the Xcode target copies it
    /// there only if `project.yml` lists it under the target's sources with the resources phase (a
    /// target-level `resources:` key is ignored by XcodeGen).
    @Test func creditsNameTheLicenceAndTheProjectPage() throws {
        let credits = try String(contentsOf: Self.appFolder.appending(path: "Credits.html"), encoding: .utf8)
        #expect(credits.contains("MIT licence"))
        #expect(credits.contains("href=\"https://github.com/jaydenk/mdPreview\""))
        #expect(credits.contains("Acknowledgements"))
        let project = try String(contentsOf: Self.appFolder.appending(path: "project.yml"), encoding: .utf8)
        #expect(project.contains("      - path: Credits.html\n        buildPhase: resources\n"))
    }

    @Test func readsAFile() throws {
        let fixture = try WindowFixture("# Heading\n\n- [ ] task\n")
        defer { fixture.cleanUp() }
        let document = MarkdownDocument()
        try document.read(from: fixture.file, ofType: WindowFixture.markdownType)
        #expect(document.loadedDocument?.document.headings.map(\.text) == ["Heading"])
        #expect(document.loadedDocument?.document.tasks.count == 1)
    }

    /// With concurrent reading, the document controller allocates, initialises and reads the
    /// document on a background thread. Any initialiser Swift emitted for the class would trap there
    /// on its main-actor check, ending the process.
    @Test func isMadeAndReadOffTheMainThread() async throws {
        let fixture = try WindowFixture("# Away\n")
        defer { fixture.cleanUp() }
        let file = fixture.file
        let headings = try await Task.detached { try Self.makeAndRead(file) }.value
        #expect(headings == ["Away"])
    }

    /// What the document controller does on its background queue, through the Objective-C runtime.
    private nonisolated static func makeAndRead(_ file: URL) throws -> [String]? {
        #expect(pthread_main_np() == 0)
        let documentClass = try #require(NSClassFromString("MDPMarkdownDocument") as? NSObject.Type)
        let document = try #require(documentClass.init() as? MarkdownDocument)
        try document.read(from: file, ofType: WindowFixture.markdownType)
        // The rest of `-initWithContentsOfURL:ofType:error:`: setting the file URL reads the
        // class's version settings.
        document.fileURL = file
        document.fileType = WindowFixture.markdownType
        document.fileModificationDate = Date()
        return document.loadedDocument?.document.headings.map(\.text)
    }

    @Test func eachLoadErrorHasItsMessage() throws {
        let messages: [(LoadError, String)] = [
            (.missing, "The file could not be found."),
            (.unreadable, "The file could not be read."),
            (.notAFile, "That is not a file."),
            (.tooLarge, "The file is larger than 16 MB, the most mdPreview opens."),
        ]
        for (error, message) in messages {
            #expect(MarkdownDocument.error(for: error, url: nil).localizedDescription == message)
            // The reason is what AppKit's "could not be opened" alert shows.
            #expect(MarkdownDocument.error(for: error, url: nil).localizedFailureReason == message)
        }

        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let document = MarkdownDocument()
        let missing = fixture.folder.appending(path: "absent.md")
        do {
            try document.read(from: missing, ofType: WindowFixture.markdownType)
            Issue.record("reading a missing file succeeded")
        } catch {
            #expect(error.localizedDescription == "The file could not be found.")
            #expect((error as NSError).userInfo[NSURLErrorKey] as? URL == missing)
        }
        do {
            try document.read(from: fixture.folder, ofType: WindowFixture.markdownType)
            Issue.record("reading a folder succeeded")
        } catch {
            #expect(error.localizedDescription == "That is not a file.")
        }
        #expect(document.loadedDocument == nil)
    }

    @Test func neverReportsEdited() {
        let document = MarkdownDocument()
        document.updateChangeCount(.changeDone)
        document.updateChangeCount(.changeReadOtherContents)
        #expect(!document.isDocumentEdited)
        #expect(!document.hasUnautosavedChanges)
        document.hasUndoManager = true
        #expect(!document.hasUndoManager)
        #expect(document.undoManager == nil)
    }

    @Test func refusesToWrite() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let before = try Data(contentsOf: fixture.file)
        let document = MarkdownDocument()
        try document.read(from: fixture.file, ofType: WindowFixture.markdownType)
        let type = WindowFixture.markdownType

        #expect(throws: (any Error).self) { try document.write(to: fixture.file, ofType: type) }
        #expect(throws: (any Error).self) { try document.writeSafely(to: fixture.file, ofType: type, for: .saveOperation) }
        #expect(throws: (any Error).self) {
            try document.write(to: fixture.file, ofType: type, for: .saveOperation, originalContentsURL: fixture.file)
        }
        #expect(throws: (any Error).self) { try document.data(ofType: type) }
        #expect(throws: (any Error).self) { try document.fileWrapper(ofType: type) }
        #expect(throws: (any Error).self) { try document.duplicate() }
        await #expect(throws: (any Error).self) { try await document.save(to: fixture.file, ofType: type, for: .saveOperation) }
        await #expect(throws: (any Error).self) {
            try await document.save(to: fixture.file, ofType: type, for: .autosaveInPlaceOperation)
        }
        await #expect(throws: (any Error).self) { try await document.autosave(withImplicitCancellability: false) }

        #expect(try Data(contentsOf: fixture.file) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.folder.path).sorted() == ["doc.md"])
    }

    @Test func viewerFeaturesAreOff() {
        #expect(!MarkdownDocument.autosavesInPlace)
        #expect(!MarkdownDocument.preservesVersions)
        #expect(!MarkdownDocument.autosavesDrafts)
        #expect(!MarkdownDocument.usesUbiquitousStorage)
        #expect(MarkdownDocument.canConcurrentlyReadDocuments(ofType: WindowFixture.markdownType))
    }

    @Test func writingCommandsAreDisabled() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let document = MarkdownDocument()
        try document.read(from: fixture.file, ofType: WindowFixture.markdownType)
        document.fileURL = fixture.file
        document.fileType = WindowFixture.markdownType
        let refused: [Selector] = [
            #selector(NSDocument.save(_:)),
            #selector(NSDocument.saveAs(_:)),
            #selector(NSDocument.saveTo(_:)),
            #selector(NSDocument.revertToSaved(_:)),
            #selector(NSDocument.duplicate(_:)),
            #selector(NSDocument.rename(_:)),
            #selector(NSDocument.move(_:)),
            #selector(NSDocument.moveToUbiquityContainer(_:)),
            #selector(NSDocument.lock(_:)),
            #selector(NSDocument.unlock(_:)),
            #selector(NSDocument.browseVersions(_:)),
        ]
        for action in refused {
            let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
            #expect(!document.validateUserInterfaceItem(item), "\(action) is enabled")
        }
        let print = NSMenuItem(title: "", action: #selector(NSDocument.printDocument(_:)), keyEquivalent: "")
        #expect(document.validateUserInterfaceItem(print))
    }

    @Test func closingStopsTheSession() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let document = MarkdownDocument()
        try document.read(from: fixture.file, ofType: WindowFixture.markdownType)
        let controller = try fixture.makeController()
        document.addWindowController(controller)
        let session = controller.session
        #expect(!session.isStopped)
        document.close()
        #expect(session.isStopped)
    }

    @Test func closingReleasesTheWebView() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        weak var webView: WKWebView?
        weak var page: DocumentPage?
        do {
            let document = MarkdownDocument()
            try document.read(from: fixture.file, ofType: WindowFixture.markdownType)
            let controller = try fixture.makeController()
            document.addWindowController(controller)
            webView = controller.page.webView
            page = controller.page
            document.close()
        }
        for _ in 0..<250 where webView != nil || page != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(page == nil)
        #expect(webView == nil)
    }

    @Test func movingTheFileMovesTheSession() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let document = MarkdownDocument()
        try document.read(from: fixture.file, ofType: WindowFixture.markdownType)
        document.fileURL = fixture.file
        let controller = try fixture.makeController()
        document.addWindowController(controller)
        defer { document.close() }

        let moved = fixture.folder.appending(path: "renamed.md")
        try FileManager.default.moveItem(at: fixture.file, to: moved)
        document.fileURL = moved
        // The change reaches the session on the main actor's next turn.
        for _ in 0..<100 where controller.session.url != moved { await Task.yield() }
        #expect(controller.session.url == moved)
    }
}
