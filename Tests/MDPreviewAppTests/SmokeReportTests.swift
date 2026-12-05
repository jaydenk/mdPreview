import Foundation
import Testing

@testable import MDPreviewApp
@testable import MDPreviewCore

@Suite struct SmokeReportTests {
    private func parse(_ markdown: String) -> Document {
        MarkdownParser.parse(Data(markdown.utf8))
    }

    @Test func theLineCountsChunksHeadingsAndTasks() {
        let document = parse("# One\n\ntext\n\n## Two\n\n- [ ] a\n- [x] b\n")
        let line = SmokeReport.line(chunks: 4, document: document, themeID: "system")
        #expect(line == #"{"chunks":4,"headings":2,"tasks":2,"theme":"system"}"#)
    }

    @Test func theLineIsOneLineOfValidJSON() throws {
        let line = SmokeReport.line(chunks: 0, document: parse(""), themeID: "a \"quoted\"\nid")
        #expect(!line.contains("\n"))
        let object = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(object["chunks"] as? Int == 0)
        #expect(object["headings"] as? Int == 0)
        #expect(object["tasks"] as? Int == 0)
        #expect(object["theme"] as? String == "a \"quoted\"\nid")
    }

    @Test func itIsOnlyOnWhenTheVariableIsOne() {
        #expect(SmokeReport.isEnabled(environment: ["MDPREVIEW_APP_SMOKE": "1"]))
        #expect(!SmokeReport.isEnabled(environment: [:]))
        #expect(!SmokeReport.isEnabled(environment: ["MDPREVIEW_APP_SMOKE": "0"]))
        #expect(!SmokeReport.isEnabled(environment: ["MDPREVIEW_APP_SMOKE": ""]))
        #expect(!SmokeReport.isEnabled(environment: ["MDPREVIEW_APP_SMOKE": "true"]))
    }
}
