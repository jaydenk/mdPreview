import Foundation
import Testing
import CMD4C
@testable import MDPreviewCore

// MARK: - Helpers

private func lineIndex(_ text: String) -> LineIndex {
    Array(text.utf8).withUnsafeBufferPointer { LineIndex($0) }
}

private func parse(_ markdown: String) -> Document {
    MarkdownParser.parse(Data(markdown.utf8))
}

/// Every block in document order (a block before its children), written as
/// `name@line`, so a whole tree's lines can be compared in one list.
private func outline(_ blocks: [Block]) -> [String] {
    blocks.flatMap { block in
        ["\(block.kind.name)@\(block.line)"] + outline(block.children)
    }
}

private extension Block.Kind {
    var name: String {
        switch self {
        case .heading: "heading"
        case .paragraph: "paragraph"
        case .list: "list"
        case .listItem: "listItem"
        case .blockQuote: "blockQuote"
        case .codeBlock: "codeBlock"
        case .table: "table"
        case .tableRow: "tableRow"
        case .tableCell: "tableCell"
        case .thematicBreak: "thematicBreak"
        case .html: "html"
        }
    }
}

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "md", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

// MARK: - LineIndex

@Test func lineIndexWithTrailingNewline() {
    let index = lineIndex("ab\ncd\n")
    #expect(index.line(atOffset: 0) == 1)  // line start
    #expect(index.line(atOffset: 1) == 1)  // mid-line
    #expect(index.line(atOffset: 2) == 1)  // on the \n
    #expect(index.line(atOffset: 3) == 2)  // next line start
    #expect(index.line(atOffset: 5) == 2)  // on the final \n
    #expect(index.line(atOffset: 6) == 2)  // end of file
    #expect(index.lineCount == 2)
    #expect(index.lineRange(containing: 1) == 0..<2)
    #expect(index.lineRange(containing: 2) == 0..<2)
    #expect(index.lineRange(containing: 4) == 3..<5)
    #expect(index.lineRange(containing: 6) == 3..<5)
}

@Test func lineIndexWithoutTrailingNewline() {
    let index = lineIndex("ab\ncd")
    #expect(index.line(atOffset: 4) == 2)
    #expect(index.line(atOffset: 5) == 2)  // end of file
    #expect(index.lineCount == 2)
    #expect(index.lineRange(containing: 5) == 3..<5)
}

@Test func lineIndexWithCRLF() {
    let index = lineIndex("ab\r\ncd\r\n")
    #expect(index.line(atOffset: 2) == 1)  // the \r
    #expect(index.line(atOffset: 3) == 1)  // the \n
    #expect(index.line(atOffset: 4) == 2)
    #expect(index.line(atOffset: 8) == 2)  // end of file
    #expect(index.lineRange(containing: 0) == 0..<2)
    #expect(index.lineRange(containing: 3) == 0..<2)
    #expect(index.lineRange(containing: 4) == 4..<6)
}

@Test func lineIndexWithLoneCRAndBlankLines() {
    // A lone \r ends a line, as it does for CommonMark and md4c.
    let index = lineIndex("a\rb\n\nc")
    #expect(index.line(atOffset: 2) == 2)
    #expect(index.line(atOffset: 4) == 3)  // the blank line
    #expect(index.lineRange(containing: 4) == 4..<4)
    #expect(index.line(atOffset: 5) == 4)
    #expect(index.lineCount == 4)
}

@Test func lineIndexOfEmptyInput() {
    let index = lineIndex("")
    #expect(index.line(atOffset: 0) == 1)
    #expect(index.lineRange(containing: 0) == 0..<0)
    #expect(index.lineCount == 1)
}

// MARK: - Block lines

@Test func blockLinesInFixture() throws {
    let document = MarkdownParser.parse(try fixture("positions"))
    #expect(outline(document.blocks) == [
        "heading@1",
        "paragraph@3",
        "list@6",
        "listItem@6", "paragraph@6",
        "list@7",
        "listItem@7", "paragraph@7",
        "listItem@8", "paragraph@8",
        "listItem@9", "paragraph@9",
        "blockQuote@11", "paragraph@11",
        "table@13",
        "tableRow@13", "tableCell@13", "tableCell@13",
        "tableRow@15", "tableCell@15", "tableCell@15",
        "tableRow@16", "tableCell@16", "tableCell@16",
        "codeBlock@18",  // with a language: the opening fence
        "codeBlock@22",  // without a language: the opening fence
        "codeBlock@26",  // indented
        "paragraph@30",  // after a blank-line gap
    ])
}

