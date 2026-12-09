import Foundation
import MDPreviewCore

/// What the hover overlay says about a link: what following it would do under the app's link
/// rules (`LinkTarget.classify`, then `LinkOpener`), never the address WebKit resolved it to
/// (`mdpreview-app://…`).
///
/// - A web link shows its address, as `URL` parses it (which is what is handed to the browser),
///   with three changes so the real host is plain: any user name and password are left out
///   (`https://apple.com@evil.example/` goes to evil.example and shows `https://evil.example/`);
///   the host is lowercased and always ASCII: macOS's `URL` turns an internationalised host into its
///   punycode (`аpple.com` with a Cyrillic "а" becomes `xn--pple-43d.com`), and a percent-encoded
///   one stays percent-encoded, so no look-alike can pass as the real name.
/// - A mail link shows its address (as `URL` encodes it, so ASCII too) and its fields.
/// - A Markdown file shows the path of the file it opens, resolved against the document's folder
///   (the path as written, such as `../../x.md`, would not say where that is), with the home folder
///   as `~` and any `#anchor`.
/// - Any other local file says it will be revealed in Finder, with its path.
/// - An anchor in this document shows `#name`. Not the heading's text: a heading can say anything,
///   such as a web address, and the overlay must not show document text as if it were a destination.
/// - A refused scheme says it is not opened, naming the scheme; an empty link shows nothing.
///
/// Every part is neutralised (`ControlCharacters.neutralised`), and a path, query or fragment is
/// shown decoded only when the decoded text holds no white space or control character (otherwise
/// as written, percent-encoded), so nothing can start a control sequence, reorder the text, or put
/// a second, believable address after a space. The whole is cut to `characterLimit` characters.
enum LinkStatus {
    /// The most characters shown, before fitting to the overlay's width.
    static let characterLimit = 2_000

    /// The overlay's text in three parts, so it can be fitted to a width without losing the part
    /// that says where the link really goes.
    struct Display: Equatable {
        /// Fixed words or the scheme (`https://`, `Reveal in Finder: `), never shortened.
        var kept: String
        /// What must stay in view: a web link's host and port, or a mail link's address. Shortened
        /// only when it alone is too wide, and then from its start, keeping its end (the part of a
        /// host that names who owns it).
        var key: String
        /// The rest (a path, query or fragment), shortened in its middle.
        var rest: String

        var text: String { kept + key + rest }
    }

    /// The overlay's words for `href` in the document at `document`, or nil when there is nothing to
    /// say. `home` is the home folder's path (`NSHomeDirectory()` in the app).
    static func text(for href: String, document: URL, home: String) -> String? {
        display(for: href, document: document, home: home)?.text
    }

    static func display(for href: String, document: URL, home: String) -> Display? {
        let shown: Display
        switch LinkTarget.classify(href, relativeTo: document) {
        case .web(let url):
            guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
            var key = asciiHost(parts.encodedHost ?? "")
            if let port = parts.port { key += ":\(port)" }
            shown = Display(kept: (parts.scheme ?? "").lowercased() + "://", key: key, rest: tail(of: parts))
        case .mail(let url):
            guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
            shown = Display(kept: "mailto:", key: parts.percentEncodedPath, rest: tail(of: parts))
        case .markdownFile(let file, let anchor):
            shown = Display(kept: "", key: "", rest: path(of: file, home: home) + (anchor.map { "#" + $0 } ?? ""))
        case .otherFile(let file):
            shown = Display(kept: "Reveal in Finder: ", key: "", rest: path(of: file, home: home))
        case .anchor(let anchor):
            shown = Display(kept: "", key: "", rest: "#" + anchor)
        case .refused(let scheme):
            guard !scheme.isEmpty else { return nil }
            shown = Display(kept: "Not opened: ", key: "", rest: scheme + " links")
        }
        return capped(Display(
            kept: ControlCharacters.neutralised(shown.kept), key: ControlCharacters.neutralised(shown.key),
            rest: ControlCharacters.neutralised(shown.rest)))
    }

