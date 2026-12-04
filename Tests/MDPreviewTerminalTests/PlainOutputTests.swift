import Foundation
import MDPreviewCore
import Testing
@testable import MDPreviewTerminal

/// A temporary folder that is removed when the test ends.
private struct Scratch: ~Copyable {
    let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mdpreview-plain-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    func file(_ name: String, _ contents: Data) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try contents.write(to: url)
        return url
    }
}

private func expectedPlain(_ markdown: String, contentWidth: Int) -> String {
    let lines = snapshot(markdown, width: contentWidth).split(separator: "\n", omittingEmptySubsequences: false)
    let trimmed = lines.map { line -> String in
        var text = "  " + line
        while text.last == " " { text.removeLast() }
        return text
    }
    return trimmed.joined(separator: "\n") + "\n"
}

private func render(
    _ input: Input, colour: ColourChoice = .auto, width: Int? = nil, standardInput: FileHandle = .nullDevice
) async -> (output: String, status: Int32, error: String?) {
    await renderPlain(input: input, colour: colour, width: width, standardInput: standardInput)
}

@Suite("PlainOutput")
struct PlainOutputTests {
    @Test func fixtureRendersAtTheDefaultWidthWithAGutter() async throws {
        let scratch = try Scratch()
        for name in fixtureNames {
            let markdown = try fixture(name)
            let url = try scratch.file("\(name).md", Data(markdown.utf8))
            let result = await render(.file(url))
            #expect(result.status == 0, "\(name)")
            #expect(result.error == nil, "\(name)")
            #expect(result.output == expectedPlain(markdown, contentWidth: 78), "\(name)")
        }
    }

    @Test func widthWrapsAtTheRequestedWidth() async throws {
        let scratch = try Scratch()
        let markdown = try fixture("everything")
        let url = try scratch.file("a.md", Data(markdown.utf8))
        let result = await render(.file(url), width: 40)
        #expect(result.output == expectedPlain(markdown, contentWidth: 38))
        // Every line fits, except the table lines the layout flagged to scroll sideways.
        let laid = layOut(markdown, width: 38)
        let lines = result.output.components(separatedBy: "\n")
        for (line, rendered) in zip(lines, laid.lines) where !rendered.scrollsSideways {
            #expect(line.displayWidth <= 40, "\(line)")
        }
    }

    @Test func aTinyWidthStillRenders() async throws {
        let scratch = try Scratch()
        let url = try scratch.file("a.md", Data("hello world".utf8))
        let result = await render(.file(url), width: 1)
        #expect(result.status == 0)
        #expect(result.output == expectedPlain("hello world", contentWidth: 1))
    }

    @Test func tablesTooWideKeepTheirFullWidth() async throws {
        let scratch = try Scratch()
        let markdown = "| a very long heading indeed | another quite long heading |\n| --- | --- |\n| x | y |\n"
        let url = try scratch.file("t.md", Data(markdown.utf8))
        let result = await render(.file(url), width: 20)
        let widest = result.output.components(separatedBy: "\n").map { $0.count }.max() ?? 0
        #expect(widest > 20)
        #expect(result.output.contains("another quite long heading"))
    }

    @Test func autoAndNeverProduceNoEscapes() async throws {
        let scratch = try Scratch()
        let markdown = try fixture("everything") + "\n```swift\nlet x = 1\n```\n[link](https://example.com)\n"
        let url = try scratch.file("a.md", Data(markdown.utf8))
        for choice in [ColourChoice.auto, .never] {
            let result = await render(.file(url), colour: choice)
            #expect(!result.output.isEmpty)
            #expect(!result.output.unicodeScalars.contains("\u{1B}"), "\(choice)")
        }
    }

    @Test func alwaysProducesColourAndHyperlinks() async throws {
        let scratch = try Scratch()
        let markdown = "# Title\n\n[site](https://example.com)\n\n```swift\nlet x = \"hi\"\n```\n"
        let url = try scratch.file("a.md", Data(markdown.utf8))
        let result = await render(.file(url), colour: .always)
        #expect(result.output.contains("\u{1B}[1"))
        #expect(result.output.contains("\u{1B}]8;;https://example.com"))
        // `let` is a keyword (magenta) and the string is green, so the code is coloured by token.
        #expect(result.output.contains("\u{1B}[0;35mlet"))
        #expect(result.output.contains("\u{1B}[32m"))
        // Every line ends reset, with no trailing spaces before the reset.
        for line in result.output.components(separatedBy: "\n") {
            #expect(!line.hasSuffix(" \u{1B}[0m"), "\(line)")
            #expect(line != "\u{1B}[0m", "an empty line is empty")
        }
    }

