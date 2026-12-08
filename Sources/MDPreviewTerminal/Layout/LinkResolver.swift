import Foundation
import MDPreviewCore

/// Turns a link destination as written in a document into the absolute address a terminal
/// hyperlink, or the printed link list, points at.
///
/// Local files follow the Mac app's policy (`LinkOpener`): a Markdown file is linked directly,
/// and any other file only through its folder, so a script, `.command` file or app placed beside
/// a hostile document is never one click from opening.
///
/// - `#x` becomes the document's own `file://` URL with the fragment `x`.
/// - Relative paths and `file:` URLs (links and images alike) resolve against the document's
///   folder, or against `workingDirectory` for standard input, where an anchor has nowhere to
///   point. A Markdown file gets its `file://` URL; any other file gets its folder's, ending `/`.
///   With neither a document nor a working directory, relative references get no address.
/// - `http`, `https` and `mailto` stay as written.
/// - Every other scheme gets no address, nor does a `file:` URL naming another host, a raw
///   destination holding a control or bidirectional character, or an address that
///   `Sanitiser.cleanLinkDestination` rejects once resolved.
enum LinkResolver {
    static func destination(_ raw: String, documentURL: URL?, workingDirectory: URL?) -> String? {
        // Checked before classifying: `LinkTarget.classify` drops controls as a browser would, but
        // a destination carrying a control or bidirectional character gets no link at all.
        // Spaces are left to the resolved address, which percent-encodes them.
        guard !raw.unicodeScalars.contains(where: ControlCharacters.contains) else { return nil }
        let document = documentURL.map { $0.absoluteURL.standardizedFileURL }
        let folder = document?.deletingLastPathComponent() ?? workingDirectory
        let target = LinkTarget.classify(raw, inFolder: folder ?? URL(fileURLWithPath: "/", isDirectory: true))
        if folder == nil {
            // Nowhere to resolve against: only addresses that need no folder.
            switch target {
            case .web, .mail: break
            default: return nil
            }
        }
        let address: String?
        switch target {
        case .anchor(let name):
            address = document.flatMap { withFragment($0, name) }
        case .web(let url), .mail(let url):
            address = url.absoluteString
        case .markdownFile(let url, let anchor):
            address = anchor.map { withFragment(url, $0) } ?? url.absoluteString
        case .otherFile(let url):
            address = URL(fileURLWithPath: url.deletingLastPathComponent().path, isDirectory: true).absoluteString
        case .refused:
            address = nil
        }
        return address.flatMap(Sanitiser.cleanLinkDestination)
    }

    /// Every distinct address the document's links and images resolve to, in document order:
    /// the numbers printed output gives them, counting from 1.
    static func destinations(in document: Document, documentURL: URL?, workingDirectory: URL?) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        func note(_ raw: String) {
            guard let address = destination(raw, documentURL: documentURL, workingDirectory: workingDirectory),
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

    /// The file URL with `fragment`, percent-encoded as a fragment needs.
    private static func withFragment(_ url: URL, _ fragment: String) -> String? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
        components.fragment = fragment
        return components.url?.absoluteString
    }
}
