import AppKit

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
