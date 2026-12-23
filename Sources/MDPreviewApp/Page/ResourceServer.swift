import Foundation
import Synchronization
import UniformTypeIdentifiers

/// What the private scheme answers with, independent of WebKit.
struct ResourceResponse: Equatable, Sendable {
    var status: Int
    var mimeType: String
    var headers: [String: String]
    var body: Data

    /// The Content-Type header value: text is always declared UTF-8.
    var contentType: String {
        mimeType.hasPrefix("text/") ? "\(mimeType); charset=utf-8" : mimeType
    }
}

/// Accumulates downloaded chunks and refuses to grow past a limit.
struct CappedBuffer: Sendable {
    let limit: Int
    private(set) var data = Data()

    init(limit: Int) { self.limit = limit }

    /// Returns false, leaving the buffer unchanged, when the chunk would pass the limit.
    mutating func append(_ chunk: Data) -> Bool {
        guard data.count + chunk.count <= limit else { return false }
        data.append(chunk)
        return true
    }
}

/// One remote image download: collects it in chunks, refusing it the moment it passes the limit,
/// refuses a redirect to anything but `https`, and hands the outcome to whoever awaits it.
///
/// Every method may be called on any thread; the state is behind a lock. The outcome may be
/// known before `start` has stored the continuation (a task cancelled before it was resumed
/// reports at once): it is then kept, and `start` hands it over instead of resuming the task.
/// The continuation is resumed exactly once.
final class CappedFetch: @unchecked Sendable {
    typealias Outcome = Result<(Data, URLResponse), any Error>

    private let lock = NSLock()
    private var buffer: CappedBuffer
    private var response: URLResponse?
    private var exceeded = false
    private var refusedRedirect = false
    private var continuation: CheckedContinuation<(Data, URLResponse), any Error>?
    private var outcome: Outcome?
    private var isFinished = false

    init(limit: Int) { buffer = CappedBuffer(limit: limit) }

    /// Only `https` may be followed: the app has no App Transport Security exception, and the
    /// page is promised https images only.
    static func allowsRedirect(to request: URLRequest) -> Bool {
        request.url?.scheme?.lowercased() == "https"
    }

    /// Stores `continuation`, then calls `resume` to start the download; or, if the outcome is
    /// already known, hands it over at once and does not call `resume`.
    func start(_ continuation: CheckedContinuation<(Data, URLResponse), any Error>, resume: () -> Void) {
        let known: Outcome? = lock.withLock {
            if let outcome { return outcome }
            self.continuation = continuation
            return nil
        }
        if let known { continuation.resume(with: known) } else { resume() }
    }

    /// False when the response already announces more than the limit; the download should stop.
    @discardableResult
    func receive(response: URLResponse) -> Bool {
        lock.withLock {
            self.response = response
            if response.expectedContentLength > Int64(buffer.limit) { exceeded = true }
            return !exceeded
        }
    }

    /// False when this chunk passes the limit; the download should stop.
    @discardableResult
    func receive(data: Data) -> Bool {
        lock.withLock {
            if !exceeded && !buffer.append(data) { exceeded = true }
            return !exceeded
        }
    }

    /// The request to follow, or nil to refuse the redirect (the fetch then fails).
    func redirect(to request: URLRequest) -> URLRequest? {
        guard Self.allowsRedirect(to: request) else {
            lock.withLock { refusedRedirect = true }
            return nil
        }
        return request
    }

    /// The download ended, with `error` if it failed. Only the first call counts.
    func complete(error: (any Error)?) {
        let (waiting, result): (CheckedContinuation<(Data, URLResponse), any Error>?, Outcome?) = lock.withLock {
            guard !isFinished else { return (nil, nil) }
            isFinished = true
            let result: Outcome
            if exceeded {
                result = .failure(URLError(.dataLengthExceedsMaximum))
            } else if refusedRedirect {
                result = .failure(URLError(.appTransportSecurityRequiresSecureConnection))
            } else if let error {
                result = .failure(error)
            } else if let response {
                result = .success((buffer.data, response))
            } else {
                result = .failure(URLError(.badServerResponse))
            }
            guard let continuation else {
                outcome = result
                return (nil, nil)
            }
            self.continuation = nil
            return (continuation, result)
        }
        if let waiting, let result { waiting.resume(with: result) }
    }
}

