import AppKit
import Foundation
import Testing

@testable import MDPreviewApp
@testable import MDPreviewCore

/// What the hover overlay says for a link: what following it would do under the app's link rules
/// (`LinkTarget`, `LinkOpener`), as plain text with nothing in it that could act as a control or
/// reorder what is shown. The home folder is passed in, so no test reads the real one.
@Suite struct LinkStatusTests {
    let home = "/Users/someone"
    let document = URL(fileURLWithPath: "/Users/someone/Docs/plan.md")

    private func text(_ href: String) -> String? {
        LinkStatus.text(for: href, document: document, home: home)
    }

    private func display(_ href: String) -> LinkStatus.Display? {
        LinkStatus.display(for: href, document: document, home: home)
    }

    @Test func linkStatusShowsAddressesAndPaths() {
        // Web and mail links show their address.
        #expect(text("https://a.example/x") == "https://a.example/x")
        #expect(text("http://a.example:8080/x?y=1#z") == "http://a.example:8080/x?y=1#z")
        #expect(text("mailto:someone@a.example") == "mailto:someone@a.example")
        #expect(text("mailto:someone@a.example?subject=Hello") == "mailto:someone@a.example?subject=Hello")
        // A Markdown file shows the file it opens, resolved, with the home folder as ~.
        #expect(text("notes.md") == "~/Docs/notes.md")
        #expect(text("../Archive/old.md#Intro") == "~/Archive/old.md#Intro")
        #expect(text("file:///Users/someone/Docs/notes.md") == "~/Docs/notes.md")
        #expect(text("/etc/notes.md") == "/etc/notes.md")
        // Another local file is only revealed in Finder, and says so.
        #expect(text("run-me.command") == "Reveal in Finder: ~/Docs/run-me.command")
        #expect(text("/Users/someoneelse/x.pdf") == "Reveal in Finder: /Users/someoneelse/x.pdf")
        // An anchor shows itself, decoded.
        #expect(text("#section-3") == "#section-3")
        #expect(text("#caf%C3%A9") == "#café")
        #expect(text("notes.md") != nil)
        // A refused scheme says it will not be opened, naming the scheme; an empty link says nothing.
        #expect(text("javascript:x") == "Not opened: javascript links")
        #expect(text("ftp://a.example/x") == "Not opened: ftp links")
        #expect(text("") == nil)
        #expect(text("   ") == nil)
    }

    /// Never the internal address WebKit resolves a relative link to.
    @Test func linkStatusNeverShowsTheInternalAddress() {
        for href in ["notes.md", "#x", "x.pdf", "../x.md", "?q", "notes.md?x#y"] {
            let shown = text(href) ?? ""
            #expect(!shown.contains(ResourceServer.scheme), "\(href) → \(shown)")
        }
        // A document that writes the app's scheme itself is refused like any other scheme: only the
        // scheme's name is shown, never an address.
        #expect(text("mdpreview-app://doc/notes.md") == "Not opened: mdpreview-app links")
    }

    @Test func linkStatusRemovesControlAndBidiCharacters() {
        let rlo = text("https://a.example/\u{202E}gpj.exe")
        #expect(rlo != nil)
        #expect(rlo?.unicodeScalars.contains("\u{202E}") == false)
        let escape = text("\u{1B}[31m")
        #expect(escape != nil)
        #expect(escape?.unicodeScalars.contains("\u{1B}") == false)

        // Every character ControlCharacters names, in every kind of link, in every part of it.
        let controls = (0x00...0x1F).map { $0 } + (0x7F...0x9F).map { $0 }
            + [0x2028, 0x2029, 0x200E, 0x200F] + (0x202A...0x202E).map { $0 } + (0x2066...0x2069).map { $0 }
        for value in controls {
            let c = String(Unicode.Scalar(UInt32(value))!)
            let encoded = c.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? c
            for href in [
                "https://a.example/a\(c)b", "https://a.example/a\(encoded)b?q=\(encoded)#\(encoded)",
                "mailto:x@a.example?subject=\(encoded)", "no\(c)tes.md", "no\(encoded)tes.md#a\(encoded)",
                "x\(encoded).pdf", "#a\(encoded)b", "/Users/someone/\(encoded)/x.md",
            ] {
                let shown = text(href) ?? ""
                let bad = shown.unicodeScalars.first(where: ControlCharacters.contains)
                #expect(bad == nil, "U+\(String(value, radix: 16)) in \(href.debugDescription) → \(shown.debugDescription)")
            }
        }
    }

