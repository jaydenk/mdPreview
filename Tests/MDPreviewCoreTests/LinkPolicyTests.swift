import Foundation
import Testing
import MDPreviewCore

/// The shared link policy's rules for web and mail addresses, which both the app and the terminal
/// tool follow (`LinkTarget.classify`, `LinkTarget.mailAddress`).
@Suite struct LinkPolicyTests {
    private let folder = URL(fileURLWithPath: "/Users/u/docs", isDirectory: true)

    private func classify(_ href: String) -> LinkTarget {
        LinkTarget.classify(href, inFolder: folder)
    }

    /// A web address without `//` and a host, or with a backslash before its path, is refused:
    /// Foundation reads it with no host (and no user), while a browser's parser reads a host into
    /// it (`https:apple.com@evil.example/` goes to evil.example), so what is shown and what opens
    /// could differ.
    @Test(arguments: [
        ("https:apple.com@evil.example/", "https"), ("https:/x", "https"), ("https:\\\\x", "https"),
        ("http:///x", "http"), ("https://\\evil.example/", "https"), ("https://evil.example\\@apple.com/", "https"),
        ("https:", "https"), ("https://", "https"), ("http:evil.example", "http"), ("HTTPS:/\\evil.example", "https"),
        // A `%` in the host: shown encoded, while a browser decodes it (U+3002 is a full stop to
        // it), so `apple.com%e3%80%82evil.example` goes to evil.example.
        ("https://apple.com%e3%80%82evil.example/", "https"), ("http://%65vil.example/x", "http"),
        ("https://user@apple.com%2eevil.example:443/", "https"),
    ])
    func malformedWebAddressesAreRefused(href: String, scheme: String) {
        #expect(classify(href) == .refused(scheme))
    }

    @Test func wellFormedWebAddressesAreUnaffected() {
        for href in ["https://evil.example", "https://@evil.example/", "https://example.com/a?b=c#d", "http://example.com",
                     "HTTPS://Example.com/x", "https://example.com/a\\b", "http://[::1]:8080/x", "https://bücher.example/"] {
            guard case .web = classify(href) else {
                Issue.record("\(href) → \(classify(href))")
                continue
            }
        }
        #expect(classify("https://@evil.example/") == .web(URL(string: "https://@evil.example/")!))
    }

    /// One definition of what a `mailto` address keeps: the addressee and only `to`, `cc`, `bcc`,
    /// `subject` and `body` (names compared percent-decoded, any case), split on a literal `&`,
    /// fragment dropped; nil when a field name cannot be decoded.
    @Test(arguments: [
        ("mailto:a@b.c?subject=Hi&attach=/etc/passwd", "mailto:a@b.c?subject=Hi"),
        ("mailto:a@b.c?ATTACH=x", "mailto:a@b.c"),
        ("mailto:a@b.c?att%61ch=x", "mailto:a@b.c"),
        ("mailto:a@b.c#?attach=/etc/passwd", "mailto:a@b.c"),
        ("mailto:a@b.c?body=see%26attach=x", "mailto:a@b.c?body=see%26attach=x"),
        ("mailto:a@b.c?To=d@e.f&CC=g@h.i&bcc=j@k.l&Subject=S&BODY=B&x=1",
         "mailto:a@b.c?To=d@e.f&CC=g@h.i&bcc=j@k.l&Subject=S&BODY=B"),
        ("mailto:a@b.c", "mailto:a@b.c"),
    ])
    func mailAddressesKeepOnlyTheirHeaderFields(address: String, kept: String) {
        #expect(LinkTarget.mailAddress(address) == kept)
    }

    @Test func aMailFieldNameThatCannotBeDecodedGivesNothing() {
        #expect(LinkTarget.mailAddress("mailto:a@b.c?%ZZ=x") == nil)
        #expect(LinkTarget.mailAddress("mailto:a@b.c?subject=y&%E0%A4=x") == nil)
        #expect(LinkTarget.mailFields == ["to", "cc", "bcc", "subject", "body"])
    }
}
