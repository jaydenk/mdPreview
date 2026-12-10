import AppKit
import Foundation
import Testing
import WebKit

@testable import MDPreviewApp
@testable import MDPreviewCore

/// A temporary folder of things a reader might drop on a window.
private final class DropFolder {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appending(path: "mdpreview-drop-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func file(_ name: String, _ text: String = "# Dropped\n") throws -> URL {
        let url = folder.appending(path: name)
        try Data(text.utf8).write(to: url)
        return url
    }

    func directory(_ name: String) throws -> URL {
        let url = folder.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func link(_ name: String, to target: URL) throws -> URL {
        let url = folder.appending(path: name)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        return url
    }

    /// An application bundle named `name`: a folder with `Contents/Info.plist` and an executable.
    func appBundle(_ name: String) throws -> URL {
        let url = try directory(name)
        let contents = url.appending(path: "Contents/MacOS", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
            """.utf8).write(to: url.appending(path: "Contents/Info.plist"))
        try Data("#!/bin/sh\n".utf8).write(to: contents.appending(path: "run"))
        return url
    }

    /// A Finder alias file named `name` pointing at `target` (bookmark data written as an alias
    /// file, `URL.writeBookmarkData(_:to:)`); no Finder and no UI involved.
    func alias(_ name: String, to target: URL) throws -> URL {
        let url = folder.appending(path: name)
        let data = try target.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil,
                                           relativeTo: nil)
        try URL.writeBookmarkData(data, to: url)
        return url
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: folder)
    }
}

/// A pasteboard of the test's own, never the general or drag pasteboard; released by `release`.
@MainActor private func namedPasteboard() -> NSPasteboard {
    NSPasteboard(name: .init("mdPreview.test.drop.\(UUID().uuidString)"))
}

/// A pasteboard holding one item per file URL, as Finder writes them.
@MainActor private func pasteboard(fileURLs: [URL]) -> NSPasteboard {
    let board = namedPasteboard()
    board.clearContents()
    board.writeObjects(fileURLs.map { $0 as NSURL })
    return board
}

@MainActor @Suite struct DropPolicyTests {
    @Test func dropPolicyKeepsMarkdownFilesOnly() throws {
        let drop = try DropFolder()
        defer { drop.cleanUp() }
        let markdown = try drop.file("a.md")
        let text = try drop.file("b.txt")
        let folder = try drop.directory("c.md")
        let link = try drop.link("link.md", to: markdown)
        #expect(DropPolicy.openableFiles([markdown, text, folder, link]) == [markdown, link])
    }

    /// Only a regular Markdown file on disk is openable: a folder, app bundle or package with a
    /// Markdown name, a link to anything else, a file that is not there and any URL that is not a
    /// file URL are all refused.
    @Test func dropPolicyRefusesEverythingElse() throws {
        let drop = try DropFolder()
        defer { drop.cleanUp() }
        let text = try drop.file("b.txt")
        let script = try drop.file("run.command", "#!/bin/sh\n")
        let folder = try drop.directory("c.md")
        let app = try drop.appBundle("x.md")
        let package = try drop.directory("notes.markdown")
        let toText = try drop.link("d.md", to: text)
        let toFolder = try drop.link("e.md", to: folder)
        let dangling = try drop.link("f.md", to: drop.folder.appending(path: "gone.md"))
        let missing = drop.folder.appending(path: "missing.md")
        let refused = [
            text, script, folder, app, package, toText, toFolder, dangling, missing,
            URL(string: "https://example.com/a.md")!, URL(string: "mdpreview-app://doc/a.md")!,
            URL(string: "ftp://example.com/a.md")!,
        ]
        #expect(DropPolicy.openableFiles(refused) == [])
        for url in refused { #expect(DropPolicy.openableFiles([url]) == [], "\(url)") }
    }

    /// Every Markdown extension the app declares counts, in any case.
    @Test func dropPolicyKnowsEveryMarkdownExtension() throws {
        let drop = try DropFolder()
        defer { drop.cleanUp() }
        let files = try LinkTarget.markdownExtensions.sorted().map { try drop.file("n.\($0)") }
            + [try drop.file("UPPER.MD")]
        #expect(DropPolicy.openableFiles(files) == files)
    }

    /// Only items carrying a file URL are read: a string that looks like a path, a web address or a
    /// promised file is none, and one such item refuses the whole drop.
    @Test func fileURLsAreReadOnlyFromFileURLItems() throws {
        let drop = try DropFolder()
        defer { drop.cleanUp() }
        let markdown = try drop.file("a.md")
        let other = try drop.file("b.md")

        let files = pasteboard(fileURLs: [markdown, other])
        defer { files.releaseGlobally() }
        #expect(DropPolicy.fileURLs(on: files)?.map(\.standardizedFileURL) == [markdown, other])

        let path = namedPasteboard()
        defer { path.releaseGlobally() }
        path.clearContents()
        path.setString(markdown.path, forType: .string)
        #expect(DropPolicy.fileURLs(on: path) == nil)

        let web = namedPasteboard()
        defer { web.releaseGlobally() }
        web.clearContents()
        web.writeObjects([URL(string: "https://example.com/a.md")! as NSURL])
        #expect(DropPolicy.fileURLs(on: web) == nil)

        let promise = namedPasteboard()
        defer { promise.releaseGlobally() }
        promise.clearContents()
        let promised = NSPasteboardItem()
        promised.setString("net.daringfireball.markdown",
                           forType: NSPasteboard.PasteboardType("com.apple.NSFilePromiseItemMetaData"))
        promise.writeObjects([promised])
        #expect(DropPolicy.fileURLs(on: promise) == nil)

        let mixed = namedPasteboard()
        defer { mixed.releaseGlobally() }
        mixed.clearContents()
        let textItem = NSPasteboardItem()
        textItem.setString("hello", forType: .string)
        mixed.writeObjects([markdown as NSURL, textItem])
        #expect(DropPolicy.fileURLs(on: mixed) == nil)

        let empty = namedPasteboard()
        defer { empty.releaseGlobally() }
        empty.clearContents()
        #expect(DropPolicy.fileURLs(on: empty) == nil)
    }

    /// A Finder alias is followed as the Open panel follows it, without mounting anything or asking
    /// anything, and what it points at is judged by the whole rule; an alias that cannot be followed
    /// that way is refused.
    @Test func aliasesAreJudgedByWhatTheyPointAt() throws {
        let drop = try DropFolder()
        defer { drop.cleanUp() }
        let markdown = try drop.file("a.md")
        let text = try drop.file("b.txt")
        let folder = try drop.directory("c.md")
        let gone = try drop.file("gone.md")
        let toMarkdown = try drop.alias("alias.md", to: markdown)
        let unnamed = try drop.alias("alias to a", to: markdown)
        let toText = try drop.alias("text.md", to: text)
        let toFolder = try drop.alias("folder.md", to: folder)
        let toGone = try drop.alias("dangling.md", to: gone)
        try FileManager.default.removeItem(at: gone)
        let isAlias = try toMarkdown.resourceValues(forKeys: [.isAliasFileKey, .isRegularFileKey])
        #expect(isAlias.isAliasFile == true && isAlias.isRegularFile == true, "the fixture is a real alias file")

        #expect(DropPolicy.openableFiles([toMarkdown, unnamed, toText, toFolder, toGone]) == [toMarkdown, unnamed])
        let target = markdown.resolvingSymlinksInPath().path
        #expect(DropPolicy.filesToOpen([toMarkdown])?.map(\.path) == [target])
        #expect(DropPolicy.filesToOpen([unnamed])?.map(\.path) == [target])
        #expect(DropPolicy.filesToOpen([toText]) == nil)
        #expect(DropPolicy.filesToOpen([toFolder]) == nil)
        #expect(DropPolicy.filesToOpen([toGone]) == nil)
    }

    /// A drop opens only if every item is an openable Markdown file and there are no more than
    /// `maximumFiles` of them; otherwise nothing at all is opened.
    @Test func aDropOpensAllOrNothing() throws {
        let drop = try DropFolder()
        defer { drop.cleanUp() }
        let markdown = try drop.file("a.md")
        let text = try drop.file("b.txt")
        let link = try drop.link("link.md", to: markdown)
        #expect(DropPolicy.filesToOpen([markdown]) == [markdown])
        // A link opens the file it points at, as the Open panel hands over.
        #expect(DropPolicy.filesToOpen([link])?.map(\.path) == [markdown.resolvingSymlinksInPath().path])
        #expect(DropPolicy.filesToOpen([markdown, text]) == nil)
        #expect(DropPolicy.filesToOpen([]) == nil)

        let many = try (0...DropPolicy.maximumFiles).map { try drop.file("n\($0).md") }
        #expect(DropPolicy.filesToOpen(Array(many.prefix(DropPolicy.maximumFiles)))?.count == DropPolicy.maximumFiles)
        #expect(DropPolicy.filesToOpen(many) == nil)
    }
}

// MARK: - Dropping on the page

/// What AppKit hands a drag destination, over a pasteboard of the test's own.
@MainActor private final class FakeDrag: NSObject, @MainActor NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    var draggingSourceOperationMask: NSDragOperation = [.copy, .generic, .link]
    /// Each fake drag is a new drag, as AppKit numbers them.
    let draggingSequenceNumber: Int
    private static var nextSequence = 1
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    init(_ pasteboard: NSPasteboard, mask: NSDragOperation = [.copy, .generic, .link]) {
        draggingPasteboard = pasteboard
        draggingSourceOperationMask = mask
        draggingSequenceNumber = Self.nextSequence
        Self.nextSequence += 1
    }

    var draggingDestinationWindow: NSWindow? { nil }
    var draggingLocation: NSPoint { NSPoint(x: 100, y: 100) }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
                                classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}
}

@MainActor @Suite(.webPages) struct PageDropTests {
    @Test func thePageTakesFileDropsItself() async throws {
        let harness = try await WebHarness.make()
        defer { harness.close() }
        #expect(harness.page.webView.registeredDraggedTypes.contains(.fileURL))
    }

    @Test func aMarkdownFileDroppedOnThePageIsOpened() async throws {
        let harness = try await WebHarness.make()
        defer { harness.close() }
        let drop = try DropFolder()
        defer { drop.cleanUp() }
        let markdown = try drop.file("a.md")
        var dropped: [[URL]] = []
        harness.page.onDropFiles = { dropped.append($0) }
        let board = pasteboard(fileURLs: [markdown])
        defer { board.releaseGlobally() }
        let info = FakeDrag(board)
        let view = harness.page.webView
        #expect(view.draggingEntered(info) == .copy)
        #expect(view.draggingUpdated(info) == .copy)
        #expect(view.prepareForDragOperation(info))
        #expect(view.performDragOperation(info))
        view.concludeDragOperation(info)
        #expect(dropped.map { $0.map(\.path) } == [[markdown.resolvingSymlinksInPath().path]])
        #expect(harness.links.isEmpty)
    }

    /// A drop is judged once per drag: further moves over the page answer from that, and a new drag
    /// is judged again.
    @Test func aDragIsJudgedOnce() async throws {
        let harness = try await WebHarness.make()
        defer { harness.close() }
        let drop = try DropFolder()
        defer { drop.cleanUp() }
        let board = pasteboard(fileURLs: [try drop.file("a.md")])
        defer { board.releaseGlobally() }
        harness.page.onDropFiles = { _ in }
        let view = harness.page.webView
        let drops = harness.page.drops
        let first = FakeDrag(board)
        #expect(view.draggingEntered(first) == .copy)
        #expect(view.draggingUpdated(first) == .copy)
        #expect(view.draggingUpdated(first) == .copy)
        #expect(drops.evaluations == 1)
        view.draggingExited(first)
        let second = FakeDrag(board)
        #expect(view.draggingEntered(second) == .copy)
        #expect(drops.evaluations == 2)
        #expect(view.prepareForDragOperation(second))
        #expect(view.performDragOperation(second))
        #expect(drops.evaluations == 2)
    }

    /// Finder offers copy, a Command-drag offers move only, and some sources offer only "generic":
    /// each is taken, answered with the first of copy, generic and move that the source allows, so
    /// the system shows its usual badge. A source allowing none of them is refused.
    /// Pairs of the source's mask and the answer, as raw values (`NSDragOperation`).
    nonisolated static let masks: [(UInt, UInt)] = [
        (NSDragOperation.copy.rawValue, NSDragOperation.copy.rawValue),
        (NSDragOperation.generic.rawValue, NSDragOperation.generic.rawValue),
        (NSDragOperation.move.rawValue, NSDragOperation.move.rawValue),
        (NSDragOperation([.move, .generic]).rawValue, NSDragOperation.generic.rawValue),
        (NSDragOperation([.copy, .move]).rawValue, NSDragOperation.copy.rawValue),
        (NSDragOperation.link.rawValue, 0), (0, 0),
    ]

    @Test(arguments: PageDropTests.masks)
    func theOperationFollowsWhatTheSourceAllows(maskValue: UInt, expectedValue: UInt) async throws {
        let mask = NSDragOperation(rawValue: maskValue)
        let expected = NSDragOperation(rawValue: expectedValue)
        let harness = try await WebHarness.make()
        defer { harness.close() }
        let drop = try DropFolder()
        defer { drop.cleanUp() }
        let markdown = try drop.file("a.md")
        var dropped: [[URL]] = []
        harness.page.onDropFiles = { dropped.append($0) }
        let board = pasteboard(fileURLs: [markdown])
        defer { board.releaseGlobally() }
        let info = FakeDrag(board, mask: mask)
        let view = harness.page.webView
        #expect(view.draggingEntered(info) == expected)
        #expect(view.draggingUpdated(info) == expected)
        #expect(view.prepareForDragOperation(info) == !expected.isEmpty)
        #expect(view.performDragOperation(info) == !expected.isEmpty)
        #expect(dropped.count == (expected.isEmpty ? 0 : 1))
    }

    /// Text, a web address, a non-Markdown file and a folder are refused with no drop highlight:
    /// nothing is opened, nothing reaches the link rules, and the page is not navigated or changed.
    @Test func aRefusedDropNeverReachesTheLinkRulesOrThePage() async throws {
        let harness = try await WebHarness.make()
        defer { harness.close() }
        let drop = try DropFolder()
        defer { drop.cleanUp() }
        try await harness.render("# Page\n\nBody.\n")
        let before = try await harness.page.evaluateForTesting("return document.body.innerHTML") as? String
        var dropped: [[URL]] = []
        harness.page.onDropFiles = { dropped.append($0) }

        let text = namedPasteboard()
        text.clearContents()
        text.setString("<b>inserted</b>", forType: .string)
        text.setString("<b>inserted</b>", forType: .html)
        let web = namedPasteboard()
        web.clearContents()
        web.writeObjects([URL(string: "https://example.com/a.md")! as NSURL])
        let boards = [
            text, web, pasteboard(fileURLs: [try drop.file("b.txt")]),
            pasteboard(fileURLs: [try drop.directory("c.md")]),
            pasteboard(fileURLs: [try drop.file("run.command", "#!/bin/sh\n")]),
        ]
        defer { boards.forEach { $0.releaseGlobally() } }
        let view = harness.page.webView
        for board in boards {
            let info = FakeDrag(board)
            #expect(view.draggingEntered(info) == [])
            #expect(view.draggingUpdated(info) == [])
            #expect(!view.prepareForDragOperation(info))
            #expect(!view.performDragOperation(info))
            view.concludeDragOperation(info)
            view.draggingExited(info)
        }
        // Give anything WebKit might have started a moment to arrive.
        try await Task.sleep(for: .milliseconds(300))
        #expect(dropped.isEmpty)
        #expect(harness.links.isEmpty)
        #expect(view.url == ResourceServer.shellURL)
        let after = try await harness.page.evaluateForTesting("return document.body.innerHTML") as? String
        #expect(after == before)
        #expect(after?.contains("inserted") == false)
    }

    /// A file navigation that is not a link click (which is how WebKit itself would load a dropped
    /// file) is cancelled and never reaches the link rules.
    @Test func aFileNavigationThatIsNotALinkClickIsRefusedSilently() async throws {
        let harness = try await WebHarness.make()
        defer { harness.close() }
        let action = FakeNavigationAction(url: URL(fileURLWithPath: "/tmp/b.txt"), type: .other)
        var decision: WKNavigationActionPolicy?
        harness.page.webView(harness.page.webView, decidePolicyFor: action) { decision = $0 }
        #expect(decision == .cancel)
        #expect(harness.links.isEmpty)
    }
}

/// A navigation WebKit might ask about, with no frame.
private final class FakeNavigationAction: WKNavigationAction {
    private let fakeRequest: URLRequest
    private let fakeType: WKNavigationType

    init(url: URL, type: WKNavigationType) {
        fakeRequest = URLRequest(url: url)
        fakeType = type
        super.init()
    }

    override var request: URLRequest { fakeRequest }
    override var navigationType: WKNavigationType { fakeType }
    override var targetFrame: WKFrameInfo? { nil }
}
