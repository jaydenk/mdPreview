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
}