    /// A path, query or fragment that decodes to white space or a control character is shown as
    /// written (percent-encoded), so nothing that looks like a second address can follow a space.
    @Test func linkStatusKeepsSpacesEncoded() {
        #expect(text("https://evil.example/%20%E2%80%94%20https://apple.com")
            == "https://evil.example/%20%E2%80%94%20https://apple.com")
        #expect(text("https://a.example/caf%C3%A9") == "https://a.example/café")
    }

    /// `https://apple.com@evil.example/` goes to evil.example: the user part is not shown, and the
    /// host is what must stay in view.
    @Test func linkStatusShowsTheRealHost() throws {
        #expect(text("https://apple.com@evil.example/") == "https://evil.example/")
        #expect(text("https://user:secret@evil.example:8080/p") == "https://evil.example:8080/p")
        #expect(text("HTTPS://Evil.Example/Path") == "https://evil.example/Path")
        // Foundation reads a backslash in the user part as part of it (and encodes it as %5C), so
        // this goes to apple.com, which is what is shown.
        #expect(text("https://evil.example\\@apple.com/") == "https://apple.com/")
        let shown = try #require(display("https://apple.com@evil.example/login"))
        #expect(shown.key == "evil.example")
        #expect(shown.kept == "https://")
    }

    /// An internationalised host is shown in its ASCII (punycode) form, as macOS's `URL` gives it,
    /// so a look-alike such as Cyrillic "а" in "аpple.com" cannot pass as the real name.
    @Test func linkStatusShowsInternationalHostsInASCII() {
        #expect(text("https://аpple.com/") == "https://xn--pple-43d.com/")
        #expect(text("https://bücher.example/a") == "https://xn--bcher-kva.example/a")
        let encoded = text("https://%D0%B0pple.com/") ?? ""
        #expect(encoded.unicodeScalars.allSatisfy { $0.isASCII }, "\(encoded)")
        #expect(!encoded.contains("apple.com"))
        #expect(text("mailto:a@аpple.com")?.unicodeScalars.allSatisfy { $0.isASCII } == true)
    }

    /// The text is cut at 2,000 characters, keeping the scheme and host and the end of the address.
    @Test func linkStatusIsCutAt2000Characters() throws {
        let path = String(repeating: "a", count: 5_000) + "/end"
        let shown = try #require(text("https://a.example/" + path))
        #expect(shown.count <= 2_000)
        #expect(shown.hasPrefix("https://a.example/"))
        #expect(shown.hasSuffix("/end"))
        #expect(shown.contains("…"))
        let host = String(repeating: "b", count: 3_000) + ".evil.example"
        let long = try #require(text("https://" + host + "/x"))
        #expect(long.count <= 2_000)
        #expect(long.contains("b.evil.example"))
    }

    // MARK: Fitting the width

    /// Width as characters, so the tests need no font.
    private static func width(_ text: String) -> CGFloat { CGFloat(text.count) }

    @Test func fittingKeepsTheHostAndCutsTheMiddleOfThePath() throws {
        let short = try #require(display("https://a.example/x"))
        #expect(LinkStatus.fitted(short, maxWidth: 100, width: Self.width) == "https://a.example/x")

        let long = try #require(display("https://evil.example/" + String(repeating: "p", count: 200) + "/last"))
        let fitted = LinkStatus.fitted(long, maxWidth: 40, width: Self.width)
        #expect(fitted.count <= 40)
        #expect(fitted.hasPrefix("https://evil.example/"))
        #expect(fitted.hasSuffix("/last"))
        #expect(fitted.contains("…"))
    }

    /// A host too long for the width keeps its end, the part that names who really owns it, and
    /// is never pushed out of view by a long start such as "apple.com.".
    @Test func fittingKeepsTheEndOfALongHost() throws {
        let host = "apple.com." + String(repeating: "a", count: 300) + ".evil.example"
        let shown = try #require(display("https://" + host + "/" + String(repeating: "x", count: 100)))
        let fitted = LinkStatus.fitted(shown, maxWidth: 40, width: Self.width)
        #expect(fitted.count <= 40)
        #expect(fitted.hasPrefix("https://…"))
        #expect(fitted.hasSuffix("a.evil.example"))
        #expect(!fitted.contains("apple.com"))
    }

    @Test func fittingAPathKeepsTheFileName() throws {
        let shown = try #require(display(String(repeating: "folder/", count: 40) + "notes.md"))
        let fitted = LinkStatus.fitted(shown, maxWidth: 30, width: Self.width)
        #expect(fitted.count <= 30)
        #expect(fitted.hasPrefix("~/Docs/"))
        #expect(fitted.hasSuffix("notes.md"))
    }
}

