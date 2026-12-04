import Foundation
import Testing
@testable import MDPreviewCore

@Suite struct LoaderTests {
    private func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url)
    }

    @Test func loadsFileWithDocumentAndIdentity() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("a.md")
            let text = "# Title\n\n- [ ] one\n"
            try write(text, to: url)

            let loaded = try DocumentLoader.load(url)

            #expect(loaded.document == MarkdownParser.parse(Data(text.utf8)))
            #expect(loaded.document.byteCount == text.utf8.count)
            #expect(loaded.identity.size == Int64(text.utf8.count))
            #expect(loaded.identity == (try FileIdentity(path: url.path)))
        }
    }

    @Test func missingPathIsMissing() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("nope.md")
            #expect(throws: LoadError.missing) { try DocumentLoader.load(url) }
        }
    }

    @Test func missingParentDirectoryIsMissing() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("no/such/dir/nope.md")
            #expect(throws: LoadError.missing) { try DocumentLoader.load(url) }
        }
    }

    @Test func pathThroughAFileIsMissing() throws {
        try withTempDirectory { directory in
            let file = directory.appendingPathComponent("a.md")
            try write("x", to: file)
            let url = file.appendingPathComponent("child.md")
            #expect(throws: LoadError.missing) { try DocumentLoader.load(url) }
        }
    }

    @Test func directoryIsNotAFile() throws {
        try withTempDirectory { directory in
            #expect(throws: LoadError.notAFile) { try DocumentLoader.load(directory) }
            #expect(throws: LoadError.notAFile) { try FileIdentity(path: directory.path) }
        }
    }

    @Test func fifoIsNotAFileAndDoesNotHang() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("pipe.md")
            try #require(mkfifo(url.path, 0o600) == 0)
            // No writer ever opens the FIFO, so a blocking open or read never returns.
            let outcome = resultWithin(seconds: 10) {
                Result { () throws(LoadError) in try DocumentLoader.load(url) }
            }
            let result = try #require(outcome, "loading a FIFO did not return within 10 seconds")
            #expect(throws: LoadError.notAFile) { try result.get() }
        }
    }

    @Test(.disabled(if: geteuid() == 0, "root bypasses file permissions"))
    func modeZeroFileIsUnreadable() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("secret.md")
            try write("# Hidden\n", to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
            #expect(throws: LoadError.unreadable) { try DocumentLoader.load(url) }
        }
    }

    @Test func symlinkLoadsTargetAndReportsTargetInode() throws {
        try withTempDirectory { directory in
            let target = directory.appendingPathComponent("target.md")
            let link = directory.appendingPathComponent("link.md")
            try write("# Target\n", to: target)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

            let viaLink = try DocumentLoader.load(link)
            let direct = try DocumentLoader.load(target)

            #expect(viaLink.identity.inode == direct.identity.inode)
            #expect(viaLink.identity == direct.identity)
            #expect(viaLink.document == direct.document)
        }
    }

    @Test func danglingSymlinkIsMissing() throws {
        try withTempDirectory { directory in
            let link = directory.appendingPathComponent("link.md")
            try FileManager.default.createSymbolicLink(
                at: link, withDestinationURL: directory.appendingPathComponent("gone.md"))
            #expect(throws: LoadError.missing) { try DocumentLoader.load(link) }
        }
    }

    @Test func appendChangesIdentity() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("a.md")
            try write("# One\n", to: url)
            let before = try FileIdentity(path: url.path)

            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("more\n".utf8))
            try handle.close()
            let after = try FileIdentity(path: url.path)

            #expect(before != after)
            #expect(before.inode == after.inode)
            #expect(before.device == after.device)
            #expect(after.size == before.size + 5)
        }
    }

    @Test func sameSizeEditThatRestoresTheModificationTimeChangesIdentity() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("a.md")
            try write("# One\n", to: url)
            let before = try FileIdentity(path: url.path)

            overwriteInPlace("T", at: 2, in: url, keepingModificationTime: true)
            let after = try FileIdentity(path: url.path)

            #expect(try Data(contentsOf: url) == Data("# Tne\n".utf8))
            #expect(after.inode == before.inode)
            #expect(after.size == before.size)
            #expect(after.modifiedSeconds == before.modifiedSeconds)
            #expect(after.modifiedNanoseconds == before.modifiedNanoseconds)
            #expect(after != before)
        }
    }

    @Test func replaceByRenameChangesInode() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("a.md")
            let replacement = directory.appendingPathComponent("a.md.tmp")
            try write("# One\n", to: url)
            let before = try FileIdentity(path: url.path)

            // Same length, so only the inode can tell the files apart.
            try write("# Two\n", to: replacement)
            #expect(rename(replacement.path, url.path) == 0)
            let after = try FileIdentity(path: url.path)

            #expect(before.size == after.size)
            #expect(before.inode != after.inode)
            #expect(before != after)
        }
    }

    @Test func identityIsEqualForTwoReadsWithoutChange() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("a.md")
            try write("# Stable\n", to: url)
            let first = try DocumentLoader.load(url)
            let second = try DocumentLoader.load(url)
            #expect(first.identity == second.identity)
            #expect(first == second)
        }
    }

    @Test func descriptorAndPathIdentitiesAgree() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("a.md")
            try write("# Same\n", to: url)
            let descriptor = open(url.path, O_RDONLY)
            #expect(descriptor >= 0)
            defer { close(descriptor) }
            #expect(try FileIdentity(descriptor: descriptor) == (try FileIdentity(path: url.path)))
        }
    }

    @Test func invalidDescriptorIsUnreadable() {
        #expect(throws: LoadError.unreadable) { try FileIdentity(descriptor: -1) }
    }

    @Test func limitIsSixteenMebibytes() {
        #expect(DocumentLoader.maximumByteCount == 16 * 1024 * 1024)
    }

    @Test func fileOverTheLimitIsTooLarge() throws {
        try withTempDirectory { directory in
            let url = directory.appendingPathComponent("big.md")
            // A sparse file: the size is large but no blocks are written.
            let descriptor = open(url.path, O_WRONLY | O_CREAT, 0o600)
            #expect(descriptor >= 0)
            defer { close(descriptor) }
            #expect(ftruncate(descriptor, off_t(DocumentLoader.maximumByteCount) + 1) == 0)
            #expect(throws: LoadError.tooLarge) { try DocumentLoader.load(url) }
        }
    }
}
