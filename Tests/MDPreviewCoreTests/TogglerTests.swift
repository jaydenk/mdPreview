import Darwin
import Foundation
import Testing
@testable import MDPreviewCore

// MARK: - Helpers

private let space = UInt8(ascii: " ")
private let lowerX = UInt8(ascii: "x")
private let upperX = UInt8(ascii: "X")

/// Fails unless `before` and `after` have the same length and differ at exactly
/// one byte, at `offset`, which changed from `from` to `to`.
private func assertSingleByteDifference(
    before: Data, after: Data, at offset: Int, from: UInt8, to: UInt8,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    let before = Array(before), after = Array(after)
    guard before.count == after.count else {
        Issue.record("length changed from \(before.count) to \(after.count)", sourceLocation: sourceLocation)
        return
    }
    let differences = before.indices.filter { before[$0] != after[$0] }
    guard differences == [offset] else {
        Issue.record("expected a difference only at \(offset), found \(differences)", sourceLocation: sourceLocation)
        return
    }
    #expect(before[offset] == from, sourceLocation: sourceLocation)
    #expect(after[offset] == to, sourceLocation: sourceLocation)
}

private func write(_ bytes: Data, to url: URL) throws {
    try bytes.write(to: url)
}

private func write(_ text: String, to url: URL) throws {
    try write(Data(text.utf8), to: url)
}

