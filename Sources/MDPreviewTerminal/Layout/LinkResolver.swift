import Foundation
import MDPreviewCore

/// What a link or image destination in a document means, kept in two separate forms so that
/// nothing local is ever written to the terminal.
///
/// - `hyperlinkAddress` is the only address that may go into an OSC 8 hyperlink: `http` and
///   `https` as written, and `mailto` with only its header fields. Everything local gets nil. A `file://` address would hand
///   the choice of what opens to the terminal and LaunchServices, which run a script, a
///   `.command` file or an app (or a symbolic link named `guide.md` pointing at one, or a file
///   inside a package) as readily as they show a document, and a pure layout cannot rule those out.
/// - `target` is the destination classified by `LinkTarget`, with local paths resolved, for code
///   inside mdpreview that follows a link itself. Its URLs must never be written to the terminal.
/// - `listedText` is what printed output lists: the web address, the absolute path of a local
///   file (as text, never a `file://` URL), or `#name` for an anchor.
///
/// A raw destination holding a control or bidirectional character gets nothing from any of them.
/// Relative paths and `file:` URLs resolve against the document's folder, or against
/// `workingDirectory` for standard input; with neither, a local file has no target.
enum LinkResolver {
    /// The address to write into a terminal hyperlink, to list in printed output, or to give to
    /// `open` when the link is followed, or nil. Only `http`, `https` and `mailto`; a `mailto`
    /// address is rebuilt from what it is allowed to keep (see `mailAddress`).
    static func hyperlinkAddress(_ raw: String) -> String? {
        guard isSafe(raw) else { return nil }
        // The folder cannot matter: only schemes that name their own address are kept.
        switch LinkTarget.classify(raw, inFolder: URL(fileURLWithPath: "/", isDirectory: true)) {
        case .web(let url): return Sanitiser.cleanLinkDestination(url.absoluteString)
        case .mail:
            // From the destination as written, so a field name is judged exactly as it was spelt.
            return mailAddress(raw.trimmingCharacters(in: CharacterSet(charactersIn: " ")))
                .flatMap(Sanitiser.cleanLinkDestination)
        case .anchor, .markdownFile, .otherFile, .refused: return nil
        }
    }

    /// The header fields a `mailto` address keeps: the ones that only fill in the message (RFC
    /// 6068). Any other field is dropped: some mail apps act on fields such as `attach`, attaching
    /// the local file it names to the message they open.
    static let mailFields: Set<String> = ["to", "cc", "bcc", "subject", "body"]

    /// A `mailto` address as written, rebuilt from an allowlist: the addressee part, then only the
    /// `mailFields` (names compared percent-decoded, in any letter case), in their order and as
    /// they were encoded. The fragment is dropped. Fields are split only on a literal `&`; a value
    /// is never looked inside. No `?` is left when no field is kept. Nil when a field's name cannot
    /// be percent-decoded, since a mail app might read it some other way.
    static func mailAddress(_ address: String) -> String? {
        let withoutFragment = address.prefix { $0 != "#" }
        guard let question = withoutFragment.firstIndex(of: "?") else { return String(withoutFragment) }
        var kept: [Substring] = []
        for field in withoutFragment[withoutFragment.index(after: question)...].split(separator: "&") {
            guard let name = field.prefix(while: { $0 != "=" }).removingPercentEncoding else { return nil }
            if mailFields.contains(name.lowercased()) { kept.append(field) }
        }
        let base = String(withoutFragment[..<question])
        return kept.isEmpty ? base : base + "?" + kept.joined(separator: "&")
    }

    /// The destination classified, local paths resolved, for following inside mdpreview; nil
    /// when the raw destination is unsafe or a local path has nowhere to resolve against.
    /// Never write its file URLs to the terminal: see `hyperlinkAddress`.
    static func target(_ raw: String, documentURL: URL?, workingDirectory: URL?) -> LinkTarget? {
        guard isSafe(raw) else { return nil }
        let document = documentURL.map { $0.absoluteURL.standardizedFileURL }
        guard let folder = document?.deletingLastPathComponent() ?? workingDirectory else {
            let target = LinkTarget.classify(raw, inFolder: URL(fileURLWithPath: "/", isDirectory: true))
            switch target {
            case .markdownFile, .otherFile: return nil
            case .anchor, .web, .mail, .refused: return target
            }
        }
        return LinkTarget.classify(raw, inFolder: folder)
    }

    /// The text printed output lists for the destination, or nil when it has none. Callers
    /// neutralise it before printing (`PlainOutput.linkList`): a percent-decoded path or anchor
    /// can hold any character.
    static func listedText(_ raw: String, documentURL: URL?, workingDirectory: URL?) -> String? {
        switch target(raw, documentURL: documentURL, workingDirectory: workingDirectory) {
        case .web, .mail: return hyperlinkAddress(raw)
        case .anchor(let name): return "#" + name
        case .markdownFile(let url, let anchor): return url.path + (anchor.map { "#" + $0 } ?? "")
        case .otherFile(let url): return url.path
        case .refused, nil: return nil
        }
    }

    /// False when the raw destination holds a control or bidirectional character. Checked before
    /// classifying, since `LinkTarget.classify` drops controls as a browser would. Spaces are fine.
    static func isSafe(_ raw: String) -> Bool {
        !raw.unicodeScalars.contains(where: ControlCharacters.contains)
    }

    /// Every distinct `listedText` of the document's links and images, in document order: the
    /// numbers printed output gives them, counting from 1.
    static func destinations(in document: Document, documentURL: URL?, workingDirectory: URL?) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        func note(_ raw: String) {
            guard let address = listedText(raw, documentURL: documentURL, workingDirectory: workingDirectory),
                  seen.insert(address).inserted else { return }
            result.append(address)
        }
        // Explicit stacks, next item last, so nesting as deep as the core allows cannot exhaust
        // the thread's stack. The order matches the layout's walk.
        var blocks: [Block] = document.blocks.reversed()
        while let block = blocks.popLast() {
            var inlines: [Inline] = []
            switch block.kind {
            case .heading(_, let content, _), .paragraph(let content), .tableCell(let content):
                inlines = content
            default:
                break
            }
            var pending: [Inline] = inlines.reversed()
            while let inline = pending.popLast() {
                switch inline {
                case .link(let destination, _, let content):
                    note(destination)
                    pending.append(contentsOf: content.reversed())
                case .image(let source, _, _):
                    note(source)
                case .emphasis(let content), .strong(let content), .strikethrough(let content):
                    pending.append(contentsOf: content.reversed())
                case .text, .softBreak, .lineBreak, .code, .html:
                    break
                }
            }
            blocks.append(contentsOf: block.children.reversed())
        }
        return result
    }

    /// The number each address is printed with: its place in `destinations`, counting from 1.
    static func numbers(for destinations: [String]) -> [String: Int] {
        Dictionary(destinations.enumerated().map { ($1, $0 + 1) }, uniquingKeysWith: { first, _ in first })
    }
}
