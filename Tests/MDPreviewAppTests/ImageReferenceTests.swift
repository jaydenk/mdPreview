import Foundation
import Testing

@testable import MDPreviewApp

@Suite struct ImageReferenceTests {
    @Test func relativePathsAreLocal() {
        #expect(ImageReference.classify("pics/a.png") == .local(path: "pics/a.png"))
        #expect(ImageReference.classify("../a.png") == .local(path: "../a.png"))
    }

    @Test func absolutePathIsLocal() {
        #expect(ImageReference.classify("/abs/a.png") == .local(path: "/abs/a.png"))
    }

    @Test func localPathIsPercentDecoded() {
        #expect(ImageReference.classify("my%20pics/a%23b.png") == .local(path: "my pics/a#b.png"))
    }

    /// The path as written comes first, since `?` and `#` can be in a file's name; the suffix is cut
    /// before decoding, so an encoded one stays in the name.
    @Test func aQueryOrFragmentGivesASecondPathWithoutIt() throws {
        #expect(ImageReference.classify("a.png?raw=true") == .local(path: "a.png?raw=true", withoutSuffix: "a.png"))
        #expect(ImageReference.classify("a%23b.png#x?y") == .local(path: "a#b.png#x?y", withoutSuffix: "a#b.png"))
        #expect(ImageReference.classify("?raw=true") == .local(path: "?raw=true"))
        let url = try #require(ImageReference.classify("a&b.png?raw=true").pageURL(allowRemote: false))
        #expect(queryValue(url, "p") == "a&b.png?raw=true")
        #expect(queryValue(url, "q") == "a&b.png")
    }

    @Test func onlyHttpsIsRemote() {
        #expect(ImageReference.classify("https://h/a.png") == .remote(URL(string: "https://h/a.png")!))
        #expect(ImageReference.classify("HTTPS://h/a.png") == .remote(URL(string: "HTTPS://h/a.png")!))
    }

    /// The built app has no App Transport Security exception, so a plain `http` image could never
    /// load: it is refused like any other scheme rather than offered as remote.
    @Test func httpIsRefused() {
        for source in ["http://h/a.png", "HTTP://h/a.png", " http://h/a.png"] {
            #expect(ImageReference.classify(source) == .refused, "\(source.debugDescription)")
        }
    }

    @Test func otherSourcesAreRefused() {
        let refused = [
            "file:///a.png", "data:image/png;base64,AA", "javascript:alert(1)", "x-foo:bar", "", "//host/a.png",
            "   ", "JaVa\tScRiPt:alert(1)", "\u{1}javascript:alert(1)", "http:a.png", "https://",
        ]
        for source in refused {
            #expect(ImageReference.classify(source) == .refused, "\(source.debugDescription)")
        }
    }

    @Test func localPageURLUsesTheLocalRoute() throws {
        let url = try #require(ImageReference.local(path: "pics/a.png").pageURL(allowRemote: false))
        #expect(url.hasPrefix("mdpreview-app://doc/image/local?p="))
        #expect(queryValue(url, "p") == "pics/a.png")
    }

    @Test func remotePageURLDependsOnPermission() throws {
        let reference = ImageReference.remote(URL(string: "https://h/a b.png?x=1&y=2")!)
        #expect(reference.pageURL(allowRemote: false) == nil)
        let url = try #require(reference.pageURL(allowRemote: true))
        #expect(url.hasPrefix("mdpreview-app://doc/image/remote?u="))
        #expect(queryValue(url, "u") == "https://h/a%20b.png?x=1&y=2")
    }

    @Test func refusedHasNoPageURL() {
        #expect(ImageReference.refused.pageURL(allowRemote: true) == nil)
        #expect(ImageReference.refused.pageURL(allowRemote: false) == nil)
    }

    @Test func awkwardPathRoundTripsThroughURLComponents() throws {
        let path = "/Users/a/my pics/#1 what?&x=y+z é.png"
        let url = try #require(ImageReference.local(path: path).pageURL(allowRemote: false))
        #expect(queryValue(url, "p") == path)
        let components = try #require(URLComponents(string: url))
        #expect(components.scheme == "mdpreview-app")
        #expect(components.host == "doc")
        #expect(components.path == "/image/local")
        #expect(components.queryItems?.count == 1)
    }

    private func queryValue(_ url: String, _ name: String) -> String? {
        URLComponents(string: url)?.queryItems?.first { $0.name == name }?.value
    }
}
