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

/// The layout printed output uses without colour: struck-through text keeps its `~~` marks, and
/// links are numbered.
private func layOutPlain(_ markdown: String, width: Int, file: URL? = nil) -> LaidOutDocument {
    let document = MarkdownParser.parse(Data(markdown.utf8))
    let workingDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    var options = LayoutOptions(width: width, marksStrikethrough: true, documentURL: file,
                                workingDirectory: workingDirectory)
    let destinations = LinkResolver.destinations(in: document, documentURL: file, workingDirectory: workingDirectory)
    options.linkNumbers = LinkResolver.numbers(for: destinations)
    return DocumentLayout.layOut(document, options: options)
}

private func expectedPlain(_ markdown: String, contentWidth: Int, file: URL? = nil) -> String {
    let lines = layOutPlain(markdown, width: contentWidth, file: file).lines.map(\.content.plainText)
    let trimmed = lines.map { line -> String in
        var text = "  " + line
        while text.last == " " { text.removeLast() }
        return text
    }
    let destinations = LinkResolver.destinations(
        in: MarkdownParser.parse(Data(markdown.utf8)), documentURL: file,
        workingDirectory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true))
    let list = destinations.isEmpty ? "" : "\n" + PlainOutput.linkList(destinations)
    return trimmed.joined(separator: "\n") + "\n" + list
}

