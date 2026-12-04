import AppKit
import Foundation

/// Where copied text goes.
struct Clipboard: Sendable {
    var copy: @Sendable (String) -> Void

    /// The Mac's general pasteboard. When `MDPREVIEW_CLIPBOARD_FILE` is set to a path, the text is
    /// written to that file instead, so tests can read it without touching the real clipboard.
    static let system = Clipboard { text in
        if let path = ProcessInfo.processInfo.environment["MDPREVIEW_CLIPBOARD_FILE"], !path.isEmpty {
            try? Data(text.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}
