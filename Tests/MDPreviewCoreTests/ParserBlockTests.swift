import Foundation
import Testing
import CMD4C
@testable import MDPreviewCore

// MARK: - Helpers

/// Parses `markdown` and returns its blocks with every `line` set to 0, so the
/// expected values below stay independent of source positions.
private func blocks(_ markdown: String) -> [Block] {
    MarkdownParser.parse(Data(markdown.utf8)).blocks.map(\.withoutLines)
}

private extension Block {
    var withoutLines: Block {
        Block(line: 0, kind: kind, children: children.map(\.withoutLines))
    }
}

/// Builds an expected block with `line` 0.
private func block(_ kind: Block.Kind, _ children: [Block] = []) -> Block {
    Block(line: 0, kind: kind, children: children)
}

private func paragraph(_ content: Inline...) -> Block {
    block(.paragraph(content))
}

private func item(_ children: Block...) -> Block {
    block(.listItem(taskIndex: nil), children)
}

// MARK: - Headings

@Test func atxHeadings() {
    #expect(blocks("# One\n\n### Three *em*\n") == [
        block(.heading(level: 1, content: [.text("One")], headingIndex: 0)),
        block(.heading(level: 3, content: [.text("Three "), .emphasis([.text("em")])], headingIndex: 1)),
    ])
}

@Test func setextHeadings() {
    #expect(blocks("Title\n=====\n\nSub\n---\n") == [
        block(.heading(level: 1, content: [.text("Title")], headingIndex: 0)),
        block(.heading(level: 2, content: [.text("Sub")], headingIndex: 1)),
    ])
}

// MARK: - Inlines

@Test func paragraphWithInlineFormatting() {
    let markdown = "*em* **strong** ~~gone~~ `code` [link](https://example.com \"The title\")\n"
    #expect(blocks(markdown) == [
        paragraph(
            .emphasis([.text("em")]), .text(" "),
            .strong([.text("strong")]), .text(" "),
            .strikethrough([.text("gone")]), .text(" "),
            .code("code"), .text(" "),
            .link(destination: "https://example.com", title: "The title", content: [.text("link")])
        ),
    ])
}

@Test func bareURLBecomesLink() {
    #expect(blocks("See https://example.org/path now\n") == [
        paragraph(
            .text("See "),
            .link(destination: "https://example.org/path", title: nil, content: [.text("https://example.org/path")]),
            .text(" now")
        ),
    ])
}

@Test func hardAndSoftBreaks() {
    // Two trailing spaces and a trailing backslash are hard breaks; a plain
    // newline is a soft break.
    #expect(blocks("one  \ntwo\\\nthree\nfour\n") == [
        paragraph(.text("one"), .lineBreak, .text("two"), .lineBreak, .text("three"), .softBreak, .text("four")),
    ])
}

@Test func inlineHTML() {
    #expect(blocks("Press <kbd>Cmd</kbd> now\n") == [
        paragraph(.text("Press "), .html("<kbd>"), .text("Cmd"), .html("</kbd>"), .text(" now")),
    ])
}

@Test func imageAltTextIsFlattened() {
    #expect(blocks("![A *big* `cat`](cat.png \"Puss\")\n") == [
        paragraph(.image(source: "cat.png", title: "Puss", alt: "A big cat")),
    ])
}

@Test func entitiesAreDecoded() {
    #expect(blocks("Fish &amp; chips &copy; &#169; &#xA9; &bogus;\n") == [
        paragraph(.text("Fish & chips \u{A9} \u{A9} \u{A9} &bogus;")),
    ])
}

@Test func entitiesInLinkAttributesAreDecoded() {
    #expect(blocks("[x](/a?b=1&amp;c=2 \"Tom &amp; Jerry\")\n") == [
        paragraph(.link(destination: "/a?b=1&c=2", title: "Tom & Jerry", content: [.text("x")])),
    ])
}

// MARK: - Lists

@Test func tightBulletList() {
    #expect(blocks("- one\n- two\n") == [
        block(.list(ordered: false, start: 0, isTight: true), [
            item(paragraph(.text("one"))),
            item(paragraph(.text("two"))),
        ]),
    ])
}

