import Foundation
import Testing
import MDPreviewCore

@Suite struct LinkTargetTests {
    let document = URL(fileURLWithPath: "/Users/u/docs/plan.md")

    private func classify(_ href: String) -> LinkTarget {
        LinkTarget.classify(href, relativeTo: document)
    }

    @Test func anchorIsPercentDecoded() {
        #expect(classify("#Top%20Bit") == .anchor("Top Bit"))
    }

    @Test func markdownFilesResolveToStandardisedAbsoluteURLs() {
        #expect(classify("other.md") == .markdownFile(URL(fileURLWithPath: "/Users/u/docs/other.md"), anchor: nil))
        #expect(classify("sub/../other.MD#x") == .markdownFile(URL(fileURLWithPath: "/Users/u/docs/other.MD"), anchor: "x"))
    }

    @Test func otherLocalFilesAreRevealedNeverOpened() {
        #expect(classify("notes.txt") == .otherFile(URL(fileURLWithPath: "/Users/u/docs/notes.txt")))
        #expect(classify("run.command") == .otherFile(URL(fileURLWithPath: "/Users/u/docs/run.command")))
        #expect(classify("/Applications/Safari.app") == .otherFile(URL(fileURLWithPath: "/Applications/Safari.app")))
        #expect(classify("file:///Applications/Safari.app") == .otherFile(URL(fileURLWithPath: "/Applications/Safari.app")))
    }

    @Test func webAndMail() {
        #expect(classify("https://a.b/c") == .web(URL(string: "https://a.b/c")!))
        #expect(classify("mailto:a@b.c") == .mail(URL(string: "mailto:a@b.c")!))
    }

    @Test func everyOtherSchemeIsRefused() {
        #expect(classify("javascript:alert(1)") == .refused("javascript"))
        #expect(classify("x-apple.systempreferences:x") == .refused("x-apple.systempreferences"))
        #expect(classify("ftp://h/f") == .refused("ftp"))
        #expect(classify("smb://h/s") == .refused("smb"))
        #expect(classify("JavaScript:alert(1)") == .refused("javascript"))
    }

    @Test func emptyIsRefused() {
        #expect(classify("") == .refused(""))
    }

    @Test func spaceAndPercentTwentyResolveToTheSameFile() {
        let expected = LinkTarget.markdownFile(URL(fileURLWithPath: "/Users/u/docs/my notes.md"), anchor: nil)
        #expect(classify("my notes.md") == expected)
        #expect(classify("my%20notes.md") == expected)
    }

    @Test func fileURLAnchorIsDecoded() {
        #expect(classify("file:///Users/u/docs/x.md#A%20B") == .markdownFile(URL(fileURLWithPath: "/Users/u/docs/x.md"), anchor: "A B"))
    }

    @Test func anchorsAreDecodedExactlyOnce() {
        let file = URL(fileURLWithPath: "/Users/u/docs/x.md")
        #expect(classify("#a%2520b") == .anchor("a%20b"))
        #expect(classify("x.md#a%2520b") == .markdownFile(file, anchor: "a%20b"))
        #expect(classify("file:///Users/u/docs/x.md#a%2520b") == .markdownFile(file, anchor: "a%20b"))
    }

    @Test func controlCharactersAndOuterSpacesAreRemovedFirst() {
        #expect(classify(" javascript:alert(1)") == .refused("javascript"))
        #expect(classify("java\tscript:alert(1)") == .refused("javascript"))
        #expect(classify("\njavascript:alert(1)") == .refused("javascript"))
        #expect(classify("jav\r\nascript:alert(1)") == .refused("javascript"))
        #expect(classify("  other.md ") == .markdownFile(URL(fileURLWithPath: "/Users/u/docs/other.md"), anchor: nil))
        #expect(classify(" \t ") == .refused(""))
    }

    @Test func relativeFileURLResolvesAgainstTheDocumentsFolder() {
        #expect(classify("file:notes.md") == .markdownFile(URL(fileURLWithPath: "/Users/u/docs/notes.md"), anchor: nil))
        #expect(classify("file:sub/run.command") == .otherFile(URL(fileURLWithPath: "/Users/u/docs/sub/run.command")))
        #expect(LinkTarget.classify("file:notes.md", inFolder: URL(fileURLWithPath: "/work/", isDirectory: true))
            == .markdownFile(URL(fileURLWithPath: "/work/notes.md"), anchor: nil))
    }

    @Test func fileURLWithARemoteHostIsRefused() {
        #expect(classify("file://server/share/x.md") == .refused("file"))
        #expect(classify("file://localhost/Users/u/docs/x.md") == .markdownFile(URL(fileURLWithPath: "/Users/u/docs/x.md"), anchor: nil))
    }
}
