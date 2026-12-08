import MDPreviewCore

/// One whole grapheme cluster and the style it is drawn in.
struct StyledCharacter: Sendable, Equatable {
    var character: Character
    var style: Style
}

/// Turns inline content and other document text into wrapped styled lines.
///
/// Every piece of document text passes through `Sanitiser.clean` here, before it becomes part of
/// a `Span`. Text is split into rows on newlines first, and each row is cut into grapheme
/// clusters as a whole, so no span ever holds a newline or splits a `Character`.
enum InlineLayout {
    /// A character that marks where an isolated combining mark or joiner sits, as Unicode
    /// recommends for showing such a mark on its own.
    private static let dottedCircle: Unicode.Scalar = "\u{25CC}"

    // MARK: Building rows

    /// The rows of an inline sequence: one per hard break, plus one. A soft break reads as a
    /// space, as does any newline left in text. With `options.marksStrikethrough`, struck-through
    /// text is also put between `~~` marks, drawn in the surrounding style. Links and images are
    /// styled as links; only web and mail ones carry a hyperlink (`LinkResolver.hyperlinkAddress`).
    /// With `options.linkNumbers`, each one whose `LinkResolver.listedText` is listed there is
    /// followed by its number, `[n]`, also in the surrounding style.
    ///
    /// Each link's destination, as written, is appended to `links`, and its text is styled with
    /// that index as its `linkOrdinal`, so links are numbered in the order they are laid out.
    ///
    /// The walk keeps its own stack of open inline sequences rather than recursing, so nesting as
    /// deep as the core allows cannot exhaust the thread's stack.
    static func rows(_ inlines: [Inline], style: Style, options: LayoutOptions,
                     links: inout [String]) -> [[StyledCharacter]] {
        func marker(for destination: String) -> String? {
            guard let numbers = options.linkNumbers,
                  let listed = LinkResolver.listedText(destination, documentURL: options.documentURL,
                                                       workingDirectory: options.workingDirectory),
                  let number = numbers[listed] else { return nil }
            return "[\(number)]"
        }
        var rows: [[(text: String, style: Style)]] = [[]]
        func append(_ text: String, _ style: Style) {
            let cleaned = Sanitiser.clean(text).replacing("\n", with: " ")
            rows[rows.count - 1].append((cleaned, style))
        }
        // Each entry is the rest of an open sequence and the style it is drawn in.
        var open: [(inlines: ArraySlice<Inline>, style: Style)] = [(inlines[...], style)]
        while let top = open.indices.last {
            guard let inline = open[top].inlines.popFirst() else {
                open.removeLast()
                continue
            }
            let style = open[top].style
            switch inline {
            case .text(let text):
                append(text, style)
            case .softBreak:
                append(" ", style)
            case .lineBreak:
                rows.append([])
            case .code(let text):
                append(text, style.adding(Palette.inlineCode))
            case .html(let text):
                append(text, style.adding(Palette.htmlText))
            case .emphasis(let content):
                open.append((content[...], style.adding(Palette.emphasis)))
            case .strong(let content):
                open.append((content[...], style.adding(Palette.strong)))
            case .strikethrough(let content):
                if options.marksStrikethrough {
                    // The closing mark waits beneath the content, so it comes after it.
                    append("~~", style)
                    open.append(([Inline.text("~~")][...], style))
                }
                open.append((content[...], style.adding(Palette.strikethrough)))
            case .link(let destination, _, let content):
                var linkStyle = style.adding(Palette.link)
                linkStyle.link = LinkResolver.hyperlinkAddress(destination)
                linkStyle.linkOrdinal = links.count
                links.append(destination)
                if let marker = marker(for: destination) {
                    // As with `~~`, the number waits beneath the content, so it comes after it.
                    open.append(([Inline.text(marker)][...], style))
                }
                open.append((content[...], linkStyle))
            case .image(let source, _, let alt):
                var imageStyle = style.adding(Palette.link)
                imageStyle.link = LinkResolver.hyperlinkAddress(source)
                append("[image: \(alt)]", imageStyle)
                if let marker = marker(for: source) { append(marker, style) }
            }
        }
        return rows.map(characters)
    }

    /// The rows of verbatim text, such as a code block or raw HTML, all in one style.
    /// Text ending in a newline has no empty row after it; empty text is one empty row.
    static func rows(verbatim text: String, style: Style) -> [[StyledCharacter]] {
        var lines = Sanitiser.clean(text).split(separator: "\n", omittingEmptySubsequences: false)
        if lines.count > 1, lines.last?.isEmpty == true { lines.removeLast() }
        return lines.map { characters([(String($0), style)]) }
    }

    /// The rows of verbatim text made of styled runs, such as a highlighted code block. Run text
    /// is cleaned, and a run holding newlines is split across rows, each piece keeping the run's
    /// style. Row rules are those of `rows(verbatim:style:)`.
    static func rows(verbatim runs: [(text: String, style: Style)]) -> [[StyledCharacter]] {
        var rows: [[(text: String, style: Style)]] = [[]]
        for run in runs {
            let pieces = Sanitiser.clean(run.text).split(separator: "\n", omittingEmptySubsequences: false)
            for (index, piece) in pieces.enumerated() {
                if index > 0 { rows.append([]) }
                if !piece.isEmpty { rows[rows.count - 1].append((String(piece), run.style)) }
            }
        }
        if rows.count > 1, rows.last?.isEmpty == true { rows.removeLast() }
        return rows.map(characters)
    }

