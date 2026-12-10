/// Every style decision in one place. Only the terminal's 16 colours and its attributes.
///
/// Nothing uses bright black: on Solarized-style schemes it is the background colour, so text
/// in it vanishes. Rules, borders, bars, list markers, comments and meta tokens are dim
/// instead, which follows the reader's own foreground colour on every scheme.
enum Palette {
    /// Levels 1 to 4 bold; 5 and 6 bold and dim.
    static func heading(level: Int) -> Style {
        level >= 5 ? Style(isBold: true, isDim: true) : Style(isBold: true)
    }

    static let inlineCode = Style(foreground: .cyan)
    static let link = Style(foreground: .blue, isUnderlined: true)
    static let quoteBar = Style(isDim: true)
    static let codeBar = Style(isDim: true)
    static let rule = Style(isDim: true)
    /// The text of a table's header cells. Table borders use `rule`.
    static let tableHeader = Style(isBold: true)
    static let taskDone = Style(foreground: .green)
    static let taskOpen = Style.plain
    static let listMarker = Style(isDim: true)
    static let htmlText = Style(isDim: true)

    static let emphasis = Style(isItalic: true)
    static let strong = Style(isBold: true)
    static let strikethrough = Style(isStruckThrough: true)

    /// The style of a highlighted code token, by its highlight.js scope. A dotted scope with no
    /// entry of its own takes its first component's (`string.special` is a string). Nil and
    /// scopes with no entry are plain.
    static func token(kind: String?) -> Style {
        guard let kind else { return .plain }
        if let style = tokenStyles[kind] { return style }
        if let dot = kind.firstIndex(of: "."), let style = tokenStyles[String(kind[..<dot])] {
            return style
        }
        return .plain
    }

    private static let tokenStyles: [String: Style] = [
        "keyword": Style(foreground: .magenta),
        "string": Style(foreground: .green),
        "comment": Style(isDim: true),
        "number": Style(foreground: .yellow), "literal": Style(foreground: .yellow),
        "title": Style(foreground: .blue), "title.function": Style(foreground: .blue),
        "type": Style(foreground: .cyan), "built_in": Style(foreground: .cyan), "title.class": Style(foreground: .cyan),
        "attr": Style(foreground: .cyan), "attribute": Style(foreground: .cyan), "variable": Style(foreground: .cyan),
        "meta": Style(isDim: true),
        "deletion": Style(foreground: .red),
        "addition": Style(foreground: .green),
    ]

    /// Every style above, the token styles and each heading level included, so a test can check
    /// them all. A new style must be added here too.
    static var allStyles: [Style] {
        (1...6).map(heading(level:)) + [
            inlineCode, link, quoteBar, codeBar, rule, tableHeader, taskDone, taskOpen, listMarker, htmlText,
            emphasis, strong, strikethrough,
        ] + tokenStyles.values
    }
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
            link: other.link ?? link,
            linkOrdinal: other.linkOrdinal ?? linkOrdinal
        )
    }
}
