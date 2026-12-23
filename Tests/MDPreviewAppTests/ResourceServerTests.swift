import Foundation
import Testing
@testable import MDPreviewApp

/// Counts calls to the injected fetch so tests can prove it was (not) used.
private final class FetchLog: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    func record(_ url: URL) { lock.lock(); urls.append(url); lock.unlock() }
    var calls: [URL] { lock.lock(); defer { lock.unlock() }; return urls }
}

private let pngBytes = Data(base64Encoded:
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

private struct Fixture {
    let root: URL
    let folder: URL
    let log = FetchLog()

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("rs-\(UUID().uuidString)")
        folder = root.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func write(_ name: String, _ data: Data = Data("x".utf8)) throws {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    func server(
        allowRemote: Bool = true,
        localLimit: Int = ResourceServer.maximumLocalImageBytes,
        remoteLimit: Int = ResourceServer.maximumRemoteImageBytes,
        fetch: (@Sendable (URL) async throws -> (Data, URLResponse))? = nil
    ) -> ResourceServer {
        let folder = folder
        let log = log
        return ResourceServer(
            documentFolder: { folder },
            themeCSS: { $0 == "dark" ? Data("body{}".utf8) : nil },
            allowRemoteImages: { allowRemote },
            fetch: { url in
                log.record(url)
                if let fetch { return try await fetch(url) }
                throw URLError(.notConnectedToInternet)
            },
            maximumLocalImageBytes: localLimit,
            maximumRemoteImageBytes: remoteLimit
        )
    }
}

private func page(_ path: String, host: String = "doc") -> URL {
    URL(string: "mdpreview-app://\(host)\(path)")!
}

private func localImageURL(_ p: String) -> URL {
    var c = URLComponents(string: "mdpreview-app://doc/image/local")!
    c.queryItems = [URLQueryItem(name: "p", value: p)]
    return c.url!
}

private func remoteImageURL(_ u: String) -> URL {
    var c = URLComponents(string: "mdpreview-app://doc/image/remote")!
    c.queryItems = [URLQueryItem(name: "u", value: u)]
    return c.url!
}

private func httpResponse(_ url: URL, status: Int = 200, mime: String?) -> URLResponse {
    HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                    headerFields: mime.map { ["Content-Type": $0] } ?? [:])!
}

@Suite struct ResourceServerTests {
    @Test func shellCarriesThePolicy() async throws {
        let f = try Fixture(); defer { f.remove() }
        let r = await f.server().respond(to: ResourceServer.shellURL)
        #expect(r.status == 200)
        #expect(r.mimeType == "text/html")
        #expect(r.headers["Content-Security-Policy"] == ResourceServer.contentSecurityPolicy)
        let html = String(decoding: r.body, as: UTF8.self)
        #expect(html.contains("<main id=\"doc\">"))
        #expect(html.contains("href=\"base.css\""))
        #expect(html.contains("src=\"page.js\""))
    }

    @Test func baseStylesheetAndScriptAreServed() async throws {
        let f = try Fixture(); defer { f.remove() }
        let web = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/MDPreviewApp/Resources/Web")
        let css = await f.server().respond(to: page("/base.css"))
        let js = await f.server().respond(to: page("/page.js"))
        #expect(css.status == 200 && css.mimeType == "text/css")
        #expect(js.status == 200 && js.mimeType == "text/javascript")
        #expect(css.body == (try Data(contentsOf: web.appendingPathComponent("base.css"))))
        #expect(js.body == (try Data(contentsOf: web.appendingPathComponent("page.js"))))
        #expect(css.headers["Content-Security-Policy"] == nil)
    }

    @Test func textTypesDeclareUTF8() async throws {
        let f = try Fixture(); defer { f.remove() }
        let s = f.server()
        #expect(await s.respond(to: ResourceServer.shellURL).contentType == "text/html; charset=utf-8")
        #expect(await s.respond(to: page("/base.css")).contentType == "text/css; charset=utf-8")
        #expect(await s.respond(to: page("/page.js")).contentType == "text/javascript; charset=utf-8")
        #expect(await s.respond(to: page("/theme.css?id=dark")).contentType == "text/css; charset=utf-8")
        try f.write("docs/a.png", pngBytes)
        #expect(await s.respond(to: localImageURL("a.png")).contentType == "image/png")
    }

    @Test func imagesCarryASandboxPolicyAndOtherRoutesDoNot() async throws {
        let f = try Fixture(); defer { f.remove() }
        try f.write("docs/a.png", pngBytes)
        try f.write("docs/a.svg", Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8))
        let s = f.server { url in (pngBytes, httpResponse(url, mime: "image/png")) }
        let policy = "sandbox; script-src 'none'; object-src 'none'"
        for url in [localImageURL("a.png"), localImageURL("a.svg"), remoteImageURL("https://example.com/a.png")] {
            let r = await s.respond(to: url)
            #expect(r.status == 200, "\(url)")
            #expect(r.headers["Content-Security-Policy"] == policy, "\(url)")
        }
        #expect(await s.respond(to: ResourceServer.shellURL).headers["Content-Security-Policy"]
                == ResourceServer.contentSecurityPolicy)
        for path in ["/base.css", "/page.js", "/theme.css?id=dark"] {
            #expect(await s.respond(to: page(path)).headers["Content-Security-Policy"] == nil, "\(path)")
        }
    }

    @Test func cappedBufferStopsAtTheLimit() {
        var buffer = CappedBuffer(limit: 10)
        let first = buffer.append(Data(count: 6))
        let second = buffer.append(Data(count: 4))
        #expect(first && second)
        #expect(buffer.data.count == 10)
        let third = buffer.append(Data(count: 1))
        #expect(!third)
        #expect(buffer.data.count == 10)
    }

    @Test func unknownPathAndForeignHostAre404() async throws {
        let f = try Fixture(); defer { f.remove() }
        let s = f.server()
        #expect(await s.respond(to: page("/nope")).status == 404)
        #expect(await s.respond(to: page("/shell.html/")).status == 404)
        #expect(await s.respond(to: page("/shell.html", host: "evil")).status == 404)
        #expect(await s.respond(to: URL(string: "https://doc/shell.html")!).status == 404)
        #expect(await s.respond(to: page("/image/local")).status == 404)
        #expect(await s.respond(to: page("/image/remote")).status == 404)
    }

    @Test func themeRouteServesAndMisses() async throws {
        let f = try Fixture(); defer { f.remove() }
        let s = f.server()
        let hit = await s.respond(to: page("/theme.css?id=dark"))
        #expect(hit.status == 200 && hit.mimeType == "text/css" && hit.body == Data("body{}".utf8))
        #expect(await s.respond(to: page("/theme.css?id=missing")).status == 404)
        #expect(await s.respond(to: page("/theme.css")).status == 404)
        // The revision only makes an edited theme a new address; the server ignores it.
        #expect(await s.respond(to: page("/theme.css?id=dark&rev=1765.25-120")) == hit)
    }

    @Test func localImageIsServedWithItsType() async throws {
        let f = try Fixture(); defer { f.remove() }
        try f.write("docs/pics/a b.png", pngBytes)
        let r = await f.server().respond(to: localImageURL("pics/a b.png"))
        #expect(r.status == 200)
        #expect(r.mimeType == "image/png")
        #expect(r.body == pngBytes)
    }

    /// What the page gets for an image written as `source` in a document.
    private func respond(_ server: ResourceServer, toImage source: String) async throws -> ResourceResponse {
        let address = try #require(ImageReference.classify(source).pageURL(allowRemote: false))
        return await server.respond(to: try #require(URL(string: address)))
    }

    /// Hosts such as GitHub read a query or fragment after an image's path; a file has neither.
    @Test(arguments: ["a.png?raw=true", "a.png#gh-dark-mode-only", "a.png?raw=true#x", "./a.png?v=100%", "my%20pic%231.png?raw=true"])
    func localImageWithASuffixIsServed(source: String) async throws {
        let f = try Fixture(); defer { f.remove() }
        try f.write("docs/a.png", pngBytes)
        try f.write("docs/my pic#1.png", pngBytes)
        let r = try await respond(f.server(), toImage: source)
        #expect(r.status == 200)
        #expect(r.body == pngBytes)
    }

    /// `#` and `?` can be part of a file's name: a file with exactly the name written comes first.
    @Test func localImageNamedWithAHashOrQuestionMarkIsServedFirst() async throws {
        let f = try Fixture(); defer { f.remove() }
        let other = pngBytes + Data([0])
        try f.write("docs/Screenshot #2.png", pngBytes)
        try f.write("docs/what?.png", pngBytes)
        try f.write("docs/a.png", other)
        try f.write("docs/a.png#b.png", pngBytes)
        for source in ["Screenshot #2.png", "what?.png", "a.png#b.png"] {
            #expect(try await respond(f.server(), toImage: source).body == pngBytes, "\(source)")
        }
    }

    /// The path without its suffix is held to the same rules as any other.
    @Test func aSuffixDoesNotLetANonImageThrough() async throws {
        let f = try Fixture(); defer { f.remove() }
        try f.write("docs/notes.txt")
        try f.write("docs/secret")
        for source in ["notes.txt?a.png", "notes.txt#a.png", "secret?x=.png", "missing.png?raw=true"] {
            #expect(try await respond(f.server(), toImage: source).status == 404, "\(source)")
        }
    }

    @Test func localNonImageIsRefused() async throws {
        let f = try Fixture(); defer { f.remove() }
        for name in ["secret.txt", "id_rsa", "x.html", "x.js", "x.pdf"] {
            try f.write("docs/\(name)")
            #expect(await f.server().respond(to: localImageURL(name)).status == 404, "\(name)")
        }
    }

    @Test func localImageOutsideTheFolderIsServedOnlyIfAnImage() async throws {
        let f = try Fixture(); defer { f.remove() }
        try f.write("a.png", pngBytes)
        try f.write(".ssh/id_rsa")
        #expect(await f.server().respond(to: localImageURL("../a.png")).status == 200)
        #expect(await f.server().respond(to: localImageURL("../.ssh/id_rsa")).status == 404)
        #expect(await f.server().respond(to: localImageURL("../../.ssh/id_rsa")).status == 404)
    }

    @Test func symlinkedImageNameToNonImageIsRefused() async throws {
        let f = try Fixture(); defer { f.remove() }
        try f.write("secret.txt")
        try FileManager.default.createSymbolicLink(
            at: f.folder.appendingPathComponent("pic.png"),
            withDestinationURL: f.root.appendingPathComponent("secret.txt"))
        #expect(await f.server().respond(to: localImageURL("pic.png")).status == 404)
    }

    @Test func directoryNamedLikeAnImageIsRefused() async throws {
        let f = try Fixture(); defer { f.remove() }
        try FileManager.default.createDirectory(
            at: f.folder.appendingPathComponent("dir.png"), withIntermediateDirectories: true)
        #expect(await f.server().respond(to: localImageURL("dir.png")).status == 404)
    }

    @Test func oversizeLocalImageIsRefused() async throws {
        let f = try Fixture(); defer { f.remove() }
        try f.write("docs/big.png", Data(count: 101))
        try f.write("docs/ok.png", Data(count: 100))
        let s = f.server(localLimit: 100)
        #expect(await s.respond(to: localImageURL("big.png")).status == 404)
        #expect(await s.respond(to: localImageURL("ok.png")).status == 200)
    }

    @Test func missingFileIs404() async throws {
        let f = try Fixture(); defer { f.remove() }
        #expect(await f.server().respond(to: localImageURL("gone.png")).status == 404)
    }

    @Test func noDocumentFolderIs404() async throws {
        let server = ResourceServer(
            documentFolder: { nil }, themeCSS: { _ in nil }, allowRemoteImages: { false },
            fetch: { _ in throw URLError(.badURL) })
        #expect(await server.respond(to: localImageURL("a.png")).status == 404)
    }

    @Test func remoteRefusedWhenNotAllowed() async throws {
        let f = try Fixture(); defer { f.remove() }
        let r = await f.server(allowRemote: false).respond(to: remoteImageURL("https://example.com/a.png"))
        #expect(r.status == 403)
        #expect(f.log.calls.isEmpty)
    }

    @Test func remoteServedWhenAllowed() async throws {
        let f = try Fixture(); defer { f.remove() }
        let s = f.server { url in (pngBytes, httpResponse(url, mime: "image/png")) }
        let r = await s.respond(to: remoteImageURL("https://example.com/a.png"))
        #expect(r.status == 200 && r.mimeType == "image/png" && r.body == pngBytes)
        #expect(f.log.calls == [URL(string: "https://example.com/a.png")!])
    }

    @Test func remoteNonImageIs502() async throws {
        let f = try Fixture(); defer { f.remove() }
        let s = f.server { url in (Data("<html>".utf8), httpResponse(url, mime: "text/html")) }
        #expect(await s.respond(to: remoteImageURL("https://example.com/a.png")).status == 502)
    }

    @Test func remoteWithoutAMimeTypeIs502() async throws {
        let f = try Fixture(); defer { f.remove() }
        let s = f.server { url in (pngBytes, httpResponse(url, mime: nil)) }
        #expect(await s.respond(to: remoteImageURL("https://example.com/a.png")).status == 502)
    }

    @Test func remoteOversizeIs502() async throws {
        let f = try Fixture(); defer { f.remove() }
        let s = f.server(remoteLimit: 100) { url in (Data(count: 101), httpResponse(url, mime: "image/png")) }
        #expect(await s.respond(to: remoteImageURL("https://example.com/a.png")).status == 502)
        let ok = f.server(remoteLimit: 100) { url in (Data(count: 100), httpResponse(url, mime: "image/png")) }
        #expect(await ok.respond(to: remoteImageURL("https://example.com/a.png")).status == 200)
    }

    @Test func remoteNon200Is502() async throws {
        let f = try Fixture(); defer { f.remove() }
        let s = f.server { url in (pngBytes, httpResponse(url, status: 404, mime: "image/png")) }
        #expect(await s.respond(to: remoteImageURL("https://example.com/a.png")).status == 502)
    }

    @Test func remoteFetchErrorIs502() async throws {
        let f = try Fixture(); defer { f.remove() }
        let r = await f.server().respond(to: remoteImageURL("https://example.com/a.png"))
        #expect(r.status == 502)
        #expect(f.log.calls.count == 1)
    }

    @Test func remoteWithFileOrDataSchemeIs502WithoutFetching() async throws {
        let f = try Fixture(); defer { f.remove() }
        for u in ["file:///etc/passwd", "data:image/png;base64,AAAA", "ftp://example.com/a.png",
                  "mdpreview-app://doc/shell.html", "not a url", "https:///a.png",
                  "http://example.com/a.png", "HTTP://example.com/a.png"] {
            #expect(await f.server().respond(to: remoteImageURL(u)).status == 502, "\(u)")
        }
        #expect(f.log.calls.isEmpty)
    }

    @Test func everyResponseHasNosniff() async throws {
        let f = try Fixture(); defer { f.remove() }
        try f.write("docs/a.png", pngBytes)
        let s = f.server { url in (pngBytes, httpResponse(url, mime: "image/png")) }
        let urls = [
            ResourceServer.shellURL, page("/base.css"), page("/page.js"),
            page("/theme.css?id=dark"), page("/theme.css?id=nope"), page("/nope"),
            page("/shell.html", host: "evil"),
            localImageURL("a.png"), localImageURL("gone.png"),
            remoteImageURL("https://example.com/a.png"), remoteImageURL("file:///x"),
        ]
        for url in urls {
            let r = await s.respond(to: url)
            #expect(r.headers["X-Content-Type-Options"] == "nosniff", "\(url)")
            #expect(r.headers["Cache-Control"] == "no-store", "\(url)")
        }
        let refused = await f.server(allowRemote: false).respond(to: remoteImageURL("https://example.com/a.png"))
        #expect(refused.headers["X-Content-Type-Options"] == "nosniff")
    }
}

