import Foundation
import Testing
@testable import MDPreviewCore

// MARK: - Helpers

private func parse(_ markdown: String) -> Document {
    MarkdownParser.parse(Data(markdown.utf8))
}

/// Checks that `task.markOffset` points at the mark between `[` and `]` in
/// `markdown`, and that the mark agrees with `task.isChecked`.
private func expectMark(of task: TaskItem, in markdown: String, sourceLocation: SourceLocation = #_sourceLocation) {
    let bytes = Array(markdown.utf8)
    let offset = task.markOffset
    guard offset >= 1, offset + 1 < bytes.count else {
        Issue.record("mark offset \(offset) is outside the source", sourceLocation: sourceLocation)
        return
    }
    #expect(bytes[offset - 1] == UInt8(ascii: "["), sourceLocation: sourceLocation)
    #expect(bytes[offset + 1] == UInt8(ascii: "]"), sourceLocation: sourceLocation)
    let mark = bytes[offset]
    if task.isChecked {
        #expect(mark == UInt8(ascii: "x") || mark == UInt8(ascii: "X"), sourceLocation: sourceLocation)
    } else {
        #expect(mark == UInt8(ascii: " "), sourceLocation: sourceLocation)
    }
}

/// The `taskIndex` of every list item, in document order.
private func listItemTaskIndices(_ blocks: [Block]) -> [Int?] {
    blocks.flatMap { block -> [Int?] in
        var result: [Int?] = []
        if case .listItem(let taskIndex) = block.kind {
            result.append(taskIndex)
        }
        return result + listItemTaskIndices(block.children)
    }
}

// MARK: - Recognised tasks

@Test(arguments: [
    ("- [ ]", false),
    ("- [ ] dash", false),
    ("* [x] star", true),
    ("+ [X] plus", true),
    ("1. [ ] ordered with a dot", false),
    ("2) [x] ordered with a parenthesis", true),
])
func singleTaskIsRecognised(markdown: String, isChecked: Bool) throws {
    let source = markdown + "\n"
    let document = parse(source)
    try #require(document.tasks.count == 1)
    let task = document.tasks[0]
    #expect(task.index == 0)
    #expect(task.isChecked == isChecked)
    #expect(task.line == 1)
    #expect(task.lineText == markdown)
    #expect(task.headingIndex == nil)
    expectMark(of: task, in: source)
    #expect(listItemTaskIndices(document.blocks) == [0])
}

@Test func nestedTasksAreRecognised() throws {
    let source = "- [ ] outer\n  - [x] middle\n    - [ ] inner\n"
    let document = parse(source)
    try #require(document.tasks.count == 3)
    #expect(document.tasks.map(\.isChecked) == [false, true, false])
    #expect(document.tasks.map(\.line) == [1, 2, 3])
    #expect(document.tasks.map(\.lineText) == ["- [ ] outer", "  - [x] middle", "    - [ ] inner"])
    #expect(document.tasks.map(\.index) == [0, 1, 2])
    for task in document.tasks {
        expectMark(of: task, in: source)
    }
    #expect(listItemTaskIndices(document.blocks) == [0, 1, 2])
}

@Test func taskInsideBlockQuoteIsRecognised() throws {
    let source = "> - [x] quoted\n"
    let document = parse(source)
    try #require(document.tasks.count == 1)
    #expect(document.tasks[0].isChecked)
    #expect(document.tasks[0].lineText == "> - [x] quoted")
    expectMark(of: document.tasks[0], in: source)
}

@Test func taskInsideBlockQuoteInsideListIsRecognised() throws {
    let source = "- item\n\n  > - [ ] deep\n"
    let document = parse(source)
    try #require(document.tasks.count == 1)
    #expect(!document.tasks[0].isChecked)
    #expect(document.tasks[0].line == 3)
    #expect(document.tasks[0].lineText == "  > - [ ] deep")
    expectMark(of: document.tasks[0], in: source)
    #expect(listItemTaskIndices(document.blocks) == [nil, 0])
}

@Test func laterBracketsOnTheLineDoNotChangeTheState() throws {
    let source = "- [ ] see [x] later\n"
    let document = parse(source)
    try #require(document.tasks.count == 1)
    #expect(!document.tasks[0].isChecked)
    #expect(document.tasks[0].markOffset == 3)
    expectMark(of: document.tasks[0], in: source)
}

@Test func markOffsetCountsBytesNotCharacters() throws {
    let source = "naïve café\n\n- [x] après\n"
    let document = parse(source)
    try #require(document.tasks.count == 1)
    #expect(document.tasks[0].markOffset == 17)
    #expect(document.tasks[0].line == 3)
    #expect(document.tasks[0].lineText == "- [x] après")
    expectMark(of: document.tasks[0], in: source)
}

@Test func taskReferenceCarriesIndexStateAndText() {
    let document = parse("- [ ] a\n- [x] b\n")
    #expect(document.tasks[1].reference == TaskReference(index: 1, isChecked: true, line: 2, lineText: "- [x] b"))
}