/// The reference a viewer would hold after displaying `bytes`.
private func reference(_ index: Int, in bytes: Data, sourceLocation: SourceLocation = #_sourceLocation) throws
    -> TaskReference
{
    let tasks = MarkdownParser.parse(bytes).tasks
    try #require(tasks.indices.contains(index), sourceLocation: sourceLocation)
    return tasks[index].reference
}

private func reference(_ index: Int, in text: String, sourceLocation: SourceLocation = #_sourceLocation) throws
    -> TaskReference
{
    try reference(index, in: Data(text.utf8), sourceLocation: sourceLocation)
}

/// Replaces the file at `url` by writing `text` to a sibling and renaming it over
/// `url`, the way many editors save. Records an issue rather than throwing so it
/// can run inside `beforeWrite`.
private func replaceByRename(_ url: URL, with text: String, sourceLocation: SourceLocation = #_sourceLocation) {
    let sibling = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".tmp")
    #expect(FileManager.default.createFile(atPath: sibling.path, contents: Data(text.utf8)), sourceLocation: sourceLocation)
    #expect(rename(sibling.path, url.path) == 0, sourceLocation: sourceLocation)
}

/// Appends bytes to the file in place, keeping its inode. Records an issue
/// rather than throwing so it can run inside `beforeWrite`.
private func append(_ text: String, to url: URL, sourceLocation: SourceLocation = #_sourceLocation) {
    let descriptor = open(url.path, O_WRONLY | O_APPEND)
    #expect(descriptor >= 0, sourceLocation: sourceLocation)
    defer { close(descriptor) }
    let bytes = Array(text.utf8)
    #expect(Darwin.write(descriptor, bytes, bytes.count) == bytes.count, sourceLocation: sourceLocation)
}

private func inode(of url: URL) throws -> UInt64 {
    try FileIdentity(path: url.path).inode
}

// MARK: - Ticking and unticking

@Suite struct TogglerTests {
    @Test(arguments: [
        ("- [ ] a\n", space, lowerX, true),
        ("- [x] a\n", lowerX, space, false),
        ("- [X] a\n", upperX, space, false),
    ])
    func flipsTheMarkAndReturnsTheNewState(text: String, from: UInt8, to: UInt8, newState: Bool) throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("a.md")
            try write(text, to: url)
            let before = try Data(contentsOf: url)

            let result = try TaskToggler.toggle(try reference(0, in: text), at: url)

            #expect(result.isChecked == newState)
            #expect(result.identity == (try FileIdentity(path: url.path)))
            assertSingleByteDifference(before: before, after: try Data(contentsOf: url), at: 3, from: from, to: to)
        }
    }

    /// Each list form the parser recognises, as the last task in a 50-task file.
    /// `markOffset` is the offset of the last task's mark within `form`, and
    /// `oldMark` is the byte expected there before the tick.
    @Test(arguments: [
        ("- [ ] dash", 3, space),
        ("* [x] star", 3, lowerX),
        ("+ [X] plus", 3, upperX),
        ("1. [ ] ordered with a dot", 4, space),
        ("2) [x] ordered with a parenthesis", 4, lowerX),
        ("- [ ] outer\n  - [x] middle\n    - [ ] inner", 34, space),
        ("> - [x] quoted", 5, lowerX),
        ("- item\n\n  > - [ ] deep", 15, space),
        ("- [ ] see [x] later", 3, space),
    ])
    func ticksTheLastTaskInALongFile(form: String, markOffset: Int, oldMark: UInt8) throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("long.md")
            let formTaskCount = MarkdownParser.parse(Data(form.utf8)).tasks.count
            let filler = (0..<(50 - formTaskCount)).map { "- [ ] filler \($0)\n" }.joined() + "\n"
            let text = filler + form + "\n"
            try write(text, to: url)
            let before = try Data(contentsOf: url)
            let task = try reference(49, in: before)
            try #require(MarkdownParser.parse(before).tasks.count == 50)
            let isChecked = oldMark != space
            #expect(task.isChecked == isChecked)

            let result = try TaskToggler.toggle(task, at: url)

            #expect(result.isChecked == !isChecked)
            assertSingleByteDifference(
                before: before, after: try Data(contentsOf: url), at: filler.utf8.count + markOffset,
                from: oldMark, to: isChecked ? space : lowerX)
        }
    }

    @Test func ticksInACRLFFile() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("crlf.md")
            let text = "- [ ] first\r\n- [x] second\r\n"
            try write(text, to: url)
            let before = try Data(contentsOf: url)

            #expect(try TaskToggler.toggle(try reference(1, in: text), at: url).isChecked == false)

            assertSingleByteDifference(before: before, after: try Data(contentsOf: url), at: 16, from: lowerX, to: space)
        }
    }

    @Test
    func ticksInAFileWithAByteOrderMark() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("bom.md")
            let bytes = Data([0xEF, 0xBB, 0xBF]) + Data("- [ ] a\n".utf8)
            try write(bytes, to: url)

            #expect(try TaskToggler.toggle(try reference(0, in: bytes), at: url).isChecked == true)

            assertSingleByteDifference(before: bytes, after: try Data(contentsOf: url), at: 6, from: space, to: lowerX)
        }
    }

    /// A nested task indented with a tab, and a task whose text holds tabs.
    /// `markOffset` is the offset of task `index`'s mark.
    @Test(arguments: [
        ("- [ ] parent\n\t- [ ] child\n", 1, 17),
        ("- [ ] a\tb\t\tc\n", 0, 3),
        ("- [ ] parent\n\t- [ ] child\twith\ttabs\n", 1, 17),
    ])
    func ticksWithTabs(text: String, index: Int, markOffset: Int) throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("tabs.md")
            try write(text, to: url)
            let before = try Data(contentsOf: url)

            #expect(try TaskToggler.toggle(try reference(index, in: text), at: url).isChecked == true)

            assertSingleByteDifference(
                before: before, after: try Data(contentsOf: url), at: markOffset, from: space, to: lowerX)
        }
    }

    @Test func ticksAfterMultiByteText() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("accents.md")
            let text = "naïve café\n\n- [x] après\n"
            try write(text, to: url)
            let before = try Data(contentsOf: url)

            #expect(try TaskToggler.toggle(try reference(0, in: text), at: url).isChecked == false)

            assertSingleByteDifference(before: before, after: try Data(contentsOf: url), at: 17, from: lowerX, to: space)
        }
    }

    // MARK: - What a tick preserves

    @Test func preservesTheInode() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("a.md")
            try write("- [ ] a\n", to: url)
            let before = try inode(of: url)

            try TaskToggler.toggle(try reference(0, in: "- [ ] a\n"), at: url)

            #expect(try inode(of: url) == before)
        }
    }

    @Test func preservesPermissions() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("a.md")
            try write("- [ ] a\n", to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)

            try TaskToggler.toggle(try reference(0, in: "- [ ] a\n"), at: url)

            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o640)
        }
    }

    @Test func preservesExtendedAttributes() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("a.md")
            try write("- [ ] a\n", to: url)
            let name = "com.example.mdpreview.test"
            let value = Array("kept".utf8)
            try #require(setxattr(url.path, name, value, value.count, 0, 0) == 0)

            try TaskToggler.toggle(try reference(0, in: "- [ ] a\n"), at: url)

            var buffer = [UInt8](repeating: 0, count: 64)
            let count = getxattr(url.path, name, &buffer, buffer.count, 0, 0)
            try #require(count >= 0)
            #expect(Array(buffer[0..<count]) == value)
        }
    }

    @Test func editsTheTargetOfASymlinkAndKeepsTheLink() throws {
        try withTempDirectory { directory in
            let target = directory.appendingPathComponent("target.md")
            let link = directory.appendingPathComponent("link.md")
            try write("- [ ] a\n", to: target)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            let before = try Data(contentsOf: target)

            try TaskToggler.toggle(try reference(0, in: "- [ ] a\n"), at: link)

            let attributes = try FileManager.default.attributesOfItem(atPath: link.path)
            #expect((attributes[.type] as? FileAttributeType) == .typeSymbolicLink)
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == target.path)
            assertSingleByteDifference(before: before, after: try Data(contentsOf: target), at: 3, from: space, to: lowerX)
        }
    }

    // MARK: - Refused because the file is not what the caller saw

    /// The file on disk, and the reference the caller holds from an earlier look.
    @Test(arguments: [
        ("- [ ] a\n", TaskReference(index: 0, isChecked: false, line: 1, lineText: "- [ ] b")),
        ("- [ ] a\n", TaskReference(index: 0, isChecked: true, line: 1, lineText: "- [ ] a")),
        ("- [ ] a\n", TaskReference(index: 1, isChecked: false, line: 2, lineText: "- [ ] a")),
        // A line was inserted above: index 0 now holds different text.
        ("- [ ] new\n- [ ] a\n- [ ] b\n", TaskReference(index: 0, isChecked: false, line: 1, lineText: "- [ ] a")),
        // The task's text moved to index 1; index 0 holds something else.
        ("- [ ] b\n- [ ] a\n", TaskReference(index: 0, isChecked: false, line: 1, lineText: "- [ ] a")),
        // A paragraph was inserted above: same index, state and text, different line.
        ("intro\n\n- [ ] a\n", TaskReference(index: 0, isChecked: false, line: 1, lineText: "- [ ] a")),
    ])
    func staleReferenceIsRefusedAndTheFileUntouched(text: String, task: TaskReference) throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("a.md")
            try write(text, to: url)
            let before = try Data(contentsOf: url)

            #expect(throws: ToggleError.fileChanged) { try TaskToggler.toggle(task, at: url) }

            #expect(try Data(contentsOf: url) == before)
        }
    }

    /// Two identical task lines, and the reader clicks the second. Another program
    /// then inserts an identical task and a blank line above. Index 1 now holds the
    /// same text and state, but it is the line the reader did not click.
    @Test func identicalTaskInsertedAboveDuplicatesIsRefused() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("a.md")
            let task = try reference(1, in: "- [ ] a\n- [ ] a\n")
            let text = "- [ ] a\n\n- [ ] a\n- [ ] a\n"
            try write(text, to: url)
            let now = try reference(1, in: text)
            try #require(now.index == task.index && now.isChecked == task.isChecked && now.lineText == task.lineText)
            try #require(now.line == 3 && task.line == 2)

            #expect(throws: ToggleError.fileChanged) { try TaskToggler.toggle(task, at: url) }

            #expect(try Data(contentsOf: url) == Data(text.utf8))
        }
    }

    @Test func appendBeforeTheWriteIsRefused() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("a.md")
            try write("- [ ] a\n", to: url)
            let task = try reference(0, in: "- [ ] a\n")

            #expect(throws: ToggleError.fileChanged) {
                try TaskToggler.toggle(task, at: url, beforeWrite: { append("b", to: url) })
            }

            #expect(try Data(contentsOf: url) == Data("- [ ] a\nb".utf8))
        }
    }

    @Test func sameSizeEditBeforeTheWriteIsRefused() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("a.md")
            try write("- [ ] a\n- [ ] b\n", to: url)
            let task = try reference(0, in: "- [ ] a\n- [ ] b\n")

            // Another program ticks the second task in place: same inode, same length.
            #expect(throws: ToggleError.fileChanged) {
                try TaskToggler.toggle(task, at: url, beforeWrite: { overwriteInPlace("x", at: 11, in: url) })
            }

            #expect(try Data(contentsOf: url) == Data("- [ ] a\n- [x] b\n".utf8))
        }
    }

    @Test func sameSizeEditThatRestoresTheModificationTimeIsRefused() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("a.md")
            try write("- [ ] a\n- [ ] b\n", to: url)
            let task = try reference(0, in: "- [ ] a\n- [ ] b\n")
            let original = try FileIdentity(path: url.path)

            #expect(throws: ToggleError.fileChanged) {
                try TaskToggler.toggle(task, at: url, beforeWrite: {
                    overwriteInPlace("x", at: 11, in: url, keepingModificationTime: true)
                })
            }

            #expect(try Data(contentsOf: url) == Data("- [ ] a\n- [x] b\n".utf8))
            // The edit really did hide itself from size, inode and modification time.
            let edited = try FileIdentity(path: url.path)
            #expect(edited.inode == original.inode)
            #expect(edited.size == original.size)
            #expect(edited.modifiedSeconds == original.modifiedSeconds)
            #expect(edited.modifiedNanoseconds == original.modifiedNanoseconds)
        }
    }

    /// A change the identity check cannot see, such as one inside a timestamp
    /// granule on a coarse volume, is simulated by editing after that check. The
    /// re-read of the bytes around the mark must still refuse the tick.
    @Test(arguments: [
        ("x", 3, "- [x] a\n- [ ] b\n"),  // someone else ticked the same task
        ("(", 2, "- ( ] a\n- [ ] b\n"),  // the brackets are gone
        (")", 4, "- [ ) a\n- [ ] b\n"),
    ])
    func editAfterTheIdentityCheckIsRefused(replacement: String, offset: Int, expected: String) throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("a.md")
            try write("- [ ] a\n- [ ] b\n", to: url)
            let task = try reference(0, in: "- [ ] a\n- [ ] b\n")

            #expect(throws: ToggleError.fileChanged) {
                try TaskToggler.toggle(task, at: url, beforeWrite: {}, afterIdentityCheck: {
                    overwriteInPlace(replacement, at: offset, in: url, keepingModificationTime: true)
                })
            }

            #expect(try Data(contentsOf: url) == Data(expected.utf8))
        }
    }

    @Test func replaceByRenameBeforeTheWriteIsRefused() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("a.md")
            let original = directory.appendingPathComponent("original.md")
            try write("- [ ] a\n", to: url)
            // A second name for the original inode, to show it is not written either.
            try #require(link(url.path, original.path) == 0)
            let task = try reference(0, in: "- [ ] a\n")

            #expect(throws: ToggleError.fileChanged) {
                try TaskToggler.toggle(task, at: url, beforeWrite: { replaceByRename(url, with: "- [ ] b\n") })
            }

            #expect(try Data(contentsOf: url) == Data("- [ ] b\n".utf8))
            #expect(try Data(contentsOf: original) == Data("- [ ] a\n".utf8))
        }
    }

    @Test func tickAfterAnEarlierReplaceByRenameWithTheSameContentSucceeds() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("a.md")
            let text = "- [ ] a\n"
            try write(text, to: url)
            let task = try reference(0, in: text)
            let oldInode = try inode(of: url)

            replaceByRename(url, with: text)
            let newInode = try inode(of: url)
            try #require(newInode != oldInode)
            let before = try Data(contentsOf: url)

            #expect(try TaskToggler.toggle(task, at: url).isChecked == true)

            #expect(try inode(of: url) == newInode)
            assertSingleByteDifference(before: before, after: try Data(contentsOf: url), at: 3, from: space, to: lowerX)
        }
    }

    // MARK: - Refused because of the file itself

    @Test func deletedPathIsMissing() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("a.md")
            let task = TaskReference(index: 0, isChecked: false, line: 1, lineText: "- [ ] a")
            #expect(throws: ToggleError.fileMissing) { try TaskToggler.toggle(task, at: url) }
        }
    }

    @Test(.disabled(if: geteuid() == 0, "root bypasses file permissions"))
    func readOnlyFileIsNotWritable() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("a.md")
            try write("- [ ] a\n", to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
            let task = try reference(0, in: "- [ ] a\n")

            #expect(throws: ToggleError.notWritable) { try TaskToggler.toggle(task, at: url) }

            #expect(try Data(contentsOf: url) == Data("- [ ] a\n".utf8))
        }
    }

    @Test func directoryIsNotAFile() throws {
        try withTempDirectory { directory in
            let task = TaskReference(index: 0, isChecked: false, line: 1, lineText: "- [ ] a")
            #expect(throws: ToggleError.notAFile) { try TaskToggler.toggle(task, at: directory) }
        }
    }

    @Test func fifoIsNotAFileAndDoesNotHang() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("pipe.md")
            try #require(mkfifo(url.path, 0o600) == 0)
            let task = TaskReference(index: 0, isChecked: false, line: 1, lineText: "- [ ] a")
            // Reading a FIFO with no data blocks, so it must be refused before any read.
            let outcome = resultWithin(seconds: 10) {
                Result { () throws(ToggleError) in try TaskToggler.toggle(task, at: url) }
            }
            let result = try #require(outcome, "ticking a FIFO did not return within 10 seconds")
            #expect(throws: ToggleError.notAFile) { try result.get() }
        }
    }

    @Test func characterDeviceIsNotAFile() throws {
        let task = TaskReference(index: 0, isChecked: false, line: 1, lineText: "- [ ] a")
        let outcome = resultWithin(seconds: 10) {
            Result { () throws(ToggleError) in try TaskToggler.toggle(task, at: URL(fileURLWithPath: "/dev/null")) }
        }
        let result = try #require(outcome, "ticking a device did not return within 10 seconds")
        #expect(throws: ToggleError.notAFile) { try result.get() }
    }

    /// The tools only tick files the loader accepted, so a file over the loader's
    /// limit has changed since it was shown. It is refused before it is read.
    @Test func fileOverTheLoaderLimitIsRefused() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("big.md")
            try write("- [ ] a\n", to: url)
            let task = try reference(0, in: "- [ ] a\n")
            // Sparse: the rest of the file reads as zeros but no blocks are written.
            let descriptor = open(url.path, O_WRONLY)
            try #require(descriptor >= 0)
            defer { close(descriptor) }
            try #require(ftruncate(descriptor, off_t(DocumentLoader.maximumByteCount) + 1) == 0)
            let before = try FileIdentity(path: url.path)

            #expect(throws: ToggleError.fileChanged) { try TaskToggler.toggle(task, at: url) }

            #expect(try FileIdentity(path: url.path) == before)
        }
    }

    @Test func invalidUTF8IsRefusedAndTheFileUntouched() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("a.md")
            let bytes = Data("- [ ] a\n".utf8) + Data([0xFF, 0x0A])
            try write(bytes, to: url)
            let task = try reference(0, in: bytes)

            #expect(throws: ToggleError.notUTF8) { try TaskToggler.toggle(task, at: url) }

            #expect(try Data(contentsOf: url) == bytes)
        }
    }
}

