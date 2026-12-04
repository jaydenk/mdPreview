import Foundation
import Testing
@testable import MDPreviewCore

/// Collects watcher events and lets a test wait for the next one with a timeout.
private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var buffered: [FileWatcher.Event] = []
    private var waiter: (token: Int, continuation: CheckedContinuation<FileWatcher.Event?, Never>)?
    private var nextToken = 0

    func record(_ event: FileWatcher.Event) {
        let continuation: CheckedContinuation<FileWatcher.Event?, Never>? = lock.withLock {
            if let waiting = waiter {
                waiter = nil
                return waiting.continuation
            }
            buffered.append(event)
            return nil
        }
        continuation?.resume(returning: event)
    }

    /// The next event, or nil if none arrives within `timeout`.
    func next(timeout: Duration) async -> FileWatcher.Event? {
        await withCheckedContinuation { continuation in
            let token: Int? = lock.withLock {
                if !buffered.isEmpty {
                    continuation.resume(returning: buffered.removeFirst())
                    return nil
                }
                nextToken += 1
                waiter = (nextToken, continuation)
                return nextToken
            }
            guard let token else { return }
            DispatchQueue.global().asyncAfter(deadline: .now() + .nanoseconds(Int(timeout.components.attoseconds / 1_000_000_000) + Int(timeout.components.seconds) * 1_000_000_000)) {
                let expired: CheckedContinuation<FileWatcher.Event?, Never>? = self.lock.withLock {
                    guard let waiting = self.waiter, waiting.token == token else { return nil }
                    self.waiter = nil
                    return waiting.continuation
                }
                expired?.resume(returning: nil)
            }
        }
    }

    /// The next event, waiting up to five seconds.
    func event() async -> FileWatcher.Event? { await next(timeout: .seconds(5)) }

    /// True if no event arrives within `duration` (waits exactly that long).
    func isQuiet(for duration: Duration = .milliseconds(500)) async -> Bool {
        await next(timeout: duration) == nil
    }
}

private let settle: Duration = .milliseconds(20)

