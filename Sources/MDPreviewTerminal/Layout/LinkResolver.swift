import Foundation
import MDPreviewCore

/// Turns a link destination as written in a document into the absolute address a terminal
/// hyperlink, or the printed link list, points at.
///
/// - `#x` becomes the document's own `file://` URL with the fragment `x`.
/// - Relative paths (links and images alike) become `file://` URLs against the document's folder,
///   or against the working directory for standard input, where an anchor has nowhere to point.
/// - `http`, `https` and `mailto` stay as written.
/// - Every other scheme gets no address, nor does anything `Sanitiser.cleanLinkDestination`
///   rejects, before or after resolving.
enum LinkResolver {
    static func destination(_ raw: String, documentURL: URL?, workingDirectory: URL) -> String? {
        // Checked before classifying: `LinkTarget.classify` drops controls as a browser would, but
        // a destination carrying a control or bidirectional character gets no link at all.
        guard let cleaned = Sanitiser.cleanLinkDestination(raw) else { return nil }
        let document = documentURL.map { $0.absoluteURL.standardizedFileURL }
        let target = document.map { LinkTarget.classify(cleaned, relativeTo: $0) }
            ?? LinkTarget.classify(cleaned, inFolder: workingDirectory)
        let address: String?
        switch target {
        case .anchor(let name):
            address = document.flatMap { withFragment($0, name) }
        case .web(let url), .mail(let url):
            address = url.absoluteString
        case .markdownFile(let url, let anchor):
            address = anchor.map { withFragment(url, $0) } ?? url.absoluteString
        case .otherFile(let url):
            address = url.absoluteString
        case .refused:
            address = nil
        }
        return address.flatMap(Sanitiser.cleanLinkDestination)
    }

    /// Every distinct address the document's links and images resolve to, in document order:
    /// the numbers printed output gives them, counting from 1.
    static func destinations(in document: Document, documentURL: URL?, workingDirectory: URL) -> [String] {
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

    /// The file URL with `fragment`, percent-encoded as a fragment needs.
    private static func withFragment(_ url: URL, _ fragment: String) -> String? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
        components.fragment = fragment
        return components.url?.absoluteString
    }
}
