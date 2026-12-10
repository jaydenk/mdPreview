import AppKit
import Testing
import WebKit

/// Puts `window` on screen far away from every display, so WebKit lays its page out and draws it,
/// without AppKit's animation for ordering a window in or out.
///
/// The test runner never runs `NSApplication`'s event loop, and there that animation
/// (`_NSWindowTransformAnimation`, which a titled window's default `animationBehavior` runs)
/// never finishes: every window ordered in or out leaves a libdispatch worker thread blocked in
/// `-[NSAnimation _runBlocking]` for the rest of the process. libdispatch starts at most 64 such
/// threads; once they are all taken, nothing queued on a global queue runs again, so Swift timers
/// (`Task.sleep`, and with it every harness timeout) and WebKit's script replies stop arriving and
/// the web tests in flight hang. Every test window is ordered in through here.
@MainActor func orderInOffScreen(_ window: NSWindow) {
    window.animationBehavior = .none
    window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
    window.orderFrontRegardless()
}

/// Has WebKit treat `webView`'s page as seen although its window is off every display, so the page's
/// CSS animations run (a notice's entrance, which starts at opacity 0) and a test can tell what a
/// reader would see. Puts nothing on a display and takes no focus.
///
/// A window ordered in by `orderInOffScreen(_:)` is occluded, and WebKit then reports the page as
/// hidden (`document.visibilityState`) and holds its animations at their first frame. It does that
/// only while it watches the window's occlusion, which `-[WKWebView _setWindowOcclusionDetectionEnabled:]`
/// turns off. That method is not in the public SDK, so it is called by name, and the test fails
/// rather than going on without it.
@MainActor func drawAsIfOnScreen(_ webView: WKWebView, sourceLocation: SourceLocation = #_sourceLocation) throws {
    let setter = Selector(("_setWindowOcclusionDetectionEnabled:"))
    try #require(webView.responds(to: setter), "WebKit no longer offers \(setter)", sourceLocation: sourceLocation)
    typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
    unsafeBitCast(webView.method(for: setter), to: Setter.self)(webView, setter, false)
}