/// `withTempDirectory` takes a synchronous body, and these tests wait on events,
/// so they manage their own folder. It sits behind the /var symbolic link on
/// macOS, which is exactly what the watcher's path resolution has to cope with.
private func makeTempDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("MDPreviewCoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

private func removeTempDirectory(_ directory: URL) {
    try? FileManager.default.removeItem(at: directory)
}

@Suite struct WatcherTests {
    /// A started watcher on `url`. No pause is needed before the test's first
    /// write: the watcher asks FSEvents for events since an ID taken before its
    /// baseline, so a write made before the stream is live is replayed, not lost.
    private func makeWatcher(
        _ url: URL, recorder: Recorder
    ) -> FileWatcher {
        let queue = DispatchQueue(label: "WatcherTests.\(UUID().uuidString)")
        let watcher = FileWatcher(url: url, settleDelay: settle, queue: queue) { recorder.record($0) }
        watcher.start()
        return watcher
    }

    private func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url)
    }

    private func append(_ text: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    private func replaceByRename(_ url: URL, with text: String) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".tmp-\(UUID().uuidString)")
        try write(text, to: temporary)
        #expect(rename(temporary.path, url.path) == 0)
    }

    @Test func appendProducesOneChange() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let url = directory.appendingPathComponent("a.md")
        try write("# One\n", to: url)
        let recorder = Recorder()
        let watcher = makeWatcher(url, recorder: recorder)
        defer { watcher.stop() }

        try append("more\n", to: url)

        #expect(await recorder.event() == .changed)
        #expect(await recorder.isQuiet(for: .milliseconds(200)))
    }

    @Test func replaceByRenameKeepsReporting() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let url = directory.appendingPathComponent("a.md")
        try write("# One\n", to: url)
        let recorder = Recorder()
        let watcher = makeWatcher(url, recorder: recorder)
        defer { watcher.stop() }

        try replaceByRename(url, with: "# Two\n")
        #expect(await recorder.event() == .changed)

        try replaceByRename(url, with: "# Three\n")
        #expect(await recorder.event() == .changed)

        try replaceByRename(url, with: "# Four\n")
        #expect(await recorder.event() == .changed)
    }

    @Test func burstOfWritesProducesOneChange() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let url = directory.appendingPathComponent("a.md")
        try write("", to: url)
        let recorder = Recorder()
        let watcher = makeWatcher(url, recorder: recorder)
        defer { watcher.stop() }

        for index in 0..<5 {
            try append("line \(index)\n", to: url)
        }

        #expect(await recorder.event() == .changed)
        #expect(await recorder.isQuiet())
    }

    @Test func deleteProducesRemovedOnceThenRecreateProducesChanged() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let url = directory.appendingPathComponent("a.md")
        try write("# One\n", to: url)
        let recorder = Recorder()
        let watcher = makeWatcher(url, recorder: recorder)
        defer { watcher.stop() }

        try FileManager.default.removeItem(at: url)
        #expect(await recorder.event() == .removed)
        #expect(await recorder.isQuiet())

        try write("# Back\n", to: url)
        #expect(await recorder.event() == .changed)
    }

    @Test func siblingChangeProducesNothing() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let url = directory.appendingPathComponent("a.md")
        let sibling = directory.appendingPathComponent("b.md")
        try write("# One\n", to: url)
        try write("# Other\n", to: sibling)
        let recorder = Recorder()
        let watcher = makeWatcher(url, recorder: recorder)
        defer { watcher.stop() }

        try append("changed\n", to: sibling)

        #expect(await recorder.isQuiet())
    }

    @Test func markSeenSuppressesOwnWriteButNotLaterOnes() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let url = directory.appendingPathComponent("a.md")
        try write("# One\n", to: url)
        let recorder = Recorder()
        let watcher = makeWatcher(url, recorder: recorder)
        defer { watcher.stop() }

        try append("mine\n", to: url)
        watcher.markSeen()
        #expect(await recorder.isQuiet())

        try append("theirs\n", to: url)
        #expect(await recorder.event() == .changed)
    }

    @Test func modificationTimeAloneProducesChanged() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let url = directory.appendingPathComponent("a.md")
        try write("# One\n", to: url)
        let before = try FileIdentity(path: url.path)
        let recorder = Recorder()
        let watcher = makeWatcher(url, recorder: recorder)
        defer { watcher.stop() }

        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: 3600)], ofItemAtPath: url.path)

        let after = try FileIdentity(path: url.path)
        #expect(after.size == before.size && after.inode == before.inode && after != before)
        #expect(await recorder.event() == .changed)
    }

    @Test func nothingIsReportedAfterStop() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let url = directory.appendingPathComponent("a.md")
        try write("# One\n", to: url)
        let recorder = Recorder()
        let watcher = makeWatcher(url, recorder: recorder)

        watcher.stop()
        watcher.stop()  // idempotent
        try append("after\n", to: url)

        #expect(await recorder.isQuiet())
    }

    /// Appends to `url` every `interval` until cancelled.
    private func startWriter(to url: URL, every interval: Duration) -> Task<Void, Never> {
        Task.detached {
            while !Task.isCancelled {
                if let handle = try? FileHandle(forWritingTo: url) {
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: Data("x".utf8))
                    try? handle.close()
                }
                try? await Task.sleep(for: interval)
            }
        }
    }

    /// Seconds from now until the recorder's next event (nil if none within five seconds).
    private func secondsToNextChange(_ recorder: Recorder) async -> Double? {
        let start = ContinuousClock.now
        guard await recorder.event() == .changed else { return nil }
        let elapsed = ContinuousClock.now - start
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    @Test func busySubfolderDoesNotDelayReporting() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let url = directory.appendingPathComponent("a.md")
        let subfolder = directory.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: true)
        let busy = subfolder.appendingPathComponent("noise")
        try write("", to: url)
        try write("", to: busy)
        let recorder = Recorder()
        let watcher = makeWatcher(url, recorder: recorder)
        defer { watcher.stop() }

        let writer = startWriter(to: busy, every: .milliseconds(5))
        defer { writer.cancel() }
        try await Task.sleep(for: .milliseconds(100))
        try append("real\n", to: url)

        let delay = try #require(await secondsToNextChange(recorder))
        #expect(delay < 0.5, "reported after \(delay) s")
    }

    @Test func busySiblingDelaysReportingByAtMostTheCap() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let url = directory.appendingPathComponent("a.md")
        let busy = directory.appendingPathComponent("noise")
        try write("", to: url)
        try write("", to: busy)
        let recorder = Recorder()
        let watcher = makeWatcher(url, recorder: recorder)
        defer { watcher.stop() }

        let writer = startWriter(to: busy, every: .milliseconds(10))
        defer { writer.cancel() }
        try await Task.sleep(for: .milliseconds(100))
        try append("real\n", to: url)

        // Cap is 4 x the 20 ms settle delay; allow generous scheduling slack.
        let delay = try #require(await secondsToNextChange(recorder))
        #expect(delay < 0.5, "reported after \(delay) s")
    }

    @Test func symlinkToAFileInAnotherFolderFollowsTheTarget() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let linkFolder = directory.appendingPathComponent("A", isDirectory: true)
        let targetFolder = directory.appendingPathComponent("B", isDirectory: true)
        try FileManager.default.createDirectory(at: linkFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: targetFolder, withIntermediateDirectories: true)
        let target = targetFolder.appendingPathComponent("target.md")
        let link = linkFolder.appendingPathComponent("link.md")
        try write("# Target\n", to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let recorder = Recorder()
        let watcher = makeWatcher(link, recorder: recorder)
        defer { watcher.stop() }

        try append("more\n", to: target)
        #expect(await recorder.event() == .changed)

        try replaceByRename(target, with: "# Replaced\n")
        #expect(await recorder.event() == .changed)
    }

    @Test func repointingASymlinkProducesChanged() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let linkFolder = directory.appendingPathComponent("A", isDirectory: true)
        let targetFolder = directory.appendingPathComponent("B", isDirectory: true)
        try FileManager.default.createDirectory(at: linkFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: targetFolder, withIntermediateDirectories: true)
        let first = targetFolder.appendingPathComponent("first.md")
        let second = targetFolder.appendingPathComponent("second.md")
        let link = linkFolder.appendingPathComponent("link.md")
        try write("# First\n", to: first)
        try write("# Second, longer\n", to: second)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: first)
        let recorder = Recorder()
        let watcher = makeWatcher(link, recorder: recorder)
        defer { watcher.stop() }

        let temporary = linkFolder.appendingPathComponent(".tmp-link")
        try FileManager.default.createSymbolicLink(at: temporary, withDestinationURL: second)
        #expect(rename(temporary.path, link.path) == 0)

        #expect(await recorder.event() == .changed)
    }

    @Test func movingTheParentFolderProducesRemoved() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let folder = directory.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("a.md")
        try write("# One\n", to: url)
        let recorder = Recorder()
        let watcher = makeWatcher(url, recorder: recorder)
        defer { watcher.stop() }

        try FileManager.default.moveItem(at: folder, to: directory.appendingPathComponent("moved"))

        #expect(await recorder.event() == .removed)
    }

    @Test func stopWhileASettleTimerIsArmedProducesNothing() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let url = directory.appendingPathComponent("a.md")
        try write("# One\n", to: url)
        let recorder = Recorder()
        let queue = DispatchQueue(label: "WatcherTests.\(UUID().uuidString)")
        let watcher = FileWatcher(url: url, settleDelay: .milliseconds(300), queue: queue) { recorder.record($0) }
        watcher.start()

        try append("more\n", to: url)
        try await Task.sleep(for: .milliseconds(100))  // event delivered, timer armed
        watcher.stop()

        #expect(await recorder.isQuiet())
    }

    @Test func stopFromTheEventHandlerDoesNotDeadlock() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let url = directory.appendingPathComponent("a.md")
        try write("# One\n", to: url)
        let recorder = Recorder()
        let queue = DispatchQueue(label: "WatcherTests.\(UUID().uuidString)")
        let box = WatcherBox()
        let watcher = FileWatcher(url: url, settleDelay: settle, queue: queue) { event in
            box.watcher?.stop()  // runs on `queue`
            recorder.record(event)
        }
        box.watcher = watcher
        watcher.start()

        try append("more\n", to: url)
        #expect(await recorder.event() == .changed)

        try append("again\n", to: url)
        #expect(await recorder.isQuiet(for: .milliseconds(200)))
        box.watcher = nil
    }

    @Test func droppingTheWatcherStopsIt() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let url = directory.appendingPathComponent("a.md")
        try write("# One\n", to: url)
        let recorder = Recorder()
        do {
            let queue = DispatchQueue(label: "WatcherTests.\(UUID().uuidString)")
            let watcher = FileWatcher(url: url, settleDelay: settle, queue: queue) { recorder.record($0) }
            watcher.start()
            withExtendedLifetime(watcher) {}
        }

        try append("after\n", to: url)
        #expect(await recorder.isQuiet(for: .milliseconds(200)))
    }
}

private final class WatcherBox: @unchecked Sendable {
    var watcher: FileWatcher?
}
