import Testing

/// The tests' `mdpreview` children are admitted a few at a time (see `ChildSlots`): otherwise a
/// parallel run starts about 100 at once (see `ChildSlots` for the capacity) and the first ones miss their waits.
@Suite("ChildSlots")
struct ChildSlotsTests {
    @Test func startingAChildOutsideASlotIsReported() {
        #expect(!ChildSlots.isHeld)
        withKnownIssue {
            requireChildSlot()
        } matching: { issue in
            issue.comments.contains { $0.rawValue.contains("outside a child slot") }
        }
    }

    @Suite(.childProcesses) struct WithTheTrait {
        @Test(arguments: [1, 2]) func everyTestCaseHoldsASlot(_ number: Int) {
            #expect(ChildSlots.isHeld)
        }
    }

    @MainActor @Test func slotsGoOutInTurnAndNoMoreThanTheCapacity() async {
        let slots = ChildSlots(capacity: 2)
        await slots.acquire()
        await slots.acquire()
        var admitted: [Int] = []
        let third = Task { @MainActor in
            await slots.acquire()
            admitted.append(3)
        }
        let fourth = Task { @MainActor in
            // Asked for after the third (the main actor runs these in order).
            await slots.acquire()
            admitted.append(4)
        }
        // Both have reached the gate and are held there: their arrival is recorded, not guessed.
        let deadline = ContinuousClock.now + .seconds(10)
        while slots.waitingCount < 2, ContinuousClock.now < deadline { await Task.yield() }
        #expect(slots.waitingCount == 2)
        #expect(admitted.isEmpty)
        slots.release()
        await third.value
        #expect(admitted == [3])
        slots.release()
        await fourth.value
        #expect(admitted == [3, 4])
        slots.release()
        slots.release()
    }
}
