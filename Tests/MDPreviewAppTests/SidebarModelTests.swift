import AppKit
import Foundation
import Testing

@testable import MDPreviewApp
@testable import MDPreviewCore

private func parse(_ markdown: String) -> Document {
    MarkdownParser.parse(Data(markdown.utf8))
}

@MainActor @Suite struct SidebarModelTests {
    @Test func rowsFollowHeadingOrder() {
        let rows = SidebarModel.rows(for: parse("# One\n\n## Two\n\n# Three\n"))
        #expect(rows.map(\.title) == ["One", "Two", "Three"])
        #expect(rows.map(\.headingIndex) == [0, 1, 2])
        #expect(rows.map(\.depth) == [0, 1, 0])
    }

    @Test func depthIsRelativeToTheShallowestHeading() {
        let rows = SidebarModel.rows(for: parse("## Start\n\n### Deeper\n\n#### Deepest\n\n## Again\n"))
        #expect(rows.map(\.depth) == [0, 1, 2, 0])
    }

    @Test func progressUsesRolledUpTasks() {
        let markdown = """
            ## Parent

            ### First

            - [x] a
            - [ ] b

            ### Second

            - [x] c
            - [ ] d
            - [ ] e
            """
        let rows = SidebarModel.rows(for: parse(markdown))
        #expect(rows.map(\.progress) == ["2/5", "1/2", "1/3"])
    }

    @Test func noLabelWithoutTasks() {
        let rows = SidebarModel.rows(for: parse("# Notes\n\nJust text.\n"))
        #expect(rows.first?.progress == nil)
        #expect(SidebarModel.progressLabel(done: 0, total: 0) == nil)
        #expect(SidebarModel.progressLabel(done: 0, total: 4) == "0/4")
    }

    @Test func toolbarProgressFormat() {
        let document = parse("# A\n\n- [x] one\n- [x] two\n- [x] three\n- [ ] four\n")
        #expect(SidebarModel.toolbarProgress(for: document) == "3 / 4")
        #expect(SidebarModel.toolbarProgress(for: parse("# No tasks\n")) == nil)
    }

    @Test func headingWithOnlyMarkupHasANonEmptyTitle() {
        let rows = SidebarModel.rows(for: parse("# <br>\n\n## Real\n"))
        #expect(rows.map(\.title) == ["Untitled", "Real"])
    }

    @Test func accessibilityLabelNamesTheProgress() {
        let rows = SidebarModel.rows(for: parse("# Plan\n\n- [x] a\n- [ ] b\n\n# Notes\n"))
        #expect(rows.map(\.accessibilityLabel) == ["Plan, 1 of 2 done", "Notes"])
    }

    /// Later tasks build rows with the memberwise initialiser: exactly the four stored fields.
    @Test func rowHasTheFourStoredFields() {
        let row = SidebarRow(headingIndex: 3, title: "Plan", depth: 1, progress: "2/5")
        #expect(row.accessibilityLabel == "Plan, 2 of 5 done")
        #expect(Mirror(reflecting: row).children.map(\.label) == ["headingIndex", "title", "depth", "progress"])
        #expect(SidebarRow(headingIndex: 0, title: "Notes", depth: 0, progress: nil).accessibilityLabel == "Notes")
    }

    /// The toolbar's counter is plain numbers: no glyph, which a toolbar item's label replaces.
    @Test func toolbarProgressHasNoGlyph() {
        let markdown = "# A\n\n" + (0..<12).map { $0 < 3 ? "- [x] t\($0)" : "- [ ] t\($0)" }.joined(separator: "\n") + "\n"
        #expect(SidebarModel.toolbarProgress(for: parse(markdown)) == "3 / 12")
    }

