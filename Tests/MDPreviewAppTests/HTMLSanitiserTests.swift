import Foundation
import MDPreviewCore
import Testing

@testable import MDPreviewApp

@Suite struct HTMLSanitiserTests {
    // MARK: Escaping helpers

    @Test func escapeTextEscapesAmpersandAndAngleBrackets() {
        #expect(HTMLEscape.text("a & <b> \"c\" 'd'") == "a &amp; &lt;b&gt; \"c\" 'd'")
    }

    @Test func escapeAttributeAlsoEscapesQuotes() {
        #expect(HTMLEscape.attribute("a & <b> \"c\" 'd'") == "a &amp; &lt;b&gt; &quot;c&quot; &#39;d&#39;")
    }

    // MARK: Elements

    @Test func everyAllowedElementIsKept() {
        let names = "details summary kbd sub sup b i strong em u s del ins mark small code pre span div p blockquote ul ol li dl dt dd h1 h2 h3 h4 h5 h6 a table thead tbody tfoot tr th td caption"
        for name in names.split(separator: " ") {
            var sanitiser = HTMLSanitiser(allowRemoteImages: false)
            #expect(sanitiser.sanitise("<\(name)>x</\(name)>") == "<\(name)>x</\(name)>")
            #expect(sanitiser.openElements.isEmpty)
        }
    }

