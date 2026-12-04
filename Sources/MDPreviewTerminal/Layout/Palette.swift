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

    /// The style of a highlighted code token. Every kind is plain until highlighting is drawn.
    static func token(kind: String?) -> Style {
        .plain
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
            link: other.link ?? link
        )
    }
}
