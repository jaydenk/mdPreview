import AppKit
import MDPreviewCore

/// The find pasteboard (`NSPasteboard.Name.find`), which every app on the Mac shares so that a
/// search made in one can be repeated in another. Apple's documentation: it "holds information
/// about the current state of the active application's find panel. This information permits users
/// to enter a search string into the find panel, then switch to another application to conduct
/// another search."
///
/// What another app put there is outside text, of any size and shape. Only its first line is
/// taken, at most `maximumLength` characters of it, without control or bidirectional characters
/// (`ControlCharacters`), so it is fit for a one-line search field and for WebKit's find.
enum FindPasteboard {
    /// The most characters (grapheme clusters, as the field shows them) a search takes.
    static let maximumLength = 1_000

    /// The search on `pasteboard`, or nil when it holds no string or nothing usable is left.
    static func searchString(from pasteboard: NSPasteboard) -> String? {
        guard let text = pasteboard.string(forType: .string) else { return nil }
        return searchString(in: text)
    }

    /// `text`'s first line, without control or bidirectional characters, cut to `maximumLength`
    /// characters; nil when that leaves nothing.
    static func searchString(in text: String) -> String? {
        var result = ""
        var length = 0
        for character in text {
            if character.isNewline || length == maximumLength { break }
            let kept = character.unicodeScalars.filter { !ControlCharacters.contains($0) }
            guard !kept.isEmpty else { continue }
            result.unicodeScalars.append(contentsOf: kept)
            length += 1
        }
        return result.isEmpty ? nil : result
    }

    /// Replaces the pasteboard's contents with `text`, so other apps offer it as their search.
    static func write(_ text: String, to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

/// The words beside the Find field. WebKit's find says only whether there is a match
/// (`WKFindResult.matchFound`), not which one is selected, so this gives the number of matches
/// and no "3 of 12".
enum FindStatus {
    static func text(count: Int, query: String) -> String {
        guard !query.isEmpty else { return "" }
        return switch count {
        case 0: "Not found"
        case 1: "1 match"
        default: "\(count) matches"
        }
    }
}
