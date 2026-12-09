import CoreServices
import Dispatch
import Foundation
import os

/// Reports when a file changes or disappears.
///
/// The watch is an FSEvents stream on the file's parent folder, not on the file
/// itself. Many editors save by writing a new file and renaming it over the old
/// one, which leaves a watcher attached to the file's old inode silent for good.
/// A folder-level stream keeps working across any number of such replacements.
///
/// FSEvents is only used as a prompt to look again. Each event for the folder
/// (re)starts a settle timer, and when the timer fires the file's `FileIdentity`
/// is compared with the last one seen. The decision never depends on which paths
/// FSEvents reported, so coalesced or renamed-path events cannot be missed.
///
/// Events from elsewhere in the folder tree are ignored, so a busy subfolder
/// (`.git`, `node_modules`) neither wakes the queue nor delays reporting. A busy
/// sibling file can delay a report by at most four settle delays.
///
/// If the file is a symbolic link to a file in another folder, that folder is
/// watched too, while the identity is still read through the link so re-pointing
/// the link is noticed as well.
///
/// All mutable state is confined to `queue`, which must be a serial queue, and
/// `onEvent` is called on it.
/// `start`, `stop` and `markSeen` may be called from any thread, including
/// `queue` itself.
///
/// To miss nothing, give the watcher the identity of what was actually shown:
/// `start(baseline: loaded.identity)` after loading, and after a tick
/// `markSeen(result.identity)` before reloading. A change that lands in between
/// is then still reported.
public final class FileWatcher: @unchecked Sendable {
    public enum Event: Sendable, Equatable {
        /// The file was modified, or replaced by a different file.
        case changed
        /// The file was present and is now gone.
        case removed
    }

    /// Carries the watcher into the C callback without retaining it. The weak
    /// reference only covers deallocation; that no callback arrives after `stop()`
    /// is FSEvents' own guarantee for `FSEventStreamStop`.
    private final class CallbackBox {
        weak var watcher: FileWatcher?
        /// The real paths of the folders being watched (without trailing slashes).
        let folders: Set<String>
        init(_ watcher: FileWatcher, folders: Set<String>) {
            self.watcher = watcher
            self.folders = folders
        }
    }

    private static let log = Logger(subsystem: "mdpreview.core", category: "FileWatcher")

    /// A settle timer never waits longer than this many settle delays from the
    /// first unreported event, however busy the folder is.
    private static let maximumSettleMultiple = 4

    private let url: URL
    private let settleDelay: Duration
    private let queue: DispatchQueue
    private let onEvent: @Sendable (Event) -> Void
    private let queueKey = DispatchSpecificKey<Void>()

    // Confined to `queue`.
    private var stream: FSEventStreamRef?
    private var callbackBox: CallbackBox?
    private var settleTimer: DispatchSourceTimer?
    private var watchedPath: String?
    private var lastSeen: FileIdentity?
    private var firstUnreported: DispatchTime?

    /// Called on `queue` each time the settle timer is (re)scheduled. For tests, which use it to
    /// act at a known point in the watcher's work rather than after a guessed pause. Set it before
    /// `start()`.
    var settleTimerScheduled: (() -> Void)?

    /// `queue` defaults to `.main`, which only works in a process that runs the
    /// main queue (an app, or a tool that calls `dispatchMain()`). A tool that
    /// does not must pass a serial queue of its own.
    public init(url: URL,
                settleDelay: Duration = .milliseconds(75),
                queue: DispatchQueue = .main,
                onEvent: @escaping @Sendable (Event) -> Void) {
        self.url = url
        self.settleDelay = settleDelay
        self.queue = queue
        self.onEvent = onEvent
        queue.setSpecific(key: queueKey, value: ())
    }

    deinit {
        stop()
        // Specific values are keyed by the key object's address and live as long as
        // the queue; remove ours so a later watcher cannot match a stale entry.
        queue.setSpecific(key: queueKey, value: nil)
    }

    /// Starts watching. Does nothing if already started.
    ///
    /// `baseline` is the file as the caller last saw it, normally
    /// `LoadedDocument.identity`. If the file already differs from it, that is
    /// reported as `.changed` (or `.removed`) shortly after the stream comes up.
    /// With nil, the file's state at this moment is the baseline and only later
    /// differences are reported, so a change made since the caller loaded the
    /// file would go unnoticed.
    ///
    /// Returns false if the FSEvents stream could not be created or started, in
    /// which case nothing will be reported; true if watching (or already was).
    @discardableResult
    public func start(baseline: FileIdentity? = nil) -> Bool {
        onQueue { startOnQueue(baseline: baseline) }
    }

    /// Stops watching. Safe to call repeatedly. When it returns, `onEvent` will
    /// not be called again until a later `start()`.
    public func stop() {
        onQueue { stopOnQueue() }
    }

    /// Treats the file's current state as already seen, so the caller's own
    /// write does not come back as a change. Anything written by others since
    /// that write is swallowed as well; prefer `markSeen(_:)` with the identity
    /// the write produced.
    public func markSeen() {
        onQueue {
            guard let path = watchedPath else { return }
            lastSeen = try? FileIdentity(path: path)
        }
    }

    /// Treats exactly `identity` as last seen, typically `ToggleResult.identity`
    /// after a tick: call it, then reload. If the file has moved on from
    /// `identity` (someone else wrote after the tick), that is still reported.
    /// Does nothing if the watcher is not started.
    public func markSeen(_ identity: FileIdentity) {
        onQueue {
            guard watchedPath != nil else { return }
            lastSeen = identity
            // Look again even if FSEvents has nothing more to say, in case the
            // file already differs from `identity`.
            folderChanged()
        }
    }

