import Foundation
import JavaScriptCore
import Synchronization

public struct HighlightToken: Sendable, Equatable {
    /// The highlight.js scope, for example "keyword", "string" or "title.function"; nil for plain text.
    public var kind: String?
    public var text: String

    public init(kind: String?, text: String) {
        self.kind = kind
        self.text = text
    }
}

/// Turns code into tokens with highlight.js running in JavaScriptCore.
///
/// All JavaScript runs on one background thread that the highlighter owns,
/// one call at a time, so a highlighter can be shared freely between tasks.
///
/// Each call has a deadline, `timeout` after the engine starts on it (a call
/// first waits for any calls queued before it). Some inputs make highlight.js
/// backtrack for a very long time, and a running script cannot be interrupted,
/// so a call that passes its deadline returns nil at the deadline and leaves the
/// script running. From then until that script finally returns, the highlighter
/// is unavailable: every call returns nil at once, without queueing, and calls
/// that were already waiting return nil too. A document with such a block loses
/// its highlighting rather than freezing the tool.
///
/// A stuck call keeps the background thread busy until it completes or the
/// process exits, even if the highlighter is released meanwhile. There is only
/// ever one such thread per highlighter.
///
/// The deadline is measured in wall-clock time and the thread runs at utility
/// quality of service, so on a heavily loaded machine even ordinary code can
/// overrun a short timeout; it then loses its highlighting the same way.
public final class Highlighter: Sendable {
    /// Code longer than this many UTF-8 bytes is not highlighted.
    public static let maximumByteCount = 100_000
    /// How long the engine may spend on one call before its caller gets nil.
    public static let defaultTimeout: Duration = .seconds(2)

    private let worker: HighlightWorker

    /// Starts the background thread, which loads highlight.js straight away.
    public convenience init() {
        self.init(makePerformer: {
            let engine = HighlightEngine()
            engine.prepare()
            return { request in engine.highlight(request.code, language: request.language) }
        })
    }

    /// `makePerformer` runs once, on the worker thread, and returns the function
    /// that then serves every request on that thread. Tests use it to stand in
    /// for the engine, and pass `scheduleDeadline` to decide when deadlines pass.
    init(
        makePerformer: @escaping @Sendable () -> (HighlightRequest) -> [HighlightToken]?,
        scheduleDeadline: @escaping HighlightWorker.DeadlineScheduler = HighlightWorker.scheduleOnTimer
    ) {
        worker = HighlightWorker(makePerformer: makePerformer, scheduleDeadline: scheduleDeadline)
    }

    deinit {
        worker.shutDown()
    }

    /// nil when the language is unknown, the code is over the limit, the
    /// deadline passes, or the engine is unavailable after an earlier overrun.
    public func highlight(
        _ code: String, language tag: String, timeout: Duration = Highlighter.defaultTimeout
    ) async -> [HighlightToken]? {
        guard let language = Self.canonicalLanguage(for: tag) else { return nil }
        guard code.utf8.count <= Self.maximumByteCount else { return nil }
        return await worker.run(HighlightRequest(code: code, language: language), timeout: timeout)
    }

    /// False while a previous call that overran its deadline is still running.
    public var isAvailable: Bool {
        worker.isAvailable
    }

    /// How many calls are waiting for their turn, for tests.
    var queuedCount: Int {
        worker.queuedCount
    }

    /// The highlight.js language name for a fence tag, or nil.
    public static func canonicalLanguage(for tag: String) -> String? {
        let key = tag.lowercased()
        let name = aliases[key] ?? key
        return supportedLanguages.contains(name) ? name : nil
    }

    // MARK: - Languages

    /// Languages in the common build, plus the two vendored extras. `plaintext` is left out on purpose.
    private static let supportedLanguages: Set<String> = [
        "bash", "c", "cpp", "csharp", "css", "diff", "go", "graphql", "ini", "java",
        "javascript", "json", "kotlin", "less", "lua", "makefile", "markdown",
        "objectivec", "perl", "php", "php-template", "python", "python-repl", "r",
        "ruby", "rust", "scss", "sql", "swift", "typescript", "vbnet",
        "wasm", "xml", "yaml", "powershell", "dockerfile",
    ]

    private static let aliases: [String: String] = [
        "sh": "bash", "shell": "bash", "zsh": "bash",
        "ts": "typescript", "tsx": "typescript",
        "js": "javascript", "jsx": "javascript", "mjs": "javascript", "cjs": "javascript",
        "c#": "csharp", "cs": "csharp",
        "py": "python",
        "yml": "yaml",
        "ps1": "powershell", "pwsh": "powershell",
        "svelte": "xml", "html": "xml", "vue": "xml",
        "docker": "dockerfile",
        "c++": "cpp", "h": "c", "hpp": "cpp",
        "golang": "go",
        "rs": "rust",
        "rb": "ruby",
        "kt": "kotlin",
        "md": "markdown",
        "objc": "objectivec",
        "make": "makefile",
        "patch": "diff",
    ]
}

