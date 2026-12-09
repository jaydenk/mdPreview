import Testing

@testable import MDPreviewApp

/// The tests' web pages are admitted a few at a time (see `PageSlots`): otherwise a parallel run
/// queues some 200 pages on the main thread at once and the first ones miss their harness waits.
@MainActor @Suite struct PageSlotsTests {
    @Test func aPageMadeOutsideASlotIsReported() async throws {
        #expect(!PageSlots.isHeld)
        await withKnownIssue {
            // Not loaded, so no web content process is started for it.
            let harness = try await WebHarness.make(load: false)
            harness.close()
        }
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        withKnownIssue {
            // The controller is never shown or loaded far enough to matter; it stops at once.
            try fixture.makeController().stop()
        }
    }

    @Suite(.webPages) struct WithTheTrait {
        @Test(arguments: [1, 2]) func everyTestCaseHoldsASlot(_ number: Int) {
            #expect(PageSlots.isHeld)
        }
    }

    @Test func slotsGoOutInTurnAndNoMoreThanTheCapacity() async {
        let slots = PageSlots(capacity: 2)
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
        for _ in 0..<20 { await Task.yield() }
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