    // MARK: - Queue confinement

    /// Runs `body` on `queue`: directly if already there, otherwise synchronously.
    private func onQueue<T>(_ body: () -> T) -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            body()
        } else {
            queue.sync(execute: body)
        }
    }

    // MARK: - Lifecycle (on queue)

    private func startOnQueue(baseline: FileIdentity?) -> Bool {
        guard stream == nil else { return true }

        // FSEvents reports real paths, and the temporary directory (for one) sits
        // behind a symbolic link, so resolve the folder once and watch the file by
        // name within it.
        let parent = url.deletingLastPathComponent().path
        let realParent = realPath(parent) ?? parent
        let path = (realParent as NSString).appendingPathComponent(url.lastPathComponent)
        watchedPath = path

        // The daemon registers a new stream asynchronously, so a write made just
        // after `start()` could fall before the stream is live and be lost. Asking
        // for events since an ID taken *before* the baseline below closes that gap:
        // the daemon replays anything newer, and a replayed event for a state the
        // baseline already captured compares equal and reports nothing.
        // (`FSEventStreamFlushSync` is no alternative here: it needs `queue` to
        // deliver callbacks, so it deadlocks when called on it.)
        let since = FSEventsGetCurrentEventId()
        lastSeen = baseline ?? (try? FileIdentity(path: path))

        // A symbolic link to a file elsewhere: writes to the target happen in the
        // target's folder, so watch that as well.
        var folders: Set<String> = [realParent]
        if let target = realPath(path) {
            folders.insert((target as NSString).deletingLastPathComponent)
        }

        let box = CallbackBox(self, folders: folders)
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(box).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, eventPaths, eventFlags, _ in
            guard let info else { return }
            let box = Unmanaged<CallbackBox>.fromOpaque(info).takeUnretainedValue()
            // Without kFSEventStreamCreateFlagUseCFTypes, `eventPaths` is a C array of C strings.
            let paths = eventPaths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            for index in 0..<count where FileWatcher.isRelevant(
                path: String(cString: paths[index]), flags: eventFlags[index], folders: box.folders) {
                box.watcher?.folderChanged()
                return
            }
        }
        // WatchRoot reports the watched folder itself being moved or deleted.
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer
                | kFSEventStreamCreateFlagWatchRoot)
        guard let created = FSEventStreamCreate(
            nil, callback, &context, folders.sorted() as CFArray,
            since, 0.01, flags)
        else {
            Self.log.error("FSEventStreamCreate failed for \(realParent, privacy: .private)")
            watchedPath = nil
            lastSeen = nil
            return false
        }

        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else {
            Self.log.error("FSEventStreamStart failed for \(realParent, privacy: .private)")
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            watchedPath = nil
            lastSeen = nil
            return false
        }
        stream = created
        callbackBox = box

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.settled() }
        timer.resume()
        settleTimer = timer

        // A caller-supplied baseline may already be out of date, and the change
        // that made it so came before `since`, so it is not replayed. Look once
        // the stream is up rather than rely on any other event arriving.
        if baseline != nil { folderChanged() }
        return true
    }

    private func stopOnQueue() {
        callbackBox?.watcher = nil
        callbackBox = nil
        settleTimer?.cancel()
        settleTimer = nil
        if let stream {
            // The documented teardown order: stop, invalidate, then release.
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
        watchedPath = nil
        lastSeen = nil
        firstUnreported = nil
    }

    // MARK: - Events (on queue)

    /// Whether an FSEvents event should prompt a look at the file. Events for
    /// entries directly inside a watched folder do; events deeper in the tree do
    /// not. Flags that mean events were lost, or that the watched folder itself
    /// changed, always do, because the paths can no longer be trusted.
    private static func isRelevant(path: String, flags: FSEventStreamEventFlags, folders: Set<String>) -> Bool {
        let alwaysRelevant = FSEventStreamEventFlags(
            kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged
                | kFSEventStreamEventFlagHistoryDone)
        if flags & alwaysRelevant != 0 { return true }
        var trimmed = Substring(path)
        while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed = trimmed.dropLast() }
        let entry = String(trimmed)
        return folders.contains(entry) || folders.contains((entry as NSString).deletingLastPathComponent)
    }

    /// A relevant event (re)starts the settle timer, but never pushes it past the
    /// maximum wait counted from the first event not yet checked.
    private func folderChanged() {
        guard let settleTimer else { return }
        let now = DispatchTime.now()
        let first = firstUnreported ?? now
        firstUnreported = first
        let delay = nanoseconds(of: settleDelay)
        let latest = first + .nanoseconds(Int(clamping: UInt64(Self.maximumSettleMultiple) * delay))
        settleTimer.schedule(deadline: min(now + .nanoseconds(Int(clamping: delay)), latest))
        settleTimerScheduled?()
    }

    private func nanoseconds(of duration: Duration) -> UInt64 {
        let components = duration.components
        let total = components.seconds * 1_000_000_000 + components.attoseconds / 1_000_000_000
        return UInt64(max(0, total))
    }

    /// The folder has been quiet for `settleDelay`: compare the file with what was last seen.
    private func settled() {
        firstUnreported = nil
        guard stream != nil, let path = watchedPath else { return }
        do {
            let current = try FileIdentity(path: path)
            guard current != lastSeen else { return }
            lastSeen = current
            onEvent(.changed)
        } catch {
            guard lastSeen != nil else { return }
            lastSeen = nil
            onEvent(.removed)
        }
    }

    private func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
