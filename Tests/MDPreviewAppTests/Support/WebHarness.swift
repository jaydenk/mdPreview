import AppKit
import Foundation
import MDPreviewCore
import Synchronization
import Testing
import WebKit

@testable import MDPreviewApp

struct HarnessTimeout: Error, CustomStringConvertible {
    var what: String
    var description: String { "timed out waiting for \(what)" }
}

/// A script returned something other than the type the test asked for.
struct UnexpectedResult: Error, CustomStringConvertible {
    var expected: String
    var value: String
    var description: String { "expected \(expected), got \(value)" }
}

/// What the harness's server sees from outside the main actor: the remote-image switch and every fetch.
final class HarnessNetwork: Sendable {
    let allowRemote = Mutex(false)
    let fetched = Mutex<[URL]>([])

    /// A 2 × 2 PNG, so a fetched remote image really displays.
    static let png: Data = {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.setColor(.red, atX: 0, y: 0)
        return rep.representation(using: .png, properties: [:])!
    }()

    func fetch(_ url: URL) async throws -> (Data, URLResponse) {
        fetched.withLock { $0.append(url) }
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "image/png"])!
        return (Self.png, response)
    }
}

/// Holds back the answer to every theme stylesheet whose id starts "held" until the test (or the
/// harness's `close`) releases them, so a test can act while a theme is still loading, or see what
/// a load that never settles does.
final class ThemeGate: Sendable {
    private let state = Mutex<(isOpen: Bool, waiting: [CheckedContinuation<Void, Never>])>((false, []))

    /// Returns once the gate is open.
    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let isOpen = state.withLock { state in
                if !state.isOpen { state.waiting.append(continuation) }
                return state.isOpen
            }
            if isOpen { continuation.resume() }
        }
    }

    /// Answers every held stylesheet, and any asked for from now on.
    func open() {
        let waiting = state.withLock { state in
            state.isOpen = true
            defer { state.waiting = [] }
            return state.waiting
        }
        for continuation in waiting { continuation.resume() }
    }
}

/// Records the announcements a page or window asks for, in place of the real accessibility system.
@MainActor final class AnnouncementLog {
    var items: [String] = []
}

/// A `DocumentPage` in an off-screen 800 × 600 window, over a `ResourceServer` with a temporary
/// document folder and a recording `fetch`.
@MainActor
final class WebHarness {
    static let timeout: Duration = .seconds(10)

    let page: DocumentPage
    let window: NSWindow
    let folder: URL
    let network = HarnessNetwork()
    let heldThemes = ThemeGate()
    /// What the page would have VoiceOver announce; nothing reaches the real accessibility system.
    let announced = AnnouncementLog()

    private(set) var messages: [PageMessage] = []
    private(set) var links: [String] = []
    private var chunks: [Chunk] = []
    private var tasksEnabled = true
    private var waiters: [UUID: (from: Int, match: (PageMessage) -> Bool, resume: (PageMessage?) -> Void)] = [:]

    /// Loads the shell and waits for `ready`. `load: false` leaves that to the test.
    static func make(load: Bool = true, sourceLocation: SourceLocation = #_sourceLocation) async throws -> WebHarness {
        requirePageSlot(sourceLocation: sourceLocation)
        let harness = WebHarness()
        if load {
            harness.page.load()
            _ = try await harness.nextMessage(from: 0) { $0 == .ready }
        }
        return harness
    }

    private init() {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("mdpreview-web-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let folder = folder
        let network = network
        let heldThemes = heldThemes
        let server = ResourceServer(
            documentFolder: { folder },
            themeCSS: { id in
                if id.hasPrefix("held") { await heldThemes.wait() }
                return WebHarness.themeCSS(id)
            },
            allowRemoteImages: { network.allowRemote.withLock { $0 } },
            fetch: { try await network.fetch($0) })
        let announced = announced
        page = DocumentPage(server: server, announce: { announced.items.append($0) })
        window = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: 800, height: 600), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = page.webView
        orderInOffScreen(window)
        page.onMessage = { [weak self] in self?.record($0) }
        page.onLink = { [weak self] in self?.recordLink($0) }
    }

    /// The harness's themes: "missing" has no stylesheet (404, so the page keeps base.css's
    /// fallbacks); an id starting "roomy" or "held" has much larger type, so the page reflows when
    /// it arrives (a "held" one only once `heldThemes` is opened); any other id only names itself in
    /// a custom property.
    nonisolated static func themeCSS(_ id: String) -> Data? {
        if id == "missing" { return nil }
        if id.hasPrefix("roomy") || id.hasPrefix("held") {
            return Data(":root { --mdp-test-theme: \"\(id)\"; --mdp-font-size: 26px; --mdp-line-height: 2.2; }".utf8)
        }
        return Data(":root { --mdp-test-theme: \"\(id)\"; }".utf8)
    }