/// The delegate of a `RemoteImageFetcher`'s session: passes each task's events to its download.
private final class FetchRouter: NSObject, URLSessionDataDelegate, Sendable {
    private let fetches = Mutex<[Int: CappedFetch]>([:])

    func register(_ fetch: CappedFetch, for task: URLSessionTask) {
        fetches.withLock { $0[task.taskIdentifier] = fetch }
    }

    private func fetch(for task: URLSessionTask) -> CappedFetch? {
        fetches.withLock { $0[task.taskIdentifier] }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let allowed = fetch(for: dataTask)?.receive(response: response) ?? false
        completionHandler(allowed ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if fetch(for: dataTask)?.receive(data: data) != true { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(fetch(for: task)?.redirect(to: request))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let fetch = fetches.withLock { $0.removeValue(forKey: task.taskIdentifier) }
        fetch?.complete(error: error)
    }
}

/// The only network access the app makes: remote images, for one `ResourceServer`, over `https`
/// only, through one session made when first needed. The session keeps no cookies, cache or
/// credentials, gives each request 30 seconds, and opens at most four connections to a host. It
/// is invalidated, its downloads cancelled, when the fetcher goes (with the server that holds it).
final class RemoteImageFetcher: Sendable {
    private let limit: Int
    private let router = FetchRouter()
    private let made = Mutex<URLSession?>(nil)

    init(limit: Int = ResourceServer.maximumRemoteImageBytes) {
        self.limit = limit
    }

    deinit {
        made.withLock { $0 }?.invalidateAndCancel()
    }

    static func makeConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 30
        configuration.httpMaximumConnectionsPerHost = 4
        return configuration
    }

    /// Whether the session has been made yet (for tests).
    var hasMadeSession: Bool { made.withLock { $0 != nil } }

    /// The fetcher's one session, made on first use.
    var session: URLSession {
        made.withLock { made in
            if let made { return made }
            let session = URLSession(configuration: Self.makeConfiguration(), delegate: router, delegateQueue: nil)
            made = session
            return session
        }
    }

    func fetch(_ url: URL) async throws -> (Data, URLResponse) {
        guard url.scheme?.lowercased() == "https" else {
            throw URLError(.appTransportSecurityRequiresSecureConnection)
        }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        let task = session.dataTask(with: request)
        let fetch = CappedFetch(limit: limit)
        router.register(fetch, for: task)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                fetch.start(continuation, resume: { task.resume() })
            }
        } onCancel: {
            task.cancel()
        }
    }
}

/// Answers every request the page makes: the shell, its stylesheets and script,
/// local images and (only when the reader allows it) remote `https` images. This is the
/// single gate for what the page may load.
final class ResourceServer: Sendable {
    static let scheme = "mdpreview-app"
    static let shellURL = URL(string: "mdpreview-app://doc/shell.html")!
    static let contentSecurityPolicy =
        "default-src 'none'; script-src mdpreview-app:; style-src mdpreview-app:; img-src mdpreview-app:; base-uri 'none'; form-action 'none'"
    static let maximumLocalImageBytes = 50 * 1024 * 1024
    static let maximumRemoteImageBytes = 20 * 1024 * 1024

    /// Sent with every image so an SVG can never act as an active same-origin document.
    static let imagePolicy = "sandbox; script-src 'none'; object-src 'none'"

    private static let host = "doc"

    private let documentFolder: @Sendable () -> URL?
    /// Async so a test can hold a stylesheet back; the app's own reads the theme file straight away.
    private let themeCSS: @Sendable (String) async -> Data?
    private let allowRemoteImages: @Sendable () -> Bool
    private let fetch: @Sendable (URL) async throws -> (Data, URLResponse)
    private let localLimit: Int
    private let remoteLimit: Int

    /// The limits are parameters only so tests need not write tens of megabytes.
    init(
        documentFolder: @escaping @Sendable () -> URL?,
        themeCSS: @escaping @Sendable (String) async -> Data?,
        allowRemoteImages: @escaping @Sendable () -> Bool,
        fetch: @escaping @Sendable (URL) async throws -> (Data, URLResponse),
        maximumLocalImageBytes: Int = ResourceServer.maximumLocalImageBytes,
        maximumRemoteImageBytes: Int = ResourceServer.maximumRemoteImageBytes
    ) {
        self.documentFolder = documentFolder
        self.themeCSS = themeCSS
        self.allowRemoteImages = allowRemoteImages
        self.fetch = fetch
        self.localLimit = maximumLocalImageBytes
        self.remoteLimit = maximumRemoteImageBytes
    }