@Test func fencedCodeStartingWithBlankLines() {
    #expect(outline(parse("para\n\n```\n\n\ncode\n```\n").blocks) == ["paragraph@1", "codeBlock@3"])
}

@Test func blocksThatBeginWithAFenceTakeItsLine() {
    #expect(outline(parse("text\n\n> ```\n> code\n> ```\n").blocks) == [
        "paragraph@1", "blockQuote@3", "codeBlock@3",
    ])
}

@Test func emptyTaskItemTakesTheLineOfItsMark() {
    #expect(outline(parse("text\n\n- [ ]\n- [x] done\n").blocks) == [
        "paragraph@1", "list@3", "listItem@3", "listItem@4", "paragraph@4",
    ])
}

@Test func blocksWithoutTextAreApproximated() {
    // Thematic breaks carry no text, so each takes one line past the later of
    // the last text seen and its previous sibling. The true lines here are
    // 3 and 5; the approximation gives 2 and 3. The last line of the file caps it.
    #expect(outline(parse("text\n\n---\n\n***\n").blocks) == ["paragraph@1", "thematicBreak@2", "thematicBreak@3"])
    #expect(outline(parse("text\n***").blocks) == ["paragraph@1", "thematicBreak@2"])
    #expect(outline(parse("***\n").blocks) == ["thematicBreak@1"])
}

/// An approximated line counts for what follows, also inside a list or quote opened after it: a page
/// whose lines go down is refused by the Mac app's page.
@Test func anApproximatedLineIsNotFollowedByAnEarlierOne() {
    // The images have no alternative text, so nothing in them gives a line.
    #expect(outline(parse("Intro\n\n![](a.png)\n\n![](b.png)\n\n- ![](c.png)\n\nLast words\n").blocks) == [
        "paragraph@1", "paragraph@2", "paragraph@3", "list@4", "listItem@4", "paragraph@4", "paragraph@9",
    ])
    #expect(outline(parse("# Notes\n\n***\n\n***\n\n> ***\n\nLast words\n").blocks) == [
        "heading@1", "thematicBreak@2", "thematicBreak@3", "blockQuote@4", "thematicBreak@4", "paragraph@9",
    ])
}

/// Lines never go down in document order, whatever the document: random mixes of the pieces that
/// give no line of their own with ones that do. The seed is fixed, so a failure repeats.
@Test func linesNeverDecrease() {
    let lines = [
        "", "", "text", "# Heading", "#", "***", "- ", "- item", "  - nested", "1. ", "> ", "> quoted", "> #", "> - ",
        "> ***", "- ***", "- #", "![](a.png)", "- ![](a.png)", "> ![](a.png)", "- [ ] task", "- [ ]", "```", "    code",
        "| a | b |", "|---|---|", "| | |", "<div>", "</div>",
    ]
    var state: UInt64 = 0x0002_0001
    func random(_ bound: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((state >> 33) % UInt64(bound))
    }
    func preorder(_ blocks: [Block]) -> [Int] { blocks.flatMap { [$0.line] + preorder($0.children) } }
    var failures: [String] = []
    for _ in 0..<5_000 {
        let markdown = (0..<(2 + random(9))).map { _ in lines[random(lines.count)] + "\n" }.joined()
        let document = parse(markdown)
        let found = preorder(document.blocks)
        let headings = document.headings.map(\.line)
        if zip(found, found.dropFirst()).contains(where: >) || zip(headings, headings.dropFirst()).contains(where: >)
            || found.contains(where: { $0 < 1 })
        {
            failures.append("\(markdown.debugDescription): \(found)")
        }
    }
    #expect(failures.isEmpty, "\(failures.count) documents, such as \(failures.min { $0.count < $1.count } ?? "")")
}

@Test func crlfLines() {
    #expect(outline(parse("# A\r\n\r\ntext\r\n").blocks) == ["heading@1", "paragraph@3"])
}

// MARK: - Headings

@Test func headingsOutline() {
    let document = parse("# A\n\ntext\n\n## B\n\n# A\n")
    #expect(document.headings == [
        Heading(index: 0, level: 1, text: "A", anchor: "a", line: 1, ownTasks: 0..<0, rolledUpTasks: 0..<0),
        Heading(index: 1, level: 2, text: "B", anchor: "b", line: 5, ownTasks: 0..<0, rolledUpTasks: 0..<0),
        Heading(index: 2, level: 1, text: "A", anchor: "a-1", line: 7, ownTasks: 0..<0, rolledUpTasks: 0..<0),
    ])
}