/// The overlay itself: AppKit, outside the page, so WebKit's find, the match count, selection,
/// printing and magnification never see it. Nothing here shows a window.
@MainActor @Suite struct LinkStatusOverlayTests {
    private func makeContainer(center: NotificationCenter = NotificationCenter()) -> (NSView, LinkStatusOverlay) {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let overlay = LinkStatusOverlay(notificationCenter: center, increasesContrast: { false })
        overlay.attach(to: container)
        overlay.pointerLocation = { nil }
        container.layoutSubtreeIfNeeded()
        overlay.maximumWidth = container.bounds.width * 2 / 3
        return (container, overlay)
    }

    private func display(_ href: String) -> LinkStatus.Display? {
        LinkStatus.display(for: href, document: URL(fileURLWithPath: "/tmp/doc.md"), home: "/Users/someone")
    }

    @Test func showsTextAndHides() {
        let (_, overlay) = makeContainer()
        #expect(overlay.isHidden)
        overlay.show(display("https://apple.com@evil.example/"))
        #expect(!overlay.isHidden)
        #expect(overlay.shownText == "https://evil.example/")
        overlay.show(nil)
        #expect(overlay.isHidden)
        overlay.show(display("https://a.example/"))
        overlay.hide()
        #expect(overlay.isHidden)
    }

    /// It takes no clicks, is not an accessibility element (so VoiceOver neither lands on it nor
    /// hears it change), and its text cannot be selected.
    @Test func takesNoClicksAndIsNotAnnounced() {
        let (container, overlay) = makeContainer()
        overlay.show(display("https://a.example/"))
        container.layoutSubtreeIfNeeded()
        let inside = NSPoint(x: overlay.frame.midX, y: overlay.frame.midY)
        #expect(overlay.hitTest(inside) == nil)
        #expect(container.hitTest(inside) !== overlay)
        for view in [overlay] + subviews(of: overlay) {
            #expect(!view.isAccessibilityElement(), "\(view)")
            if let field = view as? NSTextField { #expect(!field.isSelectable && !field.isEditable) }
        }
    }

    @Test func sitsAtTheBottomLeadingCornerAndAvoidsThePointer() {
        let (container, overlay) = makeContainer()
        overlay.show(display("https://a.example/"))
        container.layoutSubtreeIfNeeded()
        #expect(overlay.side == .leading)
        #expect(overlay.frame.minX == LinkStatusOverlay.inset)
        #expect(overlay.frame.minY == LinkStatusOverlay.inset)
        #expect(overlay.frame.width <= container.bounds.width * 2 / 3)

        // Shown while the pointer is where it would go: it goes to the trailing corner instead.
        overlay.pointerLocation = { NSPoint(x: LinkStatusOverlay.inset + 2, y: LinkStatusOverlay.inset + 2) }
        overlay.show(display("https://b.example/"))
        container.layoutSubtreeIfNeeded()
        #expect(overlay.side == .trailing)
        #expect(overlay.frame.maxX == container.bounds.width - LinkStatusOverlay.inset)

        // The pointer elsewhere: back at the leading corner for the next link.
        overlay.pointerLocation = { NSPoint(x: 300, y: 300) }
        overlay.show(display("https://c.example/"))
        container.layoutSubtreeIfNeeded()
        #expect(overlay.side == .leading)
    }

    @Test func sideAvoidsThePointer() {
        let frame = NSRect(x: 6, y: 6, width: 100, height: 20)
        #expect(LinkStatusOverlay.Side.avoiding(pointer: nil, leadingFrame: frame) == .leading)
        #expect(LinkStatusOverlay.Side.avoiding(pointer: NSPoint(x: 50, y: 10), leadingFrame: frame) == .trailing)
        #expect(LinkStatusOverlay.Side.avoiding(pointer: NSPoint(x: 200, y: 10), leadingFrame: frame) == .leading)
    }

    /// A long address is fitted to two thirds of the page's width, keeping the host.
    @Test func fitsTwoThirdsOfTheWidth() {
        let (container, overlay) = makeContainer()
        overlay.show(display("https://evil.example/" + String(repeating: "segment/", count: 200) + "end"))
        container.layoutSubtreeIfNeeded()
        #expect(overlay.frame.width <= container.bounds.width * 2 / 3 + 0.5)
        #expect(overlay.shownText.hasPrefix("https://evil.example/"))
        #expect(overlay.shownText.hasSuffix("end"))
        #expect(overlay.shownText.contains("…"))
    }

    /// Any menu opening (the page's context menu or the menu bar) hides it.
    @Test func hidesWhenAMenuOpens() {
        let center = NotificationCenter()
        let (_, overlay) = makeContainer(center: center)
        overlay.show(display("https://a.example/"))
        center.post(name: NSMenu.didBeginTrackingNotification, object: NSMenu())
        #expect(overlay.isHidden)
    }

    @Test func increaseContrastAddsABorder() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        var contrast = true
        let overlay = LinkStatusOverlay(notificationCenter: NotificationCenter(), increasesContrast: { contrast })
        overlay.attach(to: container)
        #expect(overlay.borderWidth > 0)
        contrast = false
        overlay.accessibilityDisplayOptionsChanged()
        #expect(overlay.borderWidth == 0)
    }
}