    func respond(to url: URL) async -> ResourceResponse {
        guard url.scheme?.lowercased() == Self.scheme,
              url.host?.lowercased() == Self.host,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return Self.make(404) }

        func query(_ name: String) -> String? {
            components.queryItems?.first { $0.name == name }?.value
        }

        switch components.path {
        case "/shell.html":
            return bundled("shell", "html", "text/html", extra: ["Content-Security-Policy": Self.contentSecurityPolicy])
        case "/base.css":
            return bundled("base", "css", "text/css")
        case "/page.js":
            return bundled("page", "js", "text/javascript")
        case "/theme.css":
            // `rev` is ignored: it only gives an edited theme a new address, so the page fetches it again.
            guard let id = query("id"), let css = await themeCSS(id) else { return Self.make(404) }
            return Self.make(200, mimeType: "text/css", body: css)
        case "/image/local":
            guard let path = query("p") else { return Self.make(404) }
            let asWritten = localImage(path)
            // `q` is the path without its query or fragment (`ImageReference.local`).
            guard asWritten.status != 200, let withoutSuffix = query("q") else { return asWritten }
            return localImage(withoutSuffix)
        case "/image/remote":
            guard let raw = query("u") else { return Self.make(404) }
            return await remoteImage(raw)
        default:
            return Self.make(404)
        }
    }

    // MARK: Bundled files

    private func bundled(_ name: String, _ ext: String, _ mime: String, extra: [String: String] = [:]) -> ResourceResponse {
        guard let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Web"),
              let data = try? Data(contentsOf: url)
        else { return Self.make(404) }
        return Self.make(200, mimeType: mime, extra: extra, body: data)
    }

    // MARK: Local images

    private func imageType(forExtensionOf url: URL) -> UTType? {
        let ext = url.pathExtension
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext), type.conforms(to: .image) else { return nil }
        return type
    }

    private func localImage(_ path: String) -> ResourceResponse {
        guard let folder = documentFolder() else { return Self.make(404) }
        // The base must be flagged as a directory or its last component is replaced, not extended.
        let base = URL(fileURLWithPath: folder.path, isDirectory: true)
        let requested = URL(fileURLWithPath: path, relativeTo: base).standardizedFileURL
        // A symlink must not turn an image name into some other file: the type is
        // judged on the name asked for and on where it really points.
        let resolved = requested.resolvingSymlinksInPath()
        guard let type = imageType(forExtensionOf: requested), imageType(forExtensionOf: resolved) != nil,
              let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize, size <= localLimit,
              let data = try? Data(contentsOf: resolved), data.count <= localLimit,
              let mime = type.preferredMIMEType
        else { return Self.make(404) }
        return Self.make(200, mimeType: mime, extra: ["Content-Security-Policy": Self.imagePolicy], body: data)
    }

    // MARK: Remote images

    private func remoteImage(_ raw: String) async -> ResourceResponse {
        guard allowRemoteImages() else { return Self.make(403) }
        // https only: nothing else is fetched (the built app could not load plain http anyway).
        guard let url = URL(string: raw), url.scheme?.lowercased() == "https", url.host?.isEmpty == false
        else { return Self.make(502) }
        guard let (data, response) = try? await fetch(url),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let mime = http.mimeType?.lowercased(), mime.hasPrefix("image/"),
              data.count <= remoteLimit
        else { return Self.make(502) }
        return Self.make(200, mimeType: mime, extra: ["Content-Security-Policy": Self.imagePolicy], body: data)
    }

    // MARK: Responses

    private static func make(
        _ status: Int, mimeType: String = "text/plain", extra: [String: String] = [:], body: Data = Data()
    ) -> ResourceResponse {
        var headers = extra
        headers["X-Content-Type-Options"] = "nosniff"
        headers["Cache-Control"] = "no-store"
        return ResourceResponse(status: status, mimeType: mimeType, headers: headers, body: body)
    }
}
