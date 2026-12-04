/// One of the terminal's own 16 colours.
enum Colour: Sendable, Equatable {
    case black, red, green, yellow, blue, magenta, cyan, white
    case brightBlack, brightRed, brightGreen, brightYellow, brightBlue, brightMagenta, brightCyan, brightWhite

    /// The SGR foreground code: 30–37 for normal colours, 90–97 for bright ones.
    var foregroundCode: Int {
        switch self {
        case .black: 30
        case .red: 31
        case .green: 32
        case .yellow: 33
        case .blue: 34
        case .magenta: 35
        case .cyan: 36
        case .white: 37
        case .brightBlack: 90
        case .brightRed: 91
        case .brightGreen: 92
        case .brightYellow: 93
        case .brightBlue: 94
        case .brightMagenta: 95
        case .brightCyan: 96
        case .brightWhite: 97
        }
    }
}

/// How a run of text is drawn.
struct Style: Sendable, Equatable {
    var foreground: Colour?
    var isBold = false, isDim = false, isItalic = false, isUnderlined = false
    var isStruckThrough = false, isReversed = false
    /// An already cleaned destination (see `Sanitiser.cleanLinkDestination`).
    var link: String?

    static let plain = Style()
}

/// A run of already sanitised text in one style.
struct Span: Sendable, Equatable {
    var text: String
    var style: Style
}

/// One line of styled text, measured in terminal cells.
struct StyledLine: Sendable, Equatable {
    var spans: [Span]

    var displayWidth: Int {
        spans.reduce(0) { $0 + $1.text.displayWidth }
    }

    var plainText: String {
        spans.map(\.text).joined()
    }

    /// Cuts to at most `width` cells without splitting a character.
    /// A wide character that would straddle the limit is dropped.
    func truncated(to width: Int) -> StyledLine {
        var remaining = max(width, 0)
        var result: [Span] = []
        for span in spans {
            var kept = ""
            var isFull = false
            for character in span.text {
                let cells = character.displayWidth
                if cells > remaining {
                    isFull = true
                    break
                }
                kept.append(character)
                remaining -= cells
            }
            if !kept.isEmpty { result.append(Span(text: kept, style: span.style)) }
            if isFull { break }
        }
        return StyledLine(spans: result)
    }

    /// Drops the first `cells` cells (for sideways scrolling).
    /// A wide character cut by the boundary is dropped whole and replaced by spaces in its
    /// style, so later columns stay aligned.
    func droppingFirst(_ cells: Int) -> StyledLine {
        var toDrop = max(cells, 0)
        guard toDrop > 0 else { return self }
        var result: [Span] = []
        for span in spans {
            var kept = ""
            for character in span.text {
                if toDrop > 0 {
                    let width = character.displayWidth
                    if width > toDrop {
                        kept += String(repeating: " ", count: width - toDrop)
                    }
                    toDrop -= min(width, toDrop)
                    continue
                }
                kept.append(character)
            }
            if !kept.isEmpty { result.append(Span(text: kept, style: span.style)) }
        }
        return StyledLine(spans: result)
    }
}

/// Turns styled lines into terminal escape sequences (SGR attributes and OSC 8 hyperlinks).
///
/// Span text is written exactly as given: callers must have passed it through `Sanitiser.clean`.
/// Link destinations are checked again with `Sanitiser.cleanLinkDestination`; a link that fails
/// is dropped, so no OSC 8 sequence ever carries unsafe bytes.
struct ANSIEncoder: Sendable {
    var usesColour: Bool
    var usesHyperlinks: Bool

    private static let escape = "\u{1B}"
    private static let reset = "\u{1B}[0m"
    private static let stringTerminator = "\u{1B}\\"

    /// One line as escape sequences, ending with a full reset.
    func encode(_ line: StyledLine) -> String {
        var output = ""
        var currentCodes: [Int] = []
        var currentLink: String?
        for span in line.spans where !span.text.isEmpty {
            let link = usesHyperlinks ? span.style.link.flatMap(Sanitiser.cleanLinkDestination) : nil
            if link != currentLink {
                if currentLink != nil { output += Self.hyperlink(to: "") }
                if let link { output += Self.hyperlink(to: link) }
                currentLink = link
            }
            let codes = sgrCodes(for: span.style)
            if codes != currentCodes {
                let parameters = (currentCodes.isEmpty ? [] : [0]) + codes
                output += parameters.isEmpty
                    ? Self.reset
                    : Self.escape + "[" + parameters.map(String.init).joined(separator: ";") + "m"
                currentCodes = codes
            }
            output += span.text
        }
        if currentLink != nil { output += Self.hyperlink(to: "") }
        return output + Self.reset
    }

    /// `ESC ] 8 ; ; URI ST`; an empty URI closes the current hyperlink.
    private static func hyperlink(to destination: String) -> String {
        escape + "]8;;" + destination + stringTerminator
    }

    private func sgrCodes(for style: Style) -> [Int] {
        var codes: [Int] = []
        if style.isBold { codes.append(1) }
        if style.isDim { codes.append(2) }
        if style.isItalic { codes.append(3) }
        if style.isUnderlined { codes.append(4) }
        if style.isReversed { codes.append(7) }
        if style.isStruckThrough { codes.append(9) }
        if usesColour, let foreground = style.foreground { codes.append(foreground.foregroundCode) }
        return codes
    }
}
