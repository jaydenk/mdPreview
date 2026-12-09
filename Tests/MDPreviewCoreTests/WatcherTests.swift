import Foundation
import Testing
@testable import MDPreviewCore

private let settle: Duration = .milliseconds(20)

@Suite struct WatcherTests {
    /// A started watcher on `url`. No pause is needed before the test's first
    /// write: the watcher asks FSEvents for events since an ID taken before its
    /// baseline, so a write made before the stream is live is replayed, not lost.
    private func makeWatcher(
        _ url: URL, recorder: Recorder, settleDelay: Duration = settle,
        queue: DispatchQueue = DispatchQueue(label: "WatcherTests.\(UUID().uuidString)")
    ) -> FileWatcher {
        let watcher = FileWatcher(url: url, settleDelay: settleDelay, queue: queue) { recorder.record($0) }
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
        // Long enough that five back-to-back appends land within one settle
        // delay even when the test process is descheduled between them.
        let watcher = makeWatcher(url, recorder: recorder, settleDelay: .milliseconds(200))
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

    /// The own write and its mark are made on the watcher's queue, as the tools make them (their
    /// watchers use the main queue, where they tick). Made from the test's thread, a settle timer
    /// (20 ms here) could fire between the two whenever the test was held up that long, and report
    /// the write the mark was meant to cover.
    @Test func markSeenSuppressesOwnWriteButNotLaterOnes() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let url = directory.appendingPathComponent("a.md")
        try write("# One\n", to: url)
        let recorder = Recorder()
        let queue = DispatchQueue(label: "WatcherTests.\(UUID().uuidString)")
        let watcher = makeWatcher(url, recorder: recorder, queue: queue)
        defer { watcher.stop() }

        try queue.sync {
            try append("mine\n", to: url)
            watcher.markSeen()
        }
        #expect(await recorder.isQuiet())

        try append("theirs\n", to: url)
        #expect(await recorder.event() == .changed)
    }

    @Test func startReportsTrueAndIsIdempotent() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let url = directory.appendingPathComponent("a.md")
        try write("# One\n", to: url)
        let queue = DispatchQueue(label: "WatcherTests.\(UUID().uuidString)")
        let watcher = FileWatcher(url: url, settleDelay: settle, queue: queue) { _ in }
        defer { watcher.stop() }

