import AppKit
import MDPreviewApp

// The application object first, so Sparkle finds it when it starts.
_ = NSApplication.shared
// Sparkle starts only when Info.plist holds an https feed and a well-formed public key; a build
// without the key gets an updater that is greyed out and sends nothing (Updates.make).
MDPreviewApplication.run(updates: Updates.make(info: Bundle.main.infoDictionary ?? [:]) { SparkleUpdates() })