/// The page reports the raw `href` of the link under the pointer as it changes, through the same
/// message path as a click (`DocumentPage.receive`, main frame and the app's own scheme only). The
/// tests send the page the events a pointer would make; nothing moves the real pointer.
@Suite(.serialized, .webPages) @MainActor struct LinkStatusPageTests {
    private static let document = DocumentPageTests.blocks([
        "# Links", "[up](../x.md)", "[web *em*](https://b.example/)", "Plain words here.",
    ])

    private func hovers(_ h: WebHarness, from start: Int = 0) -> [String?] {
        h.messages.dropFirst(start).compactMap { if case .hover(let href) = $0 { href } else { nil } }
    }

    /// Script that sends `type` to `target` with `related` as the element the pointer came from or
    /// goes to (null when outside the page).
    private static func pointer(_ type: String, _ target: String, related: String = "null") -> String {
        "(\(target)).dispatchEvent(new MouseEvent('\(type)', { bubbles: true, relatedTarget: \(related) }));"
    }

    private static let firstLink = "document.querySelectorAll('#doc a')[0]"
    private static let secondLink = "document.querySelectorAll('#doc a')[1]"
    private static let emphasis = "document.querySelector('#doc a em')"
    private static let plain = DocumentPageTests.paragraph("Plain")

    private func settle(_ h: WebHarness) async throws {
        try await h.js("await new Promise(r => setTimeout(r, 200))")
    }

    @Test func hoverSendsTheRawHrefAndNullOnLeaving() async throws {
        try await DocumentPageTests.withPage { h in
            try await h.render(Self.document)
            let start = h.messages.count
            try await h.js(Self.pointer("mouseover", Self.firstLink))
            #expect(try await h.nextMessage(from: start) { $0 == .hover("../x.md") } == .hover("../x.md"))
            try await h.js(Self.pointer("mouseout", Self.firstLink, related: Self.plain)
                + Self.pointer("mouseover", Self.plain, related: Self.firstLink))
            try await h.nextMessage(from: start) { $0 == .hover(nil) }
            // Into the emphasis inside the second link, then onto the link itself: one report.
            try await h.js(Self.pointer("mouseover", Self.emphasis, related: Self.plain))
            try await h.js(Self.pointer("mouseout", Self.emphasis, related: Self.secondLink)
                + Self.pointer("mouseover", Self.secondLink, related: Self.emphasis))
            // Out of the page altogether.
            try await h.js(Self.pointer("mouseout", Self.secondLink))
            try await h.nextMessage(from: start + 2) { $0 == .hover(nil) }
            try await settle(h)
            #expect(hovers(h, from: start) == ["../x.md", nil, "https://b.example/", nil])
        }
    }

    /// Only a change of link is reported: moving over plain text, the app's own bar or the page
    /// outside the document sends nothing at all.
    @Test func nothingIsSentAwayFromLinks() async throws {
        try await DocumentPageTests.withPage { h in
            try await h.render(Self.document)
            h.page.setRemoteImageNotice(count: 2)
            let start = h.messages.count
            try await h.js(Self.pointer("mouseover", Self.plain)
                + Self.pointer("mouseover", "document.querySelector('#mdp-remote-images button')")
                + Self.pointer("mouseover", "document.body")
                + Self.pointer("mouseout", Self.plain, related: "document.body"))
            try await settle(h)
            #expect(hovers(h, from: start).isEmpty)
        }
    }