@Test func looseBulletList() {
    #expect(blocks("* one\n\n* two\n") == [
        block(.list(ordered: false, start: 0, isTight: false), [
            item(paragraph(.text("one"))),
            item(paragraph(.text("two"))),
        ]),
    ])
}

@Test func orderedListStartingAtThree() {
    #expect(blocks("3. three\n4. four\n") == [
        block(.list(ordered: true, start: 3, isTight: true), [
            item(paragraph(.text("three"))),
            item(paragraph(.text("four"))),
        ]),
    ])
}

@Test func nestedList() {
    #expect(blocks("- outer\n  - inner\n- after\n") == [
        block(.list(ordered: false, start: 0, isTight: true), [
            item(
                paragraph(.text("outer")),
                block(.list(ordered: false, start: 0, isTight: true), [
                    item(paragraph(.text("inner"))),
                ])
            ),
            item(paragraph(.text("after"))),
        ]),
    ])
}

@Test func blockQuoteContainingList() {
    #expect(blocks("> Quote\n>\n> 1. a\n> 2. b\n") == [
        block(.blockQuote, [
            paragraph(.text("Quote")),
            block(.list(ordered: true, start: 1, isTight: true), [
                item(paragraph(.text("a"))),
                item(paragraph(.text("b"))),
            ]),
        ]),
    ])
}

// MARK: - Code

@Test func fencedCodeWithLanguage() {
    #expect(blocks("```swift\nlet x = 1\nprint(x)\n```\n") == [
        block(.codeBlock(language: "swift", text: "let x = 1\nprint(x)\n")),
    ])
}

@Test func fencedCodeWithoutLanguage() {
    #expect(blocks("~~~\nplain *text* &amp;\n~~~\n") == [
        block(.codeBlock(language: nil, text: "plain *text* &amp;\n")),
    ])
}

@Test func indentedCode() {
    #expect(blocks("Para\n\n    indented\n      more\n") == [
        paragraph(.text("Para")),
        block(.codeBlock(language: nil, text: "indented\n  more\n")),
    ])
}

// MARK: - Tables

@Test func tableWithAlignments() {
    let markdown = """
        | Left | Centre | Right |
        |:-----|:------:|------:|
        | a | `b` | c |

        """
    #expect(blocks(markdown) == [
        block(.table(alignments: [.left, .center, .right]), [
            block(.tableRow(isHeader: true), [
                block(.tableCell([.text("Left")])),
                block(.tableCell([.text("Centre")])),
                block(.tableCell([.text("Right")])),
            ]),
            block(.tableRow(isHeader: false), [
                block(.tableCell([.text("a")])),
                block(.tableCell([.code("b")])),
                block(.tableCell([.text("c")])),
            ]),
        ]),
    ])
}

// MARK: - Other blocks

@Test func thematicBreak() {
    #expect(blocks("above\n\n***\n\nbelow\n") == [
        paragraph(.text("above")),
        block(.thematicBreak),
        paragraph(.text("below")),
    ])
}

@Test func htmlBlock() {
    #expect(blocks("<details>\n<summary>More</summary>\n</details>\n") == [
        block(.html("<details>\n<summary>More</summary>\n</details>\n")),
    ])
}

// MARK: - Document

@Test func documentRecordsByteCount() {
    let markdown = "# Č\n"
    #expect(MarkdownParser.parse(Data(markdown.utf8)).byteCount == 5)
}

@Test func nullCharacterBecomesReplacementCharacter() {
    #expect(blocks("a\u{0}b\n") == [paragraph(.text("a\u{FFFD}b"))])
}

// MARK: - Plain text

@Test func plainTextFlattensInlines() {
    let content: [Inline] = [
        .text("a "), .emphasis([.strong([.text("b")])]), .softBreak,
        .code("c"), .html("<br>"), .link(destination: "u", title: nil, content: [.text(" d")]),
        .lineBreak, .image(source: "s", title: nil, alt: "e"), .strikethrough([.text("f")]),
    ]
    #expect(content.plainText == "a b c d\nef")
}

// MARK: - Builder

