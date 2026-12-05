import Testing
@testable import MDPreviewApp

private func chunks(_ htmls: [String], lineStart: Int = 1) -> [Chunk] {
    htmls.enumerated().map { index, html in
        Chunk(html: html, line: lineStart + index * 2, firstTask: index, firstHeading: index / 2)
    }
}

/// Applies a patch to the old page's chunk HTML, as the page's script does.
private func apply(_ patch: PagePatch, to old: [String]) -> [String] {
    Array(old[..<patch.keep]) + patch.insert + Array(old[(patch.keep + patch.remove)...])
}

/// SplitMix64: a small deterministic generator, so a failure is reproducible.
private struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Suite struct PagePatchTests {
    @Test func revisionStartsAtZero() throws {
        let patch = try #require(PagePatch.between([], chunks(["a"])))
        #expect(patch.revision == 0)
    }

    @Test func identicalListsGiveNil() {
        let list = chunks(["a", "b", "c"])
        #expect(PagePatch.between(list, list) == nil)
        #expect(PagePatch.between([], []) == nil)
    }

    @Test func oneChangedChunkInTheMiddle() throws {
        let patch = try #require(PagePatch.between(chunks(["a", "b", "c", "d"]), chunks(["a", "b", "X", "d"])))
        #expect(patch.keep == 2)
        #expect(patch.remove == 1)
        #expect(patch.insert == ["X"])
        #expect(patch.lines == [1, 3, 5, 7])
        #expect(patch.firstTasks == [0, 1, 2, 3])
        #expect(patch.firstHeadings == [0, 0, 1, 1])
    }

    @Test func insertAtFront() throws {
        let patch = try #require(PagePatch.between(chunks(["a", "b"]), chunks(["z", "a", "b"])))
        #expect(patch.keep == 0)
        #expect(patch.remove == 0)
        #expect(patch.insert == ["z"])
        #expect(patch.lines.count == 3)
    }

    @Test func appendAtEnd() throws {
        let patch = try #require(PagePatch.between(chunks(["a", "b"]), chunks(["a", "b", "c"])))
        #expect(patch.keep == 2)
        #expect(patch.remove == 0)
        #expect(patch.insert == ["c"])
    }

    @Test func removeEverything() throws {
        let patch = try #require(PagePatch.between(chunks(["a", "b"]), []))
        #expect(patch.keep == 0)
        #expect(patch.remove == 2)
        #expect(patch.insert.isEmpty)
        #expect(patch.lines.isEmpty)
        #expect(patch.firstTasks.isEmpty)
        #expect(patch.firstHeadings.isEmpty)
    }

    @Test func emptyToSomething() throws {
        let patch = try #require(PagePatch.between([], chunks(["a", "b"])))
        #expect(patch.keep == 0)
        #expect(patch.remove == 0)
        #expect(patch.insert == ["a", "b"])
        #expect(patch.lines == [1, 3])
    }

    @Test func metadataOnlyChange() throws {
        let patch = try #require(PagePatch.between(chunks(["a", "b"], lineStart: 1), chunks(["a", "b"], lineStart: 10)))
        #expect(patch.remove == 0)
        #expect(patch.insert.isEmpty)
        #expect(patch.keep == 2)
        #expect(patch.lines == [10, 12])
    }

    @Test func repeatedIdenticalChunksDoNotOverlap() throws {
        let patch = try #require(PagePatch.between(chunks(["a", "a"]), chunks(["a", "a", "a"])))
        #expect(patch.keep + patch.remove <= 2)
        #expect(patch.keep + patch.insert.count <= 3)
        #expect(apply(patch, to: ["a", "a"]) == ["a", "a", "a"])
        let shrink = try #require(PagePatch.between(chunks(["a", "a", "a"]), chunks(["a", "a"])))
        #expect(apply(shrink, to: ["a", "a", "a"]) == ["a", "a"])
    }

    @Test func suffixTrimIsMaximal() throws {
        let patch = try #require(PagePatch.between(chunks(["a", "b", "c", "d"]), chunks(["a", "X", "c", "d"])))
        #expect(patch.keep == 1)
        #expect(patch.remove == 1)
        #expect(patch.insert == ["X"])
    }

    @Test func twoDistantEditsReplaceTheSpanBetween() throws {
        let patch = try #require(PagePatch.between(chunks(["a", "b", "c", "d", "e"]), chunks(["A", "b", "c", "d", "E"])))
        #expect(patch.keep == 0)
        #expect(patch.remove == 5)
        #expect(patch.insert == ["A", "b", "c", "d", "E"])
        let inner = try #require(PagePatch.between(chunks(["a", "b", "c", "d", "e", "f"]), chunks(["a", "B", "c", "d", "E", "f"])))
        #expect(inner.keep == 1)
        #expect(inner.remove == 4)
        #expect(inner.insert == ["B", "c", "d", "E"])
    }

    @Test func applyingThePatchReproducesTheNewList() {
        var rng = SplitMix64(state: 20_261_205)
        let alphabet = ["p", "q", "r", "s", "t"]
        func randomList(_ rng: inout SplitMix64) -> [String] {
            let count = Int.random(in: 0...8, using: &rng)
            return (0..<count).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &rng)] }
        }
        for _ in 0..<200 {
            let old = randomList(&rng)
            let new = randomList(&rng)
            let patch = PagePatch.between(chunks(old), chunks(new))
            if let patch {
                #expect(patch.keep >= 0 && patch.remove >= 0)
                #expect(patch.keep + patch.remove <= old.count)
                #expect(apply(patch, to: old) == new)
                #expect(patch.lines.count == new.count)
                #expect(patch.firstTasks.count == new.count)
                #expect(patch.firstHeadings.count == new.count)
            } else {
                #expect(old == new)
            }
        }
    }
}