    @Test func voidElementsAreNotLeftOpen() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        #expect(sanitiser.sanitise("a<br>b<br/>c<hr />") == "a<br>b<br>c<hr>")
        #expect(sanitiser.openElements.isEmpty)
    }

    @Test func elementNamesAreCaseInsensitiveAndOutputLowerCase() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        #expect(sanitiser.sanitise("<KBD>x</Kbd>") == "<kbd>x</kbd>")
    }

    @Test func disallowedTagIsEscapedTextBothForms() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        #expect(sanitiser.sanitise("<font color=red>x</font>") == "&lt;font color=red&gt;x&lt;/font&gt;")
        #expect(sanitiser.openElements.isEmpty)
    }

    @Test func commentsDoctypeProcessingInstructionsAndCDATAAreDropped() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        #expect(sanitiser.sanitise("a<!-- c -->b") == "ab")
        #expect(sanitiser.sanitise("<!DOCTYPE html>a") == "a")
        #expect(sanitiser.sanitise("<?xml version=\"1.0\"?>a") == "a")
        #expect(sanitiser.sanitise("<![CDATA[<b>x</b>]]>a") == "a")
        #expect(sanitiser.sanitise("<!-->a") == "a")
        #expect(sanitiser.sanitise("<!--->a") == "a")
    }

    @Test func rawTextElementsEscapeTheirContents() {
        for name in ["script", "style", "iframe", "object", "noscript", "template", "svg", "math", "textarea", "title", "xmp"] {
            var sanitiser = HTMLSanitiser(allowRemoteImages: false)
            let out = sanitiser.sanitise("<\(name)><b>x</b></\(name)><b>y</b>")
            #expect(out == "&lt;\(name)&gt;&lt;b&gt;x&lt;/b&gt;&lt;/\(name)&gt;<b>y</b>", "\(name)")
            #expect(sanitiser.openElements.isEmpty)
        }
    }

    @Test func rawTextEndIsCaseInsensitiveAndNeedsTheFullName() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        let out = sanitiser.sanitise("<script>a</scripty>b</SCRIPT ><b>c</b>")
        #expect(out == "&lt;script&gt;a&lt;/scripty&gt;b&lt;/SCRIPT &gt;<b>c</b>")
    }

    @Test func textPassesThroughWithAngleBracketsEscapedAndEntitiesKept() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        #expect(sanitiser.sanitise("a &amp; b &lt; c > d & e") == "a &amp; b &lt; c &gt; d & e")
    }

    @Test func unterminatedDeclarationsDropTheRestOfTheirFragment() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        #expect(sanitiser.sanitise("a<!-- b <b>c</b>") == "a")
        #expect(sanitiser.sanitise("a<!DOCTYPE html <b") == "a")
        #expect(sanitiser.sanitise("a<?php echo \"<b\"") == "a")
        #expect(sanitiser.sanitise("a<![CDATA[ <b>c</b>") == "a")
        #expect(sanitiser.openElements.isEmpty)
        #expect(sanitiser.sanitise("<b>next</b>") == "<b>next</b>")
    }

    /// A tag the fragment ends inside is shown as text to the end of the fragment, like a browser
    /// reaching the end of input inside a tag: later `<` are not tried again.
    @Test func unterminatedTagMakesTheRestOfTheFragmentText() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        #expect(sanitiser.sanitise("x <a title='y <b>z</b> &amp; >") == "x &lt;a title='y &lt;b&gt;z&lt;/b&gt; &amp; &gt;")
        #expect(sanitiser.sanitise("<b>x</b><a") == "<b>x</b>&lt;a")
        #expect(sanitiser.sanitise("<i>a </i title='q <b>") == "<i>a &lt;/i title='q &lt;b&gt;")
        #expect(sanitiser.sanitise("<a<a<a") == "&lt;a&lt;a&lt;a")
        #expect(sanitiser.sanitise("<img src=\"x\" alt=y") == "&lt;img src=\"x\" alt=y")
        #expect(sanitiser.openElements == ["i"])
        #expect(sanitiser.sanitise("</i><b>ok</b>") == "</i><b>ok</b>")
        #expect(sanitiser.openElements.isEmpty)
    }

    @Test func strayLessThanIsText() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        #expect(sanitiser.sanitise("1 < 2 <3 </ 4 <> 5") == "1 &lt; 2 &lt;3 &lt;/ 4 &lt;&gt; 5")
    }

    // MARK: Attributes

    @Test func detailsKeepsOnlyOpen() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        #expect(sanitiser.sanitise("<details open id=x class=y>") == "<details open=\"\">")
    }

    @Test func anchorKeepsHrefAndTitle() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        #expect(sanitiser.sanitise("<a href='https://e/?a=1&amp;b=2' title=\"T&quot;\" target=_blank rel=x>x</a>")
            == "<a href=\"https://e/?a=1&amp;b=2\" title=\"T&quot;\">x</a>")
    }

    @Test func hrefSchemesAreFiltered() {
        let kept = ["https://e", "HTTP://e", "mailto:a@b", "page.md", "#top", "/abs", "../up.md", "?q=1", "a/b:c"]
        for href in kept {
            var sanitiser = HTMLSanitiser(allowRemoteImages: false)
            #expect(sanitiser.sanitise("<a href=\"\(href)\">") == "<a href=\"\(HTMLEscape.attribute(href))\">", "\(href)")
        }
        let dropped = [
            "javascript:x", "file:///Applications/X.app", "x-apple.systempreferences:x", "data:text/html,x",
            "vbscript:x", " java\nscript:x", "\u{1}javascript:x", "ftp://e",
        ]
        for href in dropped {
            var sanitiser = HTMLSanitiser(allowRemoteImages: false)
            #expect(sanitiser.sanitise("<a href=\"\(href)\">") == "<a>", "\(href.debugDescription)")
        }
    }

    @Test func entityEncodedSchemeIsDropped() {
        let dropped = [
            "&#106;avascript:x", "&#x6A;avascript:x", "&#X6a;avascript:x", "&#106avascript:x",
            "javascript&colon;x", "java&Tab;script:x", "java&NewLine;script:x", "&#0000106;avascript:x",
        ]
        for href in dropped {
            var sanitiser = HTMLSanitiser(allowRemoteImages: false)
            #expect(sanitiser.sanitise("<a href=\"\(href)\">x</a>") == "<a>x</a>", "\(href)")
        }
    }

    @Test func imageAttributesAreFiltered() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        let out = sanitiser.sanitise("<img src=\"a.png\" alt=\"A\" title=\"T\" width=\"50%\" height=20 align=CENTER class=x>")
        #expect(out == "<img src=\"mdpreview-app://doc/image/local?p=a.png\" alt=\"A\" title=\"T\" width=\"50%\" height=\"20\" align=\"center\">")
        let bad = sanitiser.sanitise("<img src=a.png width=\"5em\" height=\"-1\" align=justify>")
        #expect(bad == "<img src=\"mdpreview-app://doc/image/local?p=a.png\">")
    }

    @Test func alignIsKeptOnlyWhereAllowed() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        for name in ["p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "td", "th"] {
            #expect(sanitiser.sanitise("<\(name) align=right></\(name)>") == "<\(name) align=\"right\"></\(name)>")
        }
        #expect(sanitiser.sanitise("<span align=right></span>") == "<span></span>")
        #expect(sanitiser.sanitise("<p align=middle></p>") == "<p></p>")
    }

    @Test func tableSpansAreDigitsUpTo1000() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        #expect(sanitiser.sanitise("<td colspan=2 rowspan=\"1000\"></td>") == "<td colspan=\"2\" rowspan=\"1000\"></td>")
        #expect(sanitiser.sanitise("<th colspan=1001 rowspan=x></th>") == "<th></th>")
        #expect(sanitiser.sanitise("<td colspan=99999999999999999999999></td>") == "<td></td>")
        #expect(sanitiser.sanitise("<tr colspan=2></tr>") == "<tr></tr>")
    }

    @Test func orderedListStartIsDigits() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        #expect(sanitiser.sanitise("<ol start=3></ol>") == "<ol start=\"3\"></ol>")
        #expect(sanitiser.sanitise("<ol start=-3></ol>") == "<ol></ol>")
        #expect(sanitiser.sanitise("<ul start=3></ul>") == "<ul></ul>")
    }

    @Test func everyOtherAttributeIsDropped() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        #expect(sanitiser.sanitise("<div id=a class=b style=\"c\" onclick=d onmouseover=e data-x=f>x</div>")
            == "<div>x</div>")
    }

    @Test func firstDuplicateAttributeWins() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        #expect(sanitiser.sanitise("<a href=\"ok.md\" href=\"javascript:x\">") == "<a href=\"ok.md\">")
        #expect(sanitiser.sanitise("<a href=\"javascript:x\" href=\"ok.md\">") == "<a>")
    }

    @Test func attributeValuesAreDecodedThenEscaped() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        #expect(sanitiser.sanitise("<a title=\"&lt;b&gt; &#233; &amp;amp; &bogus; 'q'\">")
            == "<a title=\"&lt;b&gt; é &amp;amp; &amp;bogus; &#39;q&#39;\">")
    }

    // MARK: Structure

    @Test func unmatchedClosingTagIsDropped() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        #expect(sanitiser.sanitise("a</b>b</br>c") == "abc")
    }

    @Test func closingTagClosesBackToItsMatch() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        #expect(sanitiser.sanitise("<div><b><i>x</div>y") == "<div><b><i>x</i></b></div>y")
        #expect(sanitiser.openElements.isEmpty)
    }

    @Test func fragmentsShareState() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        var out = sanitiser.sanitise("<kbd>")
        #expect(sanitiser.openElements == ["kbd"])
        out += sanitiser.sanitise("Ctrl")
        out += sanitiser.sanitise("</kbd>")
        #expect(out == "<kbd>Ctrl</kbd>")
        #expect(sanitiser.openElements.isEmpty)
    }

    @Test func scriptContentAcrossFragmentsStaysText() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        var out = sanitiser.sanitise("<script>")
        out += sanitiser.sanitise("<b>window.__pwned=1</b>")
        out += sanitiser.sanitise("</script>")
        out += sanitiser.sanitise("<b>after</b>")
        #expect(out == "&lt;script&gt;&lt;b&gt;window.__pwned=1&lt;/b&gt;&lt;/script&gt;<b>after</b>")
        #expect(sanitiser.openElements.isEmpty)
    }

    @Test func closeAllClosesInReverseOrder() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        _ = sanitiser.sanitise("<details><div><ul><li><b>")
        #expect(sanitiser.closeAll() == "</b></li></ul></div></details>")
        #expect(sanitiser.openElements.isEmpty)
        #expect(sanitiser.closeAll() == "")
    }

    @Test func endRawTextReadsTheNextFragmentAsMarkupAndKeepsElementsOpen() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        #expect(sanitiser.sanitise("<details><svg>") == "<details>&lt;svg&gt;")
        #expect(sanitiser.sanitise("<b>x</b>") == "&lt;b&gt;x&lt;/b&gt;")
        sanitiser.endRawText()
        #expect(sanitiser.openElements == ["details"])
        #expect(sanitiser.sanitise("<b>x</b></details>") == "<b>x</b></details>")
        #expect(sanitiser.openElements.isEmpty)
        sanitiser.endRawText()
        #expect(sanitiser.sanitise("<i>y</i>") == "<i>y</i>")
    }

    @Test func blockedImageEscapesSourceAndAlt() {
        #expect(HTMLSanitiser.blockedImage(source: "https://e/a\"b<.png", alt: "a <b> & \"c\"")
            == "<span class=\"mdp-blocked-image\" title=\"https://e/a&quot;b&lt;.png\">a &lt;b&gt; &amp; \"c\"</span>")
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        #expect(sanitiser.sanitise("<img src=\"https://e/x.png\" alt=\"pic\">")
            == HTMLSanitiser.blockedImage(source: "https://e/x.png", alt: "pic"))
        #expect(sanitiser.blockedRemoteImages == 1)
    }

    @Test func closeInlineLeavesDetailsOpen() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        _ = sanitiser.sanitise("<details><summary><kbd>")
        #expect(sanitiser.closeInline() == "</kbd></summary>")
        #expect(sanitiser.openElements == ["details"])
        #expect(sanitiser.closeInline() == "")
    }

    @Test func closeInlineClosesContainersOpenedInsideInlineElements() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        _ = sanitiser.sanitise("<div><b><div><i>")
        #expect(sanitiser.closeInline() == "</i></div></b>")
        #expect(sanitiser.openElements == ["div"])
    }

    @Test func deepNestingDoesNotOverflow() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        let out = sanitiser.sanitise(String(repeating: "<div>", count: 5000))
        #expect(sanitiser.openElements.count == 256)
        #expect(out == String(repeating: "<div>", count: 256) + String(repeating: "&lt;div&gt;", count: 4744))
        #expect(sanitiser.closeAll() == String(repeating: "</div>", count: 256))
    }

    // MARK: Images

    @Test func remoteImageIsKeptWhenAllowed() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: true)
        #expect(sanitiser.sanitise("<img src=\"https://e/a.png\" alt=\"A\">")
            == "<img src=\"mdpreview-app://doc/image/remote?u=https%3A%2F%2Fe%2Fa.png\" alt=\"A\">")
        #expect(sanitiser.blockedRemoteImages == 0)
    }

    @Test func remoteImageIsBlockedAndCountedWhenNotAllowed() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: false)
        let out = sanitiser.sanitise("<img src=\"https://e/a.png?x=1&amp;y=2\" alt=\"A <b>\" width=10><img src=https://e/b.png>")
        #expect(out == "<span class=\"mdp-blocked-image\" title=\"https://e/a.png?x=1&amp;y=2\">A &lt;b&gt;</span>"
            + "<span class=\"mdp-blocked-image\" title=\"https://e/b.png\"></span>")
        #expect(sanitiser.blockedRemoteImages == 2)
    }

    @Test func refusedImageIsBlockedButNotCounted() {
        var sanitiser = HTMLSanitiser(allowRemoteImages: true)
        #expect(sanitiser.sanitise("<img src=\"javascript:alert(1)\" alt=x>")
            == "<span class=\"mdp-blocked-image\" title=\"javascript:alert(1)\">x</span>")
        #expect(sanitiser.sanitise("<img alt=y>") == "<span class=\"mdp-blocked-image\" title=\"\">y</span>")
        #expect(sanitiser.blockedRemoteImages == 0)
    }

    // MARK: Hostile input

    static let hostile = [
        "<script>alert(1)</script>", "<SCRIPT SRC=//e/x.js></SCRIPT>", "<scr<script>ipt>alert(1)</script>",
        "<img src=x onerror=alert(1)>", "<img src=\"x\"onerror=\"alert(1)\">", "<img/src=x/onerror=alert(1)>",
        "<a href=\"javascript:alert(1)\">x</a>", "<a href=\"JaVa\tScRiPt:alert(1)\">x</a>", "<a href=\"&#106;avascript:alert(1)\">x</a>",
        "<iframe src=https://e></iframe>", "<svg onload=alert(1)>", "<style>*{background:url(https://e)}</style>",
        "<div style=\"background:url(https://e)\">x</div>", "<details open ontoggle=alert(1)>", "<math><mtext></mtext></math>",
        "<img src=\"https://e/a.png\">", "<!--><script>alert(1)</script>-->", "<a href=\"x\" title=\"\" onclick=\"alert(1)\">x</a>",
        "<p title='a\"><script>alert(1)</script>'>", "</p></div></details>", "<", "<<<<", "<a", "<img src=", String(repeating: "<div>", count: 5000),
    ]

    @Test(arguments: hostile)
    func hostileInputIsInert(_ input: String) {
        for allowRemote in [false, true] {
            var sanitiser = HTMLSanitiser(allowRemoteImages: allowRemote)
            var out = sanitiser.sanitise(input)
            out += sanitiser.closeAll()
            Self.expectInert(out, input: input)
        }
    }

    /// Split one scalar per fragment, no tag is complete, so everything is text; and split at
    /// every `>`, tags are whole but their contents arrive separately. Either way nothing is live.
    @Test func hostileInputSplitIntoFragmentsIsInert() {
        for input in Self.hostile {
            var perScalar = HTMLSanitiser(allowRemoteImages: false)
            var out = ""
            for scalar in input.unicodeScalars.prefix(400) {
                out += perScalar.sanitise(String(scalar))
            }
            out += perScalar.closeAll()
            #expect(!out.contains("<"), "\(input.prefix(80))")
            Self.expectInert(out, input: input, checkText: false)

            var perTag = HTMLSanitiser(allowRemoteImages: false)
            out = ""
            var piece = ""
            for character in input {
                piece.append(character)
                if character == ">" {
                    out += perTag.sanitise(piece)
                    piece = ""
                }
            }
            out += perTag.sanitise(piece)
            out += perTag.closeAll()
            Self.expectInert(out, input: input, checkText: false)
        }
    }

    @Test func hostileFixtureIsInert() throws {
        let url = try #require(Bundle.module.url(forResource: "hostile", withExtension: "md", subdirectory: "Fixtures"))
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("window.__pwned=1"))
        #expect(!text.contains("alert("))
        for allowRemote in [false, true] {
            var sanitiser = HTMLSanitiser(allowRemoteImages: allowRemote)
            var whole = sanitiser.sanitise(text)
            whole += sanitiser.closeAll()
            Self.expectInert(whole, input: "hostile.md", checkText: false)
            for line in text.split(separator: "\n") {
                var perLine = HTMLSanitiser(allowRemoteImages: allowRemote)
                var out = perLine.sanitise(String(line))
                out += perLine.closeInline()
                out += perLine.closeAll()
                Self.expectInert(out, input: String(line.prefix(80)), checkText: false)
            }
        }
    }

    /// The fixture's cases reach the sanitiser through the real parser: every `<div>` block case
    /// arrives as one HTML block, every inline case paragraph carries inline HTML, and no hostile
    /// tag is left in plain text where the sanitiser would never see it.
    @Test func hostileFixtureReachesTheSanitiser() throws {
        let url = try #require(Bundle.module.url(forResource: "hostile", withExtension: "md", subdirectory: "Fixtures"))
        let data = try Data(contentsOf: url)
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        let declaredBlocks = lines.filter { $0 == "<div>" }.count
        let declaredInline = lines.filter { $0.hasPrefix("Before ") }.count
        #expect(declaredBlocks == 28)
        #expect(declaredInline == 22)

        var fragments: [String] = []
        var texts: [String] = []
        var htmlBlocks = 0
        var inlineCases = 0
        func walk(_ inlines: [Inline]) {
            for inline in inlines {
                switch inline {
                case .html(let html): fragments.append(html)
                case .text(let text): texts.append(text)
                case .emphasis(let content), .strong(let content), .strikethrough(let content):
                    walk(content)
                case .link(_, _, let content): walk(content)
                default: break
                }
            }
        }
        func walk(_ blocks: [Block]) {
            for block in blocks {
                switch block.kind {
                case .html(let html):
                    fragments.append(html)
                    if html.hasPrefix("<div>\n") { htmlBlocks += 1 }
                case .paragraph(let content):
                    if case .text(let first) = content.first, first.hasPrefix("Before ") {
                        inlineCases += 1
                        #expect(content.contains { if case .html = $0 { true } else { false } }, "\(first)")
                    }
                    walk(content)
                case .heading(_, let content, _), .tableCell(let content):
                    walk(content)
                default: break
                }
                walk(block.children)
            }
        }
        walk(MarkdownParser.parse(data).blocks)

        #expect(htmlBlocks == declaredBlocks)
        #expect(inlineCases == declaredInline)
        let hostileMarkers = [
            "onerror", "onload", "ontoggle", "onclick", "javascript", "<script", "<iframe", "<style", "<svg",
            "<math", "<img", "<details", "style=", "&#106;", "<!--",
        ]
        for text in texts {
            let lower = text.lowercased()
            for marker in hostileMarkers {
                #expect(!lower.contains(marker), "\(marker) left as text: \(text.prefix(80))")
            }
        }

        for allowRemote in [false, true] {
            var sanitiser = HTMLSanitiser(allowRemoteImages: allowRemote)
            var out = ""
            for fragment in fragments {
                out += sanitiser.sanitise(fragment)
            }
            out += sanitiser.closeAll()
            Self.expectInert(out, input: "hostile.md fragments", checkText: false)
        }
    }

    /// Checks sanitiser output: only allowed elements, every tag well formed, no event handler,
    /// `style` or `id` attribute, and no `<script`. With `checkText`, also no `javascript:` or
    /// `style=` anywhere, even as text (a whole Markdown document may mention them as text).
    static func expectInert(
        _ out: String, input: String, checkText: Bool = true, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let lower = out.lowercased()
        #expect(!lower.contains("<script"), "\(input.prefix(80))", sourceLocation: sourceLocation)
        if checkText {
            #expect(!lower.contains("javascript:"), "\(input.prefix(80))", sourceLocation: sourceLocation)
            #expect(!lower.contains("style="), "\(input.prefix(80))", sourceLocation: sourceLocation)
        }

        let allowed = Set(
            "details summary kbd sub sup br hr img table thead tbody tfoot tr th td caption b i strong em u s del ins mark small code pre span div p blockquote ul ol li dl dt dd h1 h2 h3 h4 h5 h6 a"
                .split(separator: " ").map(String.init))
        let scalars = Array(out.unicodeScalars)
        var index = 0
        while index < scalars.count {
            guard scalars[index] == "<" else {
                #expect(scalars[index] != ">", "stray > in \(input.prefix(80))", sourceLocation: sourceLocation)
                index += 1
                continue
            }
            guard let end = scalars[index...].firstIndex(of: ">") else {
                Issue.record("unterminated tag in output for \(input.prefix(80))", sourceLocation: sourceLocation)
                return
            }
            var tag = String(String.UnicodeScalarView(scalars[(index + 1)..<end]))
            if tag.hasPrefix("/") { tag.removeFirst() }
            var parts = tag.split(separator: " ", maxSplits: 1).map(String.init)
            let name = parts.isEmpty ? "" : parts.removeFirst()
            #expect(allowed.contains(name), "element \(name) in \(input.prefix(80))", sourceLocation: sourceLocation)
            var rest = Substring(parts.first ?? "")
            while !rest.isEmpty {
                guard let equals = rest.firstIndex(of: "=") else {
                    Issue.record("malformed attributes \(rest) for \(input.prefix(80))", sourceLocation: sourceLocation)
                    break
                }
                let attribute = rest[..<equals]
                #expect(!attribute.hasPrefix("on"), "attribute \(attribute) in \(input.prefix(80))", sourceLocation: sourceLocation)
                #expect(attribute != "style" && attribute != "id", "attribute \(attribute)", sourceLocation: sourceLocation)
                if attribute == "class" {
                    #expect(name == "span", sourceLocation: sourceLocation)
                }
                let valueStart = rest.index(after: equals)
                guard valueStart < rest.endIndex, rest[valueStart] == "\"",
                    let close = rest[rest.index(after: valueStart)...].firstIndex(of: "\"")
                else {
                    Issue.record("unquoted value for \(input.prefix(80))", sourceLocation: sourceLocation)
                    break
                }
                rest = rest[rest.index(after: close)...].drop { $0 == " " }
            }
            index = end + 1
        }
    }
}