        #expect(watcher.start())
        #expect(watcher.start())
    }

    @Test func baselineFromBeforeStartReportsAChangeMadeInTheGap() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let url = directory.appendingPathComponent("a.md")
        try write("# One\n", to: url)
        let loaded = try FileIdentity(path: url.path)
        try append("theirs\n", to: url)
        // Long enough for FSEvents to journal the change before the watcher takes
        // its starting event ID, so only the baseline can reveal it.
        try await Task.sleep(for: .seconds(1))
        let recorder = Recorder()

        let queue = DispatchQueue(label: "WatcherTests.\(UUID().uuidString)")
        let watcher = FileWatcher(url: url, settleDelay: settle, queue: queue) { recorder.record($0) }
        defer { watcher.stop() }

        watcher.start(baseline: loaded)

        #expect(await recorder.event() == .changed)
        #expect(await recorder.isQuiet(for: .milliseconds(200)))
    }

    @Test func baselineThatMatchesReportsNothing() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let url = directory.appendingPathComponent("a.md")
        try write("# One\n", to: url)
        let recorder = Recorder()
        let queue = DispatchQueue(label: "WatcherTests.\(UUID().uuidString)")
        let watcher = FileWatcher(url: url, settleDelay: settle, queue: queue) { recorder.record($0) }
        defer { watcher.stop() }

        watcher.start(baseline: try FileIdentity(path: url.path))

        #expect(await recorder.isQuiet())
    }

    /// The caller's own write is followed at once by someone else's. Marking the
    /// identity of the caller's write as seen still lets the other one through.
    @Test func markSeenWithAnIdentityKeepsALaterWriteVisible() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let url = directory.appendingPathComponent("a.md")
        try write("# One\n", to: url)
        let recorder = Recorder()
        let watcher = makeWatcher(url, recorder: recorder)
        defer { watcher.stop() }

        try append("mine\n", to: url)
        let mine = try FileIdentity(path: url.path)
        try append("theirs\n", to: url)
        watcher.markSeen(mine)

        #expect(await recorder.event() == .changed)
    }

    /// On the watcher's queue, for the reason `markSeenSuppressesOwnWriteButNotLaterOnes` gives.
    @Test func markSeenWithTheCurrentIdentitySuppressesOwnWrite() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let url = directory.appendingPathComponent("a.md")
        try write("# One\n", to: url)
        let recorder = Recorder()
        let queue = DispatchQueue(label: "WatcherTests.\(UUID().uuidString)")
        let watcher = makeWatcher(url, recorder: recorder, queue: queue)
        defer { watcher.stop() }

        try queue.sync {
            try append("mine\n", to: url)
            watcher.markSeen(try FileIdentity(path: url.path))
        }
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

    /// Seconds from `start` until the recorder's next event was recorded, on the watcher's queue
    /// (nil if none within five seconds, or not a change). The end is the event's own stamp, not
    /// this test's clock after the wait: under load a test can resume long after the event.
    private func secondsToNextChange(_ recorder: Recorder, from start: ContinuousClock.Instant) async -> Double? {
        guard let next = await recorder.nextStamped(timeout: .seconds(5)), next.event == .changed else { return nil }
        let elapsed = next.at - start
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
        let start = ContinuousClock.now  // Before the write, on this thread while it runs.
        try append("real\n", to: url)

        let delay = try #require(await secondsToNextChange(recorder, from: start))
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
        let start = ContinuousClock.now  // Before the write, on this thread while it runs.
        try append("real\n", to: url)

        // Cap is 4 x the 20 ms settle delay; allow generous scheduling slack.
        let delay = try #require(await secondsToNextChange(recorder, from: start))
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

    /// Stopped from the watcher's own queue the moment the settle timer is armed, so the timer
    /// cannot have fired first. It used to stop after a 200 ms pause with a 1-second timer, and on
    /// CI's parallel run (2026-12-08) the pause overran the timer, which reported before the stop.
    /// The quiet check lasts five settle delays, so a timer that survived `stop()` would be caught.
    @Test func stopWhileASettleTimerIsArmedProducesNothing() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let url = directory.appendingPathComponent("a.md")
        try write("# One\n", to: url)
        let recorder = Recorder()
        let queue = DispatchQueue(label: "WatcherTests.\(UUID().uuidString)")
        let watcher = FileWatcher(url: url, settleDelay: .milliseconds(200), queue: queue) { recorder.record($0) }
        let box = WatcherBox()
        box.watcher = watcher
        let stopped = Signal()
        watcher.settleTimerScheduled = {
            box.watcher?.stop()  // runs on `queue`
            stopped.fire()
        }
        watcher.start()

        try append("more\n", to: url)
        #expect(await stopped.wait())
        #expect(await recorder.isQuiet(for: .seconds(1)))
        box.watcher = nil
    }

    /// As above, but `stop()` comes from another thread, so it waits its turn on the watcher's
    /// queue (`queue.sync`) behind whatever is there. The moment the timer is armed, a new thread
    /// is started to stop the watcher; both moments are noted on their own threads, which shows
    /// the stop returned while the 1-second timer was still armed. Then the quiet check lasts two
    /// settle delays.
    @Test func stopFromAnotherThreadWhileASettleTimerIsArmedProducesNothing() async throws {
        let directory = try makeTempDirectory()
        defer { removeTempDirectory(directory) }
        let url = directory.appendingPathComponent("a.md")
        try write("# One\n", to: url)
        let recorder = Recorder()
        let queue = DispatchQueue(label: "WatcherTests.\(UUID().uuidString)")
        let settleDelay = Duration.seconds(1)
        let watcher = FileWatcher(url: url, settleDelay: settleDelay, queue: queue) { recorder.record($0) }
        let box = WatcherBox()
        box.watcher = watcher
        let moments = StopMoments()
        let stopped = Signal()
        watcher.settleTimerScheduled = {
            guard moments.noteArmed() else { return }  // Only the first arming.
            Thread.detachNewThread {
                box.watcher?.stop()
                moments.noteStopped()
                stopped.fire()
            }
        }
        watcher.start()

        try append("more\n", to: url)
        #expect(await stopped.wait())
        let (armed, stoppedAt) = try #require(moments.both)
        #expect(stoppedAt - armed < settleDelay, "the stop came after the timer was due")
        #expect(await recorder.isQuiet(for: settleDelay * 2))
        box.watcher = nil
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

/// When the settle timer was first armed and when the stop returned, each noted where it happened.
private final class StopMoments: @unchecked Sendable {
    private let lock = NSLock()
    private var armed: ContinuousClock.Instant?
    private var stopped: ContinuousClock.Instant?

    /// Notes the first arming; false for any later one.
    func noteArmed() -> Bool {
        lock.withLock {
            guard armed == nil else { return false }
            armed = ContinuousClock.now
            return true
        }
    }

    func noteStopped() { lock.withLock { stopped = ContinuousClock.now } }

    var both: (ContinuousClock.Instant, ContinuousClock.Instant)? {
        lock.withLock { armed.flatMap { a in stopped.map { (a, $0) } } }
    }
}

private final class WatcherBox: @unchecked Sendable {
    var watcher: FileWatcher?
}
