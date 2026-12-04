import Foundation
import Testing
@testable import MDPreviewCore

/// Load, watch and tick together, the way a viewer uses them.
@Suite struct EndToEndTests {
    private func watcher(for url: URL, recorder: Recorder) -> FileWatcher {
        let queue = DispatchQueue(label: "EndToEndTests.\(UUID().uuidString)")
        return FileWatcher(url: url, settleDelay: .milliseconds(20), queue: queue) { recorder.record($0) }
    }

    @Test func ownTickIsNotReportedButAnExternalChangeIs() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let url = directory.appendingPathComponent("plan.md")
        try Data("# Plan\n\n- [ ] first\n- [ ] second\n".utf8).write(to: url)

        let loaded = try DocumentLoader.load(url)
        let recorder = Recorder()
        let watcher = watcher(for: url, recorder: recorder)
        defer { watcher.stop() }
        #expect(watcher.start(baseline: loaded.identity))

        let result = try TaskToggler.toggle(loaded.document.tasks[1].reference, at: url)
        watcher.markSeen(result.identity)
        #expect(result.isChecked)
        #expect(await recorder.isQuiet())

        let reloaded = try DocumentLoader.load(url)
        #expect(reloaded.identity == result.identity)
        #expect(reloaded.document.tasks.map(\.isChecked) == [false, true])

        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("- [ ] third\n".utf8))
        try handle.close()
        #expect(await recorder.event() == .changed)
        #expect(try DocumentLoader.load(url).document.tasks.count == 3)
    }

    @Test func changeBetweenLoadAndStartIsReported() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let url = directory.appendingPathComponent("plan.md")
        try Data("- [ ] first\n".utf8).write(to: url)

        let loaded = try DocumentLoader.load(url)
        try Data("- [x] first, edited elsewhere\n".utf8).write(to: url)
        // Long enough for FSEvents to journal the change before the watcher takes
        // its starting event ID, so only the baseline can reveal it.
        try await Task.sleep(for: .seconds(1))
        let recorder = Recorder()
        let watcher = watcher(for: url, recorder: recorder)
        defer { watcher.stop() }
        watcher.start(baseline: loaded.identity)

        #expect(await recorder.event() == .changed)
    }
}
