import Foundation
import MDPreviewCore
import Testing

@testable import MDPreviewApp

@Suite struct HTMLRendererTests {
    // MARK: Helpers

    static func render(
        _ markdown: String, allowRemoteImages: Bool = false, tasksEnabled: Bool = true,
        highlights: @escaping (CodeKey) -> [HighlightToken]? = { _ in nil }
    ) -> RenderedDocument {
        render(MarkdownParser.parse(Data(markdown.utf8)), allowRemoteImages: allowRemoteImages,
               tasksEnabled: tasksEnabled, highlights: highlights)
    }

    static func render(
        _ document: Document, allowRemoteImages: Bool = false, tasksEnabled: Bool = true,
        highlights: @escaping (CodeKey) -> [HighlightToken]? = { _ in nil }
    ) -> RenderedDocument {
        HTMLRenderer.render(
            document,
            options: RenderOptions(allowRemoteImages: allowRemoteImages, tasksEnabled: tasksEnabled,
                                   highlights: highlights))
    }

    static func fixture(_ name: String) throws -> String {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "md", subdirectory: "Fixtures"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    static func joined(_ rendered: RenderedDocument) -> String {
        rendered.chunks.map(\.html).joined()
    }

    // MARK: Headings and tasks

    @Test func headingCarriesRelativeIndexAndNoID() {
        let r = Self.render("# One\n\npara\n\n## Two Words\n")
        #expect(r.chunks.count == 3)
        #expect(r.chunks[0].html == "<h1 data-h=\"0\" data-stop tabindex=\"-1\" data-l=\"0\">One</h1>")
        #expect(r.chunks[1].html == "<p data-l=\"0\">para</p>")
        #expect(r.chunks[2].html
            == "<h2 data-h=\"0\" data-stop tabindex=\"-1\" data-l=\"0\">Two Words</h2>")
        #expect(r.chunks.map(\.line) == [1, 3, 5])
        #expect(r.chunks.map(\.firstHeading) == [0, 1, 1])
    }