    @Test func scrollingHidesTheStatus() async throws {
        try await DocumentPageTests.withPage { h in
            try await h.render(Self.document)
            let start = h.messages.count
            try await h.js(Self.pointer("mouseover", Self.firstLink))
            try await h.nextMessage(from: start) { $0 == .hover("../x.md") }
            try await h.js("window.dispatchEvent(new Event('scroll'))")
            try await h.nextMessage(from: start) { $0 == .hover(nil) }
            // The same link again is reported again.
            try await h.js(Self.pointer("mouseover", Self.firstLink))
            try await h.nextMessage(from: start + 2) { $0 == .hover("../x.md") }
        }
    }

    @Test func applyingContentHidesTheStatus() async throws {
        try await DocumentPageTests.withPage { h in
            try await h.render(Self.document)
            let start = h.messages.count
            try await h.js(Self.pointer("mouseover", Self.secondLink))
            try await h.nextMessage(from: start) { $0 == .hover("https://b.example/") }
            try await h.render(Self.document + "\nMore.\n")
            try await h.nextMessage(from: start) { $0 == .hover(nil) }
        }
    }
}

/// The window shows the page's hover reports in the overlay, as `LinkStatus` words them, and hides
/// it when the page changes, the window stops being key or the page is replaced.
@MainActor @Suite(.webPages) struct LinkStatusWindowTests {
    @Test func hoverReportsShowAndHideTheOverlay() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let overlay = controller.linkStatus
        #expect(overlay.isHidden)

        controller.page.onMessage?(.hover("https://apple.com@evil.example/"))
        #expect(!overlay.isHidden)
        #expect(overlay.shownText == "https://evil.example/")
        controller.page.onMessage?(.hover("other.md#part"))
        // The resolved path, fitted to the window (its middle may give way), ending with the file.
        #expect(overlay.shownText.hasPrefix("/"))
        #expect(overlay.shownText.hasSuffix("/other.md#part"))
        controller.page.onMessage?(.hover(nil))
        #expect(overlay.isHidden)

        controller.page.onMessage?(.hover("#x"))
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        #expect(overlay.isHidden)

        controller.page.onMessage?(.hover("#x"))
        controller.page.onApply?()
        #expect(overlay.isHidden)

        // A hover is not the session's business, and opens nothing.
        #expect(fixture.opened.isEmpty)
    }

    /// The overlay is a sibling above the web view, never inside it: WebKit's find, the match count,
    /// selection, printing and pinch magnification act on the web view alone.
    @Test func overlayIsOutsideTheWebView() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop() }
        let overlay = controller.linkStatus
        let webView = controller.page.webView
        #expect(!subviews(of: webView).contains(overlay))
        let container = try #require(webView.superview)
        #expect(overlay.superview === container)
        #expect(container.subviews.firstIndex(of: overlay)! > container.subviews.firstIndex(of: webView)!)
        controller.page.onMessage?(.hover("https://a.example/"))
        webView.magnification = 2
        container.layoutSubtreeIfNeeded()
        #expect(overlay.frame.minY == LinkStatusOverlay.inset)
        #expect(!overlay.isHidden)
    }

    /// From the page's own event to the overlay, end to end, in an off-screen window.
    @Test func pointerOverALinkInThePageShowsItsDestination() async throws {
        let fixture = try WindowFixture("# Title\n\n[a link](https://a.example/path)\n")
        defer { fixture.cleanUp() }
        let controller = try fixture.makeController()
        defer { controller.stop(); controller.window?.orderOut(nil) }
        #expect(await showOffScreen(controller))
        _ = try await controller.page.evaluateForTesting(
            "document.querySelector('#doc a').dispatchEvent(new MouseEvent('mouseover', { bubbles: true }))")
        #expect(await eventually { controller.linkStatus.shownText == "https://a.example/path" && !controller.linkStatus.isHidden })
        // The words are the app's, outside the page: nothing in the page holds them.
        let text = try await controller.page.evaluateForTesting("return document.documentElement.textContent") as? String
        #expect(text?.contains("a.example") == false)
        _ = try await controller.page.evaluateForTesting(
            "document.querySelector('#doc a').dispatchEvent(new MouseEvent('mouseout', { bubbles: true }))")
        #expect(await eventually { controller.linkStatus.isHidden })
    }
}