// MARK: - Engine

/// The synchronous engine: highlight.js in a `JSContext`. Not thread-safe; the
/// highlighter creates and uses it only on its worker thread.
final class HighlightEngine {
    private var context: JSContext?
    private var tokenise: JSValue?
    /// How many times highlight.js has been loaded into a fresh context, for tests.
    private(set) var loadCount = 0

    /// Loads highlight.js now rather than on the first call.
    func prepare() {
        _ = loadedContext()
    }

    /// nil when the language is unknown, the code is over the limit or the script fails.
    func highlight(_ code: String, language tag: String) -> [HighlightToken]? {
        guard let language = Highlighter.canonicalLanguage(for: tag) else { return nil }
        guard code.utf8.count <= Highlighter.maximumByteCount else { return nil }
        if code.isEmpty { return [] }
        guard let context = loadedContext(), let tokenise else { return nil }

        // The code crosses into JavaScript as an argument value, never as script text.
        context.exception = nil
        let result = tokenise.call(withArguments: [code, language])
        if context.exception != nil {
            context.exception = nil
            return nil
        }
        guard let pairs = result?.toArray() as? [[Any]] else { return nil }

        var tokens: [HighlightToken] = []
        tokens.reserveCapacity(pairs.count)
        for pair in pairs {
            guard pair.count == 2, let text = pair[1] as? String else { return nil }
            tokens.append(HighlightToken(kind: pair[0] as? String, text: text))
        }
        return tokens
    }


    /// Walks highlight.js's emitter tree depth-first and returns [scope-or-null, text] pairs,
    /// one per string leaf, using the nearest enclosing scope. The tree is semi-private API;
    /// the library is vendored and pinned, and the round-trip tests fail loudly if it changes.
    private static let walker = """
    (function (code, language) {
      var result = hljs.highlight(code, { language: language, ignoreIllegals: true });
      var out = [];
      function walk(node, scope) {
        if (typeof node === "string") { out.push([scope, node]); return; }
        var own = node.scope;
        if (typeof own === "string" && own.indexOf("language:") !== 0) {
          scope = own.replace(/_+$/, "");
        }
        for (var i = 0; i < node.children.length; i++) { walk(node.children[i], scope); }
      }
      walk(result._emitter.rootNode, null);
      return out;
    })
    """

    private func loadedContext() -> JSContext? {
        if context != nil { return context }
        guard let fresh = JSContext() else { return nil }
        let scripts = [
            PackageResources.highlight_min_js,
            PackageResources.powershell_min_js,
            PackageResources.dockerfile_min_js,
        ]
        for bytes in scripts {
            fresh.evaluateScript(String(decoding: bytes, as: UTF8.self))
            if fresh.exception != nil { return nil }
        }
        guard let function = fresh.evaluateScript(Self.walker), fresh.exception == nil,
              !function.isUndefined else { return nil }
        context = fresh
        tokenise = function
        loadCount += 1
        return fresh
    }
}

// MARK: - Worker

/// One request for the engine: the code and its canonical language name.
struct HighlightRequest: Sendable {
    var code: String
    var language: String
}

/// Runs requests one at a time on a dedicated thread, and gives each caller its
/// answer, or nil once its request has run for its timeout, whichever comes first.
///
/// Every caller's continuation is kept in `waiting` until it is resumed, and is
/// only ever resumed by whoever removes it from there under the lock: the worker
/// when the request finishes, or the deadline when it passes. So each caller is
/// resumed exactly once, however the two race.
final class HighlightWorker: Sendable {
    private typealias Continuation = CheckedContinuation<[HighlightToken]?, Never>

    /// Arranges for the action to run once `timeout` has passed. Called on the
    /// worker thread as each job starts.
    typealias DeadlineScheduler = @Sendable (_ timeout: Duration, _ action: @escaping @Sendable () -> Void) -> Void

