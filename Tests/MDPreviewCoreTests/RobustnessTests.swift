import Foundation
import Testing
@testable import MDPreviewCore

// MARK: - Helpers

private func parse(_ bytes: [UInt8]) -> Document {
    MarkdownParser.parse(Data(bytes))
}

private func parse(_ markdown: String) -> Document {
    parse(Array(markdown.utf8))
}

private let byteOrderMark: [UInt8] = [0xEF, 0xBB, 0xBF]

/// Every block in document order, a block before its children.
private func flatten(_ blocks: [Block]) -> [Block] {
    blocks.flatMap { [$0] + flatten($0.children) }
}

/// The blocks with every `line` set to 0, to compare shapes only.
private func withoutLines(_ blocks: [Block]) -> [Block] {
    blocks.map { Block(line: 0, kind: $0.kind, children: withoutLines($0.children)) }
}

/// Every inline text of the document, joined, to look for characters.
private func allText(_ document: Document) -> String {
    flatten(document.blocks).map { block -> String in
        switch block.kind {
        case .paragraph(let content), .heading(_, let content, _), .tableCell(let content):
            content.plainText
        case .codeBlock(_, let text), .html(let text):
            text
        default:
            ""
        }
    }.joined()
}

/// The properties every parse must have, whatever the input. Returns a
/// description of each violation, so callers can say which input broke it.
private func invariantViolations(of document: Document, in bytes: [UInt8]) -> [String] {
    var violations: [String] = []
    let lineIndex = bytes.withUnsafeBufferPointer { LineIndex($0) }
    for task in document.tasks {
        let offset = task.markOffset
        guard offset >= 1, offset + 1 < bytes.count else {
            violations.append("task \(task.index): mark offset \(offset) outside \(bytes.count) bytes")
            continue
        }
        let mark = bytes[offset]
        if bytes[offset - 1] != UInt8(ascii: "[") || bytes[offset + 1] != UInt8(ascii: "]") {
            violations.append("task \(task.index): bytes around offset \(offset) are \(Array(bytes[(offset - 1)...(offset + 1)]))")
        }
        let checked = mark == UInt8(ascii: "x") || mark == UInt8(ascii: "X")
        if !(checked || mark == UInt8(ascii: " ")) || checked != task.isChecked {
            violations.append("task \(task.index): mark byte \(mark) disagrees with isChecked \(task.isChecked)")
        }
        if lineIndex.line(atOffset: offset) != task.line {
            violations.append("task \(task.index): line \(task.line), mark is on \(lineIndex.line(atOffset: offset))")
        }
    }
    if document.stops.count != document.headings.count + document.tasks.count {
        violations.append("\(document.stops.count) stops for \(document.headings.count) headings and \(document.tasks.count) tasks")
    }
    let lines = flatten(document.blocks).map(\.line)
    if zip(lines, lines.dropFirst()).contains(where: { $0 > $1 }) {
        violations.append("block lines decrease: \(lines)")
    }
    return violations
}

private func fixtureURLs() throws -> [URL] {
    let directory = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    return names.filter { $0.hasSuffix(".md") }.sorted().map { directory.appendingPathComponent($0) }
}

/// SplitMix64: a small, fixed-seed generator, so every run mutates the same way.
private struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

// MARK: - Byte-order mark

@Test func byteOrderMarkIsSkippedButCounted() throws {
    let bytes = byteOrderMark + Array("- [ ] a\n".utf8)
    let document = parse(bytes)
    try #require(document.tasks.count == 1)
    #expect(document.tasks[0].markOffset == 6)
    #expect(document.tasks[0].line == 1)
    #expect(document.tasks[0].lineText == "- [ ] a")
    #expect(document.blocks.first?.line == 1)
    #expect(document.byteCount == 11)
    #expect(invariantViolations(of: document, in: bytes).isEmpty)
}

@Test func byteOrderMarkDoesNotHideAHeading() {
    // md4c would read the mark as text and the line as a paragraph.
    let document = parse(byteOrderMark + Array("# Title\n\ntext\n".utf8))
    #expect(document.headings.map(\.text) == ["Title"])
    #expect(document.headings.map(\.line) == [1])
    #expect(flatten(document.blocks).map(\.line) == [1, 3])
}

@Test func byteOrderMarkAlone() {
    let document = parse(byteOrderMark)
    #expect(document.blocks.isEmpty)
    #expect(document.byteCount == 3)
    #expect(document.isValidUTF8)
}

