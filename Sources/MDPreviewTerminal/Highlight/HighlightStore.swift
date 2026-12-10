import CryptoKit
import MDPreviewCore

/// Highlighted code blocks remembered by language tag and text, oldest dropped first.
struct HighlightCache {
    /// A digest of the tag and the text, so a long code block is not stored a second time as a key.
    private struct Key: Hashable {
        var digest: SHA256.Digest

        init(language: String, text: String) {
            var hasher = SHA256()
            hasher.update(data: Array(language.utf8))
            hasher.update(data: [0])
            hasher.update(data: Array(text.utf8))
            digest = hasher.finalize()
        }
    }

    let limit: Int
    private var entries: [Key: [HighlightToken]] = [:]
    /// Keys in insertion order, oldest first.
    private var order: [Key] = []

    init(limit: Int) {
        self.limit = limit
    }

    var count: Int { entries.count }

    func tokens(language: String, text: String) -> [HighlightToken]? {
        entries[Key(language: language, text: text)]
    }

    mutating func insert(_ tokens: [HighlightToken], language: String, text: String) {
        let key = Key(language: language, text: text)
        if entries.updateValue(tokens, forKey: key) == nil {
            order.append(key)
        }
        while order.count > max(limit, 0) {
            entries.removeValue(forKey: order.removeFirst())
        }
    }
}

/// Finds the highlighting of a document's code blocks without making the viewer wait: code is
/// drawn plain first, and `onUpdate` says when colour for more of it is ready.
@MainActor final class HighlightStore {
    static let cacheLimit = 200

    private let highlighter: Highlighter
    /// How long the engine may spend on one block before it is shown plain. Tests that are not
    /// about that deadline pass a long one, so a busy machine cannot turn their blocks plain.
    private let timeout: Duration
    private var cache = HighlightCache(limit: HighlightStore.cacheLimit)
    private var task: Task<Void, Never>?
    /// Counts requests, so a result that arrives after a newer request is ignored.
    private var generation = 0

    init(highlighter: Highlighter = Highlighter(), timeout: Duration = Highlighter.defaultTimeout) {
        self.highlighter = highlighter
        self.timeout = timeout
    }

    /// Tokens already known for these code blocks, keyed by code block index.
    func known(for blocks: [CodeBlock]) -> [Int: [HighlightToken]] {
        var result: [Int: [HighlightToken]] = [:]
        for (index, block) in blocks.enumerated() {
            guard let language = block.language, !language.isEmpty,
                  let tokens = cache.tokens(language: language, text: block.text) else { continue }
            result[index] = tokens
        }
        return result
    }

    /// Highlights the blocks not yet known, one at a time in document order, and calls `onUpdate`
    /// after each one that produced tokens. A newer request cancels this one. When the
    /// highlighter reports itself unavailable the request stops quietly; a later request tries
    /// again. A block that could not be highlighted is not cached and not retried in this request.
    func request(_ blocks: [CodeBlock], onUpdate: @escaping @MainActor () -> Void) {
        task?.cancel()
        generation += 1
        let current = generation
        task = Task { [weak self] in
            for block in blocks {
                guard let self, self.generation == current else { return }
                guard let language = block.language, !language.isEmpty,
                      self.cache.tokens(language: language, text: block.text) == nil else { continue }
                guard self.highlighter.isAvailable else { return }
                let tokens = await self.highlighter.highlight(block.text, language: language, timeout: self.timeout)
                guard self.generation == current else { return }
                guard let tokens else { continue }
                self.cache.insert(tokens, language: language, text: block.text)
                onUpdate()
            }
        }
    }
}