/// Renders with an empty environment unless one is given, so the test runner's own `NO_COLOR`
/// or `CLICOLOR_FORCE` cannot change the result.
private func render(
    _ input: Input, colour: ColourChoice = .auto, width: Int? = nil, standardInput: FileHandle = .nullDevice,
    environment: [String: String] = [:]
) async -> (output: String, status: Int32, error: String?) {
    await renderPlain(input: input, colour: colour, width: width, environment: environment,
                      standardInput: standardInput)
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
            #expect(result.output == expectedPlain(markdown, contentWidth: 78, file: url), "\(name)")
        }
    }

    @Test func widthWrapsAtTheRequestedWidth() async throws {
        let scratch = try Scratch()
        let markdown = try fixture("everything")
        let url = try scratch.file("a.md", Data(markdown.utf8))
        let result = await render(.file(url), width: 40)
        #expect(result.output == expectedPlain(markdown, contentWidth: 38, file: url))
        // Every line fits, link numbers included, except the table lines the layout flagged to
        // scroll sideways.
        #expect(result.output.contains("[1]"))
        let laid = layOutPlain(markdown, width: 38, file: url)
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

    @Test func plainOutputKeepsStrikethroughMarks() async throws {
        let scratch = try Scratch()
        let url = try scratch.file("a.md", Data("~~gone~~\n".utf8))
        let plain = await render(.file(url), colour: .never)
        #expect(plain.output == "  ~~gone~~\n")
        let coloured = await render(.file(url), colour: .always)
        #expect(coloured.output == "  \u{1B}[9mgone\u{1B}[0m\n")
    }

    @Test func clicolorForceColoursPrintedOutputUnlessNoColorIsSet() async throws {
        let scratch = try Scratch()
        let url = try scratch.file("a.md", Data("# Title\n\n~~gone~~ [site](https://example.com)\n".utf8))
        let forced = await render(.file(url), environment: ["CLICOLOR_FORCE": "1"])
        #expect(forced.output.contains("\u{1B}[1mTitle"))
        #expect(forced.output.contains("\u{1B}[9mgone"))
        #expect(forced.output.contains("\u{1B}]8;;https://example.com"))
        for environment in [["CLICOLOR_FORCE": "1", "NO_COLOR": "1"], ["CLICOLOR_FORCE": "0"], ["CLICOLOR": "1"]] {
            let result = await render(.file(url), environment: environment)
            #expect(!result.output.unicodeScalars.contains("\u{1B}"), "\(environment)")
            #expect(result.output.contains("~~gone~~"), "\(environment)")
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

    @Test func emptyStandardInputIsAUsageErrorOnlyWhenImplied() async throws {
        let implied = await render(.impliedStandardInput, standardInput: FileHandle(forReadingAtPath: "/dev/null")!)
        #expect(implied.status == 64)
        #expect(implied.output.isEmpty)
        #expect(implied.error == "mdpreview: no file given and standard input is empty\nTry 'mdpreview --help' for usage.")
        let asked = await render(.standardInput, standardInput: FileHandle(forReadingAtPath: "/dev/null")!)
        #expect(asked.status == 0)
        #expect(asked.error == nil)
        let pipe = Pipe()
        pipe.fileHandleForWriting.write(Data("# Hi".utf8))
        try pipe.fileHandleForWriting.close()
        #expect(await render(.impliedStandardInput, standardInput: pipe.fileHandleForReading).status == 0)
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
        #expect(result.error == "mdpreview: input is larger than 16 MiB")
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
                                       environment: [:], standardInput: .nullDevice, typedPath: typed)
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
        #expect(result.error == "mdpreview: file is larger than 16 MiB: \(url.path)")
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

    /// Text that must appear in the output, visible, with U+FFFD where the control was. Each
    /// marker is one payload in one place in `hostile.md`; markers 5, 7 and 12 sit in places that
    /// are not drawn (link destination, image source, fence info) or that wrap.
    private static let visibleMarkers = [
        "\u{FFFD}[31mPWN1", "\u{FFFD}]0;PWN2\u{FFFD}", "\u{FFFD}31mPWN3",
        "\u{FFFD}]8;;http://evil.example/PWN4\u{FFFD}", "\u{FFFD}31mPWN6", "\u{FFFD}31mPWN8",
        "\u{FFFD}[31mPWN9", "\u{FFFD}]0;PWN10\u{FFFD}", "\u{FFFD}]8;;http://evil.example/PWN11\u{FFFD}\\",
        "\u{FFFD}]0;PWN13\u{FFFD}", "\u{FFFD}31mPWN14", "\u{FFFD}]8;;http://evil.example/PWN15\u{FFFD}\\",
        "\u{FFFD}[31mPWN16", "\u{FFFD}]0;PWN17\u{FFFD}",
    ]

    private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        (0x00...0x1F).contains(scalar.value) || (0x7F...0x9F).contains(scalar.value)
    }

    @Test(arguments: [ColourChoice.auto, .never])
    func hostileDocumentsCarryNoControlsWithoutColour(colour: ColourChoice) async throws {
        let scratch = try Scratch()
        let markdown = try fixture("hostile")
        let url = try scratch.file("hostile.md", Data(markdown.utf8))
        let result = await render(.file(url), colour: colour)
        #expect(result.status == 0)
        for scalar in result.output.unicodeScalars where scalar != "\n" {
            #expect(!Self.isControl(scalar), "control U+\(String(scalar.value, radix: 16)) in output")
        }
        for marker in Self.visibleMarkers {
            #expect(result.output.contains(marker), "\(marker)")
        }
    }

    /// Under `always` the output holds the encoder's own escape sequences, so the check is built
    /// from what the encoder is given, not from patterns in what comes out.
    @Test func hostileDocumentsReachTheEncoderCleanAndAddNoEscapes() async throws {
        let scratch = try Scratch()
        let markdown = try fixture("hostile")
        for control in ["\u{1B}", "\u{07}", "\u{9B}", "\u{7F}"] as [Unicode.Scalar] {
            #expect(markdown.unicodeScalars.contains(control))
        }
        let url = try scratch.file("hostile.md", Data(markdown.utf8))
        let result = await render(.file(url), colour: .always)
        #expect(result.status == 0)

        // (1) Nothing hostile enters the encoder: laid-out spans hold no control, and every link
        // destination is printable ASCII.
        let laidOut = DocumentLayout.layOut(MarkdownParser.parse(Data(markdown.utf8)),
                                            options: LayoutOptions(width: 78, documentURL: url))
        var linkCount = 0
        for line in laidOut.lines {
            for span in line.content.spans {
                #expect(!span.text.unicodeScalars.contains(where: Self.isControl), "\(span.text)")
                if let link = span.style.link {
                    linkCount += 1
                    #expect(link.unicodeScalars.allSatisfy { (0x20...0x7E).contains($0.value) }, "\(link)")
                    #expect(!link.contains("evil.example"))
                }
            }
        }
        #expect(linkCount > 0)

        // (2) The output holds exactly the ESC bytes the encoder makes for those spans.
        let encoder = ANSIEncoder(usesColour: true, usesHyperlinks: true)
        let gutter = Span(text: "  ", style: .plain)
        let expected = laidOut.lines.map { line -> String in
            let shown = StyledLine(spans: [gutter] + line.content.spans).removingTrailingSpaces()
            return shown.spans.isEmpty ? "" : encoder.encode(shown)
        }.joined(separator: "\n") + "\n"
        func escapes(_ text: String) -> Int { text.unicodeScalars.filter { $0 == "\u{1B}" }.count }
        #expect(escapes(result.output) == escapes(expected))
        #expect(result.output == expected)

        // (3) The payloads are visible text, and no hyperlink goes to the attacker's address.
        for marker in Self.visibleMarkers {
            #expect(result.output.contains(marker), "\(marker)")
        }
        let openers = result.output.matches(of: /\u{1B}\]8;;([^\u{1B}]+)\u{1B}\\/)
        #expect(!openers.isEmpty)
        for opener in openers {
            #expect(!opener.1.contains("evil.example"))
            #expect(opener.1.unicodeScalars.allSatisfy { (0x20...0x7E).contains($0.value) })
        }
    }

    // MARK: Links

    @Test func plainOutputNumbersLinksAndListsThemOnce() async throws {
        let scratch = try Scratch()
        let url = try scratch.file("a.md", Data("[one](https://example.com/) and [two](https://example.com/)\n".utf8))
        let result = await render(.file(url))
        #expect(result.output == "  one[1] and two[1]\n\nLinks:\n  [1] https://example.com/\n")
        #expect(result.output.hasSuffix("\nLinks:\n  [1] https://example.com/\n"))
    }

    /// The list is printed text, not an OSC 8 hyperlink, so the terminals' 2,000-byte hyperlink
    /// limit does not apply: a longer web address is still numbered and listed in full (the
    /// viewer gives it no hyperlink).
    @Test func plainOutputListsAWebAddressLongerThanAHyperlinkMayBe() async throws {
        let scratch = try Scratch()
        let long = "https://example.com/" + String(repeating: "a", count: 2_100 - 20)
        #expect(long.utf8.count == 2_100)
        let url = try scratch.file("a.md", Data("[long](\(long)) and [mail](mailto:a@example.com?subject=Hi)\n".utf8))
        let result = await render(.file(url))
        #expect(result.output == "  long[1] and mail[2]\n\nLinks:\n  [1] \(long)\n  [2] mailto:a@example.com?subject=Hi\n")
    }

    @Test func plainOutputListsPathsAnchorsAndWebAddressesInDocumentOrder() async throws {
        let scratch = try Scratch()
        let markdown = "# Top\n\n[b](https://b.example/) ![pic](p.png) [top](#top) [b again](https://b.example/) "
            + "[mail](mailto:a@example.com) [notes](notes.md) [same](./notes.md) [up](../x.md#Part%20Two)\n"
        let url = try scratch.file("doc.md", Data(markdown.utf8))
        let folder = url.deletingLastPathComponent().absoluteURL.standardizedFileURL.path
        let parent = URL(fileURLWithPath: folder).deletingLastPathComponent().path
        let result = await render(.file(url), width: 200)
        #expect(result.output == """
              Top
              ═══

              b[1] [image: pic][2] top[3] b again[1] mail[4] notes[5] same[5] up[6]

            Links:
              [1] https://b.example/
              [2] \(folder)/p.png
              [3] #top
              [4] mailto:a@example.com
              [5] \(folder)/notes.md
              [6] \(parent)/x.md#Part Two

            """)
        #expect(!result.output.contains("file:"))
    }

    @Test func plainListShowsLocalFilesAsPaths() async throws {
        let scratch = try Scratch()
        let markdown = "[run](run.command) [app](Thing.app/x) ![photo](photo.png) [abs](file:///abs/notes.md)\n"
        let url = try scratch.file("doc.md", Data(markdown.utf8))
        let folder = url.deletingLastPathComponent().absoluteURL.standardizedFileURL.path
        let result = await render(.file(url))
        #expect(result.output == """
              run[1] app[2] [image: photo][3] abs[4]

            Links:
              [1] \(folder)/run.command
              [2] \(folder)/Thing.app/x
              [3] \(folder)/photo.png
              [4] /abs/notes.md

            """)
    }

    @Test func colouredOutputWritesOnlyWebHyperlinks() async throws {
        let scratch = try Scratch()
        let url = try scratch.file("a.md", Data("[one](https://example.com/) [two](two.md) [three](#x)\n".utf8))
        let result = await render(.file(url), colour: .always)
        #expect(result.output.matches(of: /\x{1B}\]8;;https:\/\/example.com\/\x{1B}\\/).count == 1)
        #expect(result.output.matches(of: /\x{1B}\]8;;[^\x{1B}]/).count == 1)
        #expect(!result.output.contains("file:"))
    }

    @Test func colouredOutputWritesHyperlinksAndNoList() async throws {
        let scratch = try Scratch()
        let url = try scratch.file("a.md", Data("[one](https://example.com/)\n".utf8))
        let result = await render(.file(url), colour: .always)
        #expect(result.output.contains("\u{1B}]8;;https://example.com/\u{1B}\\"))
        #expect(!result.output.contains("Links:"))
        #expect(!result.output.contains("[1]"))
    }

    @Test func aDocumentWithoutLinksHasNoList() async throws {
        let scratch = try Scratch()
        let url = try scratch.file("a.md", Data("plain [refused](javascript:x)\n".utf8))
        #expect(await render(.file(url)).output == "  plain refused\n")
    }

    @Test func plainLinkListNeutralisesControls() {
        #expect(PlainOutput.linkList(["https://a/\u{1B}[31m\u{202E}\u{9B}x", "https://b/"])
            == "Links:\n  [1] https://a/\u{FFFD}[31m\u{FFFD}\u{FFFD}x\n  [2] https://b/\n")
    }

    @Test func theEncoderExposesItsControlNeutraliser() {
        #expect(ANSIEncoder.neutralisingControls("a\u{1B}b\u{9B}c\u{7F}d\u{07}") == "a\u{FFFD}b\u{FFFD}c\u{FFFD}d\u{FFFD}")
        #expect(ANSIEncoder.neutralisingControls("plain ünï") == "plain ünï")
    }
}
