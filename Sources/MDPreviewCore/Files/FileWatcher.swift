import CoreServices
import Dispatch
import Foundation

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
/// All mutable state is confined to `queue`, and `onEvent` is called on it.
/// `start()`, `stop()` and `markSeen()` may be called from any thread, including
/// `queue` itself.
public final class FileWatcher: @unchecked Sendable {
    public enum Event: Sendable, Equatable {
        /// The file was modified, or replaced by a different file.
        case changed
        /// The file was present and is now gone.
        case removed
    }

    private final class CallbackBox {
        /// Cleared by `stop()` so a callback already queued cannot reach a stopped watcher.
        weak var watcher: FileWatcher?
        init(_ watcher: FileWatcher) { self.watcher = watcher }
    }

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
    }

    /// Starts watching. Does nothing if already started. The file's state at
    /// this moment is the baseline; only later differences are reported.
    public func start() {
        onQueue { startOnQueue() }
    }

    /// Stops watching. Safe to call repeatedly. When it returns, `onEvent` will
    /// not be called again until a later `start()`.
    public func stop() {
        onQueue { stopOnQueue() }
    }

    /// Treats the file's current state as already seen, so the caller's own
    /// write does not come back as a change.
    public func markSeen() {
        onQueue {
            guard let path = watchedPath else { return }
            lastSeen = try? FileIdentity(path: path)
        }
    }

    // MARK: - Queue confinement

    /// Runs `body` on `queue`: directly if already there, otherwise synchronously.
    private func onQueue(_ body: () -> Void) {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            body()
        } else {
            queue.sync(execute: body)
        }
    }

    // MARK: - Lifecycle (on queue)

    private func startOnQueue() {
        guard stream == nil else { return }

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
        lastSeen = try? FileIdentity(path: path)

        let box = CallbackBox(self)
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(box).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<CallbackBox>.fromOpaque(info).takeUnretainedValue().watcher?.folderChanged()
        }
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let created = FSEventStreamCreate(
            nil, callback, &context, [realParent] as CFArray,
            since, 0.01, flags)
        else { return }

        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return
        }
        stream = created
        callbackBox = box

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.settled() }
        timer.resume()
        settleTimer = timer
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
    }

    // MARK: - Events (on queue)

    /// Any event in the folder restarts the settle timer.
    private func folderChanged() {
        guard let settleTimer else { return }
        let components = settleDelay.components
        let nanoseconds = components.seconds * 1_000_000_000 + components.attoseconds / 1_000_000_000
        settleTimer.schedule(deadline: .now() + .nanoseconds(Int(clamping: nanoseconds)))
    }

    /// The folder has been quiet for `settleDelay`: compare the file with what was last seen.
    private func settled() {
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
