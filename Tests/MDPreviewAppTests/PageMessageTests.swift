import Foundation
import Testing

@testable import MDPreviewApp

@Suite struct PageMessageTests {
    // MARK: Shapes that decode

    @Test func readyDecodes() {
        #expect(PageMessage(body: ["type": "ready"]) == .ready)
    }

    @Test func toggleDecodes() {
        #expect(PageMessage(body: ["type": "toggle", "task": 3, "revision": 0]) == .toggle(task: 3, revision: 0))
        #expect(PageMessage(body: ["type": "toggle", "task": 0, "revision": 12]) == .toggle(task: 0, revision: 12))
        // JavaScript numbers arrive as doubles; a whole one is an index.
        #expect(PageMessage(body: ["type": "toggle", "task": 7.0, "revision": 2.0]) == .toggle(task: 7, revision: 2))
    }

    @Test func copyDecodes() {
        #expect(PageMessage(body: ["type": "copy", "text": "let x = 1\n"]) == .copy("let x = 1\n"))
        #expect(PageMessage(body: ["type": "copy", "text": ""]) == .copy(""))
    }

    @Test func scrollDecodes() {
        #expect(PageMessage(body: ["type": "scroll", "line": 12, "offset": 3.5, "heading": 2])
            == .scroll(position: SavedPosition(line: 12, offset: 3.5), heading: 2))
        #expect(PageMessage(body: ["type": "scroll", "line": 1, "offset": -20, "heading": NSNull()])
            == .scroll(position: SavedPosition(line: 1, offset: -20), heading: nil))
        #expect(PageMessage(body: ["type": "scroll", "line": 1, "offset": 0])
            == .scroll(position: SavedPosition(line: 1, offset: 0), heading: nil))
    }

    /// Whether the page made the scroll itself (an app's move, a restore, a placement), or the reader
    /// did: a boolean, and the reader's when it is missing.
    @Test func scrollSaysWhetherThePageMadeIt() {
        #expect(PageMessage(body: ["type": "scroll", "line": 4, "offset": 0, "heading": 1, "byPage": true])
            == .scroll(position: SavedPosition(line: 4, offset: 0), heading: 1, byPage: true))
        #expect(PageMessage(body: ["type": "scroll", "line": 4, "offset": 0, "byPage": false])
            == .scroll(position: SavedPosition(line: 4, offset: 0), heading: nil, byPage: false))
        #expect(PageMessage(body: ["type": "scroll", "line": 4, "offset": 0])
            == .scroll(position: SavedPosition(line: 4, offset: 0), heading: nil, byPage: false))
    }

    @Test func loadRemoteImagesDecodes() {
        #expect(PageMessage(body: ["type": "loadRemoteImages"]) == .loadRemoteImages)
    }

    /// The raw href of the link under the pointer (or focused), or null when there is none. Any
    /// length is passed on: `LinkStatus` shows a fixed text for one over `LinkLimit.maximumLength`.
    @Test func hoverMessageDecodes() {
        #expect(PageMessage(body: ["type": "hover", "href": "x"]) == .hover("x"))
        #expect(PageMessage(body: ["type": "hover", "href": NSNull()]) == .hover(nil))
        #expect(PageMessage(body: ["type": "hover", "href": ""]) == .hover(""))
        let long = String(repeating: "a", count: 5_000)
        #expect(PageMessage(body: ["type": "hover", "href": long]) == .hover(long))
    }

    // MARK: Malformed bodies

    /// Built on each use: `Any` is not `Sendable`, so these cannot be test arguments or a stored static.
    static var malformedBodies: [Any] {[
        // Not a dictionary.
        "toggle" as Any,
        ["toggle", 1] as Any,
        42 as Any,
        NSNull() as Any,
        // No type, or a type that is not a string or not known.
        ["task": 1] as Any,
        ["type": 1] as Any,
        ["type": "Ready"] as Any,
        ["type": "link", "href": "x"] as Any,
        ["type": "eval"] as Any,
        // toggle: missing, wrong type, negative, fractional, huge, non-finite, boolean.
        ["type": "toggle"] as Any,
        // toggle: revision missing, wrong type, negative, fractional, huge, non-finite, boolean.
        ["type": "toggle", "task": 1] as Any,
        ["type": "toggle", "task": 1, "revision": "1"] as Any,
        ["type": "toggle", "task": 1, "revision": NSNull()] as Any,
        ["type": "toggle", "task": 1, "revision": -1] as Any,
        ["type": "toggle", "task": 1, "revision": 0.5] as Any,
        ["type": "toggle", "task": 1, "revision": 1e300] as Any,
        ["type": "toggle", "task": 1, "revision": Double.infinity] as Any,
        ["type": "toggle", "task": 1, "revision": true] as Any,
        ["type": "toggle", "task": "1", "revision": 0] as Any,
        ["type": "toggle", "task": -1, "revision": 0] as Any,
        ["type": "toggle", "task": 1.5, "revision": 0] as Any,
        ["type": "toggle", "task": 1e300, "revision": 0] as Any,
        ["type": "toggle", "task": Double(1 << 60), "revision": 0] as Any,
        ["type": "toggle", "task": Double.infinity, "revision": 0] as Any,
        ["type": "toggle", "task": Double.nan, "revision": 0] as Any,
        ["type": "toggle", "task": true, "revision": 0] as Any,
        // copy: missing or not a string.
        ["type": "copy"] as Any,
        ["type": "copy", "text": 5] as Any,
        // hover: no href, or one that is neither a string nor null.
        ["type": "hover"] as Any,
        ["type": "hover", "href": 5] as Any,
        ["type": "hover", "href": true] as Any,
        ["type": "hover", "href": ["x"]] as Any,
        // scroll: missing or bad line, bad offset, bad heading.
        ["type": "scroll", "offset": 0] as Any,
        ["type": "scroll", "line": 1] as Any,
        ["type": "scroll", "line": -1, "offset": 0] as Any,
        ["type": "scroll", "line": 1.5, "offset": 0] as Any,
        ["type": "scroll", "line": "1", "offset": 0] as Any,
        ["type": "scroll", "line": 1, "offset": Double.infinity] as Any,
        ["type": "scroll", "line": 1, "offset": -Double.infinity] as Any,
        ["type": "scroll", "line": 1, "offset": Double.nan] as Any,
        ["type": "scroll", "line": 1, "offset": "0"] as Any,
        ["type": "scroll", "line": 1, "offset": false] as Any,
        ["type": "scroll", "line": 1, "offset": 0, "heading": -1] as Any,
        ["type": "scroll", "line": 1, "offset": 0, "heading": 0.5] as Any,
        ["type": "scroll", "line": 1, "offset": 0, "heading": "2"] as Any,
        ["type": "scroll", "line": 1, "offset": 0, "byPage": 1] as Any,
        ["type": "scroll", "line": 1, "offset": 0, "byPage": "true"] as Any,
    ]}

    @Test func malformedBodyGivesNil() {
        for (index, body) in Self.malformedBodies.enumerated() {
            #expect(PageMessage(body: body) == nil, "case \(index): \(body)")
        }
    }
}
