import Foundation
import Testing

@testable import MDPreviewApp

@Suite struct PositionStoreTests {
    /// A temporary folder removed by `cleanUp`.
    private final class Folder {
        let url: URL
        init() {
            url = FileManager.default.temporaryDirectory
                .appending(path: "mdpreview-positions-\(UUID().uuidString)", directoryHint: .isDirectory)
            try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        var file: URL { url.appending(path: "positions.json") }
        func cleanUp() { try? FileManager.default.removeItem(at: url) }
        func write(_ text: String) { try! Data(text.utf8).write(to: file) }
        func read() -> String { String(decoding: (try? Data(contentsOf: file)) ?? Data(), as: UTF8.self) }
    }

    private func doc(_ name: String) -> URL { URL(fileURLWithPath: "/docs/\(name).md") }

    @Test func roundTrip() {
        let folder = Folder(); defer { folder.cleanUp() }
        let store = PositionStore(fileURL: folder.file)
        #expect(store.position(for: doc("a")) == nil)
        store.save(SavedPosition(line: 42, offset: 12.5), for: doc("a"))
        #expect(store.position(for: doc("a")) == SavedPosition(line: 42, offset: 12.5))
        // A second store reads what the first wrote.
        #expect(PositionStore(fileURL: folder.file).position(for: doc("a")) == SavedPosition(line: 42, offset: 12.5))
    }

