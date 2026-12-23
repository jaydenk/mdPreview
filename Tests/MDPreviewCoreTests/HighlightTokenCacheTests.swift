import Testing
@testable import MDPreviewCore

@Suite struct HighlightTokenCacheTests {
    private func token(_ text: String) -> [HighlightToken] { [HighlightToken(kind: nil, text: text)] }

    @Test func goingOverTheBudgetDropsTheLeastRecentlyUsed() {
        var cache = HighlightTokenCache<String>(budget: 40)
        for key in ["a", "b", "c", "d"] { cache.insert(token(key), for: key, cost: 10) }
        #expect(cache.count == 4, "exactly the budget is kept")

        // Looking "a" up makes it newer than "b" and "c".
        #expect(cache.tokens(for: "a") == token("a"))
        cache.insert(token("e"), for: "e", cost: 10)
        #expect(["a", "b", "c", "d", "e"].filter(cache.contains) == ["a", "d", "e"], "down to three quarters")
    }

    @Test func anEntryPutInAgainIsCountedOnce() {
        var cache = HighlightTokenCache<String>(budget: 40)
        for _ in 0..<10 { cache.insert(token("a"), for: "a", cost: 20) }
        cache.insert(token("b"), for: "b", cost: 20)
        #expect(cache.count == 2)
    }

    @Test func anEntryLargerThanTheBudgetIsNotKept() {
        var cache = HighlightTokenCache<String>(budget: 40)
        cache.insert(token("a"), for: "a", cost: 41)
        #expect(cache.count == 0)
        cache.insert(token("b"), for: "b", cost: 40)
        #expect(cache.contains("b"))
    }
}