    @Test func taskCarriesRelativeIndexAndState() {
        let r = Self.render("- [ ] a\n\npara\n\n- [x] b\n- [ ] c\n")
        #expect(r.chunks.count == 3)
        #expect(r.chunks.map(\.firstTask) == [0, 1, 1])
        #expect(r.chunks[0].html
            == "<ul data-l=\"0\"><li class=\"task\" data-l=\"0\"><input type=\"checkbox\" data-t=\"0\" data-stop aria-label=\"a\">a</li></ul>")
        #expect(r.chunks[2].html
            == "<ul data-l=\"0\"><li class=\"task\" data-l=\"0\"><input type=\"checkbox\" data-t=\"0\" data-stop aria-label=\"b\" checked>b</li>"
            + "<li class=\"task\" data-l=\"1\"><input type=\"checkbox\" data-t=\"1\" data-stop aria-label=\"c\">c</li></ul>")
    }

    @Test func taskLabelIsThePlainFirstParagraphCappedAt200Characters() {
        let long = String(repeating: "é", count: 250)
        let r = Self.render("- [ ] *Write* the `\"layout\"` <b>now</b>\n- [ ] \(long)\n")
        let html = Self.joined(r)
        #expect(html.contains("aria-label=\"Write the &quot;layout&quot; now\""))
        #expect(html.contains("aria-label=\"\(String(repeating: "é", count: 200))\""))
        #expect(!html.contains(String(repeating: "é", count: 201) + "\""))
    }

    @Test func disabledTasksWhenNotEnabled() {
        let r = Self.render("- [ ] a\n- [x] b\n", tasksEnabled: false)
        let html = Self.joined(r)
        #expect(html.contains("<input type=\"checkbox\" data-t=\"0\" data-stop aria-label=\"a\" disabled>"))
        #expect(html.contains("<input type=\"checkbox\" data-t=\"1\" data-stop aria-label=\"b\" checked disabled>"))
    }

    @Test func plainListItemHasNoCheckbox() {
        let html = Self.joined(Self.render("- a\n- [ ] b\n"))
        #expect(html.hasPrefix("<ul data-l=\"0\"><li data-l=\"0\">a</li><li class=\"task\" data-l=\"1\">"))
    }

    @Test func nestedListItemsEachCarryALine() {
        let r = Self.render("- a\n  - b\n    - c\n")
        #expect(r.chunks.count == 1)
        #expect(r.chunks[0].html
            == "<ul data-l=\"0\"><li data-l=\"0\">a<ul data-l=\"1\"><li data-l=\"1\">b<ul data-l=\"2\"><li data-l=\"2\">c</li></ul></li></ul></li></ul>")
    }

    @Test func looseListItemsKeepTheirParagraphs() {
        let html = Self.joined(Self.render("3. a\n\n4. b\n"))
        #expect(html == "<ol data-l=\"0\" start=\"3\"><li data-l=\"0\"><p data-l=\"0\">a</p></li><li data-l=\"2\"><p data-l=\"2\">b</p></li></ol>")
    }

    // MARK: Tables

    @Test func tableRowsEachCarryALine() {
        let r = Self.render("intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |\n")
        #expect(r.chunks.count == 2)
        #expect(r.chunks[1].line == 3)
        #expect(r.chunks[1].html
            == "<div class=\"table-wrap\" data-l=\"0\"><table><thead><tr data-l=\"0\"><th>a</th><th>b</th></tr></thead>"
            + "<tbody><tr data-l=\"2\"><td>1</td><td>2</td></tr><tr data-l=\"3\"><td>3</td><td>4</td></tr></tbody></table></div>")
    }

    @Test func alignmentBecomesClasses() {
        let html = Self.joined(Self.render("| a | b | c | d |\n|:--|:-:|--:|---|\n| 1 | 2 | 3 | 4 |\n"))
        #expect(html.contains("<th class=\"al-left\">a</th><th class=\"al-center\">b</th><th class=\"al-right\">c</th><th>d</th>"))
        #expect(html.contains("<td class=\"al-left\">1</td><td class=\"al-center\">2</td><td class=\"al-right\">3</td><td>4</td>"))
    }

    // MARK: Positions

    @Test func insertingALineAboveLeavesLaterChunkHTMLIdentical() {
        let before = Self.render("a\n\n- [ ] x\n\n## H\n")
        let after = Self.render("new\n\na\n\n- [ ] x\n\n## H\n")
        #expect(before.chunks.count == 3)
        #expect(after.chunks.count == 4)
        for offset in 1...2 {
            let old = before.chunks[before.chunks.count - offset]
            let new = after.chunks[after.chunks.count - offset]
            #expect(old.html == new.html)
            #expect(new.line == old.line + 2)
            #expect(new.firstTask == old.firstTask)
            #expect(new.firstHeading == old.firstHeading)
        }
        #expect(after.chunks.map(\.firstTask) == [0, 0, 0, 1])
        #expect(after.chunks.map(\.firstHeading) == [0, 0, 0, 0])
        // A task or heading added above shifts the indices but not the HTML.
        let more = Self.render("# Top\n\n- [ ] y\n\na\n\n- [ ] x\n\n## H\n")
        #expect(more.chunks.suffix(2).map(\.html) == before.chunks.suffix(2).map(\.html))
        #expect(more.chunks.suffix(2).map(\.firstTask) == [1, 2])
        #expect(more.chunks.suffix(2).map(\.firstHeading) == [1, 1])

        // A heading with the same text added above would change a de-duplicated anchor; the
        // HTML carries none, so the later chunk is identical.
        let same = Self.render("# A\n\ntext\n\n# A\n")
        let sameMore = Self.render("# A\n\n# A\n\ntext\n\n# A\n")
        #expect(sameMore.chunks.last?.html == same.chunks.last?.html)
        #expect(sameMore.chunks.last?.firstHeading == 2)
        #expect(same.chunks.last?.firstHeading == 1)
    }

    // MARK: Code

    @Test func codeBlockPlainWhenNoTokensAndListedOnce() {
        var asked: [CodeKey] = []
        let r = Self.render("```swift\nlet a = 1\n```\n\n```Swift\nlet a = 1\n```\n", highlights: { key in
            asked.append(key)
            return nil
        })
        let key = CodeKey(language: "swift", text: "let a = 1\n")
        #expect(asked == [key, key])
        #expect(r.wantedHighlights == [key])
        #expect(r.chunks[0].html
            == "<div class=\"code\" data-l=\"0\"><button type=\"button\" class=\"copy\">Copy</button><pre><code data-lang=\"swift\">let a = 1\n</code></pre></div>")
    }

    @Test func codeBlockUsesTokens() {
        let tokens = [
            HighlightToken(kind: "keyword", text: "let"), HighlightToken(kind: nil, text: " a = "),
            HighlightToken(kind: "number", text: "1"), HighlightToken(kind: nil, text: "\n"),
        ]
        let r = Self.render("```swift\nlet a = 1\n```\n", highlights: { _ in tokens })
        #expect(r.wantedHighlights.isEmpty)
        #expect(r.chunks[0].html.contains(
            "<code data-lang=\"swift\"><span class=\"tok-keyword\">let</span> a = <span class=\"tok-number\">1</span>\n</code>"))
    }

    @Test func tokenKindIsSanitisedIntoAClassName() {
        let tokens = [
            HighlightToken(kind: "title.function\"><script>", text: "f"),
            HighlightToken(kind: "\"<>", text: "<x>\n"),
        ]
        let html = Self.joined(Self.render("```js\nf<x>\n```\n", highlights: { _ in tokens }))
        #expect(html.contains("<code data-lang=\"javascript\"><span class=\"tok-title-functionscript\">f</span>&lt;x&gt;\n</code>"))
    }

    @Test func tokensThatDoNotSpellTheCodeAreIgnored() {
        let r = Self.render("```swift\nlet a\n```\n", highlights: { _ in [HighlightToken(kind: "keyword", text: "var")] })
        #expect(r.chunks[0].html.contains("<code data-lang=\"swift\">let a\n</code>"))
        #expect(r.wantedHighlights.isEmpty)
    }

    @Test func unknownLanguageIsNotWanted() {
        var asked = 0
        let r = Self.render("```nosuchlanguage\nx\n```\n\n```\ny\n```\n\n    z\n", highlights: { _ in
            asked += 1
            return nil
        })
        #expect(asked == 0)
        #expect(r.wantedHighlights.isEmpty)
        #expect(r.chunks.map(\.html) == [
            "<div class=\"code\" data-l=\"0\"><button type=\"button\" class=\"copy\">Copy</button><pre><code>x\n</code></pre></div>",
            "<div class=\"code\" data-l=\"0\"><button type=\"button\" class=\"copy\">Copy</button><pre><code>y\n</code></pre></div>",
            "<div class=\"code\" data-l=\"0\"><button type=\"button\" class=\"copy\">Copy</button><pre><code>z\n</code></pre></div>",
        ])
    }

    // MARK: Raw HTML across blocks

    @Test func unclosedDetailsJoinsFollowingBlocksIntoOneChunk() throws {
        let r = Self.render(try Self.fixture("details"))
        #expect(r.chunks.count == 2)
        #expect(r.chunks[0].line == 1)
        #expect(r.chunks[0].html.hasPrefix("<details>"))
        #expect(r.chunks[0].html.contains("<p data-l=\"2\">A paragraph inside.</p>"))
        #expect(r.chunks[0].html.contains("<ul data-l=\"4\"><li data-l=\"4\">one</li><li data-l=\"5\">two</li></ul>"))
        #expect(r.chunks[0].html.hasSuffix("</details>\n"))
        #expect(r.chunks[1].html == "<p data-l=\"0\">After the details.</p>")
        #expect(r.chunks[1].line == 10)
    }

    @Test func detailsNeverClosedIsClosedAtTheEnd() {
        let r = Self.render("<details><summary>S\n\ntext\n\n- [ ] t\n")
        #expect(r.chunks.count == 1)
        #expect(r.chunks[0].html.hasPrefix("<details><summary>S\n</summary><p data-l=\"2\">text</p>"))
        #expect(r.chunks[0].html.hasSuffix("</ul></details>"))
        #expect(r.chunks[0].firstTask == 0)
    }

    /// A raw-text element left open (an `<svg>` the sanitiser shows as text) ends with its
    /// top-level block, so it cannot turn the raw HTML of later blocks into text, nor hold a
    /// `<details>` open for the rest of the document.
    @Test func unclosedRawTextEndsWithItsTopLevelBlock() {
        let r = Self.render("<details>\n<svg>\n\n<div>x</div>\n\n</details>\n\nAfter <kbd>k</kbd>\n")
        #expect(r.chunks.count == 2)
        #expect(r.chunks[0].html == "<details>\n&lt;svg&gt;\n<div>x</div>\n</details>\n")
        #expect(r.chunks[1].html == "<p data-l=\"0\">After <kbd>k</kbd></p>")

        let alone = Self.render("<svg>\n\n<div><b>bold</b></div>\n")
        #expect(alone.chunks.map(\.html) == ["&lt;svg&gt;\n", "<div><b>bold</b></div>\n"])
    }

    @Test func inlineHTMLIsBalancedPerParagraph() {
        let r = Self.render("a <kbd>b\n\nc</kbd> d\n")
        #expect(r.chunks.count == 2)
        #expect(r.chunks[0].html == "<p data-l=\"0\">a <kbd>b</kbd></p>")
        #expect(r.chunks[1].html == "<p data-l=\"0\">c d</p>")
    }

    /// A block container opened by inline HTML belongs to its paragraph's own sanitiser, so it
    /// is closed with the paragraph rather than left open for nothing to close.
    @Test func inlineBlockContainerClosesWithItsParagraph() {
        let r = Self.render("a <div>b\n\nc\n")
        #expect(r.chunks.map(\.html) == ["<p data-l=\"0\">a <div>b</div></p>", "<p data-l=\"0\">c</p>"])
    }

    /// Raw HTML inside a list item or quote is closed with that item or quote: the browser
    /// closes it there anyway, so it never holds a chunk open.
    @Test func rawHTMLInsideAContainerClosesWithTheContainer() {
        let r = Self.render("- <details>\n\n> <div>\n\nAfter\n")
        #expect(r.chunks.map(\.html) == [
            "<ul data-l=\"0\"><li data-l=\"0\"><details>\n</details></li></ul>",
            "<blockquote data-l=\"0\"><div>\n</div></blockquote>",
            "<p data-l=\"0\">After</p>",
        ])
    }

    // MARK: Images and links

    @Test func remoteImageBlockedAndCounted() throws {
        let r = Self.render(try Self.fixture("images"))
        let html = Self.joined(r)
        #expect(r.blockedRemoteImages == 2)
        #expect(html.contains("<span class=\"mdp-blocked-image\" title=\"https://example.com/a.png\">remote</span>"))
        #expect(html.contains("<span class=\"mdp-blocked-image\" title=\"https://example.com/b.png\">raw remote</span>"))
        #expect(!html.contains("image/remote"))
    }

    @Test func remoteImageAllowedUsesTheProxyURL() throws {
        let r = Self.render(try Self.fixture("images"), allowRemoteImages: true)
        let html = Self.joined(r)
        #expect(r.blockedRemoteImages == 0)
        #expect(html.contains("<img src=\"mdpreview-app://doc/image/remote?u=https%3A%2F%2Fexample.com%2Fa.png\" alt=\"remote\">"))
        #expect(html.contains("<img src=\"mdpreview-app://doc/image/remote?u=https%3A%2F%2Fexample.com%2Fb.png\" alt=\"raw remote\">"))
    }

    @Test func localImageUsesTheLocalURL() throws {
        let html = Self.joined(Self.render(try Self.fixture("images")))
        #expect(html.contains("<img src=\"mdpreview-app://doc/image/local?p=images%2Fdiagram.png\" alt=\"local\" title=\"T\">"))
    }

    @Test func refusedImageIsNeitherLoadedNorCounted() throws {
        let r = Self.render(try Self.fixture("images"), allowRemoteImages: true)
        #expect(Self.joined(r).contains(
            "<span class=\"mdp-blocked-image\" title=\"data:image/png;base64,AAAA\">refused</span>"))
        #expect(r.blockedRemoteImages == 0)
    }

    @Test func linkWithJavascriptSchemeHasNoAnchor() {
        let html = Self.joined(Self.render(
            "[click](javascript:alert(1)) [two](JaVaScRiPt&#58;x) [ok](https://e.com \"T\") [rel](a/b.md#c) [m](mailto:a@b.c)\n"))
        #expect(html == "<p data-l=\"0\">click two <a href=\"https://e.com\" title=\"T\">ok</a> "
            + "<a href=\"a/b.md#c\">rel</a> <a href=\"mailto:a@b.c\">m</a></p>")
    }

    @Test func inlineFormattingAndBreaks() {
        let html = Self.joined(Self.render("*e* **s** ~~d~~ `c`\nsoft\\\nhard\n\n---\n"))
        #expect(html == "<p data-l=\"0\"><em>e</em> <strong>s</strong> <del>d</del> <code>c</code>\nsoft<br>hard</p><hr data-l=\"0\">")
    }

    // MARK: Escaping and hostile input

    @Test func documentTextIsEscaped() {
        let r = Self.render("# a < b & \"q\" \\<i>\n\n```\n</code><script>\n```\n\n![say \"hi\" & 'bye' \\<x>](x.png \"t\\\"<\")\n")
        #expect(r.chunks[0].html.contains(">a &lt; b &amp; \"q\" &lt;i&gt;</h1>"))
        #expect(r.chunks[1].html.contains("<code>&lt;/code&gt;&lt;script&gt;\n</code>"))
        #expect(r.chunks[2].html.contains("alt=\"say &quot;hi&quot; &amp; &#39;bye&#39; &lt;x&gt;\" title=\"t&quot;&lt;\""))
    }

    @Test func hostileFixtureProducesNoActiveMarkup() throws {
        let text = try Self.fixture("hostile")
        for allowRemote in [false, true] {
            let r = Self.render(text, allowRemoteImages: allowRemote)
            let html = Self.joined(r)
            Self.expectNoActiveMarkup(html)
            // The last heading-free paragraph still renders: nothing swallowed the rest.
            #expect(r.chunks.last?.html.contains("after.") == true)
        }
    }

    /// The patterns are checked inside tags. Outside tags every `<` and `>` is escaped, so the
    /// hostile source shown as text (`&lt;svg onload=…&gt;`) is inert and is allowed there.
    static func expectNoActiveMarkup(_ html: String, sourceLocation: SourceLocation = #_sourceLocation) {
        let lower = html.lowercased()
        for pattern in ["<script", "<iframe", "<style"] {
            #expect(!lower.contains(pattern), "\(pattern)", sourceLocation: sourceLocation)
        }
        let allowed = Set(HTMLSanitiser.allowedElements).union(["input", "button"])
        let scalars = Array(lower.unicodeScalars)
        var index = 0
        while index < scalars.count {
            guard scalars[index] == "<" else {
                #expect(scalars[index] != ">", "stray >", sourceLocation: sourceLocation)
                index += 1
                continue
            }
            guard let end = scalars[index...].firstIndex(of: ">") else {
                Issue.record("unterminated tag", sourceLocation: sourceLocation)
                return
            }
            let tag = String(String.UnicodeScalarView(scalars[index...end]))
            let name = tag.dropFirst().drop { $0 == "/" }.prefix { $0 != " " && $0 != ">" }
            #expect(allowed.contains(String(name)), "element \(name)", sourceLocation: sourceLocation)
            #expect(tag.firstMatch(of: /\son[a-z]+=/) == nil, "\(tag.prefix(80))", sourceLocation: sourceLocation)
            #expect(!tag.contains("javascript:"), "\(tag.prefix(80))", sourceLocation: sourceLocation)
            #expect(!tag.contains("style="), "\(tag.prefix(80))", sourceLocation: sourceLocation)
            index = end + 1
        }
    }

    // MARK: Fixtures and limits

    @Test func everyCoreFixtureRenders() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var count = 0
        for folder in ["MDPreviewCoreTests/Fixtures", "MDPreviewTerminalTests/Fixtures", "MDPreviewAppTests/Fixtures"] {
            let directory = tests.appendingPathComponent(folder)
            let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".md") }
            for name in names.sorted() {
                let data = try Data(contentsOf: directory.appendingPathComponent(name))
                let document = MarkdownParser.parse(data)
                for allowRemote in [false, true] {
                    let r = Self.render(document, allowRemoteImages: allowRemote)
                    #expect(r.chunks.count <= document.blocks.count, "\(name)")
                    #expect(document.blocks.isEmpty || !r.chunks.isEmpty, "\(name)")
                    for chunk in r.chunks {
                        #expect(!chunk.html.isEmpty, "\(folder)/\(name) chunk at line \(chunk.line)")
                        #expect(!chunk.html.contains(" id="), "\(folder)/\(name) chunk at line \(chunk.line)")
                    }
                    Self.expectPageContract(r, "\(folder)/\(name)")
                    Self.expectNoActiveMarkup(Self.joined(r))
                }
                count += 1
            }
        }
        #expect(count >= 14)
    }

    @Test func emptyDocumentHasNoChunks() {
        #expect(Self.render("") == RenderedDocument(chunks: [], blockedRemoteImages: 0, wantedHighlights: []))
    }

    @Test func deepNestingRenders() {
        let quotes = String(repeating: "> ", count: 300) + "deep\n"
        let r = Self.render(quotes)
        #expect(r.chunks.count == 1)
        #expect(r.chunks[0].html.hasSuffix("deep</p>" + String(repeating: "</blockquote>", count: 256)))

        let lists = (0..<300).map { String(repeating: "  ", count: $0) + "- [ ] item \($0)" }.joined(separator: "\n")
        #expect(Self.render(lists).chunks.count == 1)
        let spans = String(repeating: "*a ", count: 300) + "x" + String(repeating: " a*", count: 300)
        #expect(Self.render(spans).chunks.count == 1)
        #expect(Self.render("- [ ] " + spans).chunks.count == 1)
        #expect(Self.render(spans).chunks[0].html.contains(String(repeating: "<em>a ", count: 200)))
    }

    @Test func largeDocumentRendersInLinearTime() {
        var markdown = ""
        for index in 0..<20_000 {
            markdown += "- [ ] task number \(index) with a little text to read\n"
        }
        for index in 0..<2_000 {
            markdown += "\nParagraph \(index) with *emphasis*, `code`, a [link](https://example.com/\(index)) and <kbd>K</kbd>.\n"
        }
        #expect(markdown.utf8.count > 1_000_000)
        let document = MarkdownParser.parse(Data(markdown.utf8))
        let clock = ContinuousClock()
        var r: RenderedDocument?
        let elapsed = clock.measure { r = Self.render(document) }
        #expect(r?.chunks.count == 2_001)
        #expect(elapsed < .seconds(5), "rendered in \(elapsed)")
        if let r { Self.expectPageContract(r, "large document") }
    }

    /// The check above does fail on what page.js would refuse.
    @Test func thePageContractCheckCatchesWhatThePageRefuses() {
        func chunk(_ line: Int, _ task: Int, _ heading: Int) -> Chunk {
            Chunk(html: "<p>x</p>", line: line, firstTask: task, firstHeading: heading)
        }
        for bad in [[chunk(3, 0, 0), chunk(1, 0, 0)], [chunk(1, 1, 0), chunk(3, 0, 0)], [chunk(1, 0, -1)]] {
            withKnownIssue {
                Self.expectPageContract(RenderedDocument(chunks: bad, blockedRemoteImages: 0, wantedHighlights: []), "bad")
            }
        }
    }

    /// What page.js refuses a patch for: each chunk's line, first task and first heading are
    /// non-negative, and none is less than the chunk's before it.
    static func expectPageContract(_ r: RenderedDocument, _ what: String,
                                   sourceLocation: SourceLocation = #_sourceLocation) {
        for (name, values) in [("lines", r.chunks.map(\.line)), ("firstTask", r.chunks.map(\.firstTask)),
                               ("firstHeading", r.chunks.map(\.firstHeading))] {
            #expect(values.allSatisfy { $0 >= 0 }, "\(what): negative \(name)", sourceLocation: sourceLocation)
            #expect(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 }, "\(what): \(name) decreases",
                    sourceLocation: sourceLocation)
        }
    }
}
