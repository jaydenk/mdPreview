import Foundation
import Testing

@testable import MDPreviewApp
@testable import MDPreviewCore

private func parse(_ markdown: String) -> Document {
    MarkdownParser.parse(Data(markdown.utf8))
}

@Suite struct SidebarModelTests {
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
        #expect(SidebarModel.toolbarProgress(for: document) == "3 / 4 ✓")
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

    // MARK: Type-select

    private func rows(_ titles: [String]) -> [SidebarRow] {
        titles.enumerated().map { SidebarRow(headingIndex: $0.offset, title: $0.element, depth: 0, progress: nil) }
    }

    /// What the reader's typing is matched against: the heading, not its indent or task count.
    @Test func typeSelectStringIsTheHeadingText() {
        let row = SidebarRow(headingIndex: 2, title: "Plan", depth: 3, progress: "2/5")
        #expect(SidebarModel.typeSelectString(for: row) == "Plan")
        let parsed = SidebarModel.rows(for: parse("# Plan\n\n## Steps\n\n- [x] a\n- [ ] b\n"))
        #expect(parsed.map(SidebarModel.typeSelectString(for:)) == ["Plan", "Steps"])
    }

    @Test func typeSelectIgnoresCaseAndDiacritics() {
        let list = rows(["Résumé", "resume notes", "Results"])
        #expect(SidebarModel.nextTypeSelectMatch("resu", in: list, from: 0, to: 0) == 0)
        #expect(SidebarModel.nextTypeSelectMatch("resu", in: list, from: 1, to: 1) == 1)
        #expect(SidebarModel.nextTypeSelectMatch("RÉS", in: list, from: 0, to: 0) == 0)
        // A prefix only: "sume" is inside two of the headings but starts none.
        #expect(SidebarModel.nextTypeSelectMatch("sume", in: list, from: 0, to: 0) == nil)
    }

    /// AppKit asks from the row after the selection round to the selection itself, so `to` may be
    /// below `from`; `from` is a candidate and `to` is not, and `from == to` means every row.
    @Test func typeSelectWraps() {
        let list = rows(["Résumé", "resume notes", "Results"])
        #expect(SidebarModel.nextTypeSelectMatch("resum", in: list, from: 2, to: 2) == 0)
        #expect(SidebarModel.nextTypeSelectMatch("resum", in: list, from: 2, to: 1) == 0)
        #expect(SidebarModel.nextTypeSelectMatch("resum", in: list, from: 2, to: 0) == nil)
        #expect(SidebarModel.nextTypeSelectMatch("resum", in: list, from: 1, to: 0) == 1)
        #expect(SidebarModel.nextTypeSelectMatch("r", in: [], from: 0, to: 0) == nil)
        #expect(SidebarModel.nextTypeSelectMatch("r", in: list, from: 3, to: 3) == nil)
        #expect(SidebarModel.nextTypeSelectMatch("r", in: list, from: -1, to: 0) == nil)
    }

    /// Headings that differ only in case or accents are all matches, so the reader gets the first
    /// after the selection, as AppKit gives it: typing on narrows from the row reached, and a
    /// fresh search (AppKit starts it after the selected row) moves on to the next of them.
    @Test func typeSelectAmongHeadingsThatDifferOnlyInCaseOrAccents() {
        let list = rows(["Intro", "Résumé", "resume", "RESUME"])
        var selected = 0
        for length in 1...6 {
            let typed = String("resume".prefix(length))
            let start = length == 1 ? selected + 1 : selected
            selected = SidebarModel.nextTypeSelectMatch(typed, in: list, from: start, to: start) ?? selected
        }
        #expect(selected == 1)
        #expect(SidebarModel.nextTypeSelectMatch("r", in: list, from: 2, to: 1) == 2)
        #expect(SidebarModel.nextTypeSelectMatch("r", in: list, from: 3, to: 2) == 3)
        #expect(SidebarModel.nextTypeSelectMatch("r", in: list, from: 0, to: 3) == 1)
    }

    /// AppKit's own rule, found by asking an `NSTableView` without these delegate methods on
    /// macOS 27.2: the heading's first characters, as many UTF-16 units as were typed, compared
    /// ignoring case and accents. Case is compared letter for letter, so "strass" does not find
    /// "Straße" nor "ss" "ß" (a folded comparison would find both); full-width letters and
    /// ligatures are not folded either.
    @Test func typeSelectFollowsAppKitsOwnComparison() {
        #expect(SidebarModel.nextTypeSelectMatch("strass", in: rows(["Straße"]), from: 0, to: 0) == nil)
        #expect(SidebarModel.nextTypeSelectMatch("ss", in: rows(["ß"]), from: 0, to: 0) == nil)
        #expect(SidebarModel.nextTypeSelectMatch("straß", in: rows(["STRASSE"]), from: 0, to: 0) == nil)
        #expect(SidebarModel.nextTypeSelectMatch("stra", in: rows(["Straße"]), from: 0, to: 0) == 0)
        #expect(SidebarModel.nextTypeSelectMatch("res", in: rows(["Ｒｅｓ"]), from: 0, to: 0) == nil)
        #expect(SidebarModel.nextTypeSelectMatch("fi", in: rows(["ﬁle"]), from: 0, to: 0) == nil)
        #expect(SidebarModel.nextTypeSelectMatch("cafe", in: rows(["cafe\u{301}"]), from: 0, to: 0) == 0)
        #expect(SidebarModel.nextTypeSelectMatch("ist", in: rows(["İstanbul"]), from: 0, to: 0) == 0)
        #expect(SidebarModel.nextTypeSelectMatch("ελλ", in: rows(["ΕΛΛΗΝΙΚΑ"]), from: 0, to: 0) == 0)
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
