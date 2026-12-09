import Foundation
import Testing

@testable import MDPreviewApp

private typealias Place = JumpHistory.Place

/// A place the page reported: the line of the element at the top of the view, and the offset.
private func at(_ line: Int, _ offset: Double = 0) -> SavedPosition {
    SavedPosition(line: line, offset: offset)
}

private func place(_ line: Int, _ offset: Double = 0) -> Place { .position(at(line, offset)) }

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
        history.record(from: place(3, 12), kind: .leap)
        #expect(history.canGoBack)
        #expect(!history.canGoForward)
        #expect(history.back(from: place(40)) == place(3, 12))
        #expect(!history.canGoBack)
        #expect(history.canGoForward)
    }

    @Test func forwardRedoesTheJump() {
        var history = JumpHistory()
        history.record(from: place(3), kind: .leap)
        // The reader scrolled on a little after landing: Forward goes back to where they left it.
        #expect(history.back(from: place(42, 5)) == place(3))
        #expect(history.forward(from: place(3)) == place(42, 5))
        #expect(history.canGoBack)
        #expect(!history.canGoForward)
        #expect(history.back(from: place(42, 5)) == place(3))
    }

    /// A place may be where a jump is still going (a heading, or the top or bottom), when Back is
    /// pressed before the page has reported landing there.
    @Test func backBeforeTheJumpHasLandedComesForwardToItsTarget() {
        var history = JumpHistory()
        history.record(from: place(3), kind: .leap)
        #expect(history.back(from: .edge(bottom: true)) == place(3))
        #expect(history.forward(from: place(3)) == .edge(bottom: true))
    }

    @Test func backAndForwardWalkSeveralJumpsInOrder() {
        var history = JumpHistory()
        history.record(from: place(1), kind: .leap)
        history.record(from: place(2), kind: .leap)
        history.record(from: place(3), kind: .leap)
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
        history.record(from: place(1), kind: .leap)
        history.record(from: place(2), kind: .leap)
        #expect(history.back(from: place(3)) == place(2))
        #expect(history.canGoForward)
        history.record(from: place(2), kind: .leap)
        #expect(!history.canGoForward)
        #expect(history.forward(from: place(9)) == nil)
        #expect(history.back(from: place(9)) == place(2))
        #expect(history.back(from: place(2)) == place(1))
    }

    /// Places closer than `JumpHistory.offsetTolerance` (on the same line) are the same place, so Back
    /// never stops twice in one spot.
    @Test func recordingTheSamePlaceTwiceKeepsIt() {
        #expect(JumpHistory.offsetTolerance == 1)
        var history = JumpHistory()
        history.record(from: place(5, 1), kind: .leap)
        history.record(from: place(5, 1.75), kind: .leap)
        #expect(history.back(from: place(9)) == place(5, 1))
        #expect(!history.canGoBack)

        history.record(from: place(5, 1), kind: .leap)
        history.record(from: place(5, 2.5), kind: .leap)
        history.record(from: place(6, 1), kind: .leap)
        #expect(history.back(from: place(9)) == place(6, 1))
        #expect(history.back(from: place(6, 1)) == place(5, 2.5))
    }

    // MARK: Runs of steps

    /// Consecutive steps of one kind (arrow keys in the sidebar, or Next and Previous Heading) keep
    /// only the place before the first: one Back undoes the whole run.
    @Test func aRunOfStepsIsOneEntry() {
        for kind in [JumpHistory.Kind.sidebarKeys, .headingCommand] {
            var history = JumpHistory()
            history.record(from: place(0), kind: kind)
            for heading in 1..<5 {
                history.landed(at: at(heading * 10))
                history.record(from: place(heading * 10), kind: kind)
            }
            #expect(history.back(from: place(50)) == place(0), "\(kind)")
            #expect(!history.canGoBack, "\(kind)")
            #expect(history.forward(from: place(0)) == place(50), "\(kind)")
        }
    }

    /// A run ends with anything else: a leap, a step of the other kind, Back or Forward, or the
    /// reader's own scrolling.
    @Test func aRunEndsWithAnyOtherMove() {
        var history = JumpHistory()
        history.record(from: place(0), kind: .headingCommand)
        history.record(from: place(10), kind: .sidebarKeys)
        history.record(from: place(20), kind: .leap)
        history.record(from: place(30), kind: .headingCommand)
        history.breakRun()
        history.record(from: place(40), kind: .headingCommand)
        #expect(history.back(from: place(50)) == place(40))
        #expect(history.back(from: place(40)) == place(30))
        #expect(history.back(from: place(30)) == place(20))
        // Back ended the run that Forward returns into: the next step starts a new entry.
        #expect(history.forward(from: place(20)) == place(30))
        history.record(from: place(30), kind: .headingCommand)
        #expect(history.back(from: place(35)) == place(30))
        #expect(history.back(from: place(30)) == place(20))
        #expect(history.back(from: place(20)) == place(10))
        #expect(history.back(from: place(10)) == place(0))
        #expect(!history.canGoBack)
    }

    /// Two leaps in a row are two entries, even before the first has landed.
    @Test func leapsAreEachAnEntry() {
        var history = JumpHistory()
        history.record(from: place(0), kind: .leap)
        history.record(from: .heading(1), kind: .leap)
        #expect(history.back(from: .heading(2)) == .heading(1))
        #expect(history.back(from: .heading(1)) == place(0))
    }

    // MARK: Jumps that do not move

    @Test func aJumpThatLandsWhereItStartedLeavesNoEntry() {
        var history = JumpHistory()
        history.record(from: place(0, -16), kind: .leap)
        history.landed(at: at(0, -15.5))
        #expect(!history.canGoBack)
    }

    @Test func aJumpThatMovesKeepsItsEntry() {
        var history = JumpHistory()
        history.record(from: place(0, -16), kind: .leap)
        history.landed(at: at(40, 3))
        #expect(history.canGoBack)
        history.landed(at: at(0, -16))
        #expect(history.canGoBack, "only the first landing after a jump decides")
    }

    /// A jump that does not move changes nothing, Forward included.
    @Test func aJumpThatDoesNotMoveLeavesForwardAlone() {
        var history = JumpHistory()
        history.record(from: place(0), kind: .leap)
        #expect(history.back(from: place(40)) == place(0))
        history.record(from: place(0), kind: .leap)
        #expect(!history.canGoForward)
        history.landed(at: at(0))
        #expect(history.canGoForward)
        #expect(!history.canGoBack)
        #expect(history.forward(from: place(0)) == place(40))
    }

    /// Steps that come back to where the run began (Next then Previous Heading) leave nothing.
    @Test func aRunThatEndsWhereItBeganLeavesNoEntry() {
        var history = JumpHistory()
        history.record(from: place(0), kind: .headingCommand)
        history.record(from: .heading(1), kind: .headingCommand)
        history.landed(at: at(0))
        #expect(!history.canGoBack)
    }

    @Test func historyKeepsAtMostOneHundred() {
        #expect(JumpHistory.limit == 100)
        var history = JumpHistory()
        for line in 0..<150 { history.record(from: place(line * 10), kind: .leap) }
        var current = place(10_000)
        var returned: [Place] = []
        while let earlier = history.back(from: current) {
            returned.append(earlier)
            current = earlier
        }
        #expect(returned == (50..<150).reversed().map { place($0 * 10) }, "the oldest fifty are forgotten")
        // Everything gone back over can be gone forward over again, and no more: the places in all
        // stay within the limit.
        var forwards = 0
        while let later = history.forward(from: current) {
            forwards += 1
            current = later
        }
        #expect(forwards == 100)
        #expect(current == place(10_000))
    }
}
