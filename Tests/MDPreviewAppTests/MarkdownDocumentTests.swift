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
    /// How many times the window would have beeped; no test ever plays the system sound.
    private(set) var beeps = 0
    private(set) var opened: [LinkTarget] = []
    private(set) var clipboard: [String] = []
    /// The windows an Open panel was asked for on; no panel is ever shown.
    private(set) var openPanels: [NSWindow] = []
    /// What the stand-in Open panel answers with.
    var openPanelChoice: [URL] = []
    /// The files handed to the document controller; nothing is really opened.
    private(set) var openedDocuments: [URL] = []
    /// What the stand-in document controller answers each open with: the document's window, and
    /// whether the document was open already.
    var openedWindow: NSWindow?
    var openedWasAlreadyOpen = false
    /// Each window put into a tab group: the group's window, then the new one. Nothing is moved.
    private(set) var tabbed: [(group: NSWindow, added: NSWindow)] = []

    /// Records panels and opens instead of showing an Open panel or asking the document controller.
    var opener: DocumentOpener {
        DocumentOpener(
            presentOpenPanel: { [weak self] window, done in
                self?.openPanels.append(window)
                done(self?.openPanelChoice ?? [])
            },
            open: { [weak self] url, done in
                self?.openedDocuments.append(url)
                done(self?.openedWindow, self?.openedWasAlreadyOpen ?? false)
            },
            addTab: { [weak self] group, added in
                self?.tabbed.append((group, added))
            })
    }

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

    /// Whether the windows made from now on treat their file as inside the app's bundle, as the
    /// Help and the notices are in the app. The real rule asks where `Bundle.main` is, which under
    /// `swift test` is the test runner, so a test says it instead.
    var insideAppBundle = false

    var environment: DocumentSession.Environment {
        let insideAppBundle = insideAppBundle
        return DocumentSession.Environment(
            writeClipboard: { [weak self] in self?.clipboard.append($0) },
            open: { [weak self] target, _ in self?.opened.append(target) },
            isInsideAppBundle: { _ in insideAppBundle })
    }

    /// `otherWindows` and `documentWindows` are none unless a test says otherwise, so a window never
    /// cascades from, or defers to, another test's window.
    func makeController(for url: URL? = nil,
                        otherWindows: @MainActor () -> [NSWindow] = { [] },
                        documentWindows: @MainActor () -> [DocumentWindowController] = { [] },
                        sourceLocation: SourceLocation = #_sourceLocation)
        throws -> DocumentWindowController
    {
        requirePageSlot(sourceLocation: sourceLocation)
        let url = url ?? file
        let controller = DocumentWindowController(
            url: url, loaded: try DocumentLoader.load(url), services: services, environment: environment,
            findPasteboard: findPasteboard, announce: { [announced] in announced.items.append($0) },
            beep: { [weak self] in self?.beeps += 1 }, opener: opener,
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

@MainActor @Suite(.webPages) struct MarkdownDocumentTests {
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

    /// The name the window title, its tab and the Window menu show has the file name's control and
    /// bidirectional characters taken out.
    @Test func theDisplayNameIsNeutralised() throws {
        let fixture = try WindowFixture(name: "notes\u{202E}dm.exe\u{2028}x.md")
        defer { fixture.cleanUp() }
        let document = MarkdownDocument()
        document.fileURL = fixture.file
        let name = try #require(document.displayName)
        #expect(!name.unicodeScalars.contains(where: ControlCharacters.contains), "\(name.unicodeScalars.map(\.value))")
        // The name as Finder shows it: macOS itself shows U+2028 in a file name as "?".
        #expect(name.hasPrefix("notesdm.exe"), "\(name)")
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

    /// Share is offered only for a document with a file, and shares that file (its file URL) and
    /// nothing else: never the rendered page or an internal address, and without saving first.
    @Test func shareOffersTheDocumentsOwnFile() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let document = MarkdownDocument()
        #expect(!document.allowsDocumentSharing, "a document with no file is not offered")
        var presented: [NSError] = []
        document.presentShareError = { presented.append($0 as NSError) }
        var noFileResult: Bool?
        let unused = RecordingSharingService()
        document.share(with: unused) { noFileResult = $0 }
        #expect(noFileResult == false)
        #expect(unused.shared.isEmpty)

        try document.read(from: fixture.file, ofType: WindowFixture.markdownType)
        document.fileURL = fixture.file
        #expect(document.allowsDocumentSharing)
        let service = RecordingSharingService()
        let earlier = SharingDelegateRecorder()
        service.delegate = earlier
        var result: Bool?
        document.share(with: service) { result = $0 }
        #expect(service.shared.count == 1)
        #expect(service.shared.first?.count == 1)
        #expect((service.shared.first?.first as? URL) == fixture.file)
        #expect(result == true)
        #expect(earlier.calls == ["didShare"], "a delegate the service already had still hears")
        #expect(service.delegate === earlier, "the service's own delegate is given back")

        #expect(presented.isEmpty)

        // A failure is shown, as AppKit's own sharing shows it; a cancellation is not.
        let failing = RecordingSharingService()
        failing.failure = CocoaError(.fileReadNoPermission)
        document.share(with: failing) { result = $0 }
        #expect(result == false)
        #expect(presented.map(\.code) == [CocoaError.fileReadNoPermission.rawValue])
        let cancelled = RecordingSharingService()
        cancelled.failure = CocoaError(.userCancelled)
        document.share(with: cancelled) { result = $0 }
        #expect(result == false)
        #expect(presented.count == 1)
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

    /// Waits for the two deallocations themselves. Neither happens in the turn that closes the
    /// document, and both wait on the main queue, which a parallel run shares with every other
    /// test (found by stamping each object's deallocation, 20 closes at once):
    /// - the page is held by the task `DocumentWindowController.stopCounting` starts to release the
    ///   page's count cache, until the main actor runs it (and, for a loaded page, until the web
    ///   content process answers it);
    /// - the web view goes only after the document, which `NSDocument` releases on a later turn of
    ///   the main queue, and each web view's teardown then takes 50-100 ms of the main thread, one
    ///   after another across tests.
    /// So the wait is the harness's standard one, as for every other page event; its old 5 s, half
    /// that, ran out once in a parallel run.
    @Test func closingReleasesTheWebView() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let pageGone: Deallocation
        let webViewGone: Deallocation
        do {
            let document = MarkdownDocument()
            try document.read(from: fixture.file, ofType: WindowFixture.markdownType)
            let controller = try fixture.makeController()
            document.addWindowController(controller)
            pageGone = Deallocation(of: controller.page)
            webViewGone = Deallocation(of: controller.page.webView)
            document.close()
        }
        #expect(await pageGone.wait(timeout: WebHarness.timeout))
        #expect(await webViewGone.wait(timeout: WebHarness.timeout))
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

/// A sharing service that shows nothing: it records what it is asked to share and reports the
/// result to its delegate at once.
@MainActor final class RecordingSharingService: NSSharingService {
    private(set) var shared: [[Any]] = []
    /// The error the share fails with; nil for success.
    var failure: (any Error)?

    init() {
        super.init(title: "Test", image: NSImage(size: NSSize(width: 1, height: 1)), alternateImage: nil) {}
    }

    override func canPerform(withItems items: [Any]?) -> Bool { true }

    /// Not main-actor isolated in the SDK; the tests call it on the main actor.
    override nonisolated func perform(withItems items: [Any]) {
        nonisolated(unsafe) let items = items
        nonisolated(unsafe) let service = self
        MainActor.assumeIsolated {
            service.shared.append(items)
            if let failure = service.failure {
                service.delegate?.sharingService?(service, didFailToShareItems: items, error: failure)
            } else {
                service.delegate?.sharingService?(service, didShareItems: items)
            }
        }
    }
}

@MainActor final class SharingDelegateRecorder: NSObject, NSSharingServiceDelegate {
    private(set) var calls: [String] = []
    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) { calls.append("didShare") }
    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: any Error) {
        calls.append("didFail")
    }
}
