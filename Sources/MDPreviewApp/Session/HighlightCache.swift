import Foundation
import MDPreviewCore

/// The highlighting of code blocks, shared by every open document, found without making anyone
/// wait: a document renders its code plain, asks for what it is missing, and re-renders as each
/// block's tokens arrive.
///
/// Blocks are highlighted one at a time, in the order asked for. A block the highlighter returns
/// nothing for is remembered and never asked for again. While the highlighter is unavailable (a
/// block overran its deadline and is still running), the queue is dropped without remembering
/// anything, so a later request tries those blocks again.
@MainActor final class HighlightCache {
    /// Larger documents are not highlighted.
    static let maximumDocumentBytes = 2 * 1024 * 1024

    /// The size above which a document is not highlighted; `maximumDocumentBytes` unless a test
    /// sets another.
    let documentByteLimit: Int

    private let highlighter: Highlighter
    private let capacity: Int
    private let timeout: Duration
    private var entries: [CodeKey: [HighlightToken]] = [:]
    /// Keys in `entries`, oldest first.
    private var order: [CodeKey] = []
    private var failed: Set<CodeKey> = []
    /// Keys waiting to be highlighted, oldest first, and who to tell when each arrives. A key is
    /// in `waiting` from when it is queued until its answer comes back.
    private var queue: [CodeKey] = []
    private var waiting: [CodeKey: [@MainActor () -> Void]] = [:]
    private var worker: Task<Void, Never>?

    /// `timeout` is how long one block may take; tests change it.
    init(highlighter: Highlighter, capacity: Int = 400, documentByteLimit: Int = HighlightCache.maximumDocumentBytes,
         timeout: Duration = Highlighter.defaultTimeout) {
        self.highlighter = highlighter
        self.capacity = max(capacity, 0)
        self.documentByteLimit = documentByteLimit
        self.timeout = timeout
    }

    /// The arrival callbacks not yet called (for tests).
    var pendingCallbackCount: Int { waiting.values.reduce(0) { $0 + $1.count } }

    func tokens(for key: CodeKey) -> [HighlightToken]? {
        entries[key]
    }

    /// Queues the keys that are neither known, nor known to fail, and calls `onArrival` once for
    /// each of them whose tokens arrive. A key already queued by someone else is not queued again;
    /// `onArrival` is called for it too.
    func request(_ keys: [CodeKey], onArrival: @escaping @MainActor () -> Void) {
        // Nothing can be highlighted until the overrunning call finishes; a later request asks again.
        guard highlighter.isAvailable else { return }
        for key in keys where entries[key] == nil && !failed.contains(key) {
            if var callbacks = waiting[key] {
                callbacks.append(onArrival)
                waiting[key] = callbacks
            } else {
                waiting[key] = [onArrival]
                queue.append(key)
            }
        }
        startWorker()
    }

    private func startWorker() {
        guard worker == nil, !queue.isEmpty else { return }
        worker = Task { [weak self] in
            // Availability is checked before a key is taken, so a dropped key never keeps its
            // callbacks waiting.
            while let self, !queue.isEmpty {
                guard highlighter.isAvailable else {
                    dropQueue()
                    break
                }
                let key = queue.removeFirst()
                let tokens = await highlighter.highlight(key.text, language: key.language, timeout: timeout)
                finish(key, tokens: tokens)
            }
            // The loop ends only on an empty queue, with no suspension since it was found empty,
            // so no request can have queued anything in between.
            self?.worker = nil
        }
    }

    private func finish(_ key: CodeKey, tokens: [HighlightToken]?) {
        let callbacks = waiting.removeValue(forKey: key) ?? []
        guard let tokens else {
            failed.insert(key)
            return
        }
        insert(tokens, for: key)
        for callback in callbacks { callback() }
    }

    private func insert(_ tokens: [HighlightToken], for key: CodeKey) {
        if entries.updateValue(tokens, forKey: key) == nil { order.append(key) }
        if order.count > capacity {
            let evicted = order.count - capacity
            for old in order.prefix(evicted) { entries.removeValue(forKey: old) }
            order.removeFirst(evicted)
        }
    }

    private func dropQueue() {
        for key in queue { waiting.removeValue(forKey: key) }
        queue.removeAll()
    }
}