// MARK: - Mark validation

/// The check that guards against a wrong offset from the parser. No input
/// reaches its failing cases through the real parser, so it is tested directly.
@Suite struct MarkValidationTests {
    @Test(arguments: [
        ("[ ]", false, true),
        ("[x]", true, true),
        ("[X]", true, true),
        // The mark disagrees with the state the caller expects.
        ("[ ]", true, false),
        ("[x]", false, false),
        ("[X]", false, false),
        // Not a mark at all.
        ("[y]", false, false),
        ("[y]", true, false),
        ("( )", false, false),
        ("[ )", false, false),
    ])
    func markMustMatchTheExpectedState(text: String, isChecked: Bool, matches: Bool) {
        #expect(TaskToggler.hasMark(isChecked: isChecked, in: Data(text.utf8), at: 1) == matches)
    }

    @Test(arguments: [-1, 0, 2, 3, 100])
    func offsetWithoutRoomForBracketsDoesNotMatch(offset: Int) {
        #expect(!TaskToggler.hasMark(isChecked: false, in: Data("[ ]".utf8), at: offset))
    }

    @Test func offsetIsRelativeToTheStartOfTheBuffer() {
        let bytes = Data("ab[x]".utf8).dropFirst(2)
        #expect(TaskToggler.hasMark(isChecked: true, in: bytes, at: 1))
    }
}