    /// A row cleans its own title, wherever it is made: control and bidirectional characters out
    /// (a tab becomes a space), spaces trimmed, and nothing left reads "Untitled".
    @Test func aRowCleansItsOwnTitle() {
        #expect(SidebarRow(headingIndex: 0, title: " Re\u{202E}sume\tnotes\u{07} ", depth: 0, progress: nil).title
                == "Resume notes")
        #expect(SidebarRow(headingIndex: 0, title: "\u{202E}\u{200F}", depth: 0, progress: nil).title == "Untitled")
        #expect(SidebarRow(headingIndex: 0, title: "Plan", depth: 0, progress: nil)
                == SidebarRow(headingIndex: 0, title: "Plan\u{2066}", depth: 0, progress: nil))
    }

    // MARK: Type-select

    /// The sidebar's table, with `titles` as its rows: not in any window, so nothing is shown and no
    /// keyboard focus is taken. Typing reaches it as `keyDown(with:)` with made-up events.
    private func sidebar(_ titles: [String]) -> (SidebarViewController, NSTableView) {
        _ = NSApplication.shared
        let controller = SidebarViewController()
        let table = (controller.view as! NSScrollView).documentView as! NSTableView
        let rows = titles.enumerated().map {
            SidebarRow(headingIndex: $0.offset, title: $0.element, depth: 0, progress: nil)
        }
        controller.update(rows: rows, selectedHeading: nil)
        return (controller, table)
    }

    /// Types `text` as one keystroke into a sidebar showing `titles`, as AppKit's own type-select
    /// takes it, and gives back the row it selected (nil for none). `selected` is the row selected
    /// before. A new sidebar each time: AppKit ends a search on a timer, which needs a run loop.
    private func type(_ text: String, in titles: [String], selected: Int? = nil) -> Int? {
        let (controller, table) = sidebar(titles)
        return withExtendedLifetime(controller) {
            controller.update(rows: controller.rows, selectedHeading: selected)
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: 0)!
            table.keyDown(with: event)
            return table.selectedRow >= 0 ? table.selectedRow : nil
        }
    }

    /// What the reader's typing is matched against: the heading, not its indent or task count.
    @Test func typeSelectStringIsTheHeadingText() {
        let row = SidebarRow(headingIndex: 2, title: "Plan", depth: 3, progress: "2/5")
        #expect(SidebarModel.typeSelectString(for: row) == "Plan")
        let parsed = SidebarModel.rows(for: parse("# Plan\n\n## Steps\n\n- [x] a\n- [ ] b\n"))
        #expect(parsed.map(SidebarModel.typeSelectString(for:)) == ["Plan", "Steps"])
        let (controller, table) = sidebar(["Plan", "Steps"])
        #expect(controller.tableView(table, typeSelectStringFor: nil, row: 1) == "Steps")
        #expect(controller.tableView(table, typeSelectStringFor: nil, row: 2) == nil)
    }

    /// AppKit does the matching from the string alone (`NSTableView.h`: the delegate's
    /// `nextTypeSelectMatchFromRow:toRow:forString:` is optional, and AppKit's own rule is what a
    /// copy of it had to reproduce), so the sidebar does not answer it.
    @Test func typeSelectMatchingIsAppKits() {
        let (controller, table) = sidebar(["Plan"])
        #expect(table.allowsTypeSelect)
        #expect(!controller.responds(to: #selector(
            NSTableViewDelegate.tableView(_:nextTypeSelectMatchFromRow:toRow:for:))))
    }

    /// What the reader gets: the first heading after the selection whose first letters match,
    /// ignoring case and accents, wrapping past the last; a prefix only.
    @Test func typeSelectIgnoresCaseAndDiacritics() {
        let list = ["Intro", "Résumé", "resume notes", "Results"]
        #expect(type("resu", in: list) == 1)
        #expect(type("RÉS", in: list, selected: 1) == 2, "a fresh search starts after the selected row")
        #expect(type("resum", in: list, selected: 2) == 1, "and wraps past the last")
        #expect(type("sume", in: list, selected: 1) == 1, "inside a heading but starting none: no move")
        #expect(type("sume", in: list) == nil)
    }

    /// Typing on narrows the search from the row reached: "r" finds the first heading starting with
    /// R, and "é" then moves to the first from there starting "ré". (That a pause starts a fresh
    /// search, moving on from the selection, needs AppKit's timer and so a run loop, which a test
    /// does not have; the manual check covers it.)
    @Test func typeSelectNarrowsAsTypingGoesOn() {
        let (controller, table) = sidebar(["Intro", "Rabbit", "Résumé", "resume"])
        withExtendedLifetime(controller) {
            for (typed, expected) in [("r", 1), ("é", 2), ("s", 2)] {
                let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                    characters: typed, charactersIgnoringModifiers: typed, isARepeat: false, keyCode: 0)!
                table.keyDown(with: event)
                #expect(table.selectedRow == expected, "after \(typed)")
            }
        }
    }

    /// Case is compared letter for letter: "strass" does not find "Straße", nor "ss" "ß"; full-width
    /// letters and ligatures are not folded either. (Found on macOS 27.2 in Task 15.)
    @Test func typeSelectComparesLetterForLetter() {
        #expect(type("strass", in: ["Straße"]) == nil)
        #expect(type("ss", in: ["ß"]) == nil)
        #expect(type("straß", in: ["STRASSE"]) == nil)
        #expect(type("stra", in: ["Straße"]) == 0)
        #expect(type("res", in: ["Ｒｅｓ"]) == nil)
        #expect(type("fi", in: ["ﬁle"]) == nil)
        #expect(type("cafe", in: ["cafe\u{301}"]) == 0)
        #expect(type("ist", in: ["İstanbul"]) == 0)
        #expect(type("ελλ", in: ["ΕΛΛΗΝΙΚΑ"]) == 0)
    }

    /// Typing reaches the cleaned title: a heading with a bidirectional override is found by the
    /// letters the reader sees.
    @Test func typeSelectMatchesTheCleanedTitle() {
        #expect(type("resume", in: ["Re\u{202E}sume"]) == 0)
    }

    // MARK: Heading text from the document

    /// A heading is document text: control and bidirectional characters (`ControlCharacters`)
    /// never reach the row's text, what VoiceOver reads, or what type-select matches.
    @Test func headingTextIsNeutralised() {
        let markdown = "# Re&#x202E;su&#x2066;me&#9;notes&#7;\n\n- [x] a\n- [ ] b\n\n# &#x202E;&#x200F;\n"
        let parsed = SidebarModel.rows(for: parse(markdown))
        #expect(parsed.map(\.title) == ["Resume notes", "Untitled"])
        #expect(parsed.first?.accessibilityLabel == "Resume notes, 1 of 2 done")
        #expect(parsed.first.map(SidebarModel.typeSelectString(for:)) == "Resume notes")
        for row in parsed {
            #expect(!row.accessibilityLabel.unicodeScalars.contains(where: ControlCharacters.contains))
        }
    }
}