    @Test func aBlockWithAnUnknownLanguageIsPrintedPlain() async throws {
        let scratch = try Scratch()
        let url = try scratch.file("a.md", Data("```nonesuchlang\nlet x = 1\n```\n".utf8))
        let result = await render(.file(url), colour: .always)
        #expect(result.status == 0)
        #expect(result.output.contains("let x = 1"))
    }

    @Test func standardInputRendersTheHeading() async throws {
        let pipe = Pipe()
        pipe.fileHandleForWriting.write(Data("# Hi".utf8))
        try pipe.fileHandleForWriting.close()
        let result = await render(.standardInput, standardInput: pipe.fileHandleForReading)
        #expect(result.status == 0)
        #expect(result.output == expectedPlain("# Hi", contentWidth: 78))
        #expect(result.output.contains("Hi"))
    }

    @Test func standardInputOverTheLimitIsRefused() async throws {
        let scratch = try Scratch()
        let url = try scratch.file("big", Data())
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(DocumentLoader.maximumByteCount) + 1)
        try handle.close()
        let result = await render(.standardInput, standardInput: try FileHandle(forReadingFrom: url))
        #expect(result.status == 66)
        #expect(result.output.isEmpty)
        #expect(result.error == "mdpreview: input is larger than 16 MB")
    }

    @Test func aMissingFileIsReportedWithThePathAsTyped() async {
        let url = URL(fileURLWithPath: "no-such-folder/missing.md")
        let result = await render(.file(url))
        #expect(result.status == 66)
        #expect(result.output.isEmpty)
        #expect(result.error == "mdpreview: no such file: no-such-folder/missing.md")
    }

    @Test func theErrorKeepsThePathExactlyAsTyped() async throws {
        let scratch = try Scratch()
        let typed = scratch.directory.path + "/"
        let result = await renderPlain(input: .file(URL(fileURLWithPath: typed)), colour: .auto, width: nil,
                                       standardInput: .nullDevice, typedPath: typed)
        #expect(result.error == "mdpreview: not a file: \(typed)")
    }

    @Test func theTypedPathIsFoundAmongTheArguments() {
        let url = URL(fileURLWithPath: "d/")
        #expect(typedPath(for: url, in: ["--width", "5", "d/"]) == "d/")
        #expect(typedPath(for: URL(fileURLWithPath: "a.md"), in: ["a.md"]) == "a.md")
        #expect(typedPath(for: URL(fileURLWithPath: "x"), in: ["--color=always"]) == "x")
    }

    @Test func standardInputThatCannotBeReadFails() async throws {
        let scratch = try Scratch()
        let descriptor = open(scratch.directory.path, O_RDONLY)
        #expect(descriptor >= 0)
        let directory = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let result = await render(.standardInput, standardInput: directory)
        #expect(result.status == 66)
        #expect(result.output.isEmpty)
        #expect(result.error == "mdpreview: cannot read input")
    }

    @Test func aDirectoryIsNotAFile() async throws {
        let scratch = try Scratch()
        let result = await render(.file(scratch.directory))
        #expect(result.status == 66)
        #expect(result.output.isEmpty)
        #expect(result.error == "mdpreview: not a file: \(scratch.directory.path)")
    }

    @Test(.disabled(if: getuid() == 0, "root can read any file")) func anUnreadableFileIsReported() async throws {
        let scratch = try Scratch()
        let url = try scratch.file("secret.md", Data("# x".utf8))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        let result = await render(.file(url))
        #expect(result.status == 66)
        #expect(result.output.isEmpty)
        #expect(result.error == "mdpreview: cannot read: \(url.path)")
    }

    @Test func aFileOverTheLimitIsReported() async throws {
        let scratch = try Scratch()
        let url = try scratch.file("big.md", Data())
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(DocumentLoader.maximumByteCount) + 1)
        try handle.close()
        let result = await render(.file(url))
        #expect(result.status == 66)
        #expect(result.output.isEmpty)
        #expect(result.error == "mdpreview: file is larger than 16 MB: \(url.path)")
    }

    @Test func invalidUTF8StillRenders() async throws {
        let scratch = try Scratch()
        let bytes = Data([0x23, 0x20, 0x48, 0x69, 0xFF, 0xFE, 0x0A, 0x0A, 0x61, 0x80, 0x62])
        let url = try scratch.file("bad.md", bytes)
        let result = await render(.file(url))
        #expect(result.status == 0)
        #expect(result.output == expectedPlain("# Hi\u{FFFD}\u{FFFD}\n\na\u{FFFD}b", contentWidth: 78))
    }

    @Test func anEmptyDocumentPrintsNothing() async throws {
        let scratch = try Scratch()
        let url = try scratch.file("empty.md", Data())
        let result = await render(.file(url))
        #expect(result.status == 0)
        #expect(result.output.isEmpty)
    }

    // MARK: Writing

    @Test func writingToAClosedPipeIsReaderGone() throws {
        let previous = signal(SIGPIPE, SIG_IGN)
        defer { signal(SIGPIPE, previous) }
        var descriptors: [Int32] = [0, 0]
        #expect(pipe(&descriptors) == 0)
        close(descriptors[0])
        defer { close(descriptors[1]) }
        // Larger than a pipe buffer, so the write cannot complete before noticing the closure.
        let text = String(repeating: "line of text\n", count: 100_000)
        #expect(PlainOutput.write(text, to: descriptors[1]) == .readerGone)
    }

    @Test func writingToAnOpenPipeDeliversEverything() throws {
        var descriptors: [Int32] = [0, 0]
        #expect(pipe(&descriptors) == 0)
        let reader = FileHandle(fileDescriptor: descriptors[0], closeOnDealloc: true)
        let text = "hello\nworld\n"
        #expect(PlainOutput.write(text, to: descriptors[1]) == .complete)
        close(descriptors[1])
        #expect(String(decoding: reader.readDataToEndOfFile(), as: UTF8.self) == text)
    }

    @Test func anyOtherWriteFailureIsFailed() {
        // Writing to a descriptor opened read-only fails with EBADF.
        let descriptor = open("/dev/null", O_RDONLY)
        defer { close(descriptor) }
        #expect(PlainOutput.write("text", to: descriptor) == .failed)
    }

    @Test func aNonBlockingPipeIsWaitedOnNotTruncated() async throws {
        var descriptors: [Int32] = [0, 0]
        #expect(pipe(&descriptors) == 0)
        _ = fcntl(descriptors[1], F_SETFL, fcntl(descriptors[1], F_GETFL) | O_NONBLOCK)
        let reader = FileHandle(fileDescriptor: descriptors[0], closeOnDealloc: true)
        let text = String(repeating: "0123456789\n", count: 50_000)
        let drained = Task.detached { reader.readDataToEndOfFile() }
        let outcome = PlainOutput.write(text, to: descriptors[1])
        close(descriptors[1])
        #expect(outcome == .complete)
        #expect(await drained.value.count == text.utf8.count)
    }

    // MARK: Hostile content

    private static let hostileControls: [Unicode.Scalar] = ["\u{1B}", "\u{07}", "\u{9B}", "\u{9C}", "\u{7F}"]

    @Test(arguments: [ColourChoice.auto, .never, .always])
    func hostileDocumentsCarryNoControls(colour: ColourChoice) async throws {
        let scratch = try Scratch()
        let markdown = try fixture("hostile")
        for control in Self.hostileControls {
            #expect(markdown.unicodeScalars.contains(control), "fixture lacks U+\(String(control.value, radix: 16))")
        }
        let url = try scratch.file("hostile.md", Data(markdown.utf8))
        let result = await render(.file(url), colour: colour)
        #expect(result.status == 0)

        var text = result.output
        if colour == .always {
            // Remove the encoder's own sequences, checking each hyperlink destination first.
            let openers = text.matches(of: /\u{1B}\]8;;([^\u{1B}]+)\u{1B}\\/)
            #expect(!openers.isEmpty)
            for opener in openers {
                #expect(opener.1.unicodeScalars.allSatisfy { (0x20...0x7E).contains($0.value) }, "\(opener.1)")
            }
            text.replace(/\u{1B}\]8;;[^\u{1B}]*\u{1B}\\/, with: "")
            text.replace(/\u{1B}\[[0-9;]*m/, with: "")
        }
        for scalar in text.unicodeScalars where scalar != "\n" {
            #expect(!(0x00...0x1F).contains(scalar.value) && !(0x7F...0x9F).contains(scalar.value),
                    "control U+\(String(scalar.value, radix: 16)) in output")
        }
        #expect(text.contains("Heading"))
    }

    @Test func theEncoderExposesItsControlNeutraliser() {
        #expect(ANSIEncoder.neutralisingControls("a\u{1B}b\u{9B}c\u{7F}d\u{07}") == "a\u{FFFD}b\u{FFFD}c\u{FFFD}d\u{FFFD}")
        #expect(ANSIEncoder.neutralisingControls("plain ünï") == "plain ünï")
    }
}