@Test func builderKeepsBlocksBuiltSoFarWhenParsingStops() {
    // md4c stops calling back when it aborts; the open frames must still be
    // closed into blocks rather than lost.
    let builder = ModelBuilder(source: UnsafeBufferPointer(start: nil, count: 0))
    builder.enterBlock(MD_BLOCK_DOC, nil)
    builder.enterBlock(MD_BLOCK_P, nil)
    Array("half".utf8).withUnsafeBufferPointer { builder.text(MD_TEXT_NORMAL, $0) }
    #expect(builder.finish().blocks.map(\.withoutLines) == [paragraph(.text("half"))])
}

@Test func builderDropsWrappersOfUnmodelledTypes() {
    // md4c reports these only with flags the parser does not set, so they are
    // fed to the builder directly: the contents stay, the wrappers go.
    let builder = ModelBuilder(source: UnsafeBufferPointer(start: nil, count: 0))
    builder.enterBlock(MD_BLOCK_DOC, nil)
    builder.enterBlock(MD_BLOCK_FOOTNOTE_DEF, nil)
    builder.enterBlock(MD_BLOCK_P, nil)
    Array("a ".utf8).withUnsafeBufferPointer { builder.text(MD_TEXT_NORMAL, $0) }
    builder.enterSpan(MD_SPAN_MARK, nil)
    Array("marked".utf8).withUnsafeBufferPointer { builder.text(MD_TEXT_NORMAL, $0) }
    builder.leaveSpan(MD_SPAN_MARK)
    builder.leaveBlock(MD_BLOCK_P)
    builder.leaveBlock(MD_BLOCK_FOOTNOTE_DEF)
    builder.leaveBlock(MD_BLOCK_DOC)
    #expect(builder.finish().blocks.map(\.withoutLines) == [paragraph(.text("a marked"))])
}

@Test func inlineHTMLTagAcrossTwoLinesIsOnePiece() {
    #expect(blocks("a <span\nclass=\"x\"> b\n") == [
        paragraph(.text("a "), .html("<span\nclass=\"x\">"), .text(" b")),
    ])
}

@Test func emptyLinkTitleIsNil() {
    #expect(blocks("[a](u \"\")\n") == [
        paragraph(.link(destination: "u", title: nil, content: [.text("a")])),
    ])
}

@Test(arguments: [
    ("www.example.com", "http://www.example.com"),
    ("me@example.com", "mailto:me@example.com"),
    ("<me@example.com>", "mailto:me@example.com"),
    ("mailto:me@example.com", "mailto:me@example.com"),
    ("https://example.com/a", "https://example.com/a"),
    ("<https://example.com/a>", "https://example.com/a"),
])
func autolinkDestinationsHaveASchemeOnce(markdown: String, destination: String) {
    // md4c itself adds `http://` to a www. autolink and `mailto:` to an
    // e-mail autolink; the builder must keep that and add nothing more.
    let text = markdown.trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
    #expect(blocks(markdown + "\n") == [
        paragraph(.link(destination: destination, title: nil, content: [.text(text)])),
    ])
}

@Test func explicitLinkDestinationIsKeptAsWritten() {
    #expect(blocks("[site](www.example.com) [mail](me@example.com)\n") == [
        paragraph(
            .link(destination: "www.example.com", title: nil, content: [.text("site")]),
            .text(" "),
            .link(destination: "me@example.com", title: nil, content: [.text("mail")])
        ),
    ])
}

@Test func inputTooLargeForTheParserGivesAnEmptyDocument() {
    let data = Data("# Heading\n\n- [ ] task\n".utf8)
    let document = MarkdownParser.parse(data, maximumParsedByteCount: data.count - 1)
    #expect(document.blocks.isEmpty)
    #expect(document.tasks.isEmpty)
    #expect(document.byteCount == data.count)
    #expect(MarkdownParser.parse(data, maximumParsedByteCount: data.count).blocks.count == 2)
}

@Test func sizeLimitIsMeasuredAfterTheByteOrderMark() {
    let data = Data([0xEF, 0xBB, 0xBF] + Array("text\n".utf8))
    #expect(MarkdownParser.parse(data, maximumParsedByteCount: 5).blocks.count == 1)
    #expect(MarkdownParser.parse(data, maximumParsedByteCount: 4).blocks.isEmpty)
}

@Test func parserSizeLimitIsMd4cSizeType() {
    #expect(MarkdownParser.maximumParsedByteCount == Int(UInt32.max))
}
