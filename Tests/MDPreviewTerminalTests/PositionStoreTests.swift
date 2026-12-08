import Foundation
import Testing
@testable import MDPreviewTerminal

@Suite("PositionStore")
struct PositionStoreTests {
    /// A temporary directory removed when the closure returns.
    private func withTemporaryDirectory<T>(_ body: (URL) throws -> T) throws -> T {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "mdpreview-store-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            // Restore access in case a test made the directory read-only.
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        return try body(directory)
    }

    /// The permission bits, or -1 if they cannot be read.
    private func mode(of url: URL) -> Int {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private func position(_ line: Int) -> SavedPosition {
        SavedPosition(sourceLine: line, focusKind: nil, focusIndex: nil, focusText: nil)
    }

    @Test func withoutResolvingLinksASymbolicLinkIsKeptUnderItsOwnPath() throws {
        try withTemporaryDirectory { directory in
            let target = try document("secret.md", in: directory)
            let link = directory.appending(path: "key.md")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            let storeFile = directory.appending(path: "state/positions.json")
            let store = PositionStore(fileURL: storeFile)
            store.save(position(7), for: link, resolvingSymbolicLinks: false)
            let written = try String(contentsOf: storeFile, encoding: .utf8)
            #expect(!written.contains("secret.md"))
            #expect(written.contains("key.md"))
            #expect(store.position(for: link, resolvingSymbolicLinks: false)?.sourceLine == 7)
            // Resolved, the link means its target, which has nothing saved.
            #expect(store.position(for: link) == nil)
        }
    }

    private func document(_ name: String, in directory: URL) throws -> URL {
        let url = directory.appending(path: name)
        try "# Title\n".write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test func saveThenReadReturnsThePosition() throws {
        try withTemporaryDirectory { directory in
            let store = PositionStore(fileURL: directory.appending(path: "positions.json"))
            let doc = try document("a.md", in: directory)
            let saved = SavedPosition(sourceLine: 42, focusKind: "heading", focusIndex: 3, focusText: "Install")
            store.save(saved, for: doc)
            #expect(store.position(for: doc) == saved)
            #expect(store.position(for: try document("b.md", in: directory)) == nil)
        }
    }

    @Test func savingAgainReplacesThePosition() throws {
        try withTemporaryDirectory { directory in
            let store = PositionStore(fileURL: directory.appending(path: "positions.json"))
            let doc = try document("a.md", in: directory)
            store.save(position(1), for: doc)
            store.save(position(9), for: doc)
            #expect(store.position(for: doc) == position(9))
        }
    }

    @Test func aSymlinkAndItsTargetShareOneEntry() throws {
        try withTemporaryDirectory { directory in
            let store = PositionStore(fileURL: directory.appending(path: "positions.json"))
            let target = try document("target.md", in: directory)
            let link = directory.appending(path: "link.md")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            store.save(position(7), for: link)
            #expect(store.position(for: target) == position(7))
            store.save(position(8), for: target)
            #expect(store.position(for: link) == position(8))
        }
    }

    @Test func aDocumentThatNoLongerExistsKeepsItsEntryByStandardisedPath() throws {
        try withTemporaryDirectory { directory in
            let store = PositionStore(fileURL: directory.appending(path: "positions.json"))
            let missing = directory.appending(path: "sub/../gone.md")
            store.save(position(5), for: missing)
            #expect(store.position(for: directory.appending(path: "gone.md")) == position(5))
            #expect(store.position(for: missing) == position(5))
        }
    }

    @Test func aFiveHundredAndFirstDocumentDropsTheLeastRecentlySaved() throws {
        try withTemporaryDirectory { directory in
            let ticks = Ticks()
            let store = PositionStore(
                fileURL: directory.appending(path: "positions.json"),
                now: { ticks.next() }
            )
            func doc(_ index: Int) -> URL { directory.appending(path: "doc-\(index).md") }
            for index in 0..<PositionStore.maximumEntries {
                store.save(position(index), for: doc(index))
            }
            // Saving document 0 again makes document 1 the least recently saved.
            store.save(position(1000), for: doc(0))
            store.save(position(500), for: doc(500))
            #expect(store.position(for: doc(1)) == nil)
            #expect(store.position(for: doc(0)) == position(1000))
            #expect(store.position(for: doc(2)) == position(2))
            #expect(store.position(for: doc(500)) == position(500))
            let count = try entryCount(directory.appending(path: "positions.json"))
            #expect(count == PositionStore.maximumEntries)
        }
    }

    @Test func aMissingStoreFileReadsAsNil() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appending(path: "positions.json")
            let store = PositionStore(fileURL: file)
            #expect(store.position(for: directory.appending(path: "a.md")) == nil)
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
    }

    @Test func aCorruptStoreFileReadsAsNilAndTheNextSaveReplacesIt() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appending(path: "positions.json")
            try Data("{ not json".utf8).write(to: file)
            let store = PositionStore(fileURL: file)
            let doc = try document("a.md", in: directory)
            #expect(store.position(for: doc) == nil)
            store.save(position(3), for: doc)
            #expect(store.position(for: doc) == position(3))
            #expect((try? JSONSerialization.jsonObject(with: Data(contentsOf: file))) != nil)
        }
    }

    @Test func aStoreFromAnUnknownVersionReadsAsNil() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appending(path: "positions.json")
            try Data(#"{"version":2,"entries":{}}"#.utf8).write(to: file)
            let store = PositionStore(fileURL: file)
            #expect(store.position(for: directory.appending(path: "a.md")) == nil)
        }
    }

    /// Saves a position for a new document, then rewrites the store by hand so its one entry
    /// holds `sourceLine` and `focusIndex` as written (any JSON number text), and reads it back.
    private func readBack(sourceLine: String, focusIndex: String, in directory: URL) throws -> SavedPosition? {
        let file = directory.appending(path: "positions.json")
        let store = PositionStore(fileURL: file)
        let doc = try document("a.md", in: directory)
        store.save(position(1), for: doc)
        let key = try #require(
            (try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
                .flatMap { $0["entries"] as? [String: Any] }?.keys.first)
        let keyJSON = String(decoding: try JSONEncoder().encode(key), as: UTF8.self)
        let text = """
            {"version":1,"entries":{\(keyJSON):{"savedAt":1,"position":{"sourceLine":\(sourceLine),\
            "focusKind":"task","focusIndex":\(focusIndex),"focusText":"- [ ] Apples"}}}}
            """
        try Data(text.utf8).write(to: file)
        return store.position(for: doc)
    }

    @Test func extremeNumbersInThePositionsFileAreClamped() throws {
        try withTemporaryDirectory { directory in
            let saved = try #require(
                try readBack(sourceLine: "9223372036854775807", focusIndex: "-9223372036854775808", in: directory))
            #expect(saved.sourceLine == Int(Int32.max) && saved.focusIndex == 0)
            #expect(saved.focusKind == "task" && saved.focusText == "- [ ] Apples")
        }
    }

    @Test func numbersBelowTheRangeAreClampedUpAndAboveItDown() throws {
        try withTemporaryDirectory { directory in
            let saved = try #require(
                try readBack(sourceLine: "-9223372036854775808", focusIndex: "9223372036854775807", in: directory))
            #expect(saved.sourceLine == 1 && saved.focusIndex == Int(Int32.max))
        }
    }

    @Test func clampingLeavesAnInRangePositionAndAMissingFocusIndexAlone() {
        let inRange = SavedPosition(sourceLine: 42, focusKind: "heading", focusIndex: 3, focusText: "Install")
        #expect(inRange.clamped() == inRange)
        #expect(position(0).clamped() == position(1))
        #expect(position(7).clamped().focusIndex == nil)
    }

    @Test func theFileRecordsVersionOne() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appending(path: "positions.json")
            PositionStore(fileURL: file).save(position(1), for: directory.appending(path: "a.md"))
            let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
            #expect(object?["version"] as? Int == 1)
        }
    }

    @Test func theDirectoryIsCreatedWithMode0700AndTheFileWithMode0600() throws {
        try withTemporaryDirectory { directory in
            let stateDirectory = directory.appending(path: "state", directoryHint: .isDirectory)
            let file = stateDirectory.appending(path: "positions.json")
            PositionStore(fileURL: file).save(position(1), for: directory.appending(path: "a.md"))
            #expect(mode(of: stateDirectory) == 0o700)
            #expect(mode(of: file) == 0o600)
        }
    }

    @Test func anExistingDirectoryKeepsItsMode() throws {
        try withTemporaryDirectory { directory in
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
            let file = directory.appending(path: "positions.json")
            PositionStore(fileURL: file).save(position(1), for: directory.appending(path: "a.md"))
            #expect(mode(of: directory) == 0o755)
            #expect(mode(of: file) == 0o600)
        }
    }

    @Test func aSaveLeavesNoTemporaryFilesBehind() throws {
        try withTemporaryDirectory { directory in
            let store = PositionStore(fileURL: directory.appending(path: "positions.json"))
            for line in 0..<5 { store.save(position(line), for: directory.appending(path: "a.md")) }
            let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            #expect(names == ["positions.json"])
        }
    }

    @Test func aReaderNeverSeesAPartialFileWhileSavesRun() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appending(path: "positions.json")
            let store = PositionStore(fileURL: file)
            let doc = directory.appending(path: "a.md")
            store.save(position(0), for: doc)
            let writer = Thread {
                for line in 1...300 { store.save(position(line), for: doc) }
            }
            writer.start()
            var reads = 0
            while !writer.isFinished || reads < 50 {
                let data = try Data(contentsOf: file)
                #expect((try? JSONSerialization.jsonObject(with: data)) != nil)
                reads += 1
                if reads > 100_000 { break }
            }
        }
    }

    @Test func anUnwritableLocationMakesSaveDoNothing() throws {
        try withTemporaryDirectory { directory in
            // The store's directory would have to be created beneath a regular file.
            let blocker = try document("blocker", in: directory)
            let store = PositionStore(fileURL: blocker.appending(path: "sub/positions.json"))
            let doc = directory.appending(path: "a.md")
            store.save(position(1), for: doc)
            #expect(store.position(for: doc) == nil)

            // A read-only directory.
            let readOnly = directory.appending(path: "ro", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: readOnly, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: readOnly.path)
            let store2 = PositionStore(fileURL: readOnly.appending(path: "positions.json"))
            store2.save(position(1), for: doc)
            #expect(store2.position(for: doc) == nil)
            #expect((try? FileManager.default.contentsOfDirectory(atPath: readOnly.path))?.isEmpty == true)
        }
    }

    @Test func defaultURLHonoursTheStateDirectoryVariable() {
        let custom = PositionStore.stateFileURL(environment: ["MDPREVIEW_STATE_DIR": "/tmp/mdp-custom"])
        #expect(custom.path == "/tmp/mdp-custom/terminal-positions.json")
        for environment in [[:], ["MDPREVIEW_STATE_DIR": ""]] as [[String: String]] {
            let url = PositionStore.stateFileURL(environment: environment)
            #expect(url.lastPathComponent == "terminal-positions.json")
            #expect(url.deletingLastPathComponent().path.hasSuffix("Library/Application Support/mdPreview"))
        }
    }

    // MARK: Helpers

    private func entryCount(_ file: URL) throws -> Int {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        return (object?["entries"] as? [String: Any])?.count ?? -1
    }
}

/// A clock that advances one second per call, so saved-at order is deterministic.
private final class Ticks: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval = 0
    func next() -> Date {
        lock.lock(); defer { lock.unlock() }
        value += 1
        return Date(timeIntervalSinceReferenceDate: value)
    }
}
