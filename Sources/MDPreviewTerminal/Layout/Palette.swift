/// Every style decision in one place. Only the terminal's 16 colours and its attributes.
enum Palette {
    /// Levels 1 to 4 bold; 5 and 6 bold and dim.
    static func heading(level: Int) -> Style {
        level >= 5 ? Style(isBold: true, isDim: true) : Style(isBold: true)
    }

    static let inlineCode = Style(foreground: .cyan)
    static let link = Style(foreground: .blue, isUnderlined: true)
    static let quoteBar = Style(foreground: .brightBlack)
    static let codeBar = Style(foreground: .brightBlack)
    static let rule = Style(foreground: .brightBlack)
    /// The text of a table's header cells. Table borders use `rule`.
    static let tableHeader = Style(isBold: true)
    static let taskDone = Style(foreground: .green)
    static let taskOpen = Style.plain
    static let listMarker = Style(foreground: .brightBlack)
    static let htmlText = Style(isDim: true)

    static let emphasis = Style(isItalic: true)
    static let strong = Style(isBold: true)
    static let strikethrough = Style(isStruckThrough: true)

    /// The style of a highlighted code token, by its highlight.js scope. A dotted scope with no
    /// entry of its own takes its first component's (`string.special` is a string). Nil and
    /// scopes with no entry are plain.
    static func token(kind: String?) -> Style {
        guard let kind else { return .plain }
        if let colour = tokenColours[kind] { return Style(foreground: colour) }
        if let dot = kind.firstIndex(of: "."), let colour = tokenColours[String(kind[..<dot])] {
            return Style(foreground: colour)
        }
        return .plain
    }

    private static let tokenColours: [String: Colour] = [
        "keyword": .magenta,
        "string": .green,
        "comment": .brightBlack,
        "number": .yellow, "literal": .yellow,
        "title": .blue, "title.function": .blue,
        "type": .cyan, "built_in": .cyan, "title.class": .cyan,
        "attr": .cyan, "attribute": .cyan, "variable": .cyan,
        "meta": .brightBlack,
        "deletion": .red,
        "addition": .green,
    ]
}

extension Style {
    /// This style with `other` laid on top: attributes combine, and `other`'s colour and link
    /// win where it has them.
    func adding(_ other: Style) -> Style {
        Style(
            foreground: other.foreground ?? foreground,
            isBold: isBold || other.isBold,
            isDim: isDim || other.isDim,
            isItalic: isItalic || other.isItalic,
            isUnderlined: isUnderlined || other.isUnderlined,
            isStruckThrough: isStruckThrough || other.isStruckThrough,
            isReversed: isReversed || other.isReversed,
            link: other.link ?? link
        )
    }
}
