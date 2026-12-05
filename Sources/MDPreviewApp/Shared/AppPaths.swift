import Foundation

public enum AppPaths {
    /// `~/Library/Application Support/mdPreview`, unless `MDPREVIEW_APP_SUPPORT_DIR` is set and non-empty.
    public static func supportFolder(environment: [String: String]) -> URL {
        if let override = environment["MDPREVIEW_APP_SUPPORT_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return URL.applicationSupportDirectory.appending(path: "mdPreview", directoryHint: .isDirectory)
    }

    public static func themesFolder(in support: URL) -> URL {
        support.appending(path: "Themes", directoryHint: .isDirectory)
    }

    public static func positionsFile(in support: URL) -> URL {
        support.appending(path: "positions.json", directoryHint: .notDirectory)
    }
}