    /// Releases any held stylesheet, takes the web view out of its window and deletes the document folder.
    func close() {
        heldThemes.open()
        window.orderOut(nil)
        window.contentView = nil
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Messages

    private func record(_ message: PageMessage) {
        messages.append(message)
        let index = messages.count - 1
        for (id, waiter) in waiters where index >= waiter.from && waiter.match(message) {
            waiters[id] = nil
            waiter.resume(message)
        }
    }

    /// The first message at or after index `from` of `messages` that matches, waiting up to ten seconds.
    @discardableResult
    func nextMessage(from: Int? = nil, where match: @escaping (PageMessage) -> Bool) async throws -> PageMessage {
        let from = from ?? messages.count
        if let found = messages.dropFirst(from).first(where: match) { return found }
        let id = UUID()
        let result: PageMessage? = await withCheckedContinuation { continuation in
            let timeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.timeout)
                guard !Task.isCancelled else { return }
                self?.waiters.removeValue(forKey: id)?.resume(nil)
            }
            waiters[id] = (from, match, { timeout.cancel(); continuation.resume(returning: $0) })
        }
        guard let result else { throw HarnessTimeout(what: "a page message") }
        return result
    }

    private var linkWaiters: [UUID: (String?) -> Void] = [:]

    private func recordLink(_ href: String) {
        links.append(href)
        let waiting = linkWaiters
        linkWaiters = [:]
        for resume in waiting.values { resume(href) }
    }

    /// The next href passed to `onLink`, waiting up to ten seconds.
    func nextLink(after count: Int) async throws -> String {
        if links.count > count { return links[count] }
        let id = UUID()
        let result: String? = await withCheckedContinuation { continuation in
            let timeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.timeout)
                guard !Task.isCancelled else { return }
                self?.linkWaiters.removeValue(forKey: id)?(nil)
            }
            linkWaiters[id] = { timeout.cancel(); continuation.resume(returning: $0) }
        }
        guard let result else { throw HarnessTimeout(what: "a link") }
        return result
    }

    // MARK: Documents

    static func fixture(_ name: String) throws -> String {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "md", subdirectory: "Fixtures"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    func renderOptions(allowRemoteImages: Bool = false) -> RenderOptions {
        RenderOptions(allowRemoteImages: allowRemoteImages, tasksEnabled: tasksEnabled, highlights: { _ in nil })
    }

    /// Parses and renders `markdown`, patches the page from the previous chunks and waits for the
    /// scroll report that every `apply` sends. Returns the parsed document.
    @discardableResult
    func render(_ markdown: String, allowRemoteImages: Bool = false, tasksEnabled: Bool = true, revision: Int = 0)
        async throws
        -> Document
    {
        self.tasksEnabled = tasksEnabled
        let document = MarkdownParser.parse(Data(markdown.utf8))
        let rendered = HTMLRenderer.render(document, options: renderOptions(allowRemoteImages: allowRemoteImages))
        try await apply(rendered.chunks, revision: revision)
        return document
    }

    /// Patches the page to show `newChunks` and waits for the scroll report that follows.
    func apply(_ newChunks: [Chunk], revision: Int = 0) async throws {
        guard var patch = PagePatch.between(chunks, newChunks) else { return }
        patch.revision = revision
        chunks = newChunks
        let start = messages.count
        page.apply(patch)
        try await nextMessage(from: start) { if case .scroll = $0 { true } else { false } }
    }

    /// A script statement applying the patch from the page's chunks to those of `markdown`, for a
    /// test that must make other calls in the same turn of the page. The harness takes the new
    /// chunks as shown; the test runs the statement.
    func applyStatement(_ markdown: String, revision: Int = 0) throws -> String {
        let document = MarkdownParser.parse(Data(markdown.utf8))
        let newChunks = HTMLRenderer.render(document, options: renderOptions()).chunks
        var patch = try #require(PagePatch.between(chunks, newChunks))
        patch.revision = revision
        chunks = newChunks
        let object: [String: Any] = [
            "keep": patch.keep, "remove": patch.remove, "insert": patch.insert, "lines": patch.lines,
            "firstTasks": patch.firstTasks, "firstHeadings": patch.firstHeadings, "revision": patch.revision,
        ]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        return "mdp.apply(\(json));"
    }

    // MARK: Script

    /// Script lines that make `settled` a promise resolved when the theme stylesheet next loads or
    /// fails. The page script's own listeners were added first, so they have run by then.
    static let themeSettled = """
        const themeLink = document.getElementById('mdp-theme');
        const settled = new Promise((resolve) => {
            themeLink.addEventListener('load', resolve, { once: true });
            themeLink.addEventListener('error', resolve, { once: true });
        });
        """

    @discardableResult
    func js(_ script: String) async throws -> Any? {
        try await page.evaluateForTesting(script)
    }

    func jsInt(_ script: String) async throws -> Int {
        let value = try await js(script)
        return try #require((value as? NSNumber)?.intValue, "not a number: \(String(describing: value))")
    }

    func jsDouble(_ script: String) async throws -> Double {
        let value = try await js(script)
        return try #require((value as? NSNumber)?.doubleValue, "not a number: \(String(describing: value))")
    }

    func jsString(_ script: String) async throws -> String {
        let value = try await js(script)
        return try #require(value as? String, "not a string: \(String(describing: value))")
    }

    func jsBool(_ script: String) async throws -> Bool {
        let value = try await js(script)
        guard let flag = value as? Bool else { throw UnexpectedResult(expected: "a boolean", value: String(describing: value)) }
        return flag
    }

    /// Sends a keydown for `key` to the focused element (or the body) and returns whether the
    /// page prevented its default action.
    @discardableResult
    func key(_ key: String, shift: Bool = false, option: Bool = false, repeating: Bool = false) async throws -> Bool {
        try await jsBool("""
            const event = new KeyboardEvent('keydown', {key: \(Self.quoted(key)), shiftKey: \(shift), altKey: \(option),
                repeat: \(repeating), bubbles: true, cancelable: true});
            (document.activeElement || document.body).dispatchEvent(event);
            return event.defaultPrevented;
            """)
    }

    /// A JavaScript string literal for test-controlled text.
    static func quoted(_ text: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [text])
        let array = String(decoding: data, as: UTF8.self)
        return String(array.dropFirst().dropLast())
    }
}