    @Test func fileHasTheDocumentedShape() throws {
        let folder = Folder(); defer { folder.cleanUp() }
        PositionStore(fileURL: folder.file).save(SavedPosition(line: 3, offset: 1), for: doc("a"))
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.file)) as? [String: Any])
        #expect(object["version"] as? Int == 1)
        let entries = try #require(object["entries"] as? [[String: Any]])
        #expect(entries.count == 1)
        #expect(entries[0]["path"] as? String == "/docs/a.md")
        #expect(entries[0]["line"] as? Int == 3)
        #expect(entries[0]["offset"] as? Double == 1)
        let saved = try #require(entries[0]["saved"] as? Double)
        #expect(abs(saved - Date().timeIntervalSince1970) < 60)
    }

    @Test func pathsThatStandardiseTogetherShareAnEntry() {
        let folder = Folder(); defer { folder.cleanUp() }
        let store = PositionStore(fileURL: folder.file)
        store.save(SavedPosition(line: 1, offset: 0), for: URL(fileURLWithPath: "/docs/sub/../a.md"))
        #expect(store.position(for: doc("a")) == SavedPosition(line: 1, offset: 0))
        store.save(SavedPosition(line: 2, offset: 0), for: doc("a"))
        #expect(store.position(for: URL(fileURLWithPath: "/docs/./a.md"))?.line == 2)
        let object = try? JSONSerialization.jsonObject(with: Data(contentsOf: folder.file)) as? [String: Any]
        #expect((object?["entries"] as? [Any])?.count == 1)
    }

    @Test func the501stSaveEvictsTheOldest() {
        let folder = Folder(); defer { folder.cleanUp() }
        let store = PositionStore(fileURL: folder.file)
        for index in 0...PositionStore.maximumEntries {
            store.save(SavedPosition(line: index, offset: 0), for: doc("d\(index)"))
        }
        #expect(store.position(for: doc("d0")) == nil)
        #expect(store.position(for: doc("d1"))?.line == 1)
        #expect(store.position(for: doc("d\(PositionStore.maximumEntries)"))?.line == PositionStore.maximumEntries)
    }

    @Test func resavingRefreshesRecency() {
        let folder = Folder(); defer { folder.cleanUp() }
        let store = PositionStore(fileURL: folder.file)
        for index in 0..<PositionStore.maximumEntries {
            store.save(SavedPosition(line: index, offset: 0), for: doc("d\(index)"))
        }
        store.save(SavedPosition(line: 0, offset: 9), for: doc("d0"))   // now the newest
        store.save(SavedPosition(line: 1, offset: 0), for: doc("extra"))
        #expect(store.position(for: doc("d0"))?.offset == 9)
        #expect(store.position(for: doc("d1")) == nil)
    }

    @Test func corruptFileStartsEmptyAndTheNextSaveSucceeds() {
        let folder = Folder(); defer { folder.cleanUp() }
        folder.write("{ not json")
        let store = PositionStore(fileURL: folder.file)
        #expect(store.position(for: doc("a")) == nil)
        store.save(SavedPosition(line: 5, offset: 0), for: doc("a"))
        #expect(store.position(for: doc("a"))?.line == 5)
    }

    @Test func missingAndEmptyFilesStartEmpty() {
        let folder = Folder(); defer { folder.cleanUp() }
        #expect(PositionStore(fileURL: folder.file).position(for: doc("a")) == nil)
        folder.write("")
        let store = PositionStore(fileURL: folder.file)
        #expect(store.position(for: doc("a")) == nil)
        store.save(SavedPosition(line: 1, offset: 0), for: doc("a"))
        #expect(store.position(for: doc("a"))?.line == 1)
    }

    @Test func aNewerVersionReadsEmptyAndIsNotOverwritten() {
        let folder = Folder(); defer { folder.cleanUp() }
        let text = #"{"version": 2, "entries": [{"path": "/docs/a.md", "line": 7, "offset": 0, "saved": 1}]}"#
        folder.write(text)
        let store = PositionStore(fileURL: folder.file)
        #expect(store.position(for: doc("a")) == nil)
        store.save(SavedPosition(line: 1, offset: 0), for: doc("b"))
        #expect(store.position(for: doc("b")) == nil)
        #expect(folder.read() == text)
    }

    @Test func hostileValuesAreClampedOrDroppedWithoutTrapping() {
        let folder = Folder(); defer { folder.cleanUp() }
        folder.write("""
        {"version": 1, "entries": [
          {"path": "/docs/neg.md", "line": -5, "offset": 3, "saved": 1},
          {"path": "/docs/huge.md", "line": 9e18, "offset": 3, "saved": 2},
          {"path": "/docs/vast.md", "line": 1e300, "offset": 3, "saved": 2},
          {"path": "/docs/negoffset.md", "line": 4, "offset": -1, "saved": 3},
          {"path": "/docs/farup.md", "line": 4, "offset": -1e12, "saved": 3},
          {"path": "/docs/nan.md", "line": 4, "offset": "NaN", "saved": 4},
          {"path": "/docs/big.md", "line": 4, "offset": 1e999, "saved": 4},
          {"path": "/docs/text.md", "line": "x", "offset": 1, "saved": 5},
          {"path": 17, "line": 1, "offset": 1, "saved": 5},
          "garbage",
          {"path": "/docs/ok.md", "line": 10, "offset": 2.5, "saved": 6}
        ]}
        """)
        let store = PositionStore(fileURL: folder.file)
        #expect(store.position(for: doc("neg")) == SavedPosition(line: 0, offset: 3))
        #expect(store.position(for: doc("huge")) == SavedPosition(line: Int(Int32.max), offset: 3))
        #expect(store.position(for: doc("vast")) == SavedPosition(line: Int(Int32.max), offset: 3))
        #expect(store.position(for: doc("negoffset")) == SavedPosition(line: 4, offset: -1))
        #expect(store.position(for: doc("farup")) == SavedPosition(line: 4, offset: -100_000))
        #expect(store.position(for: doc("nan")) == SavedPosition(line: 4, offset: 0))
        #expect(store.position(for: doc("big")) == SavedPosition(line: 4, offset: 0))
        #expect(store.position(for: doc("text")) == nil)
        #expect(store.position(for: doc("ok")) == SavedPosition(line: 10, offset: 2.5))
    }

    @Test func savedValuesAreClampedBeforeTheyAreWritten() {
        let folder = Folder(); defer { folder.cleanUp() }
        let store = PositionStore(fileURL: folder.file)
        store.save(SavedPosition(line: Int.max, offset: .infinity), for: doc("a"))
        store.save(SavedPosition(line: -3, offset: .nan), for: doc("b"))
        store.save(SavedPosition(line: 1, offset: -.infinity), for: doc("c"))
        store.save(SavedPosition(line: 1, offset: -1e12), for: doc("d"))
        store.save(SavedPosition(line: 1, offset: 1e12), for: doc("e"))
        #expect(store.position(for: doc("a")) == SavedPosition(line: Int(Int32.max), offset: 0))
        #expect(store.position(for: doc("b")) == SavedPosition(line: 0, offset: 0))
        #expect(store.position(for: doc("c")) == SavedPosition(line: 1, offset: 0))
        #expect(store.position(for: doc("d")) == SavedPosition(line: 1, offset: -100_000))
        #expect(store.position(for: doc("e")) == SavedPosition(line: 1, offset: 1e9))
    }

    /// The page's top padding puts the first element below the top of the view: a negative offset.
    @Test func aNegativeOffsetRoundTrips() {
        let folder = Folder(); defer { folder.cleanUp() }
        PositionStore(fileURL: folder.file).save(SavedPosition(line: 1, offset: -45), for: doc("a"))
        #expect(PositionStore(fileURL: folder.file).position(for: doc("a")) == SavedPosition(line: 1, offset: -45))
    }

    @Test func createsItsFolderOnFirstWrite() {
        let folder = Folder(); defer { folder.cleanUp() }
        let nested = folder.url.appending(path: "a/b/positions.json")
        let store = PositionStore(fileURL: nested)
        store.save(SavedPosition(line: 1, offset: 0), for: doc("a"))
        #expect(store.position(for: doc("a"))?.line == 1)
    }

    @Test func anUnwritableFolderMakesSaveANoOp() throws {
        let folder = Folder(); defer { folder.cleanUp() }
        // The would-be folder is a regular file, so it can neither be created nor written into.
        let blocker = folder.url.appending(path: "blocker")
        try Data("x".utf8).write(to: blocker)
        let store = PositionStore(fileURL: blocker.appending(path: "positions.json"))
        store.save(SavedPosition(line: 1, offset: 0), for: doc("a"))
        #expect(store.position(for: doc("a")) == nil)
        #expect(try Data(contentsOf: blocker) == Data("x".utf8))
    }

    @Test func twoStoresOnOneFileLeaveValidJSON() throws {
        let folder = Folder(); defer { folder.cleanUp() }
        let first = PositionStore(fileURL: folder.file)
        let second = PositionStore(fileURL: folder.file)
        for index in 0..<20 {
            first.save(SavedPosition(line: index, offset: 0), for: doc("first\(index)"))
            second.save(SavedPosition(line: index, offset: 0), for: doc("second\(index)"))
        }
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.file)) as? [String: Any])
        #expect(object["version"] as? Int == 1)
        #expect((object["entries"] as? [Any])?.count == 40)
        #expect(PositionStore(fileURL: folder.file).position(for: doc("first19"))?.line == 19)
    }

    @Test func concurrentSavesFromTwoStoresLeaveValidJSON() async throws {
        let folder = Folder(); defer { folder.cleanUp() }
        let stores = [PositionStore(fileURL: folder.file), PositionStore(fileURL: folder.file)]
        await withTaskGroup(of: Void.self) { group in
            for (storeIndex, store) in stores.enumerated() {
                group.addTask {
                    for index in 0..<30 {
                        store.save(SavedPosition(line: index, offset: 0), for: URL(fileURLWithPath: "/docs/s\(storeIndex)-\(index).md"))
                    }
                }
            }
        }
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.file)) as? [String: Any])
        #expect(object["version"] as? Int == 1)
        #expect((object["entries"] as? [Any])?.count == 60)   // saves from this process are serialised, none lost
    }

    @Test(arguments: [
        #"{"version": "2", "entries": []}"#,
        #"{"version": 1e30, "entries": []}"#,
        #"{"version": 2.5, "entries": []}"#,
        #"{"version": true, "entries": []}"#,
        #"{"version": null, "entries": []}"#,
        #"{"entries": []}"#,
    ])
    func aVersionThatIsNotExactlyOneIsLeftAlone(text: String) {
        let folder = Folder(); defer { folder.cleanUp() }
        folder.write(text)
        let store = PositionStore(fileURL: folder.file)
        #expect(store.position(for: doc("a")) == nil)
        store.save(SavedPosition(line: 1, offset: 0), for: doc("a"))
        #expect(folder.read() == text)
    }

    @Test(arguments: ["[1, 2]", "\"text\"", "42", "null"])
    func nonObjectJSONIsCorruptAndReplaceable(text: String) {
        let folder = Folder(); defer { folder.cleanUp() }
        folder.write(text)
        let store = PositionStore(fileURL: folder.file)
        store.save(SavedPosition(line: 1, offset: 0), for: doc("a"))
        #expect(store.position(for: doc("a"))?.line == 1)
    }

    @Test func anUnreadableFileReadsEmptyAndIsNotOverwritten() throws {
        let folder = Folder()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: folder.file.path)
            folder.cleanUp()
        }
        let text = #"{"version": 1, "entries": [{"path": "/docs/a.md", "line": 7, "offset": 0, "saved": 1}]}"#
        folder.write(text)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.file.path)
        let store = PositionStore(fileURL: folder.file)
        #expect(store.position(for: doc("a")) == nil)
        store.save(SavedPosition(line: 1, offset: 0), for: doc("b"))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: folder.file.path)
        #expect(folder.read() == text)
    }

    @Test func theNewestEntriesSurviveByTimestampNotArrayOrder() {
        let folder = Folder(); defer { folder.cleanUp() }
        // Hand-edited: the newest entries come first, the oldest last.
        var entries: [String] = []
        for index in 0..<(PositionStore.maximumEntries + 5) {
            let saved = 10_000 - index
            entries.append(#"{"path": "/docs/e\#(index).md", "line": \#(index), "offset": 0, "saved": \#(saved)}"#)
        }
        folder.write(#"{"version": 1, "entries": [\#(entries.joined(separator: ","))]}"#)
        let store = PositionStore(fileURL: folder.file)
        #expect(store.position(for: doc("e0"))?.line == 0)
        #expect(store.position(for: doc("e\(PositionStore.maximumEntries - 1)"))?.line == PositionStore.maximumEntries - 1)
        #expect(store.position(for: doc("e\(PositionStore.maximumEntries + 4)")) == nil)
        // A new save evicts the oldest by timestamp, not the first in the file.
        store.save(SavedPosition(line: 1, offset: 0), for: doc("fresh"))
        #expect(store.position(for: doc("e0"))?.line == 0)
        #expect(store.position(for: doc("e\(PositionStore.maximumEntries - 1)")) == nil)
    }
}
