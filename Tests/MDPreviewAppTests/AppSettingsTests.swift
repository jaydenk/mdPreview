import Foundation
import Testing

@testable import MDPreviewApp

@MainActor
@Suite struct AppSettingsTests {
    /// A throwaway defaults suite, removed again by `cleanUp`.
    private final class Suite {
        let name = "mdpreview.tests.\(UUID().uuidString)"
        let defaults: UserDefaults
        init() { defaults = UserDefaults(suiteName: name)! }
        func cleanUp() { defaults.removePersistentDomain(forName: name) }
    }

    /// Counts `didChange` posts while alive.
    @MainActor private final class Counter {
        private(set) var count = 0
        private var token: NSObjectProtocol?
        init(observing settings: AppSettings) {
            token = NotificationCenter.default.addObserver(
                forName: AppSettings.didChange, object: settings, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.count += 1 } }
        }
        isolated deinit { if let token { NotificationCenter.default.removeObserver(token) } }
    }

    @Test func defaults() {
        let suite = Suite(); defer { suite.cleanUp() }
        let settings = AppSettings(defaults: suite.defaults)
        #expect(settings.themeID == "builtin:system")
        #expect(AppSettings.defaultThemeID == "builtin:system")
        #expect(settings.alwaysLoadRemoteImages == false)
        #expect(settings.zoom == 1.0)
        #expect(settings.editorURL == nil)
    }

    @Test func eachPropertyRoundTripsThroughASecondInstance() {
        let suite = Suite(); defer { suite.cleanUp() }
        let first = AppSettings(defaults: suite.defaults)
        let editor = URL(fileURLWithPath: "/Applications/TextEdit.app")
        first.themeID = "builtin:github"
        first.alwaysLoadRemoteImages = true
        first.zoom = 1.5
        first.editorURL = editor

        let second = AppSettings(defaults: suite.defaults)
        #expect(second.themeID == "builtin:github")
        #expect(second.alwaysLoadRemoteImages == true)
        #expect(second.zoom == 1.5)
        #expect(second.editorURL == editor)

        first.editorURL = nil
        #expect(second.editorURL == nil)
    }

    @Test func zoomClampsToItsRange() {
        let suite = Suite(); defer { suite.cleanUp() }
        let settings = AppSettings(defaults: suite.defaults)
        settings.zoom = 10
        #expect(settings.zoom == 3.0)
        settings.zoom = 0.01
        #expect(settings.zoom == 0.5)
    }

    @Test func storedZoomOutsideTheRangeIsClampedOnRead() {
        let suite = Suite(); defer { suite.cleanUp() }
        suite.defaults.set(99.0, forKey: "zoom")
        #expect(AppSettings(defaults: suite.defaults).zoom == 3.0)
        suite.defaults.set(-4.0, forKey: "zoom")
        #expect(AppSettings(defaults: suite.defaults).zoom == 0.5)
        suite.defaults.set("junk", forKey: "zoom")
        #expect(AppSettings(defaults: suite.defaults).zoom == 1.0)
    }

    @Test func zoomStepsInExactTenths() {
        let suite = Suite(); defer { suite.cleanUp() }
        let settings = AppSettings(defaults: suite.defaults)
        for _ in 0..<10 { settings.zoomIn() }
        #expect(settings.zoom == 2.0)
        for _ in 0..<20 { settings.zoomIn() }
        #expect(settings.zoom == 3.0)
        for _ in 0..<40 { settings.zoomOut() }
        #expect(settings.zoom == 0.5)
        settings.zoomIn()
        #expect(settings.zoom == 0.6)
        settings.resetZoom()
        #expect(settings.zoom == 1.0)
    }

    @Test func didChangePostsOncePerRealChange() {
        let suite = Suite(); defer { suite.cleanUp() }
        let settings = AppSettings(defaults: suite.defaults)
        let counter = Counter(observing: settings)

        settings.themeID = "builtin:reading"
        #expect(counter.count == 1)
        settings.themeID = "builtin:reading"
        #expect(counter.count == 1)

        settings.alwaysLoadRemoteImages = true
        settings.alwaysLoadRemoteImages = true
        #expect(counter.count == 2)

        settings.zoom = 1.2
        settings.zoom = 1.2
        #expect(counter.count == 3)
        settings.zoom = 5      // 3.0
        settings.zoom = 9      // still 3.0: not a change
        #expect(counter.count == 4)
        settings.zoomIn()      // already at the top
        #expect(counter.count == 4)

        let editor = URL(fileURLWithPath: "/Applications/TextEdit.app")
        settings.editorURL = editor
        settings.editorURL = editor
        #expect(counter.count == 5)
        settings.editorURL = nil
        settings.editorURL = nil
        #expect(counter.count == 6)
    }

    @Test func resettingAnUnchangedDefaultPostsNothing() {
        let suite = Suite(); defer { suite.cleanUp() }
        let settings = AppSettings(defaults: suite.defaults)
        let counter = Counter(observing: settings)
        settings.themeID = AppSettings.defaultThemeID
        settings.zoom = 1.0
        settings.alwaysLoadRemoteImages = false
        settings.resetZoom()
        #expect(counter.count == 0)
    }

    @Test func aStoredNonFileEditorURLReadsBackNil() {
        let suite = Suite(); defer { suite.cleanUp() }
        suite.defaults.set("https://example.com/editor", forKey: "editorURL")
        #expect(AppSettings(defaults: suite.defaults).editorURL == nil)
        suite.defaults.set(42, forKey: "editorURL")
        #expect(AppSettings(defaults: suite.defaults).editorURL == nil)
    }

    @Test func settingANonFileEditorURLIsRefused() {
        let suite = Suite(); defer { suite.cleanUp() }
        let settings = AppSettings(defaults: suite.defaults)
        let counter = Counter(observing: settings)
        settings.editorURL = URL(string: "https://example.com/editor")
        #expect(settings.editorURL == nil)
        #expect(counter.count == 0)
    }
}

extension AppSettingsTests {
    @Test func nonFiniteZoomIsIgnored() {
        let suite = Suite(); defer { suite.cleanUp() }
        let settings = AppSettings(defaults: suite.defaults)
        settings.zoom = 2.0
        let counter = Counter(observing: settings)
        settings.zoom = .nan
        settings.zoom = .infinity
        settings.zoom = -.infinity
        #expect(settings.zoom == 2.0)
        #expect(counter.count == 0)
    }

    @Test func didChangeCarriesTheSettingsInstanceAsItsObject() {
        let suite = Suite(); defer { suite.cleanUp() }
        let settings = AppSettings(defaults: suite.defaults)
        let other = AppSettings(defaults: suite.defaults)
        let counter = Counter(observing: other)
        settings.themeID = "builtin:github"
        #expect(counter.count == 0)
        let own = Counter(observing: settings)
        settings.themeID = "builtin:reading"
        #expect(own.count == 1)
    }
}