    /// The deadline in use outside tests: a Dispatch timer, at a higher quality
    /// of service than the worker thread so a busy engine cannot hold it up. A
    /// timeout too long to count in nanoseconds never passes.
    static let scheduleOnTimer: DeadlineScheduler = { timeout, action in
        guard let interval = interval(timeout) else { return }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + interval, execute: action)
    }

    private struct Job: Sendable {
        let id: UInt64
        let request: HighlightRequest
        let timeout: Duration
    }

    private struct State: Sendable {
        var lastID: UInt64 = 0
        /// Requests not yet started, oldest first.
        var queue: [Job] = []
        /// Callers not yet resumed, by job.
        var waiting: [UInt64: Continuation] = [:]
        /// The job the worker thread is running, if any.
        var running: UInt64?
        /// The running job that passed its deadline. While set, the worker is unavailable.
        var overrun: UInt64?
        var isShutDown = false
    }

    private let state = Mutex(State())
    /// Signalled once per queued job, and once on shutdown. It can run ahead of
    /// the queue when queued jobs are dropped; the worker then finds the queue
    /// empty and waits again.
    private let wakeUp = DispatchSemaphore(value: 0)
    private let scheduleDeadline: DeadlineScheduler

    init(
        makePerformer: @escaping @Sendable () -> (HighlightRequest) -> [HighlightToken]?,
        scheduleDeadline: @escaping DeadlineScheduler
    ) {
        self.scheduleDeadline = scheduleDeadline
        let thread = Thread { [self] in serve(makePerformer) }
        thread.name = "mdpreview.highlighter"
        thread.qualityOfService = .utility
        // highlight.js recurses deeply on nested input, and JavaScriptCore sizes its
        // own stack limit from the thread's stack.
        thread.stackSize = 16 * 1024 * 1024
        thread.start()
    }

    var isAvailable: Bool {
        state.withLock { $0.overrun == nil }
    }

    var queuedCount: Int {
        state.withLock { $0.queue.count }
    }

    /// Queues `request` and waits for its tokens, or for nil once it has run for
    /// `timeout`. Returns nil at once, without queueing, while a job that overran
    /// is still running.
    func run(_ request: HighlightRequest, timeout: Duration) async -> [HighlightToken]? {
        await withCheckedContinuation { (continuation: Continuation) in
            let id: UInt64? = state.withLock { state in
                guard state.overrun == nil, !state.isShutDown else { return nil }
                state.lastID += 1
                state.waiting[state.lastID] = continuation
                state.queue.append(Job(id: state.lastID, request: request, timeout: timeout))
                return state.lastID
            }
            if id == nil {
                continuation.resume(returning: nil)
            } else {
                wakeUp.signal()
            }
        }
    }

    /// Stops the worker thread once it has finished what it is running.
    func shutDown() {
        let dropped: [Continuation] = state.withLock { state in
            state.isShutDown = true
            return Self.dropQueue(&state)
        }
        wakeUp.signal()
        for continuation in dropped { continuation.resume(returning: nil) }
    }

    // MARK: Worker thread

    private func serve(_ makePerformer: () -> (HighlightRequest) -> [HighlightToken]?) {
        let perform = makePerformer()
        while let job = nextJob() {
            scheduleDeadline(job.timeout) { [self] in expire(job.id) }
            // Bridged JavaScript values are autoreleased, and this thread has no run loop to drain them.
            let tokens = autoreleasepool { perform(job.request) }
            let continuation: Continuation? = state.withLock { state in
                state.running = nil
                if state.overrun == job.id { state.overrun = nil }
                return state.waiting.removeValue(forKey: job.id)
            }
            // nil when the deadline already answered this caller.
            continuation?.resume(returning: tokens)
        }
    }

    /// The next queued job, marked as running, or nil once shut down.
    private func nextJob() -> Job? {
        while true {
            wakeUp.wait()
            let next: (job: Job?, stop: Bool) = state.withLock { state in
                if state.isShutDown { return (nil, true) }
                guard !state.queue.isEmpty else { return (nil, false) }
                let job = state.queue.removeFirst()
                state.running = job.id
                return (job, false)
            }
            if next.stop { return nil }
            if let job = next.job { return job }
        }
    }

    // MARK: Deadlines

    /// Job `id` started `timeout` ago. If it is still running, its caller gets
    /// nil, the worker becomes unavailable until the job finishes, and every
    /// queued caller gets nil too, since none can start before then.
    private func expire(_ id: UInt64) {
        let expired: [Continuation] = state.withLock { state in
            guard state.running == id, let continuation = state.waiting.removeValue(forKey: id) else { return [] }
            state.overrun = id
            return [continuation] + Self.dropQueue(&state)
        }
        for continuation in expired { continuation.resume(returning: nil) }
    }

    /// Empties the queue and returns the callers waiting on it.
    private static func dropQueue(_ state: inout State) -> [Continuation] {
        let dropped = state.queue
        state.queue.removeAll()
        return dropped.compactMap { state.waiting.removeValue(forKey: $0.id) }
    }

    /// `duration` for Dispatch: zero if negative, nil (no deadline) if too long
    /// to count in nanoseconds.
    private static func interval(_ duration: Duration) -> DispatchTimeInterval? {
        guard duration > .zero else { return .nanoseconds(0) }
        let components = duration.components
        let nanoseconds = components.seconds.multipliedReportingOverflow(by: 1_000_000_000)
        guard !nanoseconds.overflow else { return nil }
        let total = nanoseconds.partialValue.addingReportingOverflow(components.attoseconds / 1_000_000_000)
        guard !total.overflow else { return nil }
        return .nanoseconds(Int(total.partialValue))
    }
}
