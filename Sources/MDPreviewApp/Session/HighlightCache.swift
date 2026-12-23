import Foundation
import MDPreviewCore

/// The highlighting of code blocks, shared by every open document, found without making anyone
/// wait: a document renders its code plain, asks for what it is missing, and re-renders as each
/// block's tokens arrive.
///
/// Blocks are highlighted one at a time, in the order asked for. A block the highlighter returns
/// nothing for is remembered and never asked for again. While the highlighter is unavailable (a
/// block overran its deadline and is still running), the queue is dropped without remembering
/// anything, and each dropped block is reported as unavailable, so its asker can ask again later.
@MainActor final class HighlightCache {
    /// What became of a block asked for.
    enum Outcome: Equatable, Sendable {
        /// Its tokens are in the cache.
        case highlighted
        /// The highlighter cannot do it; it is never asked for again.
        case failed
        /// The highlighter was unavailable, so it was not done; a later request tries again.
        case unavailable
    }

    /// Larger documents are not highlighted.
    static let maximumDocumentBytes = 2 * 1024 * 1024

    /// How many bytes of code the cache keeps the tokens of, over every open document. Twice the
    /// largest document highlighted, so a document's own blocks never push each other out.
    static let defaultBudget = 2 * maximumDocumentBytes

    /// The size above which a document is not highlighted; `maximumDocumentBytes` unless a test
    /// sets another.
    let documentByteLimit: Int

    private let highlighter: Highlighter
    private let timeout: Duration
    private var cache: HighlightTokenCache<CodeKey>
    private var failed: Set<CodeKey> = []
    /// Keys waiting to be highlighted, oldest first, and who to tell when each arrives. A key is
    /// in `waiting` from when it is queued until its answer comes back.
    private var queue: [CodeKey] = []
    private var waiting: [CodeKey: [@MainActor (Outcome) -> Void]] = [:]
    private var worker: Task<Void, Never>?

    /// `timeout` is how long one block may take; tests change it.
    init(highlighter: Highlighter, budget: Int = HighlightCache.defaultBudget,
         documentByteLimit: Int = HighlightCache.maximumDocumentBytes, timeout: Duration = Highlighter.defaultTimeout) {
        self.highlighter = highlighter
        cache = HighlightTokenCache(budget: budget)
        self.documentByteLimit = documentByteLimit
        self.timeout = timeout
    }

    /// The arrival callbacks not yet called (for tests).
    var pendingCallbackCount: Int { waiting.values.reduce(0) { $0 + $1.count } }

    /// The tokens of a block, if known. Asking counts as using them: the least recently used go first.
    func tokens(for key: CodeKey) -> [HighlightToken]? {
        cache.tokens(for: key)
    }

    /// Calls `onOutcome` exactly once for each distinct key in `keys`: at once for a key already
    /// known, known to fail, or asked for while the highlighter is unavailable (nothing can be
    /// highlighted until the overrunning call finishes); otherwise when its queued block is done or
    /// dropped. A key already queued by someone else is not queued again; its outcome is reported
    /// to both.
    func request(_ keys: [CodeKey], onOutcome: @escaping @MainActor (CodeKey, Outcome) -> Void) {
        let isAvailable = highlighter.isAvailable
        var seen: Set<CodeKey> = []
        for key in keys where seen.insert(key).inserted {
            if cache.contains(key) {
                onOutcome(key, .highlighted)
            } else if failed.contains(key) {
                onOutcome(key, .failed)
            } else if !isAvailable {
                onOutcome(key, .unavailable)
            } else {
                let callback: @MainActor (Outcome) -> Void = { onOutcome(key, $0) }
                if waiting[key] != nil {
                    waiting[key]?.append(callback)
                } else {
                    waiting[key] = [callback]
                    queue.append(key)
                }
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
            // The loop ends on an empty queue, with no suspension since it was found empty. A
            // dropped key's callback may have asked again in between (the highlighter can become
            // available on its own thread), so the queue is looked at once more.
            guard let self else { return }
            worker = nil
            startWorker()
        }
    }

    private func finish(_ key: CodeKey, tokens: [HighlightToken]?) {
        let callbacks = waiting.removeValue(forKey: key) ?? []
        guard let tokens else {
            failed.insert(key)
            for callback in callbacks { callback(.failed) }
            return
        }
        cache.insert(tokens, for: key, cost: key.language.utf8.count + key.text.utf8.count)
        for callback in callbacks { callback(.highlighted) }
    }

    private func dropQueue() {
        let dropped = queue.flatMap { waiting.removeValue(forKey: $0) ?? [] }
        queue.removeAll()
        for callback in dropped { callback(.unavailable) }
    }
}