    /// `display`'s text fitted to `maxWidth` as measured by `width`: whole if it fits; otherwise
    /// `kept` and `key` stay and the middle of `rest` gives way to "…"; and if `kept` and `key` alone
    /// are too wide, `rest` goes and the start of `key` gives way, keeping its end.
    static func fitted(_ display: Display, maxWidth: CGFloat, width: (String) -> CGFloat) -> String {
        let full = display.text
        if width(full) <= maxWidth { return full }
        let head = display.kept + display.key
        let rest = Array(display.rest)
        if rest.isEmpty || width(head + ellipsis) > maxWidth {
            let key = Array(display.key)
            let count = largest(upTo: key.count) { n in
                width(display.kept + ellipsis + String(key.suffix(n))) <= maxWidth
            }
            return display.kept + ellipsis + String(key.suffix(count))
        }
        let count = largest(upTo: rest.count - 1) { n in width(head + middleCut(rest, keeping: n)) <= maxWidth }
        return head + middleCut(rest, keeping: count)
    }

    // MARK: Parts

    private static let ellipsis = "…"

    /// A host as ASCII, lowercased. `URL` already gives an internationalised host as punycode and
    /// keeps percent-encoding; anything else that is not ASCII is percent-encoded here.
    private static func asciiHost(_ host: String) -> String {
        let lowered = host.lowercased()
        guard !lowered.unicodeScalars.allSatisfy(\.isASCII) else { return lowered }
        return lowered.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "\u{21}"..."\u{7E}"))
            ?? ""
    }

    /// The path, `?query` and `#fragment` of a web or mail address. A mail address's path is its
    /// key, so only its query and fragment are the tail.
    private static func tail(of parts: URLComponents) -> String {
        var text = parts.scheme?.lowercased() == "mailto" ? "" : readable(parts.percentEncodedPath)
        if let query = parts.percentEncodedQuery { text += "?" + readable(query) }
        if let fragment = parts.percentEncodedFragment { text += "#" + readable(fragment) }
        return text
    }

    /// `encoded` decoded, unless the decoded text holds white space or a control character (or does
    /// not decode), when it stays as written.
    private static func readable(_ encoded: String) -> String {
        guard let decoded = encoded.removingPercentEncoding,
              !decoded.unicodeScalars.contains(where: { ControlCharacters.contains($0) || $0.properties.isWhitespace })
        else { return encoded }
        return decoded
    }

    /// `file`'s path, with `home` (and a slash after it) as `~`.
    private static func path(of file: URL, home: String) -> String {
        let path = file.path
        let trimmedHome = home.hasSuffix("/") ? String(home.dropLast()) : home
        guard !trimmedHome.isEmpty else { return path }
        if path == trimmedHome { return "~" }
        if path.hasPrefix(trimmedHome + "/") { return "~" + path.dropFirst(trimmedHome.count) }
        return path
    }

    /// At most `characterLimit` characters: `rest` loses its middle first; a key longer than half the
    /// limit keeps only its end.
    private static func capped(_ display: Display) -> Display {
        guard display.text.count > characterLimit else { return display }
        var result = display
        let keyLimit = characterLimit / 2
        if result.key.count > keyLimit { result.key = ellipsis + String(result.key.suffix(keyLimit - 1)) }
        let room = max(characterLimit - result.kept.count - result.key.count - ellipsis.count, 0)
        if result.rest.count > room { result.rest = middleCut(Array(result.rest), keeping: room) }
        return result
    }

    /// `characters` with all but `keeping` of them taken from the middle and "…" put in their place.
    private static func middleCut(_ characters: [Character], keeping: Int) -> String {
        guard keeping < characters.count else { return String(characters) }
        let front = (keeping + 1) / 2
        return String(characters.prefix(front)) + ellipsis + String(characters.suffix(keeping - front))
    }

    /// The largest `n` in `0...limit` for which `fits(n)` holds, given that it holds for every
    /// smaller `n` once it holds for one; 0 when none does.
    private static func largest(upTo limit: Int, _ fits: (Int) -> Bool) -> Int {
        var low = 0
        var high = max(limit, 0)
        while low < high {
            let mid = (low + high + 1) / 2
            if fits(mid) { low = mid } else { high = mid - 1 }
        }
        return low
    }
}