@Test func headingTextIsPlain() {
    let document = parse("## *Styled* `code` [link](x)\n")
    #expect(document.headings.map(\.text) == ["Styled code link"])
    #expect(document.headings.map(\.anchor) == ["styled-code-link"])
}

@Test func documentWithoutHeadings() {
    #expect(parse("just text\n").headings.isEmpty)
}

@Test(arguments: [
    ("Hello, World!", "hello-world"),
    ("Task 1: Parser", "task-1-parser"),
    ("snake_case & kebab-case", "snake_case--kebab-case"),
    ("Čaj 茶", "čaj-茶"),
])
func anchorRule(text: String, anchor: String) {
    #expect(parse("# \(text)\n").headings.map(\.anchor) == [anchor])
}

@Test func punctuationOnlyHeadingsGetUniqueAnchors() {
    #expect(parse("# !!!\n\n# ???\n\n# ...\n").headings.map(\.anchor) == ["", "-1", "-2"])
}

@Test func lineIndexHintNeverChangesTheAnswer() {
    let text = "a\n\nbc\r\nd\re\n"
    let index = lineIndex(text)
    for offset in -1...(text.utf8.count + 1) {
        for hint in -1...(index.lineCount + 2) {
            #expect(index.line(atOffset: offset, near: hint) == index.line(atOffset: offset), "offset \(offset), hint \(hint)")
        }
    }
}

@Test func fenceInfoWithEscapesOrEntitiesGivesTheFenceLine() {
    // md4c copies such an info string into its own buffer, outside the source.
    #expect(outline(parse("text\n\n```c\\+\ncode\n```\n").blocks) == ["paragraph@1", "codeBlock@3"])
    #expect(outline(parse("text\n\n```c&amp;\ncode\n```\n").blocks) == ["paragraph@1", "codeBlock@3"])
}

@Test func containerTakesTheLineOfAFirstChildWithoutText() {
    #expect(outline(parse("> ***\n> text\n").blocks) == ["blockQuote@1", "thematicBreak@1", "paragraph@2"])
}

@Test func emptyTableCellsShareTheirRowsLine() {
    let markdown = "| a | b | c |\n|---|---|---|\n| 1 |\n| 1 | 2 | 3 |\n"
    #expect(outline(parse(markdown).blocks) == [
        "table@1",
        "tableRow@1", "tableCell@1", "tableCell@1", "tableCell@1",
        "tableRow@3", "tableCell@3", "tableCell@3", "tableCell@3",
        "tableRow@4", "tableCell@4", "tableCell@4", "tableCell@4",
    ])
}

@Test func detachedBuilderNoLongerReadsTheSource() {
    let bytes = Array("one\ntwo\nthree\n".utf8)
    bytes.withUnsafeBufferPointer { source in
        let lineThree = UnsafeBufferPointer(rebasing: source[8..<13])
        func build(detaching: Bool) -> [String] {
            let builder = ModelBuilder(source: source)
            if detaching {
                builder.detachSource()
            }
            builder.enterBlock(MD_BLOCK_DOC, nil)
            builder.enterBlock(MD_BLOCK_P, nil)
            builder.text(MD_TEXT_NORMAL, lineThree)
            return outline(builder.finish().blocks)
        }
        #expect(build(detaching: false) == ["paragraph@3"])
        // Detached, the pointer counts as outside the source: no line from it.
        #expect(build(detaching: true) == ["paragraph@1"])
    }
}

@Test func suffixSearchSkipsSlotsTakenByLiteralHeadings() {
    #expect(parse("# a\n# a-1\n# a\n").headings.map(\.anchor) == ["a", "a-1", "a-2"])
    #expect(parse("# a-1\n# a\n# a\n# a\n").headings.map(\.anchor) == ["a-1", "a", "a-2", "a-3"])
}

@Test func manyIdenticalHeadingsGetAnchorsInLinearTime() {
    let data = Data(String(repeating: "# Same\n", count: 50_000).utf8)
    var document: Document?
    let elapsed = ContinuousClock().measure { document = MarkdownParser.parse(data) }
    #expect(elapsed < .seconds(2), "took \(elapsed)")
    #expect(document?.headings.last?.anchor == "same-49999")
}