// MARK: - The remote image fetcher

@Suite struct RemoteImageFetcherTests {
    @Test func theSessionIsEphemeralWithNoCookiesCacheOrCredentialsAndFourConnectionsPerHost() throws {
        let fetcher = RemoteImageFetcher()
        let configuration = fetcher.session.configuration
        #expect(configuration.httpCookieStorage == nil)
        #expect(!configuration.httpShouldSetCookies)
        #expect(configuration.httpCookieAcceptPolicy == .never)
        #expect(configuration.urlCache == nil)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(configuration.timeoutIntervalForRequest == 30)
        #expect(configuration.timeoutIntervalForResource == 30)
        #expect(configuration.httpMaximumConnectionsPerHost == 4)
        // One session for every image the fetcher fetches.
        #expect(fetcher.session === fetcher.session)
    }

    @Test func theSessionIsMadeOnlyWhenFirstNeeded() {
        let fetcher = RemoteImageFetcher()
        #expect(!fetcher.hasMadeSession)
        _ = fetcher.session
        #expect(fetcher.hasMadeSession)
    }

    /// The server holds its fetcher; when the server goes, the fetcher invalidates its session,
    /// which then lets go of its delegate.
    @Test func theSessionIsInvalidatedWhenTheServerGoesAway() async throws {
        weak var delegate: AnyObject?
        weak var released: RemoteImageFetcher?
        do {
            let fetcher = RemoteImageFetcher()
            var server: ResourceServer? = ResourceServer(
                documentFolder: { nil }, themeCSS: { _ in nil }, allowRemoteImages: { true },
                fetch: { try await fetcher.fetch($0) })
            delegate = fetcher.session.delegate
            released = fetcher
            #expect(delegate != nil)
            #expect(server != nil)
            server = nil
        }
        #expect(released == nil)
        // The session lets go of its delegate once its invalidation has run.
        let deadline = ContinuousClock.now + .seconds(20)
        while delegate != nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(delegate == nil)
    }

