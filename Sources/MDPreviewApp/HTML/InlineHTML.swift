import Foundation
import MDPreviewCore

/// Writes the inline content of one paragraph, heading or table cell.
///
/// Raw inline HTML fragments of the element share one sanitiser, so a tag opened in one fragment
/// and closed in a later one stays balanced. `finish` closes whatever is still open, block
/// containers included: the sanitiser lives only as long as the element, so nothing else could
/// close them.
struct InlineHTML {
    let allowRemoteImages: Bool
    private var ownBlockedRemoteImages = 0
    private var sanitiser: HTMLSanitiser

    init(allowRemoteImages: Bool) {
        self.allowRemoteImages = allowRemoteImages
        sanitiser = HTMLSanitiser(allowRemoteImages: allowRemoteImages)
    }

    /// Remote images left out because loading is off, Markdown and raw HTML alike.
    var blockedRemoteImages: Int { ownBlockedRemoteImages + sanitiser.blockedRemoteImages }

    /// Writes `inlines` and closes any raw HTML they left open.
    static func write(
        _ inlines: [Inline], allowRemoteImages: Bool, into out: inout String, blockedRemoteImages: inout Int
    ) {
        var writer = InlineHTML(allowRemoteImages: allowRemoteImages)
        writer.append(inlines, into: &out)
        writer.finish(into: &out)
        blockedRemoteImages += writer.blockedRemoteImages
    }

    /// Closes the raw HTML still open, inline elements and block containers alike.
    mutating func finish(into out: inout String) {
        out += sanitiser.closeAll()
    }

    /// A step of the walk over the inlines. The walk keeps its own stack rather than recursing,
    /// so spans nested as deep as the core allows cannot exhaust a secondary thread's stack.
    private enum Step {
        case inline(Inline)
        case markup(String)
    }

    mutating func append(_ inlines: [Inline], into out: inout String) {
        var steps = inlines.reversed().map(Step.inline)
        while let step = steps.popLast() {
            switch step {
            case .markup(let markup):
                out += markup
            case .inline(let inline):
                append(inline, into: &out, steps: &steps)
            }
        }
    }

    /// Writes a leaf inline whole; for a span, writes its start tag and queues its content and
    /// end tag on `steps`.
    private mutating func append(_ inline: Inline, into out: inout String, steps: inout [Step]) {
        switch inline {
        case .text(let text):
            out += HTMLEscape.text(text)
        case .softBreak:
            out += "\n"
        case .lineBreak:
            out += "<br>"
        case .code(let code):
            out += "<code>" + HTMLEscape.text(code) + "</code>"
        case .html(let raw):
            out += sanitiser.sanitise(raw)
        case .emphasis(let content):
            queue("em", content, into: &out, steps: &steps)
        case .strong(let content):
            queue("strong", content, into: &out, steps: &steps)
        case .strikethrough(let content):
            queue("del", content, into: &out, steps: &steps)
        case .link(let destination, let title, let content):
            // The same rule as the sanitiser's `href`. The destination is already decoded and is
            // written back escaped, so the page sees exactly the string checked here. A link the
            // rule refuses keeps its content without the anchor.
            guard HTMLSanitiser.isAllowedLink(destination) else {
                steps += content.reversed().map(Step.inline)
                return
            }
            out += "<a href=\"" + HTMLEscape.attribute(destination) + "\""
            if let title { out += " title=\"" + HTMLEscape.attribute(title) + "\"" }
            out += ">"
            steps.append(.markup("</a>"))
            steps += content.reversed().map(Step.inline)
        case .image(let source, let title, let alt):
            image(source: source, title: title, alt: alt, into: &out)
        }
    }

    private func queue(_ name: String, _ content: [Inline], into out: inout String, steps: inout [Step]) {
        out += "<" + name + ">"
        steps.append(.markup("</" + name + ">"))
        steps += content.reversed().map(Step.inline)
    }

    private mutating func image(source: String, title: String?, alt: String, into out: inout String) {
        let reference = ImageReference.classify(source)
        guard let url = reference.pageURL(allowRemote: allowRemoteImages) else {
            if case .remote = reference { ownBlockedRemoteImages += 1 }
            out += HTMLSanitiser.blockedImage(source: source, alt: alt)
            return
        }
        out += "<img src=\"" + HTMLEscape.attribute(url) + "\" alt=\"" + HTMLEscape.attribute(alt) + "\""
        if let title { out += " title=\"" + HTMLEscape.attribute(title) + "\"" }
        out += ">"
    }
}
