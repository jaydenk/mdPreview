import AppKit

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {}

@MainActor public enum MDPreviewApplication {
    public static func run() -> Never {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        application.run()
        exit(0)
    }
}