// MARK: - Line endings

@Test func crlfDocumentMatchesItsLFTwin() throws {
    let lf = "# Plan\n\n- [ ] one\n- [x] two\n\n> quoted\n\n```\ncode\n```\n\n| a | b |\n|---|---|\n| 1 | 2 |\n"
    let crlf = lf.replacingOccurrences(of: "\n", with: "\r\n")
    let lfDocument = parse(lf)
    let crlfDocument = parse(crlf)
    #expect(withoutLines(crlfDocument.blocks) == withoutLines(lfDocument.blocks))
    #expect(flatten(crlfDocument.blocks).map(\.line) == flatten(lfDocument.blocks).map(\.line))
    try #require(crlfDocument.tasks.count == 2)
    #expect(crlfDocument.tasks.map(\.line) == lfDocument.tasks.map(\.line))
    #expect(invariantViolations(of: crlfDocument, in: Array(crlf.utf8)).isEmpty)
}

// MARK: - Invalid UTF-8

@Test func invalidBytesMidParagraph() {
    let bytes = Array("before ".utf8) + [0xFF, 0xFE] + Array(" after\n".utf8)
    let document = parse(bytes)
    #expect(!document.isValidUTF8)
    #expect(allText(document).contains("\u{FFFD}"))
    #expect(allText(document).hasPrefix("before "))
    #expect(allText(document).hasSuffix(" after"))
}

@Test func truncatedSequenceAtEndOfFile() {
    // The first two bytes of the three-byte "€" (E2 82 AC).
    let bytes = Array("price ".utf8) + [0xE2, 0x82]
    let document = parse(bytes)
    #expect(!document.isValidUTF8)
    #expect(allText(document) == "price \u{FFFD}")
}

@Test func validInputIsValidUTF8() {
    #expect(parse("# Čaj 茶\n\n- [x] done 🎉\n").isValidUTF8)
    #expect(parse("").isValidUTF8)
}

// MARK: - Unusual input that must not trap

@Test(arguments: [
    ("empty", ""),
    ("whitespace only", "   \n\t\n  \n"),
    ("lone carriage return", "\r"),
    ("unterminated fence", "```swift\nlet x = 1\n"),
    ("ragged table", "| a | b |\n|---|---|\n| 1 |\n| 1 | 2 | 3 |\n|\n"),
    ("NUL byte", "a\u{0}b\n- [ ] c\u{0}\n"),
])
func unusualInputParses(name: String, markdown: String) {
    let bytes = Array(markdown.utf8)
    let document = parse(bytes)
    #expect(document.byteCount == bytes.count)
    #expect(invariantViolations(of: document, in: bytes).isEmpty, "\(name)")
}

@Test func veryLongSingleLine() {
    let bytes = [UInt8](repeating: UInt8(ascii: "a"), count: 200_000)
    let document = parse(bytes)
    #expect(document.blocks.count == 1)
    #expect(allText(document).utf8.count == 200_000)
}

@Test func listsNestedOneHundredDeep() {
    var markdown = ""
    for depth in 0..<100 {
        markdown += String(repeating: "  ", count: depth) + "- [ ] level \(depth)\n"
    }
    let bytes = Array(markdown.utf8)
    let document = parse(bytes)
    #expect(document.tasks.count == 100)
    #expect(invariantViolations(of: document, in: bytes).isEmpty)
}

@Test func tenThousandBlockQuoteMarkers() {
    let bytes = Array((String(repeating: ">", count: 10_000) + " deep\n").utf8)
    let document = parse(bytes)
    #expect(allText(document) == "deep")
    #expect(invariantViolations(of: document, in: bytes).isEmpty)
}

/// The deepest nesting of blocks in `blocks`.
private func blockDepth(_ blocks: [Block]) -> Int {
    blocks.map { 1 + blockDepth($0.children) }.max() ?? 0
}

/// The deepest nesting of inlines in `inlines`.
private func inlineDepth(_ inlines: [Inline]) -> Int {
    inlines.map { inline -> Int in
        switch inline {
        case .emphasis(let content), .strong(let content), .strikethrough(let content), .link(_, _, let content):
            1 + inlineDepth(content)
        default:
            1
        }
    }.max() ?? 0
}

