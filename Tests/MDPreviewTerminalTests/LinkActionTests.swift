import Darwin
import Foundation
import MDPreviewCore
import Testing
@testable import MDPreviewTerminal

/// The decision a followed link comes to, case by case, without a terminal or a running `open`.
@Suite("LinkAction")
struct LinkActionTests {
    private static let document = URL(fileURLWithPath: "/docs/plan.md")

    /// What following `destination`, written in `document`, decides when the disk holds `kind` at
    /// the link's local target.
    private func decide(_ destination: String, kind: LocalKind? = nil, in document: URL? = Self.document) -> LinkAction {
        let target = LinkResolver.target(destination, documentURL: document, workingDirectory: nil)
        return LinkAction.decide(destination: destination, target: target, kind: kind, currentFile: document)
    }

    // MARK: Within the document

    @Test func anAnchorShowsItsHeading() {
        #expect(decide("#setup") == .showHeading(anchor: "setup"))
        #expect(decide("#setup", in: nil) == .showHeading(anchor: "setup"))
    }

    @Test func aLinkToTheDocumentItselfOnlyShowsItsHeading() {
        #expect(decide("plan.md#later", kind: .regularFile) == .showHeading(anchor: "later"))
        #expect(decide("./plan.md", kind: .regularFile) == .nothing)
    }

    // MARK: Markdown files

