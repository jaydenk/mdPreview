import Foundation
import UniformTypeIdentifiers

/// What the private scheme answers with, independent of WebKit.
struct ResourceResponse: Equatable, Sendable {
    var status: Int
    var mimeType: String
    var headers: [String: String]
    var body: Data
}

/// Answers every request the page makes: the shell, its stylesheets and script,
/// local images and (only when the reader allows it) remote images. This is the
/// single gate for what the page may load.
final class ResourceServer: Sendable {
    static let scheme = "mdpreview-app"
    static let shellURL = URL(string: "mdpreview-app://doc/shell.html")!
    static let contentSecurityPolicy =
        "default-src 'none'; script-src mdpreview-app:; style-src mdpreview-app:; img-src mdpreview-app:; base-uri 'none'; form-action 'none'"
    static let maximumLocalImageBytes = 50 * 1024 * 1024
    static let maximumRemoteImageBytes = 20 * 1024 * 1024

    private static let host = "doc"

    private let documentFolder: @Sendable () -> URL?
    private let themeCSS: @Sendable (String) -> Data?
    private let allowRemoteImages: @Sendable () -> Bool
    private let fetch: @Sendable (URL) async throws -> (Data, URLResponse)
    private let localLimit: Int
    private let remoteLimit: Int

    /// The limits are parameters only so tests need not write tens of megabytes.
    init(
        documentFolder: @escaping @Sendable () -> URL?,
        themeCSS: @escaping @Sendable (String) -> Data?,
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
            guard let id = query("id"), let css = themeCSS(id) else { return Self.make(404) }
            return Self.make(200, mimeType: "text/css", body: css)
        case "/image/local":
            guard let path = query("p") else { return Self.make(404) }
            return localImage(path)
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
        return Self.make(200, mimeType: mime, body: data)
    }

    // MARK: Remote images

    private func remoteImage(_ raw: String) async -> ResourceResponse {
        guard allowRemoteImages() else { return Self.make(403) }
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host?.isEmpty == false
        else { return Self.make(502) }
        guard let (data, response) = try? await fetch(url),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let mime = http.mimeType?.lowercased(), mime.hasPrefix("image/"),
              data.count <= remoteLimit
        else { return Self.make(502) }
        return Self.make(200, mimeType: mime, body: data)
    }

    // MARK: Fetching

    /// The only network access the app makes: no cookies, no cache, no stored credentials.
    static func liveFetch(_ url: URL) async throws -> (Data, URLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 30
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        let (bytes, response) = try await session.bytes(for: request)
        // Stop reading once the cap is passed rather than downloading the lot.
        if response.expectedContentLength > Int64(maximumRemoteImageBytes) {
            throw URLError(.dataLengthExceedsMaximum)
        }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > maximumRemoteImageBytes { throw URLError(.dataLengthExceedsMaximum) }
        }
        return (data, response)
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