@Test func blockNestingIsCappedAndContentKept() throws {
    let document = parse(String(repeating: "> ", count: 10_000) + "- [ ] deep\n")
    // 256 quotes and the paragraph; the list and item are past the cap.
    #expect(blockDepth(document.blocks) == ModelBuilder.maximumDepth + 1)
    #expect(allText(document) == "deep")
    try #require(document.tasks.count == 1)
    #expect(document.tasks[0].lineText.hasSuffix("- [ ] deep"))
    // The task is past the cap, so no block refers to it, but it is still a stop.
    #expect(document.stops.contains(.task(0)))
    let bytes = Array((String(repeating: "> ", count: 10_000) + "- [ ] deep\n").utf8)
    #expect(invariantViolations(of: document, in: bytes).isEmpty)
}

@Test(arguments: [
    String(repeating: "*", count: 3_000) + "a" + String(repeating: "*", count: 3_000),
    String(repeating: "~~*", count: 1_000) + "x" + String(repeating: "*~~", count: 1_000),
    String(repeating: "[", count: 2_000) + "x" + String(repeating: "](u)", count: 2_000),
])
func spanNestingIsCappedAndContentKept(markdown: String) throws {
    let document = parse(markdown + "\n")
    try #require(document.blocks.count == 1)
    guard case .paragraph(let content) = document.blocks[0].kind else {
        Issue.record("expected a paragraph")
        return
    }
    // The innermost text adds one level below the deepest span.
    #expect(inlineDepth(content) <= ModelBuilder.maximumDepth + 1)
    #expect(content.plainText.contains("a") || content.plainText.contains("x"))
}

// MARK: - Fixtures

@Test func fixturesSatisfyTheInvariants() throws {
    let urls = try fixtureURLs()
    #expect(urls.count >= 5)
    for url in urls {
        let bytes = Array(try Data(contentsOf: url))
        let violations = invariantViolations(of: parse(bytes), in: bytes)
        #expect(violations.isEmpty, "\(url.lastPathComponent): \(violations)")
    }
}

@Test func parsingAFixtureTwiceGivesEqualDocuments() throws {
    for url in try fixtureURLs() {
        let bytes = Array(try Data(contentsOf: url))
        #expect(parse(bytes) == parse(bytes), "\(url.lastPathComponent)")
    }
}

/// `bytes` with every line ending, LF or CRLF, made CRLF.
private func withCRLF(_ bytes: [UInt8]) -> [UInt8] {
    var result: [UInt8] = []
    result.reserveCapacity(bytes.count + bytes.count / 16)
    for (index, byte) in bytes.enumerated() {
        if byte == UInt8(ascii: "\n"), index == 0 || bytes[index - 1] != UInt8(ascii: "\r") {
            result.append(UInt8(ascii: "\r"))
        }
        result.append(byte)
    }
    return result
}

@Test(arguments: [(false, true), (true, false), (true, true)])
func fixturesWithAByteOrderMarkOrCRLFSatisfyTheInvariants(byteOrderMark addMark: Bool, crlf: Bool) throws {
    for url in try fixtureURLs() {
        var bytes = Array(try Data(contentsOf: url))
        if crlf { bytes = withCRLF(bytes) }
        if addMark { bytes = byteOrderMark + bytes }
        let original = parse(Array(try Data(contentsOf: url)))
        let document = parse(bytes)
        let violations = invariantViolations(of: document, in: bytes)
        #expect(violations.isEmpty, "\(url.lastPathComponent): \(violations)")
        #expect(document.tasks.count == original.tasks.count, "\(url.lastPathComponent)")
        #expect(document.headings.count == original.headings.count, "\(url.lastPathComponent)")
    }
}

@Test func mutatedFixturesSatisfyTheInvariants() throws {
    var generator = SplitMix64(state: 0x6D64_5072_6576_6965)
    for url in try fixtureURLs() {
        let original = Array(try Data(contentsOf: url))
        for _ in 0..<500 {
            var bytes = original
            let position = Int.random(in: 0...bytes.count, using: &generator)
            let byte = UInt8.random(in: 0...255, using: &generator)
            switch (Int.random(in: 0..<3, using: &generator), position < bytes.count) {
            case (0, true): bytes[position] = byte
            case (1, true): bytes.remove(at: position)
            default: bytes.insert(byte, at: position)
            }
            let violations = invariantViolations(of: parse(bytes), in: bytes)
            if !violations.isEmpty {
                Issue.record("\(url.lastPathComponent) mutated at \(position) with \(byte): \(violations)")
                return
            }
        }
    }
}

// MARK: - Local corpus

private let corpusPath = ProcessInfo.processInfo.environment["MDPREVIEW_CORPUS"]

