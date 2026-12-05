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

/// What the harness's server sees from outside the main actor: the remote-image switch and every fetch.
final class HarnessNetwork: Sendable {
    let allowRemote = Mutex(false)
    let fetched = Mutex<[URL]>([])
    /// Called on the main actor after each fetch is recorded.
    let onFetch = Mutex<(@Sendable (URL) -> Void)?>(nil)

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
        let callback = onFetch.withLock { $0 }
        callback?(url)
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "image/png"])!
        return (Self.png, response)
    }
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

    private(set) var messages: [PageMessage] = []
    private(set) var links: [String] = []
    private var chunks: [Chunk] = []
    private var tasksEnabled = true
    private var waiters: [UUID: (from: Int, match: (PageMessage) -> Bool, resume: (PageMessage?) -> Void)] = [:]

    /// Loads the shell and waits for `ready`. `load: false` leaves that to the test.
    static func make(load: Bool = true) async throws -> WebHarness {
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
        let server = ResourceServer(
            documentFolder: { folder },
            themeCSS: { id in id == "missing" ? nil : Data(":root { --mdp-test-theme: \"\(id)\"; }".utf8) },
            allowRemoteImages: { network.allowRemote.withLock { $0 } },
            fetch: { try await network.fetch($0) })
        page = DocumentPage(server: server)
        window = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: 800, height: 600), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = page.webView
        window.orderFrontRegardless()
        page.onMessage = { [weak self] in self?.record($0) }
        page.onLink = { [weak self] in self?.recordLink($0) }
    }

    /// Takes the web view out of its window and deletes the document folder.
    func close() {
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
            waiters[id] = (from, match, { continuation.resume(returning: $0) })
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.timeout)
                if let waiter = self?.waiters.removeValue(forKey: id) { waiter.resume(nil) }
            }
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
            linkWaiters[id] = { continuation.resume(returning: $0) }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.timeout)
                if let resume = self?.linkWaiters.removeValue(forKey: id) { resume(nil) }
            }
        }
        guard let result else { throw HarnessTimeout(what: "a link") }
        return result
    }

    /// The scroll reports in `messages`, in order.
    var scrollReports: [(position: SavedPosition, heading: Int?)] {
        messages.compactMap { if case .scroll(let p, let h) = $0 { (p, h) } else { nil } }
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
    func render(_ markdown: String, allowRemoteImages: Bool = false, tasksEnabled: Bool = true) async throws
        -> Document
    {
        self.tasksEnabled = tasksEnabled
        let document = MarkdownParser.parse(Data(markdown.utf8))
        let rendered = HTMLRenderer.render(document, options: renderOptions(allowRemoteImages: allowRemoteImages))
        try await apply(rendered.chunks)
        return document
    }

    /// Patches the page to show `newChunks` and waits for the scroll report that follows.
    func apply(_ newChunks: [Chunk]) async throws {
        guard let patch = PagePatch.between(chunks, newChunks) else { return }
        chunks = newChunks
        let start = messages.count
        page.apply(patch)
        try await nextMessage(from: start) { if case .scroll = $0 { true } else { false } }
    }

    // MARK: Script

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
        let flag: Bool? = (value as? NSNumber)?.boolValue
        guard let flag else {
            Issue.record("not a boolean: \(String(describing: value))")
            throw HarnessTimeout(what: "a boolean result")
        }
        return flag
    }

    /// Waits for `fetch` to be called, up to ten seconds.
    func nextFetch() async throws -> URL {
        let result: URL? = await withCheckedContinuation { continuation in
            let once = Mutex<CheckedContinuation<URL?, Never>?>(continuation)
            network.onFetch.withLock {
                $0 = { url in once.withLock { $0?.resume(returning: url); $0 = nil } }
            }
            Task { @MainActor in
                try? await Task.sleep(for: Self.timeout)
                once.withLock { $0?.resume(returning: nil); $0 = nil }
            }
        }
        network.onFetch.withLock { $0 = nil }
        guard let result else { throw HarnessTimeout(what: "a fetch") }
        return result
    }

    /// Sends a keydown for `key` to the focused element (or the body) and returns whether the
    /// page prevented its default action.
    @discardableResult
    func key(_ key: String, shift: Bool = false, option: Bool = false) async throws -> Bool {
        try await jsBool("""
            const event = new KeyboardEvent('keydown', {key: \(Self.quoted(key)), shiftKey: \(shift), altKey: \(option),
                bubbles: true, cancelable: true});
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
