import AppKit
import Foundation

/// Where copied text goes.
struct Clipboard: Sendable {
    /// Copies the text; false when it could not.
    var copy: @Sendable (String) -> Bool

    /// The Mac's general pasteboard. When `MDPREVIEW_CLIPBOARD_FILE` is set to a path, the text is
    /// written to that file instead, so tests can read it without touching the real clipboard.
    static let system = Clipboard { text in
        if let path = ProcessInfo.processInfo.environment["MDPREVIEW_CLIPBOARD_FILE"], !path.isEmpty {
            return (try? Data(text.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)) != nil
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }
}
