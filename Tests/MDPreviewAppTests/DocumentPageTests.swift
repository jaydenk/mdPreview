import AppKit
import Foundation
import MDPreviewCore
import Testing
import WebKit

@testable import MDPreviewApp

/// Drives a real `WKWebView` through `DocumentPage`. Each test has its own page in an off-screen window.
@Suite(.serialized, .webPages) @MainActor struct DocumentPageTests {
    // MARK: Helpers

    /// Blocks joined by blank lines: block `k` starts on line `2k + 1`.
    static func blocks(_ items: [String]) -> String {
        items.joined(separator: "\n\n") + "\n"
    }

    static func paragraphs(_ count: Int, _ prefix: String = "Paragraph") -> [String] {
        (0..<count).map { "\(prefix) \($0) " + String(repeating: "words ", count: 12) }
    }

    /// Runs `body` with a ready page and closes it afterwards.
    static func withPage(_ body: (WebHarness) async throws -> Void) async throws {
        let harness = try await WebHarness.make()
        defer { harness.close() }
        try await body(harness)
    }

    /// The element the test cares about, found by its text, as a JavaScript expression.
    static func paragraph(_ text: String) -> String {
        "Array.from(document.querySelectorAll('#doc p')).find(p => p.textContent.startsWith(\(WebHarness.quoted(text) + " ")))"
    }

    /// A description of the focused element: a task's label or the element's text.
    static let focused = """
        const a = document.activeElement;
        if (!a || a === document.body) return 'none';
        return a.getAttribute('aria-label') || a.textContent.trim();
        """

    // MARK: Loading

    @Test func shellLoadsAndReportsReady() async throws {
        let harness = try await WebHarness.make()
        defer { harness.close() }
        #expect(harness.messages.first == .ready)
        #expect(harness.messages.filter { $0 == .ready }.count == 1)
        #expect(try await harness.jsString("return location.href") == ResourceServer.shellURL.absoluteString)
        #expect(try await harness.jsString("return typeof window.mdp") == "object")
    }

    @Test func loadTwiceBeforeReadyStartsOneNavigation() async throws {
        let h = try await WebHarness.make(load: false)
        defer { h.close() }
        h.page.load()
        h.page.load()
        try await h.nextMessage(from: 0) { $0 == .ready }
        try await h.render(Self.blocks(["Text"]))
        try await h.js("await new Promise(r => setTimeout(r, 300))")
        #expect(h.messages.filter { $0 == .ready }.count == 1)
        #expect(try await h.jsString("return document.querySelector('#doc').textContent") == "Text")
    }

    @Test func contentProcessEndingIsReported() async throws {
        let h = try await WebHarness.make(load: false)
        defer { h.close() }
        var ended = 0
        h.page.onTerminate = { ended += 1 }
        h.page.webViewWebContentProcessDidTerminate(h.page.webView)
        #expect(ended == 1)
    }

    @Test func pageIsReleased() async throws {
        weak var released: DocumentPage?
        weak var view: WKWebView?
        do {
            let h = try await WebHarness.make()
            try await h.render(Self.blocks(["# Title", "- [ ] t"]))
            h.page.setTheme(id: "x", revision: "")
            _ = try await h.js("return 1")
            released = h.page
            view = h.page.webView
            h.close()
        }
        // Nothing announces a release; WebKit lets go of the view once its pending work drains.
        let clock = ContinuousClock()
        let deadline = clock.now + WebHarness.timeout
        while (released != nil || view != nil) && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(released == nil)
        #expect(view == nil)
    }

