import Foundation
import WebKit

/// Adapts `ResourceServer` to WebKit. `WKURLSchemeHandler` is main-actor isolated, so
/// start, stop and every call on the task happen on the main actor: once `stop` has
/// run, the task's completion check below cannot interleave with it. WebKit raises an
/// exception if a stopped task is called again, so each task is tracked until it ends.
@MainActor
final class SchemeHandler: NSObject, WKURLSchemeHandler {
    private let server: ResourceServer
    private var running: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(server: ResourceServer) {
        self.server = server
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        let key = ObjectIdentifier(urlSchemeTask)
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let server = server
        running[key] = Task { [weak self] in
            let result = await server.respond(to: url)
            // Stop cancels this task; after that WebKit must not be called again.
            guard !Task.isCancelled, self?.running[key] != nil else { return }
            self?.running[key] = nil
            var headers = result.headers
            headers["Content-Type"] = result.contentType
            headers["Content-Length"] = String(result.body.count)
            guard let response = HTTPURLResponse(
                url: url, statusCode: result.status, httpVersion: "HTTP/1.1", headerFields: headers
            ) else {
                urlSchemeTask.didFailWithError(URLError(.cannotParseResponse))
                return
            }
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(result.body)
            urlSchemeTask.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        let key = ObjectIdentifier(urlSchemeTask)
        running[key]?.cancel()
        running[key] = nil
    }
}