    @Test func aNonHTTPSAddressIsRefusedWithoutARequest() async throws {
        let fetcher = RemoteImageFetcher()
        await #expect(throws: URLError.self) {
            _ = try await fetcher.fetch(URL(string: "http://example.com/a.png")!)
        }
        #expect(!fetcher.hasMadeSession)
    }

    @Test func redirectsAreFollowedOnlyToHTTPS() {
        #expect(CappedFetch.allowsRedirect(to: URLRequest(url: URL(string: "https://elsewhere.example/a.png")!)))
        #expect(!CappedFetch.allowsRedirect(to: URLRequest(url: URL(string: "http://elsewhere.example/a.png")!)))
        #expect(!CappedFetch.allowsRedirect(to: URLRequest(url: URL(string: "ftp://elsewhere.example/a.png")!)))
    }

    @Test func aRefusedRedirectFailsTheFetch() async throws {
        let fetch = CappedFetch(limit: 100)
        #expect(fetch.redirect(to: URLRequest(url: URL(string: "https://a.example/b.png")!)) != nil)
        #expect(fetch.redirect(to: URLRequest(url: URL(string: "http://a.example/b.png")!)) == nil)
        fetch.receive(response: httpURLResponse(status: 301))
        await #expect(throws: URLError.self) {
            try await withCheckedThrowingContinuation { continuation in
                fetch.start(continuation, resume: {})
                fetch.complete(error: nil)
            }
        }
    }

    @Test func theDownloadIsCappedAsItArrives() async throws {
        let fetch = CappedFetch(limit: 10)
        #expect(fetch.receive(response: httpURLResponse(status: 200)))
        #expect(fetch.receive(data: Data(count: 6)))
        #expect(!fetch.receive(data: Data(count: 6)))
        await #expect(throws: URLError.self) {
            try await withCheckedThrowingContinuation { continuation in
                fetch.start(continuation, resume: {})
                fetch.complete(error: nil)
            }
        }
        // A response that announces too much is refused at once.
        #expect(!CappedFetch(limit: 10).receive(response: httpURLResponse(status: 200, length: 11)))
    }

    /// Completion can come before `start` has stored the continuation (a cancelled task reports
    /// at once): the outcome is kept, and `start` hands it over without resuming the task.
    @Test func anOutcomeBeforeStartIsHandedOverByStart() async throws {
        let fetch = CappedFetch(limit: 100)
        fetch.complete(error: URLError(.cancelled))
        var resumed = false
        await #expect(throws: URLError.self) {
            try await withCheckedThrowingContinuation { continuation in
                fetch.start(continuation, resume: { resumed = true })
            }
        }
        #expect(!resumed)
    }

    @Test func anOutcomeAfterStartResumesTheContinuationOnce() async throws {
        let fetch = CappedFetch(limit: 100)
        let response = httpURLResponse(status: 200)
        var resumed = false
        let (data, received) = try await withCheckedThrowingContinuation { continuation in
            fetch.start(continuation, resume: { resumed = true })
            fetch.receive(response: response)
            fetch.receive(data: Data("png".utf8))
            fetch.complete(error: nil)
            // A second completion changes nothing (and resumes nothing twice).
            fetch.complete(error: URLError(.cancelled))
        }
        #expect(resumed)
        #expect(data == Data("png".utf8))
        #expect(received === response)
    }
}

private func httpURLResponse(status: Int, length: Int? = nil) -> HTTPURLResponse {
    var headers = ["Content-Type": "image/png"]
    if let length { headers["Content-Length"] = String(length) }
    return HTTPURLResponse(url: URL(string: "https://a.example/b.png")!, statusCode: status, httpVersion: "HTTP/1.1",
                           headerFields: headers)!
}
