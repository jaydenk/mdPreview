import Foundation
import MDPreviewCore
import Synchronization
import Testing
@testable import MDPreviewTerminal

@Suite("Layout")
struct LayoutTests {
    private static let widths = [1, 2, 5, 10, 60, 100, 200]

    private static func lines(_ markdown: String, width: Int) -> [String] {
        snapshot(markdown, width: width).components(separatedBy: "\n")
    }

    // MARK: Paragraphs

    @Test func paragraphWrapsAtWordBoundaries() {
        #expect(snapshot("The quick brown fox jumps over the lazy dog", width: 20) == """
            The quick brown fox
            jumps over the lazy
            dog
            """)
    }

    @Test func wordLongerThanTheWidthIsSplitAtTheWidth() {
        #expect(snapshot("a abcdefghijklmnopqrstuvwxyz b", width: 10) == """
            a
            abcdefghij
            klmnopqrst
            uvwxyz b
            """)
    }

    @Test func wrappingCountsCellsSoTenCellsHoldFiveCJKCharacters() {
        #expect(snapshot("日本語のテキストを表示する", width: 10) == """
            日本語のテ
            キストを表
            示する
            """)
    }

    @Test func softBreakIsASpace() {
        #expect(snapshot("one\ntwo", width: 20) == "one two")
    }

    @Test func hardBreakStartsANewLine() {
        #expect(snapshot("one  \ntwo\\\nthree", width: 20) == "one\ntwo\nthree")
    }

    @Test func paragraphWrapsAtTheMaximumContentWidthInAWidePane() {
        let words = Array(repeating: "word", count: 30)
        let expected = words[0..<20].joined(separator: " ") + "\n" + words[20...].joined(separator: " ")
        #expect(snapshot(words.joined(separator: " "), width: 200) == expected)
    }

    @Test func inlineStylesCombine() {
        #expect(styledSnapshot("*a **b `c`** ~~d~~*", width: 40)
            == "[i]a [/][b,i]b [/][b,i,cyan]c[/][i] [/][i,s]d[/]")
    }

    @Test func strikethroughKeepsItsMarksOnlyWhenAsked() {
        let markdown = "a ~~b *c*~~ d\n\n| ~~e~~ |\n|---|\n| f |"
        let document = MarkdownParser.parse(Data(markdown.utf8))
        let marked = DocumentLayout.layOut(document, options: LayoutOptions(width: 40, marksStrikethrough: true))
        // The marks are in the surrounding style, so they are not struck themselves.
        #expect(marked.lines.map { styledText($0.content) } == [
            "a ~~[s]b [/][i,s]c[/]~~ d",
            "",
            "[d]┌───────┐[/]",
            "[d]│[/] [b]~~[/][b,s]e[/][b]~~[/] [d]│[/]",
            "[d]├───────┤[/]",
            "[d]│[/] f     [d]│[/]",
            "[d]└───────┘[/]",
        ])
        #expect(snapshot(markdown, width: 40).hasPrefix("a b c d\n"))
    }

    // MARK: Headings

    @Test func headingsAreBoldWithRulesUnderTheFirstTwoLevels() {
        let markdown = "# Title\n\nText\n\n## Sub\n\n### Three\n\n#### Four\n\n##### Five\n\n###### Six"
        #expect(snapshot(markdown, width: 40) == """
            Title
            ═════

            Text

            Sub
            ───

            Three

            Four

            Five

            Six
            """)
        #expect(styledSnapshot(markdown, width: 40) == """
            [b]Title[/]
            [b]═════[/]

            Text

            [b]Sub[/]
            [b]───[/]

            [b]Three[/]

            [b]Four[/]

            [b,d]Five[/]

            [b,d]Six[/]
            """)
    }

    @Test func headingRuleSpansTheWidestWrappedLine() {
        #expect(snapshot("# alpha beta gamma", width: 11) == "alpha beta\ngamma\n══════════")
    }

    @Test func headingsCarryTheirStopOnTheFirstLine() {
        let document = layOut("# One\n\ntext\n\n## Two", width: 40)
        #expect(document.lines.map(\.stop) == [.heading(0), nil, nil, nil, nil, .heading(1), nil])
    }

    // MARK: Lists

    @Test func bulletMarkersFollowDepth() {
        let markdown = "- one\n  - two\n    - three\n      - four\n- five"
        #expect(snapshot(markdown, width: 40) == """
            • one
              ◦ two
                ▪ three
                  • four
            • five
            """)
        #expect(styledSnapshot("- one", width: 40) == "[d]•[/] one")
    }

    @Test func continuationLinesAreIndentedUnderTheText() {
        #expect(snapshot("- alpha beta gamma delta", width: 12) == "• alpha beta\n  gamma\n  delta")
        #expect(snapshot("1. alpha beta gamma", width: 10) == "1. alpha\n   beta\n   gamma")
    }

    @Test func orderedListsStartAtTheirStartValueAndAlignNumbers() {
        #expect(snapshot("3. three\n4. four", width: 20) == "3. three\n4. four")
        #expect(snapshot("9. nine\n10. ten\n11. eleven", width: 20) == " 9. nine\n10. ten\n11. eleven")
    }

    @Test func looseListsHaveBlankLinesBetweenItems() {
        #expect(snapshot("- a\n\n- b\n\nafter", width: 20) == "• a\n\n• b\n\nafter")
    }

    @Test func tightListIsFollowedByABlankLine() {
        #expect(snapshot("- a\n- b\n\nafter", width: 20) == "• a\n• b\n\nafter")
    }

    // MARK: Tasks

    @Test func tasksShowTheirMarkInPlaceOfTheBulletAndCarryTheirStop() {
        let markdown = "- [ ] open\n- [x] done\n  - [ ] nested"
        #expect(snapshot(markdown, width: 40) == "[ ] open\n[x] done\n    [ ] nested")
        #expect(styledSnapshot(markdown, width: 40) == "[ ] open\n[green][x][/] done\n    [ ] nested")
        #expect(layOut(markdown, width: 40).lines.map(\.stop) == [.task(0), .task(1), .task(2)])
    }

    @Test func taskTextWrapsUnderItsText() {
        #expect(snapshot("- [ ] alpha beta gamma", width: 12) == "[ ] alpha\n    beta\n    gamma")
    }

    @Test func headingAndTaskStopsInOneDocument() {
        let document = layOut("# H\n\n- [ ] a", width: 40)
        #expect(document.lines.map(\.stop) == [.heading(0), nil, nil, .task(0)])
    }

    /// Eight levels of nested tasks, "task 0" outermost; the last one's text is longer.
    private static let eightLevels = (0..<8).map { level in
        String(repeating: "  ", count: level) + "- [ ] task \(level)" + (level == 7 ? " wraps here" : "")
    }.joined(separator: "\n")

    @Test func deeplyNestedTasksKeepTheirWholeMarkAtWidthForty() {
        // The ancestors' indentation is cut to the 20-cell cap; each item's own mark follows whole.
        #expect(Self.lines(Self.eightLevels, width: 40) == [
            "[ ] task 0",
            "    [ ] task 1",
            "        [ ] task 2",
            "            [ ] task 3",
            "                [ ] task 4",
            "                    [ ] task 5",
            "                    [ ] task 6",
            "                    [ ] task 7 wraps",
            "                        here",
        ])
        #expect(layOut(Self.eightLevels, width: 40).lines.compactMap(\.stop) == (0..<8).map { .task($0) })
    }

    @Test func deeplyNestedTasksKeepTheirWholeMarkAtWidthTwenty() {
        // The cap is 10 cells; content gets the 6 left after it and the mark. A continuation line
        // is indented to match the mark.
        #expect(Self.lines(Self.eightLevels, width: 20) == [
            "[ ] task 0",
            "    [ ] task 1",
            "        [ ] task 2",
            "          [ ] task 3",
            "          [ ] task 4",
            "          [ ] task 5",
            "          [ ] task 6",
            "          [ ] task 7",
            "              wraps",
            "              here",
        ])
    }

    @Test func deeplyNestedBulletsKeepTheirWholeMarker() {
        let markdown = (0..<8).map { String(repeating: "  ", count: $0) + "- b\($0)" }.joined(separator: "\n")
        let lines = Self.lines(markdown, width: 20)
        #expect(lines.count == 8)
        for (level, line) in lines.enumerated() {
            let bullet = ["•", "◦", "▪"][level % 3]
            #expect(line.hasSuffix("\(bullet) b\(level)"), "\(line.debugDescription)")
            #expect(line.displayWidth <= 20)
        }
    }

    @Test func aMarkThatCannotFitWholeIsLeftOut() {
        // Three cells cannot hold "[ ] " and a character: no partial mark such as "[".
        #expect(Self.lines("- [ ] ab", width: 3) == ["a", "b"])
        #expect(Self.lines("- [ ] ab", width: 5) == ["[ ] a", "    b"])
    }

    /// From 10 cells up; narrower, a wide character can need more room beside a mark than is left.
    @Test(arguments: fixtureNames, widths.filter { $0 >= 10 })
    func everyTaskShowsItsWholeMark(name: String, width: Int) throws {
        let markdown = try fixture(name)
        let parsed = MarkdownParser.parse(Data(markdown.utf8))
        let document = layOut(markdown, width: width)
        for line in document.lines {
            guard case .task(let index)? = line.stop else { continue }
            let mark = parsed.tasks[index].isChecked ? "[x]" : "[ ]"
            #expect(line.content.plainText.contains(mark), "\(name) at \(width): \(line.content.plainText.debugDescription)")
        }
    }

    @Test func taskWhoseFirstContentIsANestedTaskGetsItsOwnMarkerLine() {
        let markdown = "- [ ] outer\n- [ ] - [ ] inner"
        let document = layOut(markdown, width: 40)
        let parsed = MarkdownParser.parse(Data(markdown.utf8))
        for stop in parsed.stops {
            #expect(document.lineIndex(of: stop) != nil)
        }
        #expect(document.lines.compactMap(\.stop) == parsed.stops)
    }

    // MARK: Quotes

    @Test func quotesArePrefixedWithABar() {
        #expect(snapshot("> one\n>\n> > two", width: 20) == "│ one\n│\n│ │ two")
        #expect(snapshot("> alpha beta gamma", width: 10) == "│ alpha\n│ beta\n│ gamma")
        #expect(styledSnapshot("> one", width: 20) == "[d]│ [/]one")
    }

    @Test func taskInAQuoteKeepsItsBarAndMarkInNarrowPanes() {
        #expect(Self.lines("> - [ ] alpha beta", width: 20) == ["│ [ ] alpha beta"])
        #expect(Self.lines("> - [ ] alpha beta", width: 12) == ["│ [ ] alpha", "│     beta"])
        #expect(styledSnapshot("> - [x] alpha", width: 12) == "[d]│ [/][green][x][/] alpha")
    }

    // MARK: Code

    @Test func codeKeepsItsSpacesAndWrapsLongLinesAtTheWidth() {
        let markdown = "```swift\nlet  x = 1\n\nabcdefghijklmnop\n```"
        #expect(Self.lines(markdown, width: 12) == ["│ let  x = 1", "│ ", "│ abcdefghij", "│ klmnop"])
        let document = layOut(markdown, width: 12)
        #expect(document.lines.allSatisfy { $0.codeBlock == 0 })
        #expect(document.codeBlocks == [CodeBlock(language: "swift", text: "let  x = 1\n\nabcdefghijklmnop\n")])
        #expect(styledSnapshot("```\nx\n```", width: 12) == "[d]│ [/]x")
    }

    @Test func emptyCodeBlockRendersOneBarLine() {
        let document = layOut("```\n```", width: 20)
        #expect(document.lines.map(\.content.plainText) == ["│ "])
        #expect(document.lines.map(\.codeBlock) == [0])
    }

    @Test func codeBlocksAreNumberedInOrder() {
        let document = layOut("```\na\n```\n\ntext\n\n```\nb\n```", width: 20)
        #expect(document.lines.map(\.codeBlock) == [0, nil, nil, nil, 1])
        #expect(document.codeBlocks.map(\.text) == ["a\n", "b\n"])
    }

    @Test func codeTabsBecomeSpaces() {
        #expect(snapshot("```\n\tx\n```", width: 20) == "│     x")
    }

    // MARK: Other blocks

    @Test func thematicBreakFillsTheContentWidth() {
        #expect(snapshot("a\n\n---\n\nb", width: 10) == "a\n\n──────────\n\nb")
        #expect(styledSnapshot("---", width: 3) == "[d]───[/]")
    }

    @Test func rawHTMLIsShownAsDimLiteralText() {
        #expect(styledSnapshot("<div>\n<b>hi</b>\n</div>\n", width: 20) == "[d]<div>[/]\n[d]<b>hi</b>[/]\n[d]</div>[/]")
        #expect(styledSnapshot("a <b>c</b>", width: 20) == "a [d]<b>[/]c[d]</b>[/]")
    }

    // MARK: Links and images

    @Test func linkIsUnderlinedAndCarriesItsCleanedDestination() {
        #expect(styledSnapshot("[site](https://example.com/a)", width: 40)
            == "[u,blue,link=https://example.com/a]site[/]")
        #expect(styledSnapshot("[café](https://example.com/é)", width: 40)
            == "[u,blue,link=https://example.com/%C3%A9]café[/]")
    }

    @Test func linkWhoseDestinationFailsCleaningHasNoLink() {
        #expect(styledSnapshot("[x](<a b>)", width: 40) == "[u,blue]x[/]")
    }

    @Test func imageShowsItsAltTextStyledAsALink() {
        // A local image has no hyperlink; a web one does.
        #expect(linkedSnapshot("![a cat](cat.png)") == "[u,blue][image: a cat][/]")
        #expect(linkedSnapshot("![a cat](https://example.com/cat.png)")
            == "[u,blue,link=https://example.com/cat.png][image: a cat][/]")
    }

    // MARK: Link addresses

    private static let planDocument = URL(fileURLWithPath: "/tmp/docs/plan.md")
    private static let work = URL(fileURLWithPath: "/work/", isDirectory: true)

    private func linkedSnapshot(_ markdown: String, documentURL: URL? = planDocument,
                                linkNumbers: [String: Int]? = nil, width: Int = 60) -> String {
        let options = LayoutOptions(width: width, documentURL: documentURL, workingDirectory: Self.work,
                                    linkNumbers: linkNumbers)
        return DocumentLayout.layOut(MarkdownParser.parse(Data(markdown.utf8)), options: options)
            .lines.map { styledText($0.content) }.joined(separator: "\n")
    }

    /// The layout as the viewer writes it: colour and hyperlinks on.
    private func encodedLayout(_ markdown: String) -> String {
        let options = LayoutOptions(width: 60, documentURL: Self.planDocument, workingDirectory: Self.work)
        let document = DocumentLayout.layOut(MarkdownParser.parse(Data(markdown.utf8)), options: options)
        let encoder = ANSIEncoder(usesColour: true, usesHyperlinks: true)
        return document.lines.map { encoder.encode($0.content) }.joined(separator: "\n")
    }

    private func target(_ raw: String, documentURL: URL? = planDocument, workingDirectory: URL? = work) -> LinkTarget? {
        LinkResolver.target(raw, documentURL: documentURL, workingDirectory: workingDirectory)
    }

    private func listed(_ raw: String, documentURL: URL? = planDocument, workingDirectory: URL? = work) -> String? {
        LinkResolver.listedText(raw, documentURL: documentURL, workingDirectory: workingDirectory)
    }

    private static let localDestinations = [
        "notes.md", "../other/x.md", "/abs/notes.md", "file:///abs/notes.md", "file:notes.md", "run.command",
        "Thing.app/x", "photo.png", "sub/", "#section",
    ]

    @Test(arguments: localDestinations)
    func localLinksAreNeverWrittenAsHyperlinks(destination: String) {
        // Any file:// address hands the choice of what opens to the terminal and LaunchServices,
        // which can run a script or app (or a symbolic link to one) that a document points at.
        let output = encodedLayout("[x](\(destination)) ![p](\(destination))")
        #expect(output.contains("x") && output.contains("[image: p]"))
        #expect(!output.contains("\u{1B}]8"))
        #expect(!output.contains("file:"))
        #expect(linkedSnapshot("[x](\(destination))") == "[u,blue]x[/]")
        #expect(LinkResolver.hyperlinkAddress(destination) == nil)
    }

    @Test(arguments: [
        ("https://example.com/a", "https://example.com/a"), ("http://example.com", "http://example.com"),
        ("mailto:a@example.com", "mailto:a@example.com"), ("https://example.com/é", "https://example.com/%C3%A9"),
    ])
    func webAndMailLinksAreHyperlinksToTheExactAddress(destination: String, address: String) {
        #expect(LinkResolver.hyperlinkAddress(destination) == address)
        #expect(encodedLayout("[x](\(destination))").contains("\u{1B}]8;;\(address)\u{1B}\\"))
        #expect(linkedSnapshot("[x](\(destination))") == "[u,blue,link=\(address)]x[/]")
    }

    @Test(arguments: [
        ("mailto:a@b.c?subject=Hi&attach=/etc/passwd", "mailto:a@b.c?subject=Hi"),
        ("mailto:a@b.c?ATTACH=x", "mailto:a@b.c"),
        ("mailto:a@b.c?att%61ch=x", "mailto:a@b.c"),
        ("mailto:a@b.c?in-reply-to=x&subject=y", "mailto:a@b.c?subject=y"),
        ("mailto:a@b.c#?attach=/etc/passwd", "mailto:a@b.c"),
        ("mailto:a@b.c?subject=y#attach=x", "mailto:a@b.c?subject=y"),
        ("mailto:a@b.c?body=see%26attach=x", "mailto:a@b.c?body=see%26attach=x"),
        ("mailto:a@b.c?&subject=y", "mailto:a@b.c?subject=y"),
        ("mailto:a@b.c?To=d@e.f&CC=g@h.i&bcc=j@k.l&Subject=S&BODY=B&x=1",
         "mailto:a@b.c?To=d@e.f&CC=g@h.i&bcc=j@k.l&Subject=S&BODY=B"),
        ("mailto:a@b.c?subject=x;attach=y", "mailto:a@b.c?subject=x;attach=y"),
        ("mailto:a@b.c", "mailto:a@b.c"),
        ("MAILTO:a@b.c?attach=x&subject=y", "MAILTO:a@b.c?subject=y"),
    ])
    func mailLinksKeepOnlyTheAddresseeAndTheirHeaderFields(destination: String, address: String) {
        // A mail app may act on any other field (some attach the local file one names).
        #expect(LinkResolver.hyperlinkAddress(destination) == address)
        #expect(encodedLayout("[x](\(destination))").contains("\u{1B}]8;;\(address)\u{1B}\\"))
    }

    /// A web address without `//` and a host, or with a backslash before its path, is refused by the
    /// shared link policy (a browser would read a host into it that Foundation does not), so it gets
    /// no hyperlink, no listed address and no address to open.
    @Test(arguments: ["https:apple.com@evil.example/", "https:/x", "https:\\\\x", "http:///x",
                      "https://evil.example\\@apple.com/", "https://apple.com%e3%80%82evil.example/"])
    func malformedWebLinksGetNoHyperlink(destination: String) {
        #expect(LinkResolver.hyperlinkAddress(destination) == nil)
        // In Markdown a backslash escapes the next character, so each one is written twice.
        let written = destination.replacingOccurrences(of: "\\", with: "\\\\")
        #expect(!encodedLayout("[x](<\(written)>)").contains("\u{1B}]8"))
        #expect(listed(destination) == nil)
    }

    @Test func aMailLinkWithAFieldNameThatCannotBeDecodedHasNoAddress() {
        #expect(LinkResolver.hyperlinkAddress("mailto:a@b.c?%ZZ=x") == nil)
        #expect(LinkResolver.hyperlinkAddress("mailto:a@b.c?subject=y&%E0%A4=x") == nil)
        #expect(!encodedLayout("[x](mailto:a@b.c?%ZZ=x)").contains("\u{1B}]8"))
    }

    @Test(arguments: ["ftp://x", "ssh://x", "x-custom://y", "javascript:alert(1)", "data:text/html,x", ""])
    func otherSchemesGetNoHyperlink(destination: String) {
        #expect(LinkResolver.hyperlinkAddress(destination) == nil)
        #expect(!encodedLayout("[x](\(destination))").contains("\u{1B}]8"))
        #expect(listed(destination) == nil)
    }

    @Test func localTargetsResolveForInProcessUse() {
        #expect(target("notes.md") == .markdownFile(URL(fileURLWithPath: "/tmp/docs/notes.md"), anchor: nil))
        #expect(target("file:notes.md") == .markdownFile(URL(fileURLWithPath: "/tmp/docs/notes.md"), anchor: nil))
        #expect(target("../other/x.md#Part%20Two")
            == .markdownFile(URL(fileURLWithPath: "/tmp/other/x.md"), anchor: "Part Two"))
        #expect(target("run.command") == .otherFile(URL(fileURLWithPath: "/tmp/docs/run.command")))
        #expect(target("#top") == .anchor("top"))
        #expect(target("https://example.com/") == .web(URL(string: "https://example.com/")!))
        #expect(target("file://otherhost/x.md") == .refused("file"))
        // Standard input: against the working directory, or nowhere.
        #expect(target("notes.md", documentURL: nil) == .markdownFile(URL(fileURLWithPath: "/work/notes.md"), anchor: nil))
        #expect(target("notes.md", documentURL: nil, workingDirectory: nil) == nil)
        #expect(target("#top", documentURL: nil, workingDirectory: nil) == .anchor("top"))
    }

    @Test func spacesInAngleBracketsResolve() {
        #expect(target("my notes.md") == .markdownFile(URL(fileURLWithPath: "/tmp/docs/my notes.md"), anchor: nil))
        #expect(listed("my notes.md") == "/tmp/docs/my notes.md")
        #expect(target("my\tnotes.md") == nil)
        #expect(target("my\nnotes.md") == nil)
    }

    @Test func listedTextIsTheAbsolutePathTheAnchorOrTheWebAddress() {
        #expect(listed("notes.md") == "/tmp/docs/notes.md")
        #expect(listed("../other/x.md") == "/tmp/other/x.md")
        #expect(listed("file:///abs/notes.md") == "/abs/notes.md")
        #expect(listed("file:notes.md") == "/tmp/docs/notes.md")
        #expect(listed("Thing.app/x") == "/tmp/docs/Thing.app/x")
        #expect(listed("notes.md#Part%20Two") == "/tmp/docs/notes.md#Part Two")
        #expect(listed("#section") == "#section")
        #expect(listed("#section", documentURL: nil, workingDirectory: nil) == "#section")
        #expect(listed("https://example.com/a") == "https://example.com/a")
        #expect(listed("notes.md", documentURL: nil) == "/work/notes.md")
        #expect(listed("notes.md", documentURL: nil, workingDirectory: nil) == nil)
    }

    @Test func percentEncodedControlsNeverReachTheTerminal() {
        let output = encodedLayout("[x](a%1B]8;;b.md) [y](#%E2%80%AE) [z](https://a.example/%1B)")
        for scalar in output.unicodeScalars {
            #expect(scalar == "\u{1B}" || !ControlCharacters.contains(scalar), "U+\(String(scalar.value, radix: 16))")
        }
        #expect(!output.unicodeScalars.contains("\u{202E}"))
        // The web link keeps its escape encoded; the local ones get no hyperlink.
        #expect(output.contains("\u{1B}]8;;https://a.example/%1B\u{1B}\\"))
        let sgr = output.matches(of: /\x{1B}\[[0-9;]*m/).count
        let osc = output.matches(of: /\x{1B}\]8;;[\x{20}-\x{7E}]*\x{1B}\\/).count
        #expect(osc == 2)
        #expect(output.matches(of: /\x{1B}/).count == sgr + 2 * osc)
    }

    @Test func optionsReadNoWorkingDirectoryOfTheirOwn() {
        #expect(LayoutOptions(width: 10).workingDirectory == nil)
    }

    @Test func linkNumbersCountFromOneInOrder() {
        #expect(LinkResolver.numbers(for: ["https://a/", "/b"]) == ["https://a/": 1, "/b": 2])
        #expect(LinkResolver.numbers(for: []).isEmpty)
    }

    @Test func linkWithControlOrBidiCharactersGetsNoHyperlink() {
        #expect(LinkResolver.hyperlinkAddress("https://a.example/\u{1B}]8;;x") == nil)
        #expect(LinkResolver.hyperlinkAddress("https://a.example/\u{202E}") == nil)
        #expect(target("notes\u{202E}.md") == nil)
        let output = encodedLayout(
            "[x](<https://a.example/\u{1B}]8;;http://evil.example/\u{1B}x>) [y](<https://b.example/\u{202E}>)")
        #expect(output.contains("x") && output.contains("y"))
        // No hyperlink at all, so no OSC 8 opener, and nothing from either destination.
        #expect(!output.contains("\u{1B}]"))
        #expect(!output.contains("evil.example") && !output.contains("a.example") && !output.contains("b.example"))
        #expect(!output.unicodeScalars.contains("\u{202E}"))
        for scalar in output.unicodeScalars {
            #expect(scalar == "\u{1B}" || !ControlCharacters.contains(scalar), "U+\(String(scalar.value, radix: 16))")
        }
        // Every ESC that remains starts one of the encoder's own SGR sequences.
        #expect(output.matches(of: /\x{1B}/).count == output.matches(of: /\x{1B}\[[0-9;]*m/).count)
    }

    @Test func numberedLinksAreMarkedBeforeWrapping() {
        let numbers = ["https://example.com/": 1, "/tmp/docs/a.png": 2]
        #expect(linkedSnapshot("[one](https://example.com/) ![p](a.png) [*two*](https://example.com/)",
                               linkNumbers: numbers)
            == "[u,blue,link=https://example.com/]one[/][1] [u,blue][image: p][/][2] "
            + "[i,u,blue,link=https://example.com/]two[/][1]")
        // The marker counts towards the width, and a wrapped link gets one marker, at its end.
        #expect(linkedSnapshot("aaaa [bb cc](https://example.com/)", linkNumbers: numbers, width: 8)
            == "aaaa [u,blue,link=https://example.com/]bb[/]\n[u,blue,link=https://example.com/]cc[/][1]")
        // A link not in the numbers gets no marker.
        #expect(linkedSnapshot("[x](https://other.example/)", linkNumbers: numbers)
            == "[u,blue,link=https://other.example/]x[/]")
    }

    // MARK: Sanitising

    @Test func escapesInDocumentTextNeverReachASpanOrLink() {
        let escape = "\u{1B}[31m"
        // In link text the bracket is escaped, or `[31m](…)` would itself be the link.
        let escapeInLinkText = "\u{1B}\\[31m"
        let markdown = """
            # Head\(escape)

            Para\(escape)graph [link\(escapeInLinkText)](<https://example.com/\(escape)>) [ok](https://example.com/)

            ```
            code\(escape)
            ```

            <p>\(escape)</p>
            """
        let document = layOut(markdown, width: 60)
        let spans = document.lines.flatMap(\.content.spans)
        #expect(!spans.isEmpty)
        for span in spans {
            #expect(!span.text.unicodeScalars.contains("\u{1B}"))
            #expect(!(span.style.link ?? "").unicodeScalars.contains("\u{1B}"))
        }
        #expect(spans.contains { $0.text == "link\u{FFFD}[31m" && $0.style.link == nil && $0.style.isUnderlined })
        #expect(spans.contains { $0.style.link == "https://example.com/" })
    }

    // MARK: Every fixture at every width

    @Test func fixtureListMatchesTheFixturesDirectory() throws {
        let directory = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasSuffix(".md") }
            .map { String($0.dropLast(3)) }
        #expect(names.sorted() == fixtureNames.sorted())
    }

    @Test(arguments: fixtureNames, widths)
    func everyLineFitsTheWidth(name: String, width: Int) throws {
        let document = layOut(try fixture(name), width: width)
        let limit = min(width, LayoutOptions.maximumContentWidth)
        #expect(!document.lines.isEmpty)
        for line in document.lines where !line.scrollsSideways {
            // The one exception: a character wider than the whole width sits alone on its line.
            let isLoneWideCharacter = line.content.plainText.count == 1 && line.content.displayWidth == 2
            #expect(line.content.displayWidth <= limit || (limit == 1 && isLoneWideCharacter),
                    "\(name) at \(width): \(line.content.plainText.debugDescription)")
        }
    }

    @Test(arguments: fixtureNames, widths)
    func noSpanHoldsANewline(name: String, width: Int) throws {
        let document = layOut(try fixture(name), width: width)
        for span in document.lines.flatMap(\.content.spans) {
            #expect(!span.text.unicodeScalars.contains("\n"), "\(name) at \(width): \(span.text.debugDescription)")
        }
    }

    @Test(arguments: fixtureNames, widths)
    func spansNeverSplitACharacter(name: String, width: Int) throws {
        let document = layOut(try fixture(name), width: width)
        for line in document.lines {
            #expect(line.content.displayWidth == line.content.plainText.displayWidth,
                    "\(name) at \(width): \(line.content.plainText.debugDescription)")
        }
    }

    @Test(arguments: fixtureNames, widths)
    func sourceLinesNeverDecreaseAndEveryStopHasALine(name: String, width: Int) throws {
        let markdown = try fixture(name)
        let parsed = MarkdownParser.parse(Data(markdown.utf8))
        let document = DocumentLayout.layOut(parsed, options: LayoutOptions(width: width))
        let sourceLines = document.lines.map(\.sourceLine)
        #expect(sourceLines == sourceLines.sorted())
        #expect(!parsed.stops.isEmpty)
        for stop in parsed.stops {
            let index = try #require(document.lineIndex(of: stop), "\(stop)")
            #expect(document.lines[index].stop == stop)
        }
    }

    @Test func fixturesShowWideAndJoinedCharactersWhole() throws {
        let text = snapshot(try fixture("international"), width: 60)
        #expect(text.contains("👨‍👩‍👧‍👦"))
        #expect(text.contains("🇦🇺🇳🇿"))
        #expect(text.contains("caf" + "e\u{301}"))
        let cjk = Self.lines(try fixture("international"), width: 10)
        #expect(cjk.contains("日本語のテ"))
    }

    // MARK: Finding lines

    @Test func firstLineIndexAtOrAfterSourceLine() {
        let document = layOut("one\n\ntwo\n\nthree", width: 20)
        #expect(document.lines.map(\.sourceLine) == [1, 1, 3, 3, 5])
        #expect(document.firstLineIndex(atOrAfterSourceLine: 1) == 0)
        #expect(document.firstLineIndex(atOrAfterSourceLine: 2) == 2)
        #expect(document.firstLineIndex(atOrAfterSourceLine: 3) == 2)
        #expect(document.firstLineIndex(atOrAfterSourceLine: 99) == document.lines.count - 1)
        #expect(layOut("", width: 20).firstLineIndex(atOrAfterSourceLine: 5) == 0)
    }

    @Test func taskPastTheNestingCapHasNoLine() {
        let markdown = String(repeating: ">", count: 300) + " - [ ] deep\n"
        let parsed = MarkdownParser.parse(Data(markdown.utf8))
        let document = DocumentLayout.layOut(parsed, options: LayoutOptions(width: 40))
        #expect(parsed.stops == [.task(0)])
        #expect(document.lineIndex(of: .task(0)) == nil)
    }

    // MARK: Narrow widths

    @Test func prefixesGiveWayAtWidthOne() {
        #expect(snapshot("> - [x] ab", width: 1) == "a\nb")
        #expect(snapshot("日本", width: 1) == "日\n本")
    }

    // MARK: Tight and loose lists around quotes

    @Test func tightListItemEndingInAQuoteHasNoBlankLineAfterIt() {
        #expect(Self.lines("- > q\n- b", width: 40) == ["• │ q", "• b"])
        #expect(Self.lines("- > q\n- > r", width: 40) == ["• │ q", "• │ r"])
    }

    @Test func looseListItemEndingInAQuoteHasAPlainBlankLineAfterIt() {
        #expect(Self.lines("- > q\n\n- b", width: 40) == ["• │ q", "", "• b"])
        #expect(Self.lines("- > q\n\n- > r", width: 40) == ["• │ q", "", "• │ r"])
    }

    // MARK: Deep nesting

    /// Runs `body` on a thread with a 512 KB stack, the size of Swift's cooperative threads, and
    /// waits for it. Unbounded recursion on input depth crashes here.
    private static func onSmallStack(_ body: @escaping @Sendable () -> Void) {
        let finished = DispatchSemaphore(value: 0)
        let thread = Thread {
            body()
            finished.signal()
        }
        thread.stackSize = 512 * 1024
        thread.start()
        finished.wait()
    }

    @Test func inlineNestingAtTheCoreCapLaysOutOnASmallStack() {
        let depth = 400
        let opening = (0..<depth).map { $0.isMultiple(of: 2) ? "*a " : "_a " }.joined()
        let closing = (0..<depth).reversed().map { $0.isMultiple(of: 2) ? " a*" : " a_" }.joined()
        let markdown = opening + "x" + closing
        let document = MarkdownParser.parse(Data(markdown.utf8))
        let lineCount = Mutex(0)
        Self.onSmallStack {
            let laidOut = DocumentLayout.layOut(document, options: LayoutOptions(width: 60))
            lineCount.withLock { $0 = laidOut.lines.count }
        }
        #expect(lineCount.withLock { $0 } > 0)
    }

    @Test func blockNestingAtTheCoreCapLaysOutOnASmallStack() {
        let markdown = String(repeating: "> ", count: 300) + "- [ ] deep\n\n" + String(repeating: "- ", count: 300) + "x\n"
        let document = MarkdownParser.parse(Data(markdown.utf8))
        let lineCount = Mutex(0)
        Self.onSmallStack {
            let laidOut = DocumentLayout.layOut(document, options: LayoutOptions(width: 60))
            lineCount.withLock { $0 = laidOut.lines.count }
        }
        #expect(lineCount.withLock { $0 } > 0)
    }

    private static let longParagraph = Array(repeating: "alpha beta gamma delta", count: 20).joined(separator: " ")

    @Test func deepPrefixesAreCutSoContentKeepsTwentyCells() {
        let markdown = String(repeating: "> ", count: 100) + Self.longParagraph
        let rendered = Self.lines(markdown, width: 60)
        let expectedText = Self.lines(Self.longParagraph, width: 20)
        #expect(rendered.count == expectedText.count)
        let bars = String(repeating: "│ ", count: 20)
        for (line, text) in zip(rendered, expectedText) {
            #expect(line.displayWidth <= 60)
            #expect(line == bars + text)
        }
    }

    @Test func atWidthTenTheContentAndThePrefixGetFiveCellsEach() {
        let markdown = String(repeating: "> ", count: 100) + Self.longParagraph
        let expected = Self.lines(Self.longParagraph, width: 5).map { "│ │ │" + $0 }
        #expect(Self.lines(markdown, width: 10) == expected)
    }

    @Test func deepPrefixCapAppliesToCodeAndTables() {
        let quotes = String(repeating: "> ", count: 100)
        let code = Self.lines(quotes + "```\n" + quotes + "abcdefghijklmnopqrstuvwxyz\n" + quotes + "```", width: 60)
        // The quotes' bars are cut to 40 cells. The code block keeps the 20 cells left, and its
        // own bar, which belongs to the block like a table's borders, takes 2 of them.
        #expect(code == [String(repeating: "│ ", count: 20) + "│ abcdefghijklmnopqr",
                         String(repeating: "│ ", count: 20) + "│ stuvwxyz"])
        let table = layOut(quotes + "| a |\n" + quotes + "|---|\n" + quotes + "| b |", width: 60)
        #expect(!table.lines.isEmpty)
        for line in table.lines {
            #expect(line.content.displayWidth <= 60)
            let text = line.content.plainText
            #expect(text.hasPrefix(String(repeating: "│ ", count: 20)))
            #expect("┌│├└".contains(text.dropFirst(40).first ?? " "))
        }
    }

    /// Deep nesting must not make layout pathologically slower than the same text unnested (the
    /// original bug was about 100 times slower per line). Both are measured in this process at
    /// the same moment, interleaved, so they see the same load; an absolute limit would depend
    /// on whatever else the machine is running.
    @Test func longParagraphUnderDeepNestingIsNotMuchSlowerThanUnnested() {
        let words = Array(repeating: "word", count: 4_000).joined(separator: " ")
        #expect(words.count == 19_999)
        let unnested = MarkdownParser.parse(Data(words.utf8))
        let nested = MarkdownParser.parse(Data((String(repeating: "> ", count: 255) + words).utf8))
        let options = LayoutOptions(width: 100)
        let clock = ContinuousClock()
        var bestUnnested = Duration.seconds(1_000)
        var bestNested = Duration.seconds(1_000)
        for _ in 0..<5 {
            bestUnnested = min(bestUnnested, clock.measure { _ = DocumentLayout.layOut(unnested, options: options) })
            bestNested = min(bestNested, clock.measure { _ = DocumentLayout.layOut(nested, options: options) })
        }
        let allowed = max(bestUnnested * 25, .milliseconds(50))
        #expect(bestNested <= allowed, "nested \(bestNested), unnested \(bestUnnested), allowed \(allowed)")
        // A backstop so a true hang fails even if the unnested layout is also slow.
        #expect(bestNested < .seconds(5), "nested \(bestNested)")
    }

    // MARK: Marks at the start of a wrapped line

    /// The reviewer's probes, and the same splits at widths where the cap leaves the prefix.
    private static let splitProbes: [(String, Int)] = [
        ("- x\u{200B}\u{1F3FD}", 3),
        ("- ab\u{200B}\u{093E}", 4),
        ("- xxxxxxxxxxxxxxxxxxxx\u{200B}\u{1F3FD}", 22),
        ("- aaaaaaaaaaaaaaaaaaaa\u{200B}\u{093E}", 22),
        ("```\naaaaaaaaaaaaaaaaaaaa\u{200B}\u{093E}\n```", 22),
    ]

    @Test(arguments: splitProbes)
    func forcedSplitNeverStartsALineWithAJoiningMark(markdown: String, width: Int) {
        for line in layOut(markdown, width: width).lines {
            #expect(line.content.displayWidth == line.content.plainText.displayWidth,
                    "\(line.content.plainText.debugDescription)")
        }
    }

    // MARK: Tables

    @Test func tableCellStartingWithACombiningMarkFitsOnOneRow() {
        #expect(Self.lines("| \u{301}ab | c |\n|---|---|", width: 60) == [
            "┌─────┬───┐",
            "│ \u{25CC}\u{301}ab │ c │",
            "└─────┴───┘",
        ])
    }
}
