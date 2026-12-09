import Foundation
import Testing

@testable import MDPreviewApp

/// A place in the document, for these tests: the line of the element at the top of the view.
private func place(_ line: Int, _ offset: Double = 0) -> SavedPosition {
    SavedPosition(line: line, offset: offset)
}

@Suite struct JumpHistoryTests {
    @Test func aNewHistoryGoesNowhere() {
        var history = JumpHistory()
        #expect(!history.canGoBack)
        #expect(!history.canGoForward)
        #expect(history.back(from: place(1)) == nil)
        #expect(history.forward(from: place(1)) == nil)
        #expect(!history.canGoForward, "a Back that went nowhere leaves nothing to go forward to")
    }

    @Test func backReturnsToWhereTheJumpStarted() {
        var history = JumpHistory()
        history.record(from: place(3, 12))
        #expect(history.canGoBack)
        #expect(!history.canGoForward)
        #expect(history.back(from: place(40)) == place(3, 12))
        #expect(!history.canGoBack)
        #expect(history.canGoForward)
    }

    @Test func forwardRedoesTheJump() {
        var history = JumpHistory()
        history.record(from: place(3))
        // The reader scrolled on a little after landing: Forward goes back to where they left it.
        #expect(history.back(from: place(42, 5)) == place(3))
        #expect(history.forward(from: place(3)) == place(42, 5))
        #expect(history.canGoBack)
        #expect(!history.canGoForward)
        #expect(history.back(from: place(42, 5)) == place(3))
    }

    @Test func backAndForwardWalkSeveralJumpsInOrder() {
        var history = JumpHistory()
        history.record(from: place(1))
        history.record(from: place(2))
        history.record(from: place(3))
        #expect(history.back(from: place(4)) == place(3))
        #expect(history.back(from: place(3)) == place(2))
        #expect(history.back(from: place(2)) == place(1))
        #expect(history.back(from: place(1)) == nil)
        #expect(history.forward(from: place(1)) == place(2))
        #expect(history.forward(from: place(2)) == place(3))
        #expect(history.forward(from: place(3)) == place(4))
        #expect(history.forward(from: place(4)) == nil)
    }

    @Test func aNewJumpClearsForward() {
        var history = JumpHistory()
        history.record(from: place(1))
        history.record(from: place(2))
        #expect(history.back(from: place(3)) == place(2))
        #expect(history.canGoForward)
        history.record(from: place(2))
        #expect(!history.canGoForward)
        #expect(history.forward(from: place(9)) == nil)
        #expect(history.back(from: place(9)) == place(2))
        #expect(history.back(from: place(2)) == place(1))
    }

    /// A jump that starts where the last one started (two picks made before the page had reported
    /// the first) is one place, so Back never stops twice in the same spot.
    @Test func recordingTheSamePlaceTwiceKeepsIt() {
        var history = JumpHistory()
        history.record(from: place(5, 1))
        history.record(from: place(5, 1))
        #expect(history.back(from: place(9)) == place(5, 1))
        #expect(!history.canGoBack)
    }

    @Test func historyKeepsAtMostOneHundred() {
        #expect(JumpHistory.limit == 100)
        var history = JumpHistory()
        for line in 0..<150 { history.record(from: place(line)) }
        var current = place(1_000)
        var returned: [Int] = []
        while let earlier = history.back(from: current) {
            returned.append(earlier.line)
            current = earlier
        }
        #expect(returned == Array((50..<150).reversed()), "the oldest fifty are forgotten")
        // Everything gone back over can be gone forward over again, and no more: the places in all
        // stay within the limit.
        var forwards = 0
        while let later = history.forward(from: current) {
            forwards += 1
            current = later
        }
        #expect(forwards == 100)
        #expect(current == place(1_000))
    }
}
