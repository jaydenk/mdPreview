import MDPreviewApp
import Sparkle

/// The app's updater: Sparkle's standard controller, which shows its own windows (the permission
/// prompt on the second launch, the update's notes, the progress) and reads its settings from
/// Info.plist: the feed, the public key, signed feeds, verification before extraction and no system
/// profile. Made only by `Updates.make`, so only when the plist holds a key.
@MainActor final class SparkleUpdates: UpdateChecking {
    private let controller = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)

    var isAvailable: Bool { true }
    var canCheckForUpdates: Bool { controller.updater.canCheckForUpdates }
    var automaticallyChecksForUpdates: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }
    func checkForUpdates() { controller.checkForUpdates(nil) }
}
