/// Highlighted code blocks remembered up to a budget of bytes of code, least recently used dropped
/// first.
///
/// The budget is in bytes, not blocks, so that whoever sets it can be sure one document fits
/// however many blocks it has: its blocks together are no larger than the document. Looking a
/// block's tokens up counts as using it, so the blocks of a document being shown outlast those of
/// documents that are not.
public struct HighlightTokenCache<Key: Hashable> {
    private struct Entry {
        var tokens: [HighlightToken]
        var cost: Int
        var lastUse: UInt64
    }

    /// The most bytes of code kept. Going over it drops entries until three quarters of it is left,
    /// so a full cache is not sorted again for every block added.
    public var budget: Int
    private var entries: [Key: Entry] = [:]
    private var totalCost = 0
    private var uses: UInt64 = 0

    public init(budget: Int) {
        self.budget = budget
    }

    public var count: Int { entries.count }

    public func contains(_ key: Key) -> Bool { entries[key] != nil }

    /// The tokens kept for `key`, which this marks as used.
    public mutating func tokens(for key: Key) -> [HighlightToken]? {
        guard let index = entries.index(forKey: key) else { return nil }
        uses += 1
        entries.values[index].lastUse = uses
        return entries.values[index].tokens
    }

    /// Keeps `tokens` for `key`; `cost` is the size of its code in bytes.
    public mutating func insert(_ tokens: [HighlightToken], for key: Key, cost: Int) {
        uses += 1
        let old = entries.updateValue(Entry(tokens: tokens, cost: cost, lastUse: uses), forKey: key)
        totalCost += cost - (old?.cost ?? 0)
        guard totalCost > budget else { return }
        let target = budget / 4 * 3
        for (key, entry) in entries.sorted(by: { $0.value.lastUse < $1.value.lastUse }) {
            guard totalCost > target else { break }
            entries.removeValue(forKey: key)
            totalCost -= entry.cost
        }
    }
}
