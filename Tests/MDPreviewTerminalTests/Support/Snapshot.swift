// Render-to-text helpers for layout tests.
//
// `snapshot` gives each rendered line's plain text, one line per rendered line, joined with
// "\n". Nothing is trimmed, so a code block's empty line reads "│ ".
//
// `styledSnapshot` gives the same lines with every styled span wrapped in markers:
//
//     [attributes]text[/]
//
// `attributes` is a comma-separated list in this fixed order, naming only what is set:
//     b       bold
//     d       dim
//     i       italic
//     u       underline
//     s       strikethrough
//     r       reverse
//     <name>  the foreground colour, as its `Colour` case name: red, blue, brightBlack, ...
//     link=<destination>   the span's hyperlink destination
// A plain span (`Style.plain`) is written without markers. Each span is wrapped on its own,
// so two adjacent spans with different styles read `[b]x[/][i]y[/]`.
// Example: `[b,u,blue,link=https://example.com/]site[/]`.

import Foundation
import MDPreviewCore
import Testing
@testable import MDPreviewTerminal

func layOut(_ markdown: String, width: Int) -> LaidOutDocument {
    DocumentLayout.layOut(MarkdownParser.parse(Data(markdown.utf8)), options: LayoutOptions(width: width))
}

func snapshot(_ markdown: String, width: Int) -> String {
    layOut(markdown, width: width).lines.map(\.content.plainText).joined(separator: "\n")
}

func styledSnapshot(_ markdown: String, width: Int) -> String {
    layOut(markdown, width: width).lines.map { styledText($0.content) }.joined(separator: "\n")
}

func styledText(_ line: StyledLine) -> String {
    line.spans.map { span in
        let attributes = markerAttributes(span.style)
        return attributes.isEmpty ? span.text : "[\(attributes.joined(separator: ","))]\(span.text)[/]"
    }.joined()
}

private func markerAttributes(_ style: Style) -> [String] {
    var attributes: [String] = []
    if style.isBold { attributes.append("b") }
    if style.isDim { attributes.append("d") }
    if style.isItalic { attributes.append("i") }
    if style.isUnderlined { attributes.append("u") }
    if style.isStruckThrough { attributes.append("s") }
    if style.isReversed { attributes.append("r") }
    if let foreground = style.foreground { attributes.append("\(foreground)") }
    if let link = style.link { attributes.append("link=\(link)") }
    return attributes
}

/// The names of the Markdown fixtures, without extension.
let fixtureNames = ["everything", "hostile", "international", "nesting", "tables"]

func fixture(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "md", subdirectory: "Fixtures"))
    return try String(contentsOf: url, encoding: .utf8)
}
