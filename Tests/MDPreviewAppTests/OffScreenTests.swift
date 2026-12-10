import AppKit
import Testing

@testable import MDPreviewApp

/// The test windows are ordered in without AppKit's window animation: in the test runner it never
/// finishes and keeps a dispatch worker thread for good, and past 64 of them the web tests hang
/// (see `orderInOffScreen`).
@MainActor @Suite(.webPages) struct OffScreenTests {
    @Test func theHarnessWindowIsNotAnimated() async throws {
        let harness = try await WebHarness.make(load: false)
        defer { harness.close() }
        #expect(harness.window.isVisible)
        #expect(harness.window.animationBehavior == .none)
    }

    @Test func aDocumentWindowShownOffScreenIsNotAnimated() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        let window = try #require(controller.window)
        #expect(window.isVisible)
        #expect(window.animationBehavior == .none)
    }
}