    @Test func emptyDocumentIsShown() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["# Title", "- [ ] t"]))
            let start = h.messages.count
            try await h.render("")
            #expect(try await h.jsInt("return document.querySelectorAll('#doc > section').length") == 0)
            guard case .scroll(let position, let heading, _) = h.messages[start] else { Issue.record("no report"); return }
            #expect(position.line == 0)
            #expect(heading == nil)
            try await h.key("Tab")
            try await h.key("Tab", option: true)
            #expect(try await h.jsString(Self.focused) == "none")
        }
    }

    /// Each report says whether the page made the scroll: its own moves and placements (a heading,
    /// a place, the top or bottom, and the scroll events those cause) say so; the reader's scroll
    /// (here, a script scrolling as a trackpad would) does not.
    @Test func scrollReportsSayWhoMadeTheScroll() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks((0..<200).map { $0 % 20 == 0 ? "# H\($0)" : "Paragraph \($0)." }))
            @MainActor func reportsSince(_ start: Int) -> [Bool] {
                h.messages[start...].compactMap { if case .scroll(_, _, let byPage) = $0 { byPage } else { nil } }
            }
            for call in ["mdp.scrollToHeading(3)", "mdp.scrollTo({ line: 61, offset: 4 })", "mdp.scrollToEdge(true)",
                         "mdp.scrollToEdge(false)"]
            {
                let start = h.messages.count
                _ = try await h.jsBool("\(call); return true")
                try await Task.sleep(for: .milliseconds(150))
                let reports = reportsSince(start)
                #expect(!reports.isEmpty && reports.allSatisfy { $0 }, "\(call): \(reports)")
            }
            let start = h.messages.count
            _ = try await h.jsBool("window.scrollBy(0, 300); return true")
            try await Task.sleep(for: .milliseconds(150))
            let reports = reportsSince(start)
            #expect(!reports.isEmpty && reports.allSatisfy { !$0 }, "reader: \(reports)")
        }
    }

    @Test func malformedPatchIsRefusedBeforeTouchingThePage() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["One", "Two"]))
            for bad in [
                "{keep: 0, remove: 2, insert: ['<p>a</p>', '<p>b</p>'], lines: [3, 1], firstTasks: [0, 0], firstHeadings: [0, 0], revision: 0}",
                "{keep: 0, remove: 2, insert: ['<p>a</p>', '<p>b</p>'], lines: [1, 3], firstTasks: [1, 0], firstHeadings: [0, 0], revision: 0}",
                "{keep: 0, remove: 2, insert: ['<p>a</p>', '<p>b</p>'], lines: [1, 3], firstTasks: [0, 0], firstHeadings: [-1, 0], revision: 0}",
                "{keep: 0, remove: 2, insert: ['<p>a</p>'], lines: [1, 3], firstTasks: [0, 0], firstHeadings: [0, 0], revision: 0}",
            ] {
                #expect(try await h.jsBool("try { mdp.apply(\(bad)); return false; } catch (e) { return e instanceof TypeError; }"), "\(bad)")
                #expect(try await h.jsString("return document.querySelector('#doc').textContent") == "OneTwo")
            }
            // The same shape with sound arrays is accepted.
            try await h.js("mdp.apply({keep: 0, remove: 2, insert: ['<p>a</p>', '<p>b</p>'], lines: [1, 3], firstTasks: [0, 0], firstHeadings: [0, 0], revision: 0})")
            #expect(try await h.jsString("return document.querySelector('#doc').textContent") == "ab")
        }
    }

    /// Documents whose blocks give no line of their own were refused whole in 0.2.0, leaving a blank page.
    @Test(arguments: [
        "Intro\n\n![](a.png)\n\n![](b.png)\n\n- ![](c.png)\n\nLast words\n",
        "# Notes\n\n-\n\n---\n\n-\n\nLast words\n",
    ])
    func documentsWithEstimatedLinesAreShown(markdown: String) async throws {
        try await Self.withPage { h in
            try await h.render(markdown)
            #expect(try await h.jsString("return document.querySelector('#doc').textContent").contains("Last words"))
        }
    }

    // MARK: Patches

    @Test func applyBuildsOneSectionPerChunk() async throws {
        try await Self.withPage { h in
            let document = try await h.render(Self.blocks(["# Title", "Some text.", "- [ ] one\n- [x] two", "```\ncode\n```"]))
            let rendered = HTMLRenderer.render(document, options: h.renderOptions())
            #expect(try await h.jsInt("return document.querySelectorAll('#doc > section.chunk').length")
                == rendered.chunks.count)
            #expect(try await h.jsInt("return document.getElementById('doc').children.length") == rendered.chunks.count)
            // Positions in the DOM stay relative.
            #expect(try await h.jsString("return document.querySelector('#doc > section:nth-child(3) li').getAttribute('data-l')") == "0")
        }
    }

    @Test func patchReplacesOnlyTheChangedSection() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["First", "Second", "Third", "Fourth"]))
            try await h.js("""
                const s = document.querySelectorAll('#doc > section');
                s[0].mdpTag = 'first'; s[3].mdpTag = 'fourth';
                """)
            try await h.render(Self.blocks(["First", "Second", "Third changed", "Fourth"]))
            #expect(try await h.jsString("return document.querySelectorAll('#doc > section')[0].mdpTag") == "first")
            #expect(try await h.jsString("return document.querySelectorAll('#doc > section')[3].mdpTag") == "fourth")
            #expect(try await h.jsString("return document.querySelectorAll('#doc > section')[2].textContent") == "Third changed")
            #expect(try await h.jsBool("return document.querySelectorAll('#doc > section')[2].mdpTag === undefined"))
        }
    }

    @Test func whitespaceOnlyChunksAreHandled() async throws {
        try await Self.withPage { h in
            let tail = Self.paragraphs(30)
            let markdown = Self.blocks(["Before", "<!-- a comment -->", "- [ ] the task", "# After"] + tail)
            let document = try await h.render(markdown)
            let rendered = HTMLRenderer.render(document, options: h.renderOptions())
            // The comment's chunk has no element at all.
            let empty = try #require(rendered.chunks.firstIndex { !$0.html.contains("<") })
            #expect(rendered.chunks[empty].line == 3)
            #expect(try await h.jsInt("return document.querySelectorAll('#doc > section').length") == rendered.chunks.count)

            // Scrolling to it, and reporting from it, still works.
            let start = h.messages.count
            h.page.scroll(to: SavedPosition(line: 3, offset: 0))
            let report = try await h.nextMessage(from: start) { if case .scroll = $0 { true } else { false } }
            guard case .scroll(let position, _, _) = report else { Issue.record("no scroll"); return }
            #expect([3, 5].contains(position.line))

            // Task numbers and focus still work around it.
            #expect(try await h.key("Tab"))
            #expect(try await h.jsString(Self.focused) == "the task")
            try await h.render(Self.blocks(["- [ ] new", "Before", "<!-- a comment -->", "- [ ] the task", "# After"] + tail))
            #expect(try await h.jsString(Self.focused) == "the task")
            let before = h.messages.count
            try await h.js("document.querySelector('input[aria-label=\"the task\"]').click()")
            #expect(try await h.nextMessage(from: before) { if case .toggle = $0 { true } else { false } } == .toggle(task: 1, revision: 0))

            // Removing the empty chunk.
            try await h.render(Self.blocks(["- [ ] new", "Before", "- [ ] the task", "# After"] + tail))
            #expect(try await h.jsInt("return document.querySelectorAll('#doc > section').length") == 4 + tail.count)
        }
    }

    // MARK: Tasks

    @Test func clickingACheckboxPostsToggleAndDoesNotChangeIt() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["- [ ] zero\n- [x] one"]))
            let start = h.messages.count
            try await h.js("document.querySelectorAll('#doc input')[1].click()")
            #expect(try await h.nextMessage(from: start) { if case .toggle = $0 { true } else { false } } == .toggle(task: 1, revision: 0))
            #expect(try await h.jsBool("return document.querySelectorAll('#doc input')[1].checked"))
            #expect(try await h.jsBool("return !document.querySelectorAll('#doc input')[0].checked"))
        }
    }

    @Test func setCheckedChangesIt() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["- [ ] zero", "Text", "- [ ] one\n- [ ] two"]))
            h.page.setChecked(task: 2, true)
            #expect(try await h.jsBool("return document.querySelector('input[aria-label=\"two\"]').checked"))
            #expect(try await h.jsBool("return !document.querySelector('input[aria-label=\"one\"]').checked"))
            h.page.setChecked(task: 2, false)
            h.page.setChecked(task: 0, true)
            #expect(try await h.jsBool("return !document.querySelector('input[aria-label=\"two\"]').checked"))
            #expect(try await h.jsBool("return document.querySelector('input[aria-label=\"zero\"]').checked"))
            // An index with no box changes nothing and does not fail the page.
            h.page.setChecked(task: 99, true)
            #expect(try await h.jsInt("return document.querySelectorAll('#doc input:checked').length") == 1)
        }
    }

    @Test func taskNumbersFollowInsertedTasksAbove() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["- [ ] a", "Middle", "- [ ] b"]))
            try await h.js("document.querySelector('input[aria-label=\"b\"]').mdpTag = 'old'")
            try await h.render(Self.blocks(["- [ ] new", "Top", "- [ ] a", "Middle", "- [ ] b"]))
            // The same box, now with a new index.
            #expect(try await h.jsString("return document.querySelector('input[aria-label=\"b\"]').mdpTag") == "old")
            let start = h.messages.count
            try await h.js("document.querySelector('input[aria-label=\"b\"]').click()")
            #expect(try await h.nextMessage(from: start) { if case .toggle = $0 { true } else { false } } == .toggle(task: 2, revision: 0))
        }
    }

    @Test func toggleCarriesTheRevisionOfTheLastApply() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["- [ ] a"]), revision: 3)
            try await h.render(Self.blocks(["- [ ] a", "More"]), revision: 7)
            let start = h.messages.count
            try await h.js("document.querySelector('#doc input').click()")
            #expect(try await h.nextMessage(from: start) { if case .toggle = $0 { true } else { false } }
                == .toggle(task: 0, revision: 7))
            // A refused patch leaves the revision as it was.
            #expect(try await h.jsBool("""
                try { mdp.apply({keep: 2, remove: 0, insert: [], lines: [1, 3], firstTasks: [0, 1], firstHeadings: [0, 0],
                    revision: -1}); return false; } catch (e) { return e instanceof TypeError; }
                """))
            let again = h.messages.count
            try await h.key("Tab")
            try await h.key(" ")
            #expect(try await h.nextMessage(from: again) { if case .toggle = $0 { true } else { false } }
                == .toggle(task: 0, revision: 7))
        }
    }

    @Test func disabledCheckboxPostsNothing() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["- [ ] off"]), tasksEnabled: false)
            #expect(try await h.jsBool("return document.querySelector('#doc input').disabled"))
            let start = h.messages.count
            try await h.js("document.querySelector('#doc input').click()")
            // An enabled box clicked afterwards is the first toggle to arrive.
            try await h.render(Self.blocks(["- [ ] off", "- [ ] on"]), tasksEnabled: false)
            try await h.js("""
                const box = document.createElement('input');
                box.type = 'checkbox';
                document.querySelectorAll('#doc > section')[0].append(box);
                box.click();
                """)
            try await h.render(Self.blocks(["# Done"]))
            #expect(!h.messages.dropFirst(start).contains { if case .toggle = $0 { true } else { false } })
        }
    }

    // MARK: Keys

    static let stopsDocument = blocks([
        "# H0", "Text one.", "- [ ] Task 0\n- [ ] Task 1", "## H1", "A [link](https://example.com/) here.",
        "```\ncode\n```", "- [ ] Task 2", "### H2", "<details><summary>More</summary>\n\nInside\n\n</details>",
        "- [ ] Task 3",
    ])

    /// The labels of the document's stops, in order.
    static func expectedStops(_ document: Document) -> [String] {
        document.stops.map {
            switch $0 {
            case .heading(let i): document.headings[i].text
            case .task(let i): "Task \(i)"
            }
        }
    }

    func walk(_ h: WebHarness, count: Int, shift: Bool = false, option: Bool = false) async throws -> [String] {
        var visited: [String] = []
        for _ in 0..<count {
            #expect(try await h.key("Tab", shift: shift, option: option))
            visited.append(try await h.jsString(Self.focused))
        }
        return visited
    }

    @Test func tabWalksHeadingsAndTasksInOrder() async throws {
        try await Self.withPage { h in
            let document = try await h.render(Self.stopsDocument)
            let expected = Self.expectedStops(document)
            #expect(expected.count == 7)
            #expect(try await walk(h, count: expected.count) == expected)
        }
    }

    @Test func shiftTabWalksBack() async throws {
        try await Self.withPage { h in
            let document = try await h.render(Self.stopsDocument)
            let expected = Self.expectedStops(document)
            _ = try await walk(h, count: expected.count)
            #expect(try await walk(h, count: expected.count - 1, shift: true) == Array(expected.reversed().dropFirst()))
        }
    }

    @Test func tabStopsAtTheEnds() async throws {
        try await Self.withPage { h in
            let document = try await h.render(Self.stopsDocument)
            let expected = Self.expectedStops(document)
            _ = try await walk(h, count: expected.count)
            #expect(try await walk(h, count: 2) == [expected.last!, expected.last!])
            _ = try await walk(h, count: expected.count, shift: true)
            #expect(try await walk(h, count: 1, shift: true) == [expected.first!])
        }
    }

    @Test func tabWithNothingFocusedStartsFromTheView() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["# H0"] + Self.paragraphs(40) + ["# H1"] + Self.paragraphs(40) + ["# H2"]))
            let place = "const h = Array.from(document.querySelectorAll('#doc h1'))[1]; scrollTo(0, h.getBoundingClientRect().top + scrollY + "
            // H1 just below the top: Tab goes to it.
            try await h.js(place + "-2)")
            #expect(try await h.key("Tab"))
            #expect(try await h.jsString(Self.focused) == "H1")
            // H1 just above the top: Tab goes to the next, Shift-Tab to H1.
            try await h.js("document.activeElement.blur()")
            try await h.js(place + "5)")
            #expect(try await h.key("Tab"))
            #expect(try await h.jsString(Self.focused) == "H2")
            try await h.js("document.activeElement.blur()")
            try await h.js(place + "5)")
            #expect(try await h.key("Tab", shift: true))
            #expect(try await h.jsString(Self.focused) == "H1")
        }
    }

    @Test func optionTabAlsoVisitsLinksAndCopyButtons() async throws {
        try await Self.withPage { h in
            try await h.render(Self.stopsDocument)
            h.page.setRemoteImageNotice(count: 1)
            let visited = try await walk(h, count: 12, option: true)
            #expect(visited == [
                "Load Remote Images", "H0", "Task 0", "Task 1", "H1", "link", "Copy", "Task 2", "H2", "More", "Task 3",
                "Task 3",
            ])
        }
    }

    @Test func otherKeysAreNotIntercepted() async throws {
        try await Self.withPage { h in
            try await h.render(Self.stopsDocument)
            #expect(try await h.key("Tab"))
            for key in ["ArrowDown", "a", " ", "Enter", "Escape"] {
                #expect(try await !h.key(key), "\(key) on a heading")
            }
            // Control-Tab and Command-Tab belong to the app.
            #expect(try await !h.jsBool("""
                const e = new KeyboardEvent('keydown', {key: 'Tab', ctrlKey: true, bubbles: true, cancelable: true});
                document.activeElement.dispatchEvent(e); return e.defaultPrevented;
                """))
        }
    }

    @Test func focusMovesToTheSameStopWhenItsChunkIsReplaced() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["# H", "- [ ] Task 0\n- [ ] Task 1", "## Next"]))
            _ = try await walk(h, count: 3)
            #expect(try await h.jsString(Self.focused) == "Task 1")
            // The list is rewritten: task 1 is a new element with a new label.
            try await h.render(Self.blocks(["# H", "- [ ] Task 0\n- [ ] Task 1 renamed", "## Next"]))
            #expect(try await h.jsString(Self.focused) == "Task 1 renamed")
            // A heading too.
            _ = try await walk(h, count: 1)
            try await h.render(Self.blocks(["# H", "- [ ] Task 0\n- [ ] Task 1 renamed", "## Next one"]))
            #expect(try await h.jsString(Self.focused) == "Next one")
            // When no stop of that kind and index is left, nothing is focused.
            try await h.render(Self.blocks(["# H", "- [ ] Task 0\n- [ ] Task 1 renamed"]))
            #expect(try await h.jsString(Self.focused) == "none")
        }
    }

    @Test func spaceOnAFocusedCheckboxPostsToggle() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["# H", "- [ ] Task 0\n- [ ] Task 1"]))
            _ = try await walk(h, count: 3)
            #expect(try await h.jsString(Self.focused) == "Task 1")
            var start = h.messages.count
            #expect(try await h.key(" "))
            #expect(try await h.nextMessage(from: start) { if case .toggle = $0 { true } else { false } } == .toggle(task: 1, revision: 0))
            start = h.messages.count
            #expect(try await h.key("Enter"))
            #expect(try await h.nextMessage(from: start) { if case .toggle = $0 { true } else { false } } == .toggle(task: 1, revision: 0))
            #expect(try await h.jsBool("return !document.activeElement.checked"))
        }
    }

    @Test func heldKeyOnACheckboxPostsOneToggle() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["- [ ] Task 0", "- [ ] Task 1"]))
            #expect(try await h.key("Tab"))
            let start = h.messages.count
            #expect(try await h.key(" "))
            // Auto-repeats are swallowed, not acted on.
            #expect(try await h.key(" ", repeating: true))
            #expect(try await h.key("Enter", repeating: true))
            // A marker toggle for another task, found by what it says (so a scroll report arriving
            // in between cannot be mistaken for it), shows every earlier message has arrived.
            try await h.js("document.querySelector('input[aria-label=\"Task 1\"]').click()")
            try await h.nextMessage(from: start) { $0 == .toggle(task: 1, revision: 0) }
            let toggles = h.messages.dropFirst(start).filter { if case .toggle(0, _) = $0 { true } else { false } }
            #expect(toggles.count == 1)
        }
    }

    /// A key event as AppKit delivers it.
    static func keyEvent(_ type: NSEvent.EventType, window: NSWindow, isARepeat: Bool = false) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ",
            isARepeat: isARepeat, keyCode: 49))
    }

    @Test func realSpaceKeyOnAFocusedCheckboxPostsOneToggle() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["- [ ] Task 0", "Text"]))
            #expect(try await h.key("Tab"))
            #expect(h.window.makeFirstResponder(h.page.webView))
            let start = h.messages.count
            h.page.webView.keyDown(with: try Self.keyEvent(.keyDown, window: h.window))
            h.page.webView.keyDown(with: try Self.keyEvent(.keyDown, window: h.window, isARepeat: true))
            h.page.webView.keyDown(with: try Self.keyEvent(.keyDown, window: h.window, isARepeat: true))
            h.page.webView.keyUp(with: try Self.keyEvent(.keyUp, window: h.window))
            #expect(try await h.nextMessage(from: start) { if case .toggle = $0 { true } else { false } } == .toggle(task: 0, revision: 0))
            // Let the key up and any activation it might cause run, then count.
            try await h.js("await new Promise(r => setTimeout(r, 300))")
            let toggles = h.messages.dropFirst(start).filter { if case .toggle = $0 { true } else { false } }
            #expect(toggles.count == 1)
            #expect(try await h.jsBool("return !document.querySelector('#doc input').checked"))
        }
    }

    // MARK: Copy

    @Test func copyButtonPostsTheCodeText() async throws {
        try await Self.withPage { h in
            let document = try await h.render(Self.blocks(["Intro", "```swift\nlet x = 1 < 2\nprint(x)\n```"]))
            guard case .codeBlock(_, let text) = document.blocks[1].kind else { Issue.record("no code"); return }
            let start = h.messages.count
            try await h.js("document.querySelector('#doc .copy').click()")
            #expect(try await h.nextMessage(from: start) { if case .copy = $0 { true } else { false } } == .copy(text))
        }
    }

    // MARK: Scrolling

    static let scrollDocument = blocks(["# A"] + paragraphs(60) + ["## B"] + paragraphs(60, "Later"))

    @Test func scrollIsReportedWithLineAndHeading() async throws {
        try await Self.withPage { h in
            try await h.render(Self.scrollDocument)
            // "Later 10" is block 62 + 10 = 72, on line 145.
            let start = h.messages.count
            try await h.js("const p = \(Self.paragraph("Later 10")); scrollTo(0, p.getBoundingClientRect().top + scrollY + 5)")
            let report = try await h.nextMessage(from: start) { if case .scroll = $0 { true } else { false } }
            guard case .scroll(let position, let heading, _) = report else { return }
            #expect(position.line == 145)
            #expect(abs(position.offset - 5) <= 1)
            #expect(heading == 1)

            // Above the second heading, the first is reported.
            let again = h.messages.count
            try await h.js("const p = \(Self.paragraph("Paragraph 3")); scrollTo(0, p.getBoundingClientRect().top + scrollY)")
            let earlier = try await h.nextMessage(from: again) { if case .scroll = $0 { true } else { false } }
            guard case .scroll(let position2, let heading2, _) = earlier else { return }
            #expect(position2.line == 9)
            #expect(heading2 == 0)
        }
    }

    @Test func headingScrolledToIsReportedAsCurrent() async throws {
        try await Self.withPage { h in
            try await h.render(Self.scrollDocument)
            let start = h.messages.count
            h.page.scrollToHeading(1)
            let report = try await h.nextMessage(from: start) { if case .scroll = $0 { true } else { false } }
            guard case .scroll(let position, let heading, _) = report else { return }
            #expect(heading == 1)
            // The heading, or the end of the paragraph above it if that still shows.
            #expect((121...123).contains(position.line))
            #expect(try await h.jsDouble("return Array.from(document.querySelectorAll('#doc h2'))[0].getBoundingClientRect().top") > 0)
        }
    }

    @Test func scrollToRestoresAPosition() async throws {
        try await Self.withPage { h in
            try await h.render(Self.scrollDocument)
            let start = h.messages.count
            h.page.scroll(to: SavedPosition(line: 101, offset: 7))  // "Paragraph 49"
            let report = try await h.nextMessage(from: start) { if case .scroll = $0 { true } else { false } }
            guard case .scroll(let position, _, _) = report else { return }
            #expect(position.line == 101)
            #expect(abs(position.offset - 7) <= 1)
            #expect(abs(try await h.jsDouble("return \(Self.paragraph("Paragraph 49")).getBoundingClientRect().top") + 7) <= 1)

            // A line between blocks goes to the block before it.
            h.page.scroll(to: SavedPosition(line: 102, offset: 0))
            #expect(abs(try await h.jsDouble("return \(Self.paragraph("Paragraph 49")).getBoundingClientRect().top")) <= 1)
        }
    }

    @Test func positionHoldsWhenLinesAreInsertedAbove() async throws {
        try await Self.withPage { h in
            let original = Self.paragraphs(400)
            try await h.render(Self.blocks(original))
            try await h.js("const p = \(Self.paragraph("Paragraph 200")); scrollTo(0, p.getBoundingClientRect().top + scrollY + 3)")
            let before = try await h.jsDouble("return \(Self.paragraph("Paragraph 200")).getBoundingClientRect().top")
            try await h.render(Self.blocks(Self.paragraphs(50, "New") + original))
            let after = try await h.jsDouble("return \(Self.paragraph("Paragraph 200")).getBoundingClientRect().top")
            #expect(abs(after - before) <= 1)
            // The report sent after the patch names the paragraph's new line.
            try await h.nextMessage(from: 0) {
                if case .scroll(let position, _, _) = $0 { position.line == 2 * 250 + 1 } else { false }
            }
        }
    }

    @Test func positionHoldsWhenTheTopChunkItselfChanges() async throws {
        try await Self.withPage { h in
            var items = Self.paragraphs(400)
            try await h.render(Self.blocks(items))
            try await h.js("const p = \(Self.paragraph("Paragraph 200")); scrollTo(0, p.getBoundingClientRect().top + scrollY + 3)")
            items[200] = "Paragraph 200 rewritten " + String(repeating: "longer ", count: 40)
            try await h.render(Self.blocks(items))
            let top = try await h.jsDouble("return \(Self.paragraph("Paragraph 200")).getBoundingClientRect().top")
            #expect(abs(top + 3) <= 1)
        }
    }

    /// A 2,000-item list is one chunk. The report still names the right item, and finding it takes
    /// a handful of measurements, not one per item.
    @Test func theTopOfALongSingleChunkListIsFoundByHalving() async throws {
        try await Self.withPage { h in
            // Item k is on line k + 1.
            let list = (0..<2000).map { "- item \($0) " + String(repeating: "words ", count: 8) }.joined(separator: "\n") + "\n"
            try await h.render(list)
            #expect(try await h.jsInt("return document.querySelectorAll('#doc > section').length") == 1)

            let start = h.messages.count
            try await h.js("""
                const li = Array.from(document.querySelectorAll('#doc li'))[1500];
                scrollTo(0, li.getBoundingClientRect().top + scrollY + 3);
                """)
            let report = try await h.nextMessage(from: start) { if case .scroll = $0 { true } else { false } }
            guard case .scroll(let position, _, _) = report else { return }
            #expect(position.line == 1501)
            #expect(abs(position.offset - 3) <= 1)

            let measurements = try await h.jsInt("""
                const original = Element.prototype.getBoundingClientRect;
                let calls = 0;
                Element.prototype.getBoundingClientRect = function () { calls++; return original.call(this); };
                try { window.dispatchEvent(new Event('scroll')); } finally { Element.prototype.getBoundingClientRect = original; }
                return calls;
                """)
            #expect(measurements < 100, "\(measurements) measurements for one report")
        }
    }

    // MARK: Themes and the place in the document

    /// Paragraph `k` of `themeDocument` starts on line `2k + 1`.
    static let themeDocument = blocks(paragraphs(600))

    /// The top of "Paragraph `index`" relative to the top of the view.
    func topOfParagraph(_ h: WebHarness, _ index: Int) async throws -> Double {
        try await h.jsDouble("return \(Self.paragraph("Paragraph \(index)")).getBoundingClientRect().top")
    }

    @Test func aPositionRestoredWhileTheThemeLoadsHoldsOnceItHas() async throws {
        try await Self.withPage { h in
            try await h.render(Self.themeDocument)
            let fontSize = try await h.jsString("""
                \(WebHarness.themeSettled)
                mdp.setTheme('roomy');
                mdp.scrollTo({ line: 601, offset: 4 });
                await settled;
                return getComputedStyle(\(Self.paragraph("Paragraph 300"))).fontSize;
                """)
            // The theme really did change the metrics, so the page reflowed after the restore.
            #expect(fontSize == "26px")
            #expect(abs(try await topOfParagraph(h, 300) + 4) <= 1)
            // The report sent once the theme settled names the same place.
            let report = try await h.nextMessage(from: 0) {
                if case .scroll(let position, _, _) = $0 { position.line == 601 } else { false }
            }
            guard case .scroll(let position, _, _) = report else { return }
            #expect(abs(position.offset - 4) <= 1)
        }
    }

    @Test func switchingThemeKeepsTheSameParagraphAtTheTop() async throws {
        try await Self.withPage { h in
            try await h.render(Self.themeDocument)
            h.page.scroll(to: SavedPosition(line: 601, offset: 4))
            #expect(abs(try await topOfParagraph(h, 300) + 4) <= 1)
            // Each switch keeps the paragraph where it was just before (to within the rounding of
            // a scroll position, which is why each is measured against the one before it).
            for theme in ["roomy", "plain", "roomy again"] {
                let before = try await topOfParagraph(h, 300)
                try await h.js("\(WebHarness.themeSettled) mdp.setTheme(\(WebHarness.quoted(theme))); await settled;")
                let after = try await topOfParagraph(h, 300)
                #expect(abs(after - before) <= 1, "\(theme): \(before) then \(after)")
            }
        }
    }

    @Test func aThemeThatFailsToLoadStillKeepsThePlace() async throws {
        try await Self.withPage { h in
            try await h.render(Self.themeDocument)
            try await h.js("\(WebHarness.themeSettled) mdp.setTheme('roomy'); await settled;")
            h.page.scroll(to: SavedPosition(line: 601, offset: 4))
            // The stylesheet is refused (404): the page falls back to base.css's metrics and reflows.
            try await h.js("\(WebHarness.themeSettled) mdp.setTheme('missing'); await settled;")
            #expect(try await h.jsString("return getComputedStyle(\(Self.paragraph("Paragraph 300"))).fontSize") == "15px")
            #expect(abs(try await topOfParagraph(h, 300) + 4) <= 1)
        }
    }

    @Test func aPatchWhileTheThemeLoadsKeepsThePlace() async throws {
        try await Self.withPage { h in
            let original = Self.paragraphs(600)
            try await h.render(Self.blocks(original))
            h.page.scroll(to: SavedPosition(line: 601, offset: 4))
            // Fifty paragraphs arrive above in the same turn as the theme switch.
            let apply = try h.applyStatement(Self.blocks(Self.paragraphs(50, "New") + original), revision: 1)
            try await h.js("\(WebHarness.themeSettled) mdp.setTheme('roomy'); \(apply) await settled;")
            #expect(abs(try await topOfParagraph(h, 300) + 4) <= 1)
            // Paragraph 300 is now block 350.
            try await h.nextMessage(from: 0) {
                if case .scroll(let position, _, _) = $0 { position.line == 2 * 350 + 1 } else { false }
            }
        }
    }

    @Test func aHeadingScrolledToWhileTheThemeLoadsIsAtTheTopOnceItHas() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(Self.paragraphs(300) + ["# Middle"] + Self.paragraphs(300, "Later")))
            let headingTop = """
                const heading = document.querySelector('#doc h1');
                return heading.getBoundingClientRect().top - parseFloat(getComputedStyle(document.documentElement).scrollPaddingTop)
                    - parseFloat(getComputedStyle(heading).scrollMarginTop);
                """
            try await h.js("\(WebHarness.themeSettled) mdp.setTheme('roomy'); mdp.scrollToHeading(0); await settled;")
            #expect(abs(try await h.jsDouble(headingTop)) <= 2)
        }
    }

    @Test func anOffScreenPagePlacesAndReportsWithoutFrames() async throws {
        try await Self.withPage { h in
            try await h.render(Self.themeDocument)
            // Out of its window's screen list, the page is drawn no more and gets no animation frames.
            h.window.orderOut(nil)
            let start = h.messages.count
            try await h.js("""
                \(WebHarness.themeSettled)
                mdp.setTheme('roomy');
                mdp.scrollTo({ line: 601, offset: 4 });
                await settled;
                """)
            #expect(abs(try await topOfParagraph(h, 300) + 4) <= 1)
            // Two reports, both naming the paragraph: the restore's, and the one sent once the
            // theme settled. Neither waits for a frame.
            let isScroll: (PageMessage) -> Bool = { if case .scroll = $0 { true } else { false } }
            try await h.nextMessage(from: start, where: isScroll)
            let first = try #require(h.messages.indices.first { $0 >= start && isScroll(h.messages[$0]) })
            try await h.nextMessage(from: first + 1, where: isScroll)
            let reports = h.messages.dropFirst(start).filter(isScroll)
            #expect(reports.count >= 2)
            #expect(reports.allSatisfy { if case .scroll(let p, _, _) = $0 { p.line == 601 } else { false } })
        }
    }

    /// A script statement making `settled` a promise for the theme's next load or error, kept on
    /// `window` so a later statement can await it.
    /// Restores `position` and waits for both reports it causes (the restore's own and its scroll
    /// event's), so no report from it can be taken for a later one.
    func restore(_ h: WebHarness, _ position: SavedPosition) async throws {
        let isScroll: (PageMessage) -> Bool = { if case .scroll = $0 { true } else { false } }
        let start = h.messages.count
        h.page.scroll(to: position)
        try await h.nextMessage(from: start, where: isScroll)
        let first = try #require(h.messages.indices.first { $0 >= start && isScroll(h.messages[$0]) })
        try await h.nextMessage(from: first + 1, where: isScroll)
    }

    static let keepSettled = """
        \(WebHarness.themeSettled)
        window.mdpTestSettled = settled;
        """

    @Test func aThemeLoadThatNeverSettlesStopsHoldingThePlaceAfterTheLimit() async throws {
        try await Self.withPage { h in
            try await h.render(Self.themeDocument)
            #expect(try await h.jsInt("return mdp.themeWaitLimit") == 2000)
            let start = h.messages.count
            // The harness never answers this stylesheet: no load or error event will come. The limit
            // is injected so the test need not wait two seconds.
            let began = try await h.jsDouble("""
                mdp.themeWaitLimit = 200;
                mdp.setTheme('held forever', '');
                return performance.now();
                """)
            // The page stops waiting by itself and reports where it stands. The test waits for that
            // report, not for a fixed time.
            try await h.nextMessage(from: start) { if case .scroll = $0 { true } else { false } }
            let waited = try await h.jsDouble("return performance.now()") - began
            #expect(waited >= 190, "stopped waiting after \(waited) ms")
            // The reader scrolls and, in the same turn, the file changes: the reload keeps the
            // reader's place, not the one held when the theme was chosen.
            let apply = try h.applyStatement(Self.blocks(Self.paragraphs(600) + ["Appended"]), revision: 1)
            try await h.js("""
                const p = \(Self.paragraph("Paragraph 300"));
                scrollTo(0, p.getBoundingClientRect().top + scrollY + 4);
                \(apply)
                """)
            #expect(abs(try await topOfParagraph(h, 300) + 4) <= 1)
        }
    }

    @Test func aStylesheetArrivingAfterTheLimitIsReported() async throws {
        try await Self.withPage { h in
            try await h.render(Self.themeDocument)
            try await restore(h, SavedPosition(line: 601, offset: 4))
            var start = h.messages.count
            try await h.js("mdp.themeWaitLimit = 200; mdp.setTheme('held', '');")
            try await h.nextMessage(from: start) { if case .scroll = $0 { true } else { false } }
            // The page has stopped holding the place; now the sheet arrives and reflows the page.
            start = h.messages.count
            try await h.js(Self.keepSettled)
            h.heldThemes.open()
            try await h.js("await window.mdpTestSettled;")
            let report = try await h.nextMessage(from: start) { if case .scroll = $0 { true } else { false } }
            guard case .scroll(let position, _, _) = report else { return }
            // The report names the paragraph now at the top, in the new metrics.
            let atTop = try await h.jsInt("""
                return Array.from(document.querySelectorAll('#doc p'))
                    .filter((p) => p.getBoundingClientRect().top <= 0).length - 1;
                """)
            #expect(try await h.jsString("return getComputedStyle(\(Self.paragraph("Paragraph 0"))).fontSize") == "26px")
            #expect(position.line == 2 * atTop + 1)
            #expect(position.line != 601)
        }
    }

    @Test func aScrollWhileTheThemeLoadsIsKept() async throws {
        try await Self.withPage { h in
            try await h.render(Self.themeDocument)
            try await restore(h, SavedPosition(line: 601, offset: 4))
            #expect(abs(try await topOfParagraph(h, 300) + 4) <= 1)
            // The stylesheet is held back until the test lets it through, and the page waits for it
            // however long the test takes.
            try await h.js("mdp.themeWaitLimit = 600000; mdp.setTheme('held', '');")
            // The reader scrolls on to paragraph 400 (line 801) while it is still on its way.
            let start = h.messages.count
            try await h.js("""
                const p = \(Self.paragraph("Paragraph 400"));
                scrollTo(0, p.getBoundingClientRect().top + scrollY + 4);
                """)
            try await h.nextMessage(from: start) {
                if case .scroll(let position, _, _) = $0 { position.line == 801 } else { false }
            }
            try await h.js(Self.keepSettled)
            h.heldThemes.open()
            let fontSize = try await h.jsString("""
                await window.mdpTestSettled;
                return getComputedStyle(\(Self.paragraph("Paragraph 400"))).fontSize;
                """)
            // The theme really did reflow the page, and the reader's paragraph is still at the top.
            #expect(fontSize == "26px")
            #expect(abs(try await topOfParagraph(h, 400) + 4) <= 1)
        }
    }

    @Test func aScrollFollowedByAPatchBeforeItsEventIsKept() async throws {
        try await Self.withPage { h in
            try await h.render(Self.themeDocument)
            try await restore(h, SavedPosition(line: 601, offset: 4))
            try await h.js("mdp.themeWaitLimit = 600000; mdp.setTheme('held', '');")
            // The reader scrolls to paragraph 400 and the file changes in the same turn, before
            // the scroll event is dispatched.
            let apply = try h.applyStatement(Self.blocks(Self.paragraphs(600) + ["Appended"]), revision: 1)
            try await h.js("""
                const p = \(Self.paragraph("Paragraph 400"));
                scrollTo(0, p.getBoundingClientRect().top + scrollY + 4);
                \(apply)
                """)
            #expect(abs(try await topOfParagraph(h, 400) + 4) <= 1)
            try await h.js(Self.keepSettled)
            h.heldThemes.open()
            try await h.js("await window.mdpTestSettled;")
            #expect(abs(try await topOfParagraph(h, 400) + 4) <= 1)
        }
    }

    @Test func aClampWhileTheThemeLoadsIsNotTakenForTheReader() async throws {
        try await Self.withPage { h in
            try await h.render(Self.themeDocument)
            try await restore(h, SavedPosition(line: 1121, offset: 4))
            #expect(abs(try await topOfParagraph(h, 560) + 4) <= 1)
            try await h.js("mdp.themeWaitLimit = 600000; mdp.setTheme('held', '');")
            // Without the theme the page gets much shorter (as base.css's fallbacks can make it),
            // so the scroll position is clamped to the new bottom. That is not the reader moving.
            let start = h.messages.count
            let clamped = try await h.jsBool("""
                const before = scrollY;
                document.documentElement.style.setProperty('--mdp-font-size', '8px');
                const bottom = document.documentElement.scrollHeight - innerHeight;
                return scrollY < before && Math.abs(scrollY - bottom) < 1;
                """)
            #expect(clamped)
            let report = try await h.nextMessage(from: start) { if case .scroll = $0 { true } else { false } }
            // Reported as the page's own scroll, by the same judgement that keeps it from the reader.
            guard case .scroll(_, _, let byPage) = report else { Issue.record("no report"); return }
            #expect(byPage, "the clamp is reported as the page's")
            try await h.js("""
                document.documentElement.style.removeProperty('--mdp-font-size');
                \(Self.keepSettled)
                """)
            h.heldThemes.open()
            let fontSize = try await h.jsString("""
                await window.mdpTestSettled;
                return getComputedStyle(\(Self.paragraph("Paragraph 560"))).fontSize;
                """)
            #expect(fontSize == "26px")
            #expect(abs(try await topOfParagraph(h, 560) + 4) <= 1)
        }
    }

    // MARK: Hostile content

    /// Waits until every image under the document has loaded or failed, then two timer turns.
    static let settle = """
        await Promise.all(Array.from(document.querySelectorAll('#doc img')).map(img => img.complete ? null :
            new Promise(r => { img.addEventListener('load', r); img.addEventListener('error', r); })));
        await new Promise(r => setTimeout(r, 100));
        await new Promise(r => setTimeout(r, 100));
        """

    @Test func hostileDocumentRunsNothing() async throws {
        try await Self.withPage { h in
            try await h.js("""
                window.mdpTestViolations = [];
                document.addEventListener('securitypolicyviolation', (e) =>
                    window.mdpTestViolations.push(e.violatedDirective + ' ' + e.blockedURI));
                """)
            let document = try await h.render(try WebHarness.fixture("hostile"))
            try await h.js(Self.settle)
            #expect(try await h.jsBool("return window.__pwned === undefined"))
            // The sanitiser, not the policy, is what stops these: nothing was even attempted.
            #expect(try await h.jsString("return window.mdpTestViolations.join('; ')") == "")
            #expect(try await h.jsInt("return document.querySelectorAll('#doc :is(script, iframe, object, embed, style, link)').length") == 0)
            #expect(try await h.jsInt("return document.querySelectorAll('#doc script').length") == 0)
            #expect(h.network.fetched.withLock { $0 }.isEmpty)
            // The rest of the page still renders.
            let rendered = HTMLRenderer.render(document, options: h.renderOptions())
            #expect(try await h.jsInt("return document.querySelectorAll('#doc > section').length") == rendered.chunks.count)
        }
    }

    @Test func documentCannotShadowTheShell() async throws {
        try await Self.withPage { h in
            try await h.render(try WebHarness.fixture("hostile"))
            // Raw HTML is sanitised of ids and headings carry none, so nothing under the container has one.
            #expect(try await h.jsInt("return document.querySelectorAll('#mdp-doc [id], #doc [id]').length") == 0)
            // Even forced in, a document element named like the shell's parts changes nothing.
            try await h.js("""
                for (const id of ['doc', 'mdp-notice', 'mdp-theme', 'mdp-remote-images', 'mdp', 'webkit']) {
                    const div = document.createElement('div'); div.id = id; div.setAttribute('name', id);
                    document.querySelector('#doc > section').prepend(div);
                }
                """)
            h.page.showNotice("Still works")
            h.page.setTheme(id: "after", revision: "")
            #expect(try await h.jsString("return document.querySelector('body > #mdp-notice').getAttribute('data-text')") == "Still works")
            #expect(try await h.jsString("return document.querySelector('head > #mdp-theme').getAttribute('href')") == "theme.css?id=after&rev=")
            try await h.render(Self.blocks(["# Replaced"]))
            #expect(try await h.jsString("return document.querySelector('body > #doc').textContent") == "Replaced")
        }
    }

    @Test func inlineScriptIsBlockedByThePolicy() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["Text"]))
            let violations = try await h.jsInt("""
                let violations = 0;
                document.addEventListener('securitypolicyviolation', () => violations++);
                const section = document.querySelector('#doc > section');
                const script = document.createElement('script');
                script.textContent = 'window.__pwned = 1';
                section.append(script);
                const img = document.createElement('img');
                const failed = new Promise(r => img.addEventListener('error', r));
                img.setAttribute('onerror', 'window.__pwned = 2');
                img.src = 'missing.png';
                section.append(img);
                section.insertAdjacentHTML('beforeend', '<img src="x" onerror="window.__pwned = 3">');
                await failed;
                await new Promise(r => setTimeout(r, 100));
                return violations;
                """)
            #expect(try await h.jsBool("return window.__pwned === undefined"))
            #expect(violations >= 2)
            // The app's own calls still run.
            #expect(try await h.jsInt("return 40 + 2") == 42)
        }
    }

    // MARK: Images

    @Test func localSVGAndPNGDisplay() async throws {
        try await Self.withPage { h in
            let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="12" height="8"><rect width="12" height="8" fill="red"/></svg>"#
            try Data(svg.utf8).write(to: h.folder.appendingPathComponent("pic.svg"))
            try HarnessNetwork.png.write(to: h.folder.appendingPathComponent("pic.png"))
            try await h.render(Self.blocks(["![s](pic.svg) ![p](pic.png)"]))
            try await h.js(Self.settle)
            #expect(try await h.jsInt("return document.querySelectorAll('#doc img').length") == 2)
            #expect(try await h.jsInt("return document.querySelector('#doc img[alt=s]').naturalWidth") == 12)
            #expect(try await h.jsInt("return document.querySelector('#doc img[alt=p]').naturalWidth") == 2)
        }
    }

    @Test func remoteImageIsNotRequestedWhenOff() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["![remote](https://images.example/a.png)"]))
            #expect(try await h.jsInt("return document.querySelectorAll('#doc img').length") == 0)
            #expect(try await h.jsInt("return document.querySelectorAll('#doc .mdp-blocked-image').length") == 1)
            // Even an image forced in is refused by the server without fetching.
            try await h.js("""
                const img = document.createElement('img');
                img.src = 'mdpreview-app://doc/image/remote?u=' + encodeURIComponent('https://images.example/a.png');
                document.querySelector('#doc > section').append(img);
                """)
            try await h.js(Self.settle)
            #expect(try await h.jsInt("return document.querySelector('#doc img').naturalWidth") == 0)
            #expect(h.network.fetched.withLock { $0 }.isEmpty)
        }
    }

    @Test func remoteImageIsRequestedThroughTheServerWhenOn() async throws {
        try await Self.withPage { h in
            h.network.allowRemote.withLock { $0 = true }
            try await h.render(Self.blocks(["![remote](https://images.example/a.png)"]), allowRemoteImages: true)
            try await h.js(Self.settle)
            #expect(h.network.fetched.withLock { $0 } == [URL(string: "https://images.example/a.png")!])
            #expect(try await h.jsString("return document.querySelector('#doc img').getAttribute('src')")
                .hasPrefix("mdpreview-app://doc/image/remote?u="))
            #expect(try await h.jsInt("return document.querySelector('#doc img').naturalWidth") == 2)
        }
    }

    // MARK: Links and navigation

    @Test(arguments: ["https://example.com/", "other.md", "#x", "../up/one.md"])
    func linkClickReachesOnLinkAndDoesNotNavigate(_ href: String) async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["# x", "[the link](\(href))"]))
            let count = h.links.count
            try await h.js("document.querySelector('#doc a').click()")
            #expect(try await h.nextLink(after: count) == href)
            try await h.js("await new Promise(r => setTimeout(r, 200))")
            #expect(try await h.jsString("return location.href") == ResourceServer.shellURL.absoluteString)
            #expect(try await h.jsInt("return document.querySelectorAll('#doc > section').length") == 2)
            #expect(h.links.count == count + 1)
        }
    }

    /// A middle click (or any other non-primary click but the secondary one, which opens the
    /// context menu) takes the same path as a click: the raw href, and no navigation.
    @Test(arguments: [1, 3, 4])
    func nonPrimaryClickOnALinkGoesThroughThePageScript(_ button: Int) async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["# x", "[the link](../up/one.md)"]))
            let count = h.links.count
            let prevented = try await h.jsBool("""
                const event = new MouseEvent('auxclick', { button: \(button), bubbles: true, cancelable: true });
                document.querySelector('#doc a').dispatchEvent(event);
                return event.defaultPrevented;
                """)
            #expect(prevented)
            #expect(try await h.nextLink(after: count) == "../up/one.md")
            #expect(try await h.jsString("return location.href") == ResourceServer.shellURL.absoluteString)
        }
    }

    @Test func secondaryClickOnALinkIsLeftToTheContextMenu() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["# x", "[the link](other.md)"]))
            let prevented = try await h.jsBool("""
                const event = new MouseEvent('auxclick', { button: 2, bubbles: true, cancelable: true });
                document.querySelector('#doc a').dispatchEvent(event);
                await new Promise(r => setTimeout(r, 200));
                return event.defaultPrevented;
                """)
            #expect(!prevented)
            #expect(h.links.isEmpty)
        }
    }

    @Test func otherNavigationIsRefused() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["Text"]))
            try await h.js("location.href = 'mdpreview-app://doc/base.css'")
            try await h.js("await new Promise(r => setTimeout(r, 300))")
            #expect(try await h.jsString("return location.href") == ResourceServer.shellURL.absoluteString)
            #expect(try await h.jsBool("return window.open('https://example.com/') === null"))
            #expect(h.links.isEmpty)
            // Loading again does not replace the page.
            h.page.load()
            try await h.js("await new Promise(r => setTimeout(r, 300))")
            #expect(try await h.jsString("return document.querySelector('#doc').textContent") == "Text")
        }
    }

    // MARK: Shell parts

    @Test func setThemeSwapsTheStylesheet() async throws {
        try await Self.withPage { h in
            h.page.setTheme(id: "my theme&co", revision: "1765.25-120")
            #expect(try await h.jsString("return document.getElementById('mdp-theme').getAttribute('href')")
                == "theme.css?id=my%20theme%26co&rev=1765.25-120")
            let value = try await h.jsString("""
                const link = document.getElementById('mdp-theme');
                if (!link.sheet) await new Promise(r => { link.addEventListener('load', r); link.addEventListener('error', r); });
                return getComputedStyle(document.documentElement).getPropertyValue('--mdp-test-theme');
                """)
            #expect(value.contains("my theme&co"))
        }
    }

    @Test func noticeShowsThenHides() async throws {
        try await Self.withPage { h in
            h.page.showNotice("<b>Saved</b> elsewhere")
            #expect(try await h.jsBool("return !document.getElementById('mdp-notice').hidden"))
            #expect(try await h.jsString("return document.getElementById('mdp-notice').getAttribute('data-text')") == "<b>Saved</b> elsewhere")
            #expect(try await h.jsInt("return document.querySelectorAll('#mdp-notice b').length") == 0)
            // Drawn as generated content, as text and never as markup.
            #expect(try await h.jsString("return getComputedStyle(document.getElementById('mdp-notice'), '::before').content")
                == "\"<b>Saved</b> elsewhere\"")
            // The delay is injected so the test need not wait four seconds.
            try await h.js("mdp.notice('Brief', 50); await new Promise(r => setTimeout(r, 400))")
            #expect(try await h.jsBool("return document.getElementById('mdp-notice').hidden"))
            #expect(try await h.jsInt("return mdp.noticeDuration") == 4000)
        }
    }

    @Test func remoteImageNoticeButtonPosts() async throws {
        try await Self.withPage { h in
            #expect(try await h.jsBool("return document.getElementById('mdp-remote-images').hidden"))
            h.page.setRemoteImageNotice(count: 3)
            #expect(try await h.jsBool("return !document.getElementById('mdp-remote-images').hidden"))
            #expect(try await h.jsString("return document.querySelector('#mdp-remote-images span').getAttribute('data-text')")
                == "This document has 3 remote images. Loading them tells their hosts you opened the document.")
            #expect(try await h.jsString("return document.querySelector('#mdp-remote-images button').getAttribute('aria-label')")
                == "Load Remote Images")
            #expect(try await h.jsString(
                "return getComputedStyle(document.querySelector('#mdp-remote-images button'), '::before').content")
                == "\"Load Remote Images\"")
            let start = h.messages.count
            try await h.js("document.querySelector('#mdp-remote-images button').click()")
            #expect(try await h.nextMessage(from: start) { $0 == .loadRemoteImages } == .loadRemoteImages)
            h.page.setRemoteImageNotice(count: 0)
            #expect(try await h.jsBool("return document.getElementById('mdp-remote-images').hidden"))
        }
    }

    @Test func remoteImageNoticeWordsOneAndMany() async throws {
        try await Self.withPage { h in
            let text = "return document.querySelector('#mdp-remote-images span').getAttribute('data-text')"
            h.page.setRemoteImageNotice(count: 1)
            let one = try await h.jsString(text)
            #expect(one == "This document has 1 remote image. Loading it tells its host you opened the document.")
            h.page.setRemoteImageNotice(count: 3)
            let many = try await h.jsString(text)
            #expect(many == "This document has 3 remote images. Loading them tells their hosts you opened the document.")
            #expect(!one.contains("image(s)") && !many.contains("image(s)"))
        }
    }

    /// The bars are not live regions: their words are announced from the app instead
    /// (`theBarsAreAnnouncedOncePerChange`), so VoiceOver hears each change once, not twice. The
    /// remote-images bar is still a labelled region VoiceOver can find.
    @Test func theBarsAreLabelledButNotLiveRegions() async throws {
        try await Self.withPage { h in
            let roles = try await h.jsString("""
                const bar = document.getElementById('mdp-remote-images');
                return [bar.getAttribute('role'), bar.getAttribute('aria-label'),
                    bar.querySelector('span').getAttribute('role'),
                    document.getElementById('mdp-notice').getAttribute('role'),
                    document.querySelectorAll('[aria-live], [role=status], [role=alert]').length].join('|');
                """)
            #expect(roles == "region|Remote images|||0")
        }
    }

    /// Each notice, and each change of the remote-images bar's count while it shows, is announced
    /// once, in the neutralised words the bar shows; the same count again announces nothing.
    @Test func theBarsAreAnnouncedOncePerChange() async throws {
        try await Self.withPage { (h: WebHarness) async throws in
            h.page.showNotice("Saved\u{202E} elsewhere")
            #expect(h.announced.items == ["Saved elsewhere"])
            #expect(try await h.jsString("return document.getElementById('mdp-notice').getAttribute('data-text')")
                == "Saved elsewhere")
            h.page.showNotice("Another notice")
            #expect(h.announced.items == ["Saved elsewhere", "Another notice"], "a notice replacing a visible one")

            let one = DocumentPage.remoteImageText(count: 1)
            let three = DocumentPage.remoteImageText(count: 3)
            h.page.setRemoteImageNotice(count: 1)
            h.page.setRemoteImageNotice(count: 1)
            #expect(h.announced.items.dropFirst(2) == [one], "the same count again announces nothing")
            #expect(try await h.jsString("return document.querySelector('#mdp-remote-images span').getAttribute('data-text')")
                == one, "the announcement is the bar's own wording")
            h.page.setRemoteImageNotice(count: 3)
            #expect(h.announced.items.dropFirst(2) == [one, three], "one to many")
            #expect(try await h.jsString("return document.querySelector('#mdp-remote-images span').getAttribute('data-text')")
                == three)
            h.page.setRemoteImageNotice(count: 0)
            #expect(h.announced.items.count == 4, "the bar going away is not announced")
            h.page.setRemoteImageNotice(count: 3)
            #expect(h.announced.items.last == three, "it is announced again when it comes back")
        }
    }

    /// The server answers no-store, so a new address is all an edited theme needs to be fetched again.
    @Test func aNewRevisionOfTheSameThemeIsANewAddress() async throws {
        try await Self.withPage { h in
            // Sets the theme and returns the new address, waiting for the sheet only if the address
            // changed (an unchanged one loads nothing, so nothing would settle).
            func setTheme(_ revision: String) async throws -> String {
                try await h.jsString("""
                    \(WebHarness.themeSettled)
                    const before = themeLink.getAttribute('href');
                    mdp.setTheme('night', \(WebHarness.quoted(revision)));
                    const after = themeLink.getAttribute('href');
                    if (after !== before) await settled;
                    return after;
                    """)
            }
            let first = try await setTheme("1-10")
            #expect(first == "theme.css?id=night&rev=1-10")
            let second = try await setTheme("2-12")
            #expect(second == "theme.css?id=night&rev=2-12")
            let shown = try await h.jsString(
                "return getComputedStyle(document.documentElement).getPropertyValue('--mdp-test-theme')")
            #expect(shown.contains("night"))
        }
    }

    @Test func callsBeforeReadyAreDeliveredInOrder() async throws {
        let h = try await WebHarness.make(load: false)
        defer { h.close() }
        let document = MarkdownParser.parse(Data(Self.blocks(["# One", "- [ ] t"]).utf8))
        let chunks = HTMLRenderer.render(document, options: h.renderOptions()).chunks
        h.page.setTheme(id: "first", revision: "")
        h.page.apply(try #require(PagePatch.between([], chunks)))
        h.page.setChecked(task: 0, true)
        h.page.showNotice("first")
        h.page.setTheme(id: "second", revision: "")
        h.page.showNotice("second")
        h.page.load()
        try await h.nextMessage(from: 0) { $0 == .ready }
        #expect(try await h.jsString("return document.getElementById('mdp-theme').getAttribute('href')") == "theme.css?id=second&rev=")
        #expect(try await h.jsString("return document.getElementById('mdp-notice').getAttribute('data-text')") == "second")
        #expect(try await h.jsBool("return document.querySelector('#doc input').checked"))
        #expect(try await h.jsInt("return document.querySelectorAll('#doc > section').length") == 2)
    }

    // MARK: Find and menu

    @Test func findLocatesText() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["alpha beta gamma", "beta again"]))
            #expect(await h.page.find("beta", backwards: false))
            #expect(await h.page.find("BETA", backwards: true))
            #expect(await !h.page.find("zzzz", backwards: false))
        }
    }

    /// Pairs of document text and a search, chosen where WebKit's case-insensitive find folds more
    /// than case, or where the page's structure decides what can match. Observed on macOS 27 (WebKit's
    /// own find, `caseSensitive = false`): a search without accents matches accented text ("resume"
    /// finds "résumé") but not the reverse; a search letter with an accent must match that accent;
    /// "ss" finds ß but not the reverse, and so for æ and œ; ligatures and full-width letters match
    /// their plain forms, katakana hiragana, curly quotes straight ones. No match crosses from one
    /// block or table cell into the next; text inside a collapsed `<details>` is found (Find opens it),
    /// and so is text in a code block.
    static let findCorpus: [(text: String, query: String)] = [
        ("résumé here", "resume"), ("resume here", "résumé"), ("résumé here", "resumé"), ("résume here", "resumé"),
        ("Straße here", "strasse"), ("strasse here", "straße"), ("ﬁsh here", "fish"), ("ÅNGSTRÖM", "angstrom"),
        ("naïve", "NAIVE"), ("cafe\u{301}", "café"), ("café", "cafe\u{301}"), ("ΣΊΣΥΦΟΣ", "σίσυφος"),
        ("ｆｕｌｌ", "full"), ("カタカナ", "かたかな"), ("ガラス", "からす"), ("からす", "ガラス"), ("æble", "aeble"),
        ("øre", "ore"), ("ore", "øre"), ("Łódź", "lodz"), ("lodz", "łódź"), ("don’t", "don't"),
        ("don't", "don’t"), ("“quoted”", "\"quoted\""), ("İstanbul", "istanbul"), ("plain text", "TEXT"),
        ("aeble", "æble"), ("œuvre", "oeuvre"), ("oeuvre", "œuvre"), ("fish here", "ﬁsh"), ("full", "ｆｕｌｌ"),
        ("かたかな", "カタカナ"), ("STRASSE", "straße"), ("STRAẞE", "straße"), ("soft\u{AD}ware", "software"),
        ("nothing here", "absent"),
        // Structure: blocks, cells, inline formatting, line breaks, collapsed and open details, code.
        ("first part ends\n\nsecond starts", "ends second"), ("first part ends\n\nsecond starts", "endssecond"),
        ("| a | b |\n|---|---|\n| cellone | celltwo |", "cellone celltwo"),
        ("| a | b |\n|---|---|\n| cellone | celltwo |", "celltwo"),
        ("an *emphasised* word", "an emphasised word"), ("line one  \nline two", "one line"),
        ("<details><summary>Sum</summary>\n\nhiddenword here\n\n</details>", "hiddenword"),
        ("<details><summary>Sum</summary>\n\nhidden ends\n\nnext starts\n\n</details>", "ends next"),
        ("<details><summary>Sum</summary>\n\n<details><summary>Inner</summary>\n\ndeepword\n\n</details>\n\n</details>",
         "deepword"),
        ("<details open><summary>Sum</summary>\n\nshownword here\n\n</details>", "shownword"),
        ("```swift\nlet codeword = 1\n```", "codeword = 1"),
        // White space inside collapsed details collapses across elements, as the browser shows it.
        ("<details><summary>s</summary>foo <span> bar</span></details>", "foo bar"),
    ]

    /// The count beside the Find field agrees with WebKit's find on what matches. Each count is
    /// taken before the find, which opens a collapsed `<details>` it finds text in.
    @Test func countMatchesFollowsWebKitsMatching() async throws {
        try await Self.withPage { h in
            // Step 1 of the plan: a search without accents finds accented text.
            try await h.render("résumé\n")
            #expect(await h.page.find("resume", backwards: false))

            for (text, query) in Self.findCorpus {
                try await h.render(text + "\n")
                let count = await h.page.countMatches(query)
                let found = await h.page.find(query, backwards: false)
                #expect(count.map { $0 > 0 } == found, "\(query) in \(text): WebKit \(found), counted \(String(describing: count))")
            }

            try await h.render(Self.blocks(["alpha beta gamma", "beta again, Beta", "BETA"]))
            #expect(await h.page.countMatches("beta") == 4)
            #expect(await h.page.countMatches("a b") == 1, "across words")
            #expect(await h.page.countMatches("aa") == 0)
            #expect(await h.page.countMatches("") == 0)
            try await h.render("aaaa\n")
            #expect(await h.page.countMatches("aa") == 2, "matches do not overlap")
            // Nested collapsed details are counted once.
            try await h.render("<details><summary>S</summary>\n\n<details><summary>T</summary>\n\nonce\n\n</details>\n\n</details>\n")
            #expect(await h.page.countMatches("once") == 1)
        }
    }

    /// The search is handed to the page as data: script-like text is only text to look for.
    @Test func countMatchesTreatsTheSearchAsText() async throws {
        try await Self.withPage { h in
            try await h.render("Say `'); window.hacked = 1; ('` and `\\\" + (window.hacked = 2) + \\\"`\n")
            #expect(await h.page.countMatches("'); window.hacked = 1; ('") == 1)
            #expect(await h.page.countMatches("\\\" + (window.hacked = 2) + \\\"") == 1)
            #expect(await h.page.countMatches("${window.hacked = 3}") == 0)
            #expect(try await h.jsString("return typeof window.hacked") == "undefined")
        }
    }

    /// Before the page is ready there is nothing to count, which is not the same as no match.
    @Test func countMatchesIsUnknownBeforeThePageIsReady() async throws {
        let h = try await WebHarness.make(load: false)
        defer { h.close() }
        #expect(await h.page.countMatches("anything") == nil)
    }

    /// Counting stops one past `FindStatus.countLimit`, which the status shows as "1,000+ matches".
    @Test func countMatchesStopsPastTheLimit() async throws {
        try await Self.withPage { h in
            try await h.render(String(repeating: "x ", count: 1_500) + "\n")
            #expect(await h.page.countMatches("x") == FindStatus.countLimit + 1)
            try await h.render(String(repeating: "x ", count: 1_000) + "\n")
            #expect(await h.page.countMatches("x") == FindStatus.countLimit)
        }
    }

    /// The worst case another app can leave on the find pasteboard, 1,000 accented letters, against
    /// a document that matches its bare letters everywhere: the count gives up within its work
    /// budget (measured in steps, not time) and is unknown rather than wrong.
    @Test func aLongAccentedSearchIsBoundedInWork() async throws {
        try await Self.withPage { h in
            let length = 300_000
            try await h.render(String(repeating: "a", count: length) + "\n")
            let report = try #require(await h.page.countReport(String(repeating: "á", count: 1_000)))
            #expect(report.count == nil)
            #expect(report.exceededBudget)
            #expect(report.work <= DocumentPage.countBudget(forLength: length) + 2_000,
                    "\(report.work) steps for \(length) characters")
            // An ordinary search over the same text finishes well inside the budget.
            let plain = try #require(await h.page.countReport(String(repeating: "a", count: 1_000)))
            #expect(plain.count == length / 1_000)
            #expect(!plain.exceededBudget)
        }
    }

    /// Script for the count's own content world: sets up test hooks on the count's state, so a test
    /// can hold a count at its pauses (`gate`, opened by `release()`), see how often it paused
    /// (`pauses`), how many counts arrived (`arrivals`) and folds ended (`settled`), or make the next fold
    /// fail (`failFold`).
    static let installCountHooks = """
        const state = globalThis.mdpFindState || (globalThis.mdpFindState = { latest: 0, text: null, stale: true });
        const hooks = state.hooks = { pauses: 0, arrivals: 0, settled: 0, failFold: false };
        hooks.gate = new Promise((resolve) => { hooks.release = resolve; });
        """

    @MainActor static func countHook(_ page: DocumentPage, _ name: String) async throws -> Int {
        let value = try await page.evaluateInCountWorldForTesting("return globalThis.mdpFindState.hooks.\(name)")
        return try #require((value as? NSNumber)?.intValue)
    }

    /// A newer count supersedes an older one still running in the page, which stops at its next
    /// pause. The pauses are held by a test gate, so the order is certain.
    @Test func aSupersededCountIsAbandoned() async throws {
        try await Self.withPage { h in
            h.page.countChunk = 1_000
            try await h.render(Self.blocks((0..<400).map { "Paragraph \($0) with several words in it" }))
            try await h.page.evaluateInCountWorldForTesting(Self.installCountHooks)
            let first = Task { @MainActor in await h.page.countReport("words") }
            #expect(await eventuallyAsync { try await Self.countHook(h.page, "pauses") >= 1 })
            let second = Task { @MainActor in await h.page.countReport("paragraph 399 ") }
            #expect(await eventuallyAsync { try await Self.countHook(h.page, "arrivals") == 2 })
            try await h.page.evaluateInCountWorldForTesting("globalThis.mdpFindState.hooks.release()")
            let older = try #require(await first.value)
            let newer = try #require(await second.value)
            #expect(older.abandoned)
            #expect(older.count == nil)
            #expect(newer.count == 1)
        }
    }

    /// A change landing while the text is being folded is not lost: the count folds again and
    /// counts the new text (a word just added is found, not "Not found").
    @Test func aChangeDuringAFoldIsCounted() async throws {
        try await Self.withPage { h in
            h.page.countChunk = 1_000
            try await h.render(Self.blocks((0..<400).map { "Paragraph \($0) with several words in it" }))
            try await h.page.evaluateInCountWorldForTesting(Self.installCountHooks)
            let counting = Task { @MainActor in await h.page.countReport("newword") }
            #expect(await eventuallyAsync { try await Self.countHook(h.page, "pauses") >= 1 })
            try await h.render(Self.blocks((0..<400).map { "Paragraph \($0) with several words in it" } + ["A newword"]))
            try await h.page.evaluateInCountWorldForTesting("globalThis.mdpFindState.hooks.release()")
            let report = try #require(await counting.value)
            #expect(report.count == 1)
        }
    }

    /// A fold that fails leaves nothing behind to be counted from; the next count folds afresh.
    @Test func aFailedFoldLeavesTheCacheStale() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["alpha beta", "gamma"]))
            #expect(await h.page.countMatches("beta") == 1)
            try await h.render(Self.blocks(["alpha beta", "gamma", "beta"]))
            try await h.page.evaluateInCountWorldForTesting(Self.installCountHooks + """
                hooks.failFold = true;
                hooks.release();
                """)
            #expect(await h.page.countMatches("beta") == nil, "the failed fold gives no count")
            #expect(await h.page.countCacheSizeForTesting() == 0, "and leaves no text to count from")
            let report = try #require(await h.page.countReport("beta"))
            #expect(report.count == 2)
            #expect(report.foldedText)
        }
    }

    /// Past `countSizeLimit` characters the page is not counted at all: no fold and nothing kept.
    @Test func aDocumentPastTheSizeLimitIsNotCounted() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["alpha beta", "gamma beta"]))
            let length = try #require(await h.page.countReport("beta")?.textLength)
            h.page.countSizeLimit = length
            #expect(await h.page.countMatches("beta") == 2, "exactly the limit is counted")
            h.page.countSizeLimit = length - 1
            let report = try #require(await h.page.countReport("beta"))
            #expect(report.count == nil)
            #expect(report.tooLarge)
            #expect(await h.page.countCacheSizeForTesting() == 0)
        }
    }

    @Test func releasingTheCountDropsTheFoldedText() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["alpha beta", "gamma"]))
            #expect(await h.page.countMatches("beta") == 1)
            #expect(await h.page.countCacheSizeForTesting() > 0)
            await h.page.releaseCount()
            #expect(await h.page.countCacheSizeForTesting() == 0)
        }
    }

    /// The app's own bars (the notice and the remote-images bar) are neither counted nor found:
    /// their text is drawn as generated content, which WebKit's find does not search.
    @Test func theAppsOwnBarsAreNeitherCountedNorFound() async throws {
        try await Self.withPage { h in
            try await h.render("One barword in the document.\n")
            #expect(await h.page.countMatches("barword") == 1)
            h.page.showNotice("A barword and a noticeword")
            h.page.setRemoteImageNotice(count: 2)
            #expect(try await h.jsBool("return !document.getElementById('mdp-notice').hidden"))
            #expect(await h.page.countMatches("barword") == 1)
            #expect(await h.page.countMatches("noticeword") == 0)
            #expect(await !h.page.find("noticeword", backwards: false))
            #expect(await !h.page.find("tells their hosts", backwards: false))
            #expect(await !h.page.find("Load Remote Images", backwards: false))
        }
    }

    /// A search that is nowhere still pays for the scan, and a long line pauses while it is folded.
    @Test func aCountsWorkIncludesTheScanAndLongLinesPause() async throws {
        try await Self.withPage { h in
            h.page.countChunk = 1_000
            try await h.render(String(repeating: "word ", count: 20_000) + "\n")
            try await h.page.evaluateInCountWorldForTesting(Self.installCountHooks + "hooks.release();")
            let report = try #require(await h.page.countReport("absent"))
            #expect(report.count == 0)
            #expect(report.work >= 2 * report.textLength, "the fold and the scan are both charged")
            #expect(try await Self.countHook(h.page, "pauses") >= 90, "one line of 100,000 characters pauses every 1,000")
        }
    }

    /// The text is folded once per change of the page, not once per keystroke.
    @Test func countingAgainReusesTheFoldedText() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["alpha beta", "gamma"]))
            let first = try #require(await h.page.countReport("beta"))
            let second = try #require(await h.page.countReport("gamma"))
            #expect(first.foldedText)
            #expect(!second.foldedText)
            try await h.render(Self.blocks(["alpha beta", "gamma", "beta"]))
            let third = try #require(await h.page.countReport("beta"))
            #expect(third.foldedText, "a patch changes the text")
            #expect(third.count == 2)
        }
    }

    /// Jump to Selection with only a caret has nothing to bring into view.
    @Test func revealSelectionNeedsASelection() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(Self.paragraphs(80)))
            try await h.js("""
                const p = document.querySelectorAll('#doc p')[60];
                getSelection().collapse(p.firstChild, 3);
                scrollTo(0, 0);
                """)
            #expect(await !h.page.revealSelection())
            #expect(try await h.jsDouble("return scrollY") == 0)
            try await h.js("getSelection().removeAllRanges()")
            #expect(await !h.page.revealSelection())
        }
    }

    /// A menu of WebKit-style items: each short name becomes `WKMenuItemIdentifier<name>`, as title
    /// and identifier, aimed at `target`; "" is a separator.
    static func webKitMenu(_ names: [String], target: AnyObject? = nil) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for name in names {
            guard !name.isEmpty else {
                menu.addItem(.separator())
                continue
            }
            let item = NSMenuItem(title: "WKMenuItemIdentifier" + name,
                                  action: #selector(WebKitMenuTarget.forwardContextMenuAction(_:)), keyEquivalent: "")
            item.identifier = NSUserInterfaceItemIdentifier("WKMenuItemIdentifier" + name)
            item.target = target
            menu.addItem(item)
        }
        return menu
    }

    @Test func contextMenuKeepsLinkTranslateAndSpeechItemsInOrder() throws {
        // The identifiers are WebKit's own constants (exported by WebKit; no header declares them).
        let names = ["Copy", "LookUp", "ShareMenu", "CopyLink", "OpenLink", "Translate", "SpeechMenu"]
        for name in names {
            let symbol = try #require(
                dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_WKMenuItemIdentifier" + name), "\(name) missing")
            let value = symbol.assumingMemoryBound(to: NSString.self).pointee as String
            #expect(DocumentPage.keptMenuItems.contains(NSUserInterfaceItemIdentifier(value)))
        }
        #expect(DocumentPage.keptMenuItems.count == 7)

        // A menu for selected text keeps Share.
        let selection = Self.webKitMenu([
            "Copy", "", "Reload", "", "LookUp", "Translate", "", "InspectElement", "", "", "SpeechMenu", "ShareMenu", "",
        ])
        DocumentPage.trimContextMenu(selection)
        #expect(Self.names(selection) == ["Copy", "-", "LookUp", "Translate", "-", "SpeechMenu", "ShareMenu"])

        // A menu for a link loses Share too: WebKit would share the link's address resolved against
        // the shell (`mdpreview-app://doc/…`), as its own Copy Link would copy it.
        let link = Self.webKitMenu([
            "OpenLink", "OpenLinkInNewWindow", "DownloadLinkedFile", "CopyLink", "", "Copy", "", "Reload", "",
            "LookUp", "Translate", "", "InspectElement", "", "", "SpeechMenu", "", "ShareMenu", "",
        ])
        DocumentPage.trimContextMenu(link)
        #expect(Self.names(link) == ["OpenLink", "CopyLink", "-", "Copy", "-", "LookUp", "Translate", "-", "SpeechMenu"])
    }

    /// A menu's items by their short WebKit names, "-" for a separator.
    static func names(_ menu: NSMenu) -> [String] {
        menu.items.map { $0.isSeparatorItem ? "-" : String($0.title.dropFirst("WKMenuItemIdentifier".count)) }
    }

    /// Open Link and Copy Link act on the link's href as written, through the app, as a click does:
    /// WebKit's own actions would use the href resolved against the shell's address, which loses
    /// what it said (`../x.md`, `#x`), and would navigate or write the real clipboard.
    @Test(arguments: ["../up/one.md", "#x", "https://example.com/"])
    func contextMenuLinkItemsGoThroughTheApp(_ href: String) async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["# x", "[the link](\(href))"]))
            var copied: [String] = []
            h.page.onCopyLink = { copied.append($0) }
            try await h.js("""
                document.querySelector('#doc a').dispatchEvent(
                    new MouseEvent('contextmenu', { bubbles: true, cancelable: true, button: 2 }))
                """)
            #expect(await eventually { h.page.contextLink == href })

            let webKit = WebKitMenuTarget()
            let menu = Self.webKitMenu(["OpenLink", "CopyLink", "", "Copy"], target: webKit)
            h.page.prepareContextMenu(menu)
            #expect(menu.items.compactMap(\.identifier?.rawValue).count == 3)
            #expect(menu.items[0].isEnabled && menu.items[1].isEnabled)
            let count = h.links.count
            menu.performActionForItem(at: 0)
            #expect(try await h.nextLink(after: count) == href)
            menu.performActionForItem(at: 1)
            #expect(copied == [href])
            // Copy is WebKit's, and acts on the selection.
            menu.performActionForItem(at: 3)
            #expect(webKit.calls == 1)
            try await h.js("await new Promise(r => setTimeout(r, 200))")
            #expect(try await h.jsString("return location.href") == ResourceServer.shellURL.absoluteString)
            #expect(h.links.count == count + 1)
        }
    }

    /// Away from a link the page reports none, so a stale link is never opened.
    @Test func contextMenuAwayFromALinkOpensNothing() async throws {
        try await Self.withPage { h in
            try await h.render(Self.blocks(["# x", "[the link](other.md)", "Plain text."]))
            try await h.js("document.querySelector('#doc a').dispatchEvent(new MouseEvent('contextmenu', { bubbles: true }))")
            #expect(await eventually { h.page.contextLink == "other.md" })
            try await h.js("\(Self.paragraph("Plain")).dispatchEvent(new MouseEvent('contextmenu', { bubbles: true }))")
            #expect(await eventually { h.page.contextLink == nil })
            var copied: [String] = []
            h.page.onCopyLink = { copied.append($0) }
            let webKit = WebKitMenuTarget()
            let menu = Self.webKitMenu(["OpenLink", "CopyLink"], target: webKit)
            h.page.prepareContextMenu(menu)
            // With no link to act on, the two items are shown greyed out.
            #expect(!menu.items[0].isEnabled && !menu.items[1].isEnabled)
            menu.performActionForItem(at: 0)
            menu.performActionForItem(at: 1)
            try await h.js("await new Promise(r => setTimeout(r, 200))")
            #expect(h.links.isEmpty)
            #expect(copied.isEmpty)
            #expect(webKit.calls == 0)
        }
    }
}

/// Stands for WebKit's menu target, counting the actions that reach it.
@MainActor final class WebKitMenuTarget: NSObject {
    private(set) var calls = 0
    @objc func forwardContextMenuAction(_ sender: Any?) { calls += 1 }
}