extension HTMLSanitiserTests {
    /// Sanitising is linear in the fragment's length for every input shape. Each shape is run
    /// once on a 256 KB fragment against a generous ceiling: linear code takes well under a
    /// second even in a debug build, while a quadratic path at this size takes minutes.
    @Suite struct Linearity {
        static let size = 256 * 1024
        static let ceiling = Duration.seconds(5)

        static let shapes: [(name: String, prefix: String, unit: String, suffix: String)] = [
            ("unclosed attribute quote", "", "<a title='", ""),
            ("unterminated start tags", "<div>", "<a", ""),
            ("unterminated end tags", "", "</b", ""),
            ("unterminated end tag quotes", "", "</b title='", ""),
            ("long unquoted value", "<a title=", "x", ""),
            ("unterminated comments", "", "<!--", ""),
            ("comment near-misses", "<!--", "-- ->-!>", "-->"),
            ("unterminated declarations", "", "<!x", ""),
            ("unterminated processing instructions", "", "<?x", ""),
            ("unterminated CDATA", "", "<![CDATA[", ""),
            ("CDATA near-misses", "<![CDATA[", "]] ]>", "]]>"),
            ("raw-text close near-misses", "<script>", "</scrip</scriptx ", ""),
            ("raw-text runs", "", "<script>x</script>", ""),
            ("entity fragments in a value", "<a title=\"", "&a&#1&#x&", "\">"),
            ("long entity names in a value", "<a title=\"", "&abcdefghij", "\">"),
            ("duplicate attributes", "<a", " b=1", ">"),
            ("unmatched closes under a deep stack", String(repeating: "<div>", count: 256), "</p>", ""),
            ("depth overflow", "", "<div>", ""),
            ("stray less-than signs", "", "a < b <<", ""),
            ("images", "", "<img src=\"a b.png\" alt=x>", ""),
        ]

        @Test(arguments: shapes.indices)
        func sanitiseIsLinear(_ index: Int) {
            let shape = Self.shapes[index]
            let input = shape.prefix + String(repeating: shape.unit, count: Self.size / shape.unit.utf8.count) + shape.suffix
            var sanitiser = HTMLSanitiser(allowRemoteImages: false)
            let elapsed = ContinuousClock().measure {
                _ = sanitiser.sanitise(input)
                _ = sanitiser.closeAll()
            }
            #expect(elapsed < Self.ceiling, "\(shape.name): \(Self.size) bytes took \(elapsed)")
        }
    }
}
