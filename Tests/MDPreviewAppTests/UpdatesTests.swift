import AppKit
import Foundation
import Testing

@testable import MDPreviewApp

/// Stands in for Sparkle: records what the app asks of it, and never reaches the network or shows
/// a window.
@MainActor final class FakeUpdates: UpdateChecking {
    var isAvailable = true
    var canCheckForUpdates = true
    var automaticallyChecksForUpdates = false
    private(set) var checks = 0
    func checkForUpdates() { checks += 1 }
}

/// Check for Updates… and Settings' update controls, against a fake updater, and the Info.plist keys
/// Sparkle reads. Nothing here starts Sparkle (the Swift package does not link it).
@MainActor @Suite struct UpdatesTests {
    /// Services of the test's own: a temporary folder and a defaults suite, both removed by `cleanUp`.
    final class Fixture {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "mdpreview-updates-\(UUID().uuidString)", directoryHint: .isDirectory)
        let suiteName = "mdpreview.tests.updates.\(UUID().uuidString)"
        let services: AppServices

        @MainActor init() throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            services = AppServices(supportFolder: folder, defaults: try #require(UserDefaults(suiteName: suiteName)))
        }

        func cleanUp() {
            UserDefaults().removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: folder)
        }
    }

    static let checkAction = #selector(AppDelegate.checkForUpdates(_:))

    static func items(of menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { [$0] + ($0.submenu.map(items(of:)) ?? []) }
    }

    static func build(checksForUpdates: Bool) -> NSMenu {
        let themes = [Theme(id: "builtin:system", name: "System", appearance: .auto, isBuiltIn: true)]
        return MainMenu.build(themes: themes, selectedThemeID: "builtin:system", editorName: nil,
                              checksForUpdates: checksForUpdates)
    }

    // MARK: - The menu item

    @Test func checkForUpdatesFollowsTheUpdater() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let updates = FakeUpdates()
        let delegate = AppDelegate(services: fixture.services, acknowledgementsURL: nil, documentWindows: { [] },
                                   updates: updates)
        let item = try #require(Self.items(of: delegate.makeMainMenu()).first { $0.action == Self.checkAction })
        #expect(item.title == "Check for Updates…")

        updates.canCheckForUpdates = false
        #expect(!delegate.validateMenuItem(item))
        updates.canCheckForUpdates = true
        #expect(delegate.validateMenuItem(item))
        // A build without a key: greyed out whatever Sparkle would say.
        updates.isAvailable = false
        #expect(!delegate.validateMenuItem(item))
        updates.isAvailable = true

        delegate.checkForUpdates(item)
        #expect(updates.checks == 1)
    }

    @Test func checkForUpdatesSitsAfterAbout() throws {
        let app = try #require(Self.build(checksForUpdates: true).items.first?.submenu)
        let titles = app.items.filter { !$0.isSeparatorItem }.map(\.title)
        #expect(Array(titles.prefix(3)) == ["About mdPreview", "Check for Updates…", "Acknowledgements"])
        let item = try #require(app.items.first { $0.action == Self.checkAction })
        #expect(item.keyEquivalent.isEmpty)
    }

    /// Under `swift test` there is no updater (the package does not link Sparkle): no item at all.
    @Test func noUpdaterMeansNoItem() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let delegate = AppDelegate(services: fixture.services, acknowledgementsURL: nil, documentWindows: { [] })
        #expect(delegate.updates == nil)
        #expect(!Self.items(of: delegate.makeMainMenu()).contains { $0.action == Self.checkAction })
        #expect(!Self.items(of: Self.build(checksForUpdates: false)).contains { $0.action == Self.checkAction })
        let item = NSMenuItem(title: "Check for Updates…", action: Self.checkAction, keyEquivalent: "")
        #expect(!delegate.validateMenuItem(item))
        delegate.checkForUpdates(item)
    }

    // MARK: - Settings

    @Test func settingsChangeTheAutomaticChecksAndCheckNow() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let updates = FakeUpdates()
        let model = SettingsModel(settings: fixture.services.settings, catalog: fixture.services.themes,
                                  updates: updates)
        #expect(model.showsUpdates)
        #expect(model.updatesAvailable)
        #expect(!model.checksAutomatically)

        model.setChecksAutomatically(true)
        #expect(updates.automaticallyChecksForUpdates)
        #expect(model.checksAutomatically)

        // Sparkle's own prompt (second launch) may change it behind Settings' back: shown when it next opens.
        updates.automaticallyChecksForUpdates = false
        model.refresh()
        #expect(!model.checksAutomatically)

        #expect(model.canCheckNow)
        model.checkNow()
        #expect(updates.checks == 1)
        updates.canCheckForUpdates = false
        model.refresh()
        #expect(!model.canCheckNow)
    }

    @Test func settingsGreyOutUpdatesInABuildWithoutAKey() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let updates = FakeUpdates()
        updates.isAvailable = false
        let model = SettingsModel(settings: fixture.services.settings, catalog: fixture.services.themes,
                                  updates: updates)
        #expect(model.showsUpdates)
        #expect(!model.updatesAvailable)
        #expect(!model.canCheckNow)
        model.setChecksAutomatically(true)
        model.checkNow()
        #expect(!updates.automaticallyChecksForUpdates)
        #expect(updates.checks == 0)
    }

    @Test func settingsWithoutAnUpdaterShowNoUpdates() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let model = SettingsModel(settings: fixture.services.settings, catalog: fixture.services.themes)
        #expect(!model.showsUpdates)
        #expect(!model.canCheckNow)
    }

    // MARK: - Starting Sparkle only with a key

    static let feed = "https://github.com/jaydenk/mdPreview/releases/latest/download/appcast.xml"
    static func randomKey(bytes: Int = 32) -> String {
        Data((0..<bytes).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
    }

    @Test func aPublicKeyIsFortyFourBase64CharactersOfThirtyTwoBytes() {
        #expect(UpdateConfiguration.isWellFormedPublicKey(Self.randomKey()))
        #expect(!UpdateConfiguration.isWellFormedPublicKey(nil))
        #expect(!UpdateConfiguration.isWellFormedPublicKey(""))
        #expect(!UpdateConfiguration.isWellFormedPublicKey(String(Self.randomKey().dropLast())))
        #expect(!UpdateConfiguration.isWellFormedPublicKey(Self.randomKey(bytes: 64)))
        #expect(!UpdateConfiguration.isWellFormedPublicKey(Self.randomKey(bytes: 31)))
        #expect(!UpdateConfiguration.isWellFormedPublicKey(" " + Self.randomKey().dropFirst()))
        #expect(!UpdateConfiguration.isWellFormedPublicKey(32))
        #expect(!UpdateConfiguration.isWellFormedPublicKey("NO KEY YET: see docs/releasing.md"))
        // Thirty-two zero bytes have a key's shape but are no one's key (a placeholder someone typed).
        #expect(!UpdateConfiguration.isWellFormedPublicKey(Data(count: 32).base64EncodedString()))
    }

    /// Without a well-formed key, or with a feed that is not `https`, Sparkle is never started: the
    /// app gets an updater that is greyed out and sends nothing.
    @Test func sparkleStartsOnlyWithAKeyAndAnHTTPSFeed() {
        var started = 0
        func make(_ info: [String: Any]) -> any UpdateChecking {
            Updates.make(info: info) {
                started += 1
                return FakeUpdates()
            }
        }
        for info: [String: Any] in [
            [:],
            ["SUFeedURL": Self.feed],
            ["SUFeedURL": Self.feed, "SUPublicEDKey": "NO KEY YET: see docs/releasing.md"],
            ["SUFeedURL": "http://github.com/appcast.xml", "SUPublicEDKey": Self.randomKey()],
            ["SUFeedURL": "not a url", "SUPublicEDKey": Self.randomKey()],
            ["SUPublicEDKey": Self.randomKey()],
        ] {
            let updater = make(info)
            #expect(!updater.isAvailable, "\(info)")
            #expect(!updater.canCheckForUpdates)
            updater.automaticallyChecksForUpdates = true
            #expect(!updater.automaticallyChecksForUpdates)
            updater.checkForUpdates()
        }
        #expect(started == 0)
        let updater = make(["SUFeedURL": Self.feed, "SUPublicEDKey": Self.randomKey()])
        #expect(started == 1)
        #expect(updater.isAvailable)
    }

    // MARK: - App/Info.plist

    /// The app target's Info.plist, read from the repository (the Swift package does not build it).
    static func plist() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "App/Info.plist")
        let data = try Data(contentsOf: url)
        return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    @Test func infoPlistHasTheSparkleKeys() throws {
        let info = try Self.plist()
        #expect(info["SUFeedURL"] as? String == Self.feed)
        #expect(UpdateConfiguration.feedURL(in: info)?.scheme == "https")
        // The one place the public key lives. Until the owner adds it (docs/releasing.md), a marked
        // placeholder that names the step; once added, it must be a well-formed key, so a key pasted
        // short or with a stray character fails here rather than in every reader's copy.
        let key = try #require(info["SUPublicEDKey"] as? String)
        if !UpdateConfiguration.isWellFormedPublicKey(key) {
            #expect(key.hasPrefix("NO KEY YET") && key.contains("docs/releasing.md"), "SUPublicEDKey is \(key)")
            // And the placeholder leaves updates unavailable: Sparkle is never started.
            #expect(!UpdateConfiguration.isComplete(info))
        }
        #expect(info["SUEnableSystemProfiling"] as? Bool == false)
        #expect(info["SUVerifyUpdateBeforeExtraction"] as? Bool == true)
        #expect(info["SURequireSignedFeed"] as? Bool == true)
        // Unset, so automatic checks start only after the reader says yes to Sparkle's prompt.
        #expect(info["SUEnableAutomaticChecks"] == nil)
        // Every install is the reader's choice: Sparkle may never download and install on its own, and its
        // windows offer no switch for it (SPUUpdaterSettings.m: automaticallyDownloadsUpdates needs
        // allowsAutomaticUpdates, which this key fixes to NO).
        #expect(info["SUAllowsAutomaticUpdates"] as? Bool == false)
        #expect(info["SUAutomaticallyUpdate"] == nil || info["SUAutomaticallyUpdate"] as? Bool == false)
        // Release notes are shown without scripts (Sparkle's default when this key is absent).
        #expect(info["SUEnableJavaScript"] == nil || info["SUEnableJavaScript"] as? Bool == false)
        // Neither XPC service: the app is not sandboxed (Sparkle's sandboxing guide).
        #expect(info["SUEnableInstallerLauncherService"] == nil)
        #expect(info["SUEnableDownloaderService"] == nil)
        // Sparkle compares CFBundleVersion, which comes from the project's whole-number build.
        #expect(info["CFBundleVersion"] as? String == "$(CURRENT_PROJECT_VERSION)")
    }
}
