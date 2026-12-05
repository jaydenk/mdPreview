import Foundation
import Testing

@testable import MDPreviewApp

@Suite struct SharedTypesTests {
    @Test func supportFolderHonoursTheOverride() {
        let url = AppPaths.supportFolder(environment: ["MDPREVIEW_APP_SUPPORT_DIR": "/tmp/x"])
        #expect(url.path == "/tmp/x")

        let ignored = AppPaths.supportFolder(environment: ["MDPREVIEW_APP_SUPPORT_DIR": ""])
        #expect(ignored.path.hasSuffix("Library/Application Support/mdPreview"))
    }

    @Test func supportFolderDefaultsToApplicationSupport() {
        let url = AppPaths.supportFolder(environment: [:])
        #expect(url.path.hasSuffix("Library/Application Support/mdPreview"))
    }

    @Test func derivedPathsLiveInsideTheSupportFolder() {
        let support = URL(fileURLWithPath: "/tmp/x", isDirectory: true)
        #expect(AppPaths.themesFolder(in: support).path == "/tmp/x/Themes")
        #expect(AppPaths.positionsFile(in: support).path == "/tmp/x/positions.json")
    }

    @Test func savedPositionRoundTripsThroughJSON() throws {
        let original = SavedPosition(line: 42, offset: 12.5)
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(SavedPosition.self, from: data)
        #expect(decoded == original)
    }
}