    @Test func aMarkdownRegularFileOpensInPlace() {
        #expect(decide("notes.md", kind: .regularFile) == .openInPlace(URL(fileURLWithPath: "/docs/notes.md"), anchor: nil))
        #expect(decide("sub/notes.markdown#later", kind: .regularFile)
                == .openInPlace(URL(fileURLWithPath: "/docs/sub/notes.markdown"), anchor: "later"))
    }

    @Test(arguments: ["notes.md", "Evil.app/notes.md"])
    func aMarkdownNameOnAnythingButARegularFileIsOnlyRevealed(destination: String) {
        let url = URL(fileURLWithPath: "/docs/" + destination)
        #expect(decide(destination, kind: .other) == .reveal(url))
    }

    @Test func aMissingOrUnreadableMarkdownFileGivesANotice() {
        #expect(decide("gone.md", kind: .missing) == .notice("Not found: gone.md"))
        #expect(decide("locked.md", kind: .unreadable) == .notice("Cannot read locked.md"))
    }

    // MARK: Other local files

    @Test func anyOtherLocalFileOrFolderIsOnlyRevealed() {
        for (destination, kind) in [("Evil.app/x", LocalKind.regularFile), ("Evil.app", .other), ("run.command", .regularFile),
                                    ("file:///docs/picture.png", .regularFile)] {
            let url = destination.hasPrefix("file:") ? URL(fileURLWithPath: "/docs/picture.png")
                : URL(fileURLWithPath: "/docs/" + destination)
            #expect(decide(destination, kind: kind) == .reveal(url), "\(destination)")
        }
    }

    @Test func aMissingOtherFileGivesANotice() {
        #expect(decide("gone.txt", kind: .missing) == .notice("Not found: gone.txt"))
        #expect(decide("locked.txt", kind: .unreadable) == .notice("Cannot read locked.txt"))
    }

    // MARK: Web, mail and other schemes

    @Test func webAndMailLinksOpenTheirCleanedAddress() {
        #expect(decide("https://example.com/é") == .openAddress("https://example.com/%C3%A9"))
        #expect(decide("http://example.com") == .openAddress("http://example.com"))
        #expect(decide("mailto:a@example.com?subject=Hi&attach=/etc/passwd") == .openAddress("mailto:a@example.com?subject=Hi"))
        let tooLong = "https://example.com/" + String(repeating: "a", count: Sanitiser.maximumLinkLength)
        #expect(decide(tooLong) == .notice("Not opened: the address cannot be used"))
        #expect(decide("mailto:a@b.c?subject=y&%E0%A4=x") == .notice("Not opened: the address cannot be used"))
    }

    @Test(arguments: [("ftp://example.com/x", "ftp"), ("ssh://host", "ssh"), ("javascript:alert(1)", "javascript"),
                      ("things:///show", "things"), ("file://server/share/notes.md", "file")])
    func anyOtherSchemeOrARemoteFileHostGivesANotice(destination: String, scheme: String) {
        #expect(decide(destination) == .notice("Not opened: \(scheme) links"))
    }

    @Test func standardInputHasNoFolderForLocalLinks() {
        #expect(decide("notes.md", in: nil) == .notice("Cannot follow local links from standard input"))
        #expect(decide("picture.png", in: nil) == .notice("Cannot follow local links from standard input"))
        #expect(decide("https://example.com/", in: nil) == .openAddress("https://example.com/"))
    }

    @Test func aDestinationWithControlCharactersGivesANotice() {
        #expect(decide("notes\u{1B}.md") == .notice("Not opened: the link has control characters"))
        #expect(decide("notes\u{202E}.md", in: nil) == .notice("Not opened: the link has control characters"))
    }

    @Test func loadErrorsAreWordedWithTheFileName() {
        #expect(LinkAction.notice(for: .tooLarge, name: "big.md") == "Not opened: big.md is larger than 16 MiB")
        #expect(LinkAction.notice(for: .missing, name: "gone.md") == "Not found: gone.md")
        #expect(LinkAction.notice(for: .unreadable, name: "x.md") == "Cannot read x.md")
        #expect(LinkAction.notice(for: .notAFile, name: "x.md") == "Not opened: x.md is not a file")
    }

    // MARK: Whether a followed document's place may be remembered

    @Test(arguments: [
        ("keys/../id.md", "/d/id.md"), ("./a/./b.md#x", "/d/a/b.md"), ("sub/../other.md?q=1", "/d/other.md"),
        ("file:///a/keys/../id.md", "/a/id.md"), ("/abs/../x.md", "/x.md"), ("notes%20x.md", "/d/notes x.md"),
        ("../../../x.md", "/x.md"), ("a//b.md", "/d/a/b.md"), ("file:sub/../n.md", "/d/n.md"),
    ])
    func theLinkAsWrittenIsNormalisedAsTextAlone(destination: String, expected: String) {
        #expect(FollowedPath.lexical(destination, inFolder: "/d") == expected)
    }

    @Test func theLinkAsWrittenIsJoinedWithoutNormalising() {
        #expect(FollowedPath.joined("keys/../id.md", inFolder: "/d") == "/d/keys/../id.md")
        #expect(FollowedPath.joined("/abs/x.md", inFolder: "/d") == "/abs/x.md")
    }

    @Test(arguments: ["https://example.com/", "#top", "", "ftp://x/y.md", "file://server/x.md"])
    func onlyLocalPathsHaveALexicalPath(destination: String) {
        #expect(FollowedPath.lexical(destination, inFolder: "/d") == nil)
    }

    @Test func aPlaceIsRememberedOnlyWhenNoSymbolicLinkIsInvolved() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "mdpreview-followed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base.appending(path: "real/sub"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        // The folder as the file system names it, so `/var` → `/private/var` is not counted.
        let folder = try #require(FollowedPath.realPath(base.path))
        try FileManager.default.createDirectory(at: URL(fileURLWithPath: folder + "/plain"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: URL(fileURLWithPath: folder + "/other.md"))
        try Data("x".utf8).write(to: URL(fileURLWithPath: folder + "/real/id.md"))
        try FileManager.default.createSymbolicLink(atPath: folder + "/keys", withDestinationPath: folder + "/real/sub")
        try FileManager.default.createSymbolicLink(atPath: folder + "/guide.md", withDestinationPath: folder + "/other.md")

        func remembers(_ destination: String, opened: String) -> Bool {
            FollowedPath.remembersPlace(destination, inFolder: folder, opened: URL(fileURLWithPath: opened))
        }
        #expect(remembers("other.md", opened: folder + "/other.md"))
        #expect(remembers("plain/../other.md", opened: folder + "/other.md"))
        #expect(!remembers("keys/../id.md", opened: folder + "/real/id.md"))
        #expect(!remembers("keys/../id.md", opened: folder + "/id.md"))
        #expect(!remembers("guide.md", opened: folder + "/guide.md"))
        #expect(!remembers("other.md", opened: folder + "/elsewhere.md"))
        #expect(!remembers("missing.md", opened: folder + "/missing.md"))
    }

    // MARK: What is on disk

    @Test func localKindLooksThroughSymbolicLinksOnlyToRegularFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "mdpreview-link-kind-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appending(path: "run.command")
        try Data("#!/bin/sh\n".utf8).write(to: script)
        let guide = folder.appending(path: "guide.md")
        try FileManager.default.createSymbolicLink(at: guide, withDestinationURL: script)
        let package = folder.appending(path: "Evil.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        let folderLink = folder.appending(path: "folder.md")
        try FileManager.default.createSymbolicLink(at: folderLink, withDestinationURL: package)
        let dangling = folder.appending(path: "dangling.md")
        try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: folder.appending(path: "nowhere"))
        let fifo = folder.appending(path: "pipe.md")
        #expect(mkfifo(fifo.path, 0o600) == 0)

        #expect(LocalKind.of(script) == .regularFile)
        #expect(LocalKind.of(guide) == .regularFile)
        #expect(LocalKind.of(package) == .other)
        #expect(LocalKind.of(folderLink) == .other)
        #expect(LocalKind.of(fifo) == .other)
        #expect(LocalKind.of(URL(fileURLWithPath: "/dev/null")) == .other)
        #expect(LocalKind.of(dangling) == .missing)
        #expect(LocalKind.of(folder.appending(path: "absent.md")) == .missing)
        #expect(LocalKind.of(script.appending(path: "below")) == .missing)
    }
}
