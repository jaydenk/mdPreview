import Foundation
import MDPreviewCore

/// What a link or image destination in a document means, kept in two separate forms so that
/// nothing local is ever written to the terminal.
///
/// - `hyperlinkAddress` is the only address that may go into an OSC 8 hyperlink: `http`,
///   `https` and `mailto`, as written. Everything local gets nil. A `file://` address would hand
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
    /// The address to write into a terminal hyperlink, or to give to `open` when the link is
    /// followed, or nil. Only `http`, `https` and `mailto`; a `mailto` address loses its
    /// `attach` and `attachment` fields (see `withoutAttachments`).
    static func hyperlinkAddress(_ raw: String) -> String? {
        guard isSafe(raw) else { return nil }
        // The folder cannot matter: only schemes that name their own address are kept.
        switch LinkTarget.classify(raw, inFolder: URL(fileURLWithPath: "/", isDirectory: true)) {
        case .web(let url): return Sanitiser.cleanLinkDestination(url.absoluteString)
        case .mail(let url): return Sanitiser.cleanLinkDestination(withoutAttachments(url.absoluteString))
        case .anchor, .markdownFile, .otherFile, .refused: return nil
        }
    }

    /// The fields of a `mailto` query whose name, percent-decoded and in any letter case, is one
    /// of these are dropped: some mail apps attach the local file such a field names to the
    /// message they open, so a document could have a private file sent on by one click.
    static let attachmentFields: Set<String> = ["attach", "attachment"]

    /// A `mailto` address without its attachment fields; the other fields keep their order and
    /// their encoding, and a query left empty is dropped with its `?`.
    private static func withoutAttachments(_ address: String) -> String {
        var rest = Substring(address)
        var fragment = ""
        if let hash = rest.firstIndex(of: "#") {
            fragment = String(rest[hash...])
            rest = rest[..<hash]
        }
        guard let question = rest.firstIndex(of: "?") else { return address }
        let kept = rest[rest.index(after: question)...].split(separator: "&", omittingEmptySubsequences: false).filter { field in
            let name = field.prefix { $0 != "=" }
            return !attachmentFields.contains((name.removingPercentEncoding ?? String(name)).lowercased())
        }
        let base = String(rest[..<question])
        return (kept.isEmpty ? base : base + "?" + kept.joined(separator: "&")) + fragment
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