/// Parses every Markdown file under the directory named by `MDPREVIEW_CORPUS`.
/// Prints only failures and a final count; never writes.
@Test(.enabled(if: corpusPath != nil, "set MDPREVIEW_CORPUS to a directory to run"))
func corpusFilesSatisfyTheInvariants() throws {
    let root = URL(fileURLWithPath: try #require(corpusPath), isDirectory: true)
    let skippedDirectories: Set<String> = ["node_modules", ".git", ".build"]
    let maximumSize = 5 * 1024 * 1024
    let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey]
    let enumerator = try #require(FileManager.default.enumerator(
        at: root, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }
    ))
    let clock = ContinuousClock()
    let start = clock.now
    var count = 0
    var failures = 0
    for case let url as URL in enumerator {
        guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
        if values.isDirectory == true {
            if skippedDirectories.contains(url.lastPathComponent) {
                enumerator.skipDescendants()
            }
            continue
        }
        guard values.isRegularFile == true, url.pathExtension.lowercased() == "md",
              (values.fileSize ?? 0) <= maximumSize,
              let data = try? Data(contentsOf: url)
        else { continue }
        count += 1
        let bytes = Array(data)
        let violations = invariantViolations(of: parse(bytes), in: bytes)
        if !violations.isEmpty {
            failures += 1
            print("corpus failure: \(url.path): \(violations)")
        }
    }
    print("corpus: \(count) files parsed in \(clock.now - start), \(failures) failures")
    #expect(failures == 0)
}

// MARK: - Speed

/// A document of `lineCount` lines mixing headings, paragraphs and task
/// lists, with a table every 50 lines and a fenced code block every 30.
private func generatedDocument(lineCount: Int) -> Data {
    var lines: [String] = []
    lines.reserveCapacity(lineCount + 10)
    while lines.count < lineCount {
        let n = lines.count
        if n % 50 == 0 {
            lines += ["", "| Name | Count | Note |", "|:-----|------:|------|", "| a | 1 | *x* |", "| b | 2 | `y` |", ""]
        } else if n % 30 == 0 {
            lines += ["```swift", "let value = \(n)", "print(value)", "```"]
        } else if n % 20 == 0 {
            lines += ["", "## Section \(n / 20)", ""]
        } else if n % 7 < 3 {
            lines.append("- [\(n % 2 == 0 ? "x" : " ")] Task number \(n) with **bold** and a [link](https://example.com/\(n))")
        } else {
            lines.append("Paragraph text on line \(n), with *emphasis* and `code` and &amp; an entity.")
        }
    }
    return Data(lines.joined(separator: "\n").utf8)
}

/// The fastest of five parses of `data`, in seconds. The best run is the one
/// least disturbed by whatever else the machine is doing.
private func fastestParse(_ data: Data) -> Double {
    let clock = ContinuousClock()
    var best = Duration.seconds(1_000)
    for _ in 0..<5 {
        let elapsed = clock.measure { _ = MarkdownParser.parse(data) }
        best = min(best, elapsed)
    }
    return Double(best.components.seconds) + Double(best.components.attoseconds) / 1e18
}

@Suite(.serialized) struct ParseSpeed {
    @Test func sixThousandLinesParseQuickly() {
        let seconds = fastestParse(generatedDocument(lineCount: 6_000))
        // About 0.06 s idle in a debug build; the limit leaves eight times that.
        #expect(seconds < 0.5, "took \(seconds) s")
    }

    @Test func quadruplingTheSizeKeepsTheTimeLinear() {
        // A 4x step against a threshold of 10, as below.
        let small = fastestParse(generatedDocument(lineCount: 6_000))
        let large = fastestParse(generatedDocument(lineCount: 24_000))
        #expect(large / small < 10, "6,000 lines: \(small) s, 24,000 lines: \(large) s")
    }

    @Test func longCodeBlockAndParagraphParseInLinearTime() {
        // One code block and one paragraph, each growing with the input.
        func document(_ lines: Int) -> Data {
            Data(("```\n" + String(repeating: "code line\n", count: lines) + "```\n\n"
                + String(repeating: "paragraph line\n", count: lines)).utf8)
        }
        // A 4x step against a threshold of 10: linear growth gives about 4 and
        // quadratic about 16, leaving a wide margin for noise either way.
        let small = fastestParse(document(20_000))
        let large = fastestParse(document(80_000))
        #expect(large / small < 10, "20,000 lines: \(small) s, 80,000 lines: \(large) s")
    }
}