// MARK: - Not tasks

@Test(arguments: [
    "```\n- [ ] fenced\n```\n",
    "    - [ ] indented code\n",
    "`- [ ]` inline code\n",
    "- [x](http://example.com)\n",
    "- [] no space\n",
    "[ ] not a list item\n",
])
func lookalikeIsNotATask(markdown: String) {
    let document = parse(markdown)
    #expect(document.tasks.isEmpty)
    #expect(document.stops.isEmpty)
    #expect(listItemTaskIndices(document.blocks).allSatisfy { $0 == nil })
}

// MARK: - Line text

@Test func lineTextExcludesCarriageReturn() throws {
    let source = "- [ ] first\r\n- [x] second\r\n"
    let document = parse(source)
    try #require(document.tasks.count == 2)
    #expect(document.tasks.map(\.lineText) == ["- [ ] first", "- [x] second"])
    #expect(document.tasks.map(\.line) == [1, 2])
    for task in document.tasks {
        expectMark(of: task, in: source)
    }
}

// MARK: - Sections

private let sectionsFixture = """
    - [ ] p0
    # A
    - [x] a0
    ## A1
    - [ ] a1
    - [x] a2
    ## A2
    # B
    - [ ] b0

    """

@Test func tasksAreAssignedToSections() throws {
    let document = parse(sectionsFixture)
    try #require(document.tasks.count == 5)
    try #require(document.headings.count == 4)
    let a = document.headings[0], a1 = document.headings[1], a2 = document.headings[2], b = document.headings[3]

    #expect(document.preambleTasks == 0..<1)
    #expect(a.ownTasks == 1..<2)
    #expect(a.rolledUpTasks == 1..<4)
    #expect(a1.ownTasks == 2..<4)
    #expect(a1.rolledUpTasks == 2..<4)
    #expect(a2.ownTasks == 4..<4)
    #expect(a2.rolledUpTasks == 4..<4)
    #expect(b.ownTasks == 4..<5)
    #expect(b.rolledUpTasks == 4..<5)
    #expect(document.tasks.map(\.headingIndex) == [nil, 0, 1, 1, 3])
    #expect(document.tasks[2].headingIndex == 1)
    #expect(listItemTaskIndices(document.blocks) == Array(0..<document.tasks.count))

    let sectionProgress = document.progress(in: a.rolledUpTasks)
    #expect(sectionProgress.done == 2)
    #expect(sectionProgress.total == 3)
    let progress = document.progress
    #expect(progress.done == 2)
    #expect(progress.total == 5)
}

@Test func progressIgnoresIndicesOutsideTheTasks() {
    let document = parse(sectionsFixture)
    // Tasks 3 and 4 exist (one checked); 5 to 9 do not.
    #expect(document.progress(in: 3..<10) == (done: 1, total: 2))
    #expect(document.progress(in: 7..<10) == (done: 0, total: 0))
    #expect(parse("text\n").progress(in: 0..<3) == (done: 0, total: 0))
}

@Test func stopsInterleaveHeadingsAndTasks() {
    let document = parse(sectionsFixture)
    #expect(document.stops == [
        .task(0), .heading(0), .task(1), .heading(1), .task(2), .task(3), .heading(2), .heading(3), .task(4),
    ])
}

@Test func headingsWithTheSameTextOwnOnlyTheirOwnTasks() throws {
    let document = parse("# Same\n- [ ] one\n# Same\n- [x] two\n- [ ] three\n")
    try #require(document.headings.count == 2)
    #expect(document.headings[0].ownTasks == 0..<1)
    #expect(document.headings[0].rolledUpTasks == 0..<1)
    #expect(document.headings[1].ownTasks == 1..<3)
    #expect(document.headings[1].rolledUpTasks == 1..<3)
    #expect(document.tasks.map(\.headingIndex) == [0, 1, 1])
}

@Test func documentWithoutHeadingsHasOnlyPreambleTasks() {
    let document = parse("- [ ] a\n- [x] b\n- [ ] c\n")
    #expect(document.headings.isEmpty)
    #expect(document.tasks.map(\.headingIndex) == [nil, nil, nil])
    #expect(document.preambleTasks == 0..<3)
    #expect(document.stops == [.task(0), .task(1), .task(2)])
    #expect(document.progress.done == 1)
    #expect(document.progress.total == 3)
}

@Test func documentWithoutTasksHasEmptyRanges() {
    let document = parse("intro\n# A\n## B\n")
    #expect(document.tasks.isEmpty)
    #expect(document.preambleTasks == 0..<0)
    #expect(document.headings.map(\.ownTasks) == [0..<0, 0..<0])
    #expect(document.headings.map(\.rolledUpTasks) == [0..<0, 0..<0])
    #expect(document.stops == [.heading(0), .heading(1)])
    #expect(document.progress.done == 0)
    #expect(document.progress.total == 0)
}