    /// One row cut into grapheme clusters across its runs. Each cluster takes the style of the
    /// run its first scalar came from.
    static func characters(_ runs: [(text: String, style: Style)]) -> [StyledCharacter] {
        var text = ""
        var runEnds: [Int] = []
        var scalarCount = 0
        for run in runs {
            text += run.text
            scalarCount += run.text.unicodeScalars.count
            runEnds.append(scalarCount)
        }
        var result: [StyledCharacter] = []
        var offset = 0
        var runIndex = 0
        for character in text {
            while runIndex < runEnds.count - 1, offset >= runEnds[runIndex] { runIndex += 1 }
            offset += character.unicodeScalars.count
            result.append(StyledCharacter(character: character, style: runs[runIndex].style))
        }
        return result
    }

    // MARK: Wrapping

    /// Wraps a row at spaces to at most `width` cells per line. Spaces at a wrap are dropped;
    /// a word wider than the width is split at the width. A single character wider than the
    /// width sits alone on its line, the only case in which a line exceeds the width.
    /// Every line starts with a character that cannot join a prefix (see `startingLine`).
    /// Always returns at least one line.
    static func wrap(_ row: [StyledCharacter], width: Int) -> [StyledLine] {
        let width = max(width, 1)
        var lines: [[StyledCharacter]] = []
        var current: [StyledCharacter] = []
        var currentWidth = 0
        var spaces: ArraySlice<StyledCharacter> = []
        var index = row.startIndex
        while index < row.endIndex {
            let isSpace = row[index].character == " "
            var end = index
            while end < row.endIndex, (row[end].character == " ") == isSpace { end += 1 }
            let run = row[index..<end]
            index = end
            if isSpace {
                spaces = run
                continue
            }
            var addition = Array(spaces) + run
            if current.isEmpty { addition = startingLine(addition) }
            let additionWidth = cellCount(addition[...])
            if currentWidth + additionWidth <= width {
                current += addition
                currentWidth += additionWidth
            } else {
                if !current.isEmpty { lines.append(current) }
                let word = startingLine(Array(run))
                let wordWidth = cellCount(word[...])
                current = []
                currentWidth = 0
                if wordWidth <= width {
                    current = word
                    currentWidth = wordWidth
                } else {
                    for split in hardWrapped(run, width: width) {
                        if !current.isEmpty { lines.append(current) }
                        current = split
                        currentWidth = cellCount(split[...])
                    }
                }
            }
            spaces = []
        }
        if !current.isEmpty || lines.isEmpty { lines.append(current) }
        return lines.map(styledLine)
    }

    /// Cuts a row into lines of at most `width` cells, keeping every space. A single character
    /// wider than the width sits alone on its line. Every line starts with a character that
    /// cannot join a prefix (see `startingLine`). Always returns at least one line.
    static func hardWrap(_ row: [StyledCharacter], width: Int) -> [StyledLine] {
        let pieces = hardWrapped(row[...], width: max(width, 1))
        return pieces.isEmpty ? [StyledLine(spans: [])] : pieces.map(styledLine)
    }

    private static func hardWrapped(_ row: ArraySlice<StyledCharacter>, width: Int) -> [[StyledCharacter]] {
        var pieces: [[StyledCharacter]] = []
        var current: [StyledCharacter] = []
        var currentWidth = 0
        for original in row {
            var item = current.isEmpty ? startingCharacter(original) : original
            var cells = item.character.displayWidth
            if currentWidth + cells > width, !current.isEmpty {
                pieces.append(current)
                current = []
                currentWidth = 0
                item = startingCharacter(original)
                cells = item.character.displayWidth
            }
            current.append(item)
            currentWidth += cells
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    /// The characters with the first made safe to start a line (see `startingCharacter`), as
    /// wrapping draws them. Measure this, not the raw characters, to know a line's drawn width.
    static func startingLine(_ characters: [StyledCharacter]) -> [StyledCharacter] {
        guard let first = characters.first else { return characters }
        var result = characters
        result[0] = startingCharacter(first)
        return result
    }

    /// The character, or if it would join whatever is drawn before it on the line (a lone
    /// combining accent, a joiner, an emoji modifier or a spacing mark), the character on a
    /// dotted circle. Every line is drawn after a prefix or padding ending in a space, and a
    /// mark that merged with it would change the line's width.
    private static func startingCharacter(_ item: StyledCharacter) -> StyledCharacter {
        guard (" " + String(item.character)).count == 1 else { return item }
        var scalars = String.UnicodeScalarView()
        scalars.append(dottedCircle)
        scalars.append(contentsOf: item.character.unicodeScalars)
        return StyledCharacter(character: Character(String(scalars)), style: item.style)
    }

    private static func cellCount(_ characters: ArraySlice<StyledCharacter>) -> Int {
        characters.reduce(0) { $0 + $1.character.displayWidth }
    }

    /// Joins characters into spans, one per run of equal style.
    static func styledLine(_ characters: [StyledCharacter]) -> StyledLine {
        var spans: [Span] = []
        for item in characters {
            if let last = spans.indices.last, spans[last].style == item.style {
                spans[last].text.append(item.character)
            } else {
                spans.append(Span(text: String(item.character), style: item.style))
            }
        }
        return StyledLine(spans: spans)
    }
}
