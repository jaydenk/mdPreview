import Foundation
import MDPreviewCore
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
        #expect(styledSnapshot("- one", width: 40) == "[brightBlack]•[/] one")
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
        #expect(styledSnapshot("> one", width: 20) == "[brightBlack]│ [/]one")
    }

    // MARK: Code

    @Test func codeKeepsItsSpacesAndWrapsLongLinesAtTheWidth() {
        let markdown = "```swift\nlet  x = 1\n\nabcdefghijklmnop\n```"
        #expect(Self.lines(markdown, width: 12) == ["│ let  x = 1", "│ ", "│ abcdefghij", "│ klmnop"])
        let document = layOut(markdown, width: 12)
        #expect(document.lines.allSatisfy { $0.codeBlock == 0 })
        #expect(document.codeBlocks == [CodeBlock(language: "swift", text: "let  x = 1\n\nabcdefghijklmnop\n")])
        #expect(styledSnapshot("```\nx\n```", width: 12) == "[brightBlack]│ [/]x")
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
        #expect(styledSnapshot("---", width: 3) == "[brightBlack]───[/]")
    }

    @Test func rawHTMLIsShownAsDimLiteralText() {
        #expect(styledSnapshot("<div>\n<b>hi</b>\n</div>\n", width: 20) == "[d]<div>[/]\n[d]<b>hi</b>[/]\n[d]</div>[/]")
        #expect(styledSnapshot("a <b>c</b>", width: 20) == "a [d]<b>[/]c[d]</b>[/]")
    }

    @Test func tableIsAPlaceholderForNow() {
        let document = layOut("| a |\n|---|\n| b |\n\n| c |\n|---|", width: 20)
        #expect(document.lines.map(\.content.plainText) == ["[table]", "", "[table]"])
        #expect(document.lines.map(\.table) == [0, nil, 1])
        #expect(document.widestTableOverflow == 0)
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

    @Test func imageShowsItsAltTextLinkedToItsSource() {
        #expect(styledSnapshot("![a cat](cat.png)", width: 40) == "[u,blue,link=cat.png][image: a cat][/]")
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
}
