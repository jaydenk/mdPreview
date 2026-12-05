import Foundation

/// Turns raw HTML from a document into markup that cannot run script or load anything unasked.
///
/// The core hands raw HTML over in fragments, in document order: a block as one string, inline
/// HTML as separate pieces. Open elements and raw-text state carry over from one call to the next.
/// Output tags are rebuilt from the parsed name and the attributes the allow-list keeps; nothing
/// from a raw tag is copied through.
struct HTMLSanitiser {
    static let maximumDepth = 256

    static let allowedElements: Set<String> = [
        "details", "summary", "kbd", "sub", "sup", "br", "hr", "img", "table", "thead", "tbody", "tfoot", "tr",
        "th", "td", "caption", "b", "i", "strong", "em", "u", "s", "del", "ins", "mark", "small", "code", "pre",
        "span", "div", "p", "blockquote", "ul", "ol", "li", "dl", "dt", "dd", "h1", "h2", "h3", "h4", "h5", "h6", "a",
    ]
    /// Elements that may stay open across blocks.
    static let blockContainers: Set<String> = [
        "details", "div", "blockquote", "table", "thead", "tbody", "tfoot", "tr", "td", "th", "ul", "ol", "li", "dl",
    ]
    static let voidElements: Set<String> = ["br", "hr", "img"]
    /// Elements whose contents are shown as text up to their closing tag.
    static let rawTextElements: Set<String> = [
        "script", "style", "iframe", "object", "embed", "noscript", "template", "svg", "math", "textarea", "title", "xmp",
    ]
    static let alignElements: Set<String> = ["p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "td", "th", "img"]

    let allowRemoteImages: Bool
    /// Allowed elements opened and not yet closed, outermost first.
    private(set) var openElements: [String] = []
    /// Remote images left out because loading is off.
    private(set) var blockedRemoteImages = 0
    /// The raw-text element whose closing tag ends the current run of escaped text.
    private var rawTextElement: String?

    init(allowRemoteImages: Bool) {
        self.allowRemoteImages = allowRemoteImages
    }

    /// Sanitises one fragment. Call once per fragment, in document order.
    mutating func sanitise(_ raw: String) -> String {
        let s = Array(raw.unicodeScalars)
        var out = ""
        out.reserveCapacity(s.count)
        var i = 0
        while i < s.count {
            if let element = rawTextElement {
                let end = Self.rawTextEnd(s, from: i, element: element)
                out += HTMLEscape.text(Self.string(s, i, end ?? s.count))
                if end != nil { rawTextElement = nil }
                i = end ?? s.count
                continue
            }
            if s[i] == "<" {
                switch markup(s, at: i, into: &out) {
                case .text:
                    out += "&lt;"
                    i += 1
                case .consumed(let next):
                    i = next
                case .unterminated:
                    // As a browser does at the end of input inside a tag: the tag never ends.
                    // The rest is shown as text and no later `<` is tried, so each scalar is
                    // scanned a bounded number of times.
                    Self.appendText(s, from: i, to: s.count, into: &out)
                    i = s.count
                }
                continue
            }
            Self.appendText(s, from: i, to: i + 1, into: &out)
            i += 1
        }
        return out
    }

    /// Text between tags: `<` and `>` escaped, everything else (entities included) as it is.
    private static func appendText(_ s: [Unicode.Scalar], from start: Int, to end: Int, into out: inout String) {
        for scalar in s[start..<end] {
            switch scalar {
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            default: out.unicodeScalars.append(scalar)
            }
        }
    }

    /// Closing tags for everything still open, innermost first. Also ends any raw-text run.
    mutating func closeAll() -> String {
        rawTextElement = nil
        return close(from: 0)
    }

    /// Ends any raw-text run without closing anything, so the next fragment is read as markup
    /// again. The renderer calls it where a top-level block ends: a raw-text element left open
    /// in one block cannot turn the raw HTML of the rest of the document into text.
    mutating func endRawText() {
        rawTextElement = nil
    }

    /// Closes the open elements that are not block containers, with anything opened inside them,
    /// so that only block containers stay open.
    mutating func closeInline() -> String {
        guard let first = openElements.firstIndex(where: { !Self.blockContainers.contains($0) }) else { return "" }
        return close(from: first)
    }

    private mutating func close(from index: Int) -> String {
        var out = ""
        for name in openElements[index...].reversed() {
            out += "</\(name)>"
        }
        openElements.removeSubrange(index...)
        return out
    }

    // MARK: Markup

    private enum MarkupOutcome {
        /// The `<` does not begin markup; it is text.
        case text
        /// Markup handled; scanning resumes at the index given.
        case consumed(Int)
        /// A tag begins here but the fragment ends before it does.
        case unterminated
    }

    /// Handles markup starting at the `<` at `i`. Comments, declarations and processing
    /// instructions that do not end run to the end of the fragment and are dropped.
    private mutating func markup(_ s: [Unicode.Scalar], at i: Int, into out: inout String) -> MarkupOutcome {
        guard i + 1 < s.count else { return .text }
        let next = s[i + 1]
        if next == "!" {
            return .consumed(Self.skipDeclaration(s, at: i))
        }
        if next == "?" {
            return .consumed((Self.index(of: ">", in: s, from: i + 2) ?? s.count - 1) + 1)
        }
        if next == "/" {
            guard i + 2 < s.count else { return .text }
            if s[i + 2] == ">" { return .consumed(i + 3) }
            guard Self.isASCIIAlpha(s[i + 2]) else { return .text }
            guard let tag = Self.parseTag(s, nameStart: i + 2) else { return .unterminated }
            endTag(tag, raw: Self.string(s, i, tag.end), into: &out)
            return .consumed(tag.end)
        }
        guard Self.isASCIIAlpha(next) else { return .text }
        guard let tag = Self.parseTag(s, nameStart: i + 1) else { return .unterminated }
        startTag(tag, raw: Self.string(s, i, tag.end), into: &out)
        return .consumed(tag.end)
    }

    private mutating func startTag(_ tag: Tag, raw: String, into out: inout String) {
        let name = tag.name
        guard Self.allowedElements.contains(name) else {
            out += HTMLEscape.text(raw)
            // A void `embed`, or self-closed foreign `svg`/`math`, has no contents to escape.
            let hasContents = name != "embed" && !(tag.selfClosing && (name == "svg" || name == "math"))
            if Self.rawTextElements.contains(name) && hasContents {
                rawTextElement = name
            }
            return
        }
        if name == "img" {
            out += image(tag)
            return
        }
        let isVoid = Self.voidElements.contains(name)
        if !isVoid && openElements.count >= Self.maximumDepth {
            out += HTMLEscape.text(raw)
            return
        }
        out += Self.rebuild(name, Self.keptAttributes(of: tag))
        if !isVoid {
            openElements.append(name)
        }
    }

    private mutating func endTag(_ tag: Tag, raw: String, into out: inout String) {
        guard Self.allowedElements.contains(tag.name) else {
            out += HTMLEscape.text(raw)
            return
        }
        guard let index = openElements.lastIndex(of: tag.name) else { return }
        out += close(from: index)
    }

    private mutating func image(_ tag: Tag) -> String {
        let source = tag.attributes.first { $0.name == "src" }?.value ?? ""
        let reference = ImageReference.classify(source)
        guard let url = reference.pageURL(allowRemote: allowRemoteImages) else {
            if case .remote = reference { blockedRemoteImages += 1 }
            return Self.blockedImage(source: source, alt: tag.attributes.first { $0.name == "alt" }?.value ?? "")
        }
        let kept = Self.keptAttributes(of: tag).map { $0.name == "src" ? (name: "src", value: url) : $0 }
        return Self.rebuild("img", kept)
    }

    /// What stands in for an image the page may not load: its alt text, with the source as a tooltip.
    static func blockedImage(source: String, alt: String) -> String {
        "<span class=\"mdp-blocked-image\" title=\"\(HTMLEscape.attribute(source))\">\(HTMLEscape.text(alt))</span>"
    }

    private static func rebuild(_ name: String, _ attributes: [(name: String, value: String)]) -> String {
        var out = "<" + name
        for attribute in attributes {
            out += " \(attribute.name)=\"\(HTMLEscape.attribute(attribute.value))\""
        }
        return out + ">"
    }

    // MARK: Attribute policy

    /// The attributes the allow-list keeps, in source order, values normalised. The first of
    /// duplicate names wins, as in a browser, even when the policy drops it.
    private static func keptAttributes(of tag: Tag) -> [(name: String, value: String)] {
        var seen = Set<String>()
        var kept: [(name: String, value: String)] = []
        for attribute in tag.attributes where seen.insert(attribute.name).inserted {
            if let value = keptValue(element: tag.name, attribute: attribute.name, value: attribute.value) {
                kept.append((attribute.name, value))
            }
        }
        return kept
    }

    private static func keptValue(element: String, attribute: String, value: String) -> String? {
        switch (element, attribute) {
        case ("details", "open"):
            return ""
        case ("a", "href"):
            return isAllowedLink(value) ? value : nil
        case ("a", "title"), ("img", "title"), ("img", "alt"):
            return value
        case ("img", "src"):
            return value  // replaced by the page URL
        case ("img", "width"), ("img", "height"):
            let trimmed = trimASCIIWhitespace(value)
            let digits = trimmed.hasSuffix("%") ? String(trimmed.dropLast()) : trimmed
            return isDigits(digits) ? trimmed : nil
        case ("td", "colspan"), ("td", "rowspan"), ("th", "colspan"), ("th", "rowspan"):
            let trimmed = trimASCIIWhitespace(value)
            guard isDigits(trimmed) else { return nil }
            let significant = trimmed.drop { $0 == "0" }
            guard significant.count <= 4, let number = Int(significant.isEmpty ? "0" : String(significant)),
                number <= 1000
            else { return nil }
            return trimmed
        case ("ol", "start"):
            let trimmed = trimASCIIWhitespace(value)
            return isDigits(trimmed) ? trimmed : nil
        case (_, "align") where alignElements.contains(element):
            let lowered = trimASCIIWhitespace(value).lowercased()
            return ["left", "center", "right"].contains(lowered) ? lowered : nil
        default:
            return nil
        }
    }

    /// A link target is kept when it has no scheme, or the scheme is `http`, `https` or `mailto`.
    /// `value` is already entity-decoded, and it is written back escaped, so the browser sees
    /// exactly the string checked here.
    static func isAllowedLink(_ value: String) -> Bool {
        guard let scheme = URLScheme.leadingScheme(of: URLScheme.compacted(value)) else { return true }
        return scheme == "http" || scheme == "https" || scheme == "mailto"
    }

    private static func isDigits(_ s: String) -> Bool {
        !s.isEmpty && s.unicodeScalars.allSatisfy { $0 >= "0" && $0 <= "9" }
    }

    private static func trimASCIIWhitespace(_ s: String) -> String {
        let scalars = s.unicodeScalars
        guard let first = scalars.firstIndex(where: { !isSpace($0) }),
            let last = scalars.lastIndex(where: { !isSpace($0) })
        else { return "" }
        return String(scalars[first...last])
    }

    // MARK: Tokenising

    struct Tag {
        var name: String
        var attributes: [(name: String, value: String)]
        var selfClosing: Bool
        /// Index just past the closing `>`.
        var end: Int
    }

    /// Parses a tag from its name to its `>`, following the HTML tokeniser's tag, attribute and
    /// value states. Names are lower-cased; values are entity-decoded. Nil when the fragment ends
    /// before the tag does.
    static func parseTag(_ s: [Unicode.Scalar], nameStart: Int) -> Tag? {
        var i = nameStart
        var name = String.UnicodeScalarView()
        while i < s.count, !isSpace(s[i]), s[i] != "/", s[i] != ">" {
            name.append(lowerASCII(s[i]))
            i += 1
        }
        var tag = Tag(name: String(name), attributes: [], selfClosing: false, end: 0)
        while true {
            // Before attribute name.
            while i < s.count, isSpace(s[i]) || s[i] == "/" {
                if s[i] == "/", i + 1 < s.count, s[i + 1] == ">" {
                    tag.selfClosing = true
                    tag.end = i + 2
                    return tag
                }
                i += 1
            }
            guard i < s.count else { return nil }
            if s[i] == ">" {
                tag.end = i + 1
                return tag
            }
            // Attribute name; its first character may be `=`.
            var attributeName = String.UnicodeScalarView([lowerASCII(s[i])])
            i += 1
            while i < s.count, !isSpace(s[i]), s[i] != "/", s[i] != ">", s[i] != "=" {
                attributeName.append(lowerASCII(s[i]))
                i += 1
            }
            // After attribute name.
            while i < s.count, isSpace(s[i]) { i += 1 }
            guard i < s.count else { return nil }
            var value = ""
            if s[i] == "=" {
                i += 1
                while i < s.count, isSpace(s[i]) { i += 1 }
                guard i < s.count else { return nil }
                if s[i] == "\"" || s[i] == "'" {
                    let quote = s[i]
                    guard let close = index(of: quote, in: s, from: i + 1) else { return nil }
                    value = string(s, i + 1, close)
                    i = close + 1
                } else if s[i] != ">" {
                    let start = i
                    while i < s.count, !isSpace(s[i]), s[i] != ">" { i += 1 }
                    value = string(s, start, i)
                }
            }
            tag.attributes.append((String(attributeName), decodeCharacterReferences(value)))
        }
    }

    /// Skips a comment, `<!DOCTYPE …>` or CDATA section starting at `i`; returns the index after it.
    /// An unterminated one runs to the end of the fragment.
    private static func skipDeclaration(_ s: [Unicode.Scalar], at i: Int) -> Int {
        if hasPrefix(s, at: i, "<!--") {
            let body = i + 4
            if hasPrefix(s, at: body, ">") { return body + 1 }
            if hasPrefix(s, at: body, "->") { return body + 2 }
            var j = body
            while j < s.count {
                if hasPrefix(s, at: j, "-->") { return j + 3 }
                if hasPrefix(s, at: j, "--!>") { return j + 4 }
                j += 1
            }
            return s.count
        }
        if hasPrefix(s, at: i, "<![CDATA[") {
            var j = i + 9
            while j < s.count {
                if hasPrefix(s, at: j, "]]>") { return j + 3 }
                j += 1
            }
            return s.count
        }
        return (index(of: ">", in: s, from: i + 2) ?? s.count - 1) + 1
    }

    /// The index just past the closing tag of `element` at or after `from`, or nil if the fragment
    /// has none. The name matches case-insensitively and must be followed by whitespace, `/` or `>`.
    private static func rawTextEnd(_ s: [Unicode.Scalar], from: Int, element: String) -> Int? {
        let name = Array(element.unicodeScalars)
        var j = from
        while j + 1 < s.count {
            defer { j += 1 }
            guard s[j] == "<", s[j + 1] == "/" else { continue }
            let nameEnd = j + 2 + name.count
            guard nameEnd < s.count else { return nil }
            guard (0..<name.count).allSatisfy({ lowerASCII(s[j + 2 + $0]) == name[$0] }) else { continue }
            let after = s[nameEnd]
            guard isSpace(after) || after == "/" || after == ">" else { continue }
            return (index(of: ">", in: s, from: nameEnd) ?? s.count - 1) + 1
        }
        return nil
    }

    // MARK: Character references

    /// Decodes numeric references (`&#106;`, `&#x6A;`, the `;` optional) and the named references
    /// in `namedReferences` (the `;` required). Anything else is left as it is.
    static func decodeCharacterReferences(_ value: String) -> String {
        guard value.unicodeScalars.contains("&") else { return value }
        let s = Array(value.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        while i < s.count {
            if s[i] == "&", let (decoded, next) = reference(s, at: i) {
                // One scalar at a time: appending each reference with `append(contentsOf:)`
                // measured quadratic on large values.
                out.append(decoded)
                i = next
            } else {
                out.append(s[i])
                i += 1
            }
        }
        return String(out)
    }

    private static func reference(_ s: [Unicode.Scalar], at i: Int) -> (Unicode.Scalar, Int)? {
        var j = i + 1
        guard j < s.count else { return nil }
        if s[j] == "#" {
            j += 1
            let hex = j < s.count && (s[j] == "x" || s[j] == "X")
            if hex { j += 1 }
            var value: UInt32 = 0
            var digits = 0
            while j < s.count, let digit = digitValue(s[j], hex: hex) {
                value = min(value &* (hex ? 16 : 10) &+ digit, 0x110000)
                digits += 1
                j += 1
            }
            guard digits > 0 else { return nil }
            if j < s.count, s[j] == ";" { j += 1 }
            let isSurrogate = value >= 0xD800 && value <= 0xDFFF
            let scalar = (value == 0 || isSurrogate) ? nil : Unicode.Scalar(value)
            return (scalar ?? "\u{FFFD}", j)
        }
        let start = j
        while j < s.count, isASCIIAlphanumeric(s[j]) { j += 1 }
        guard j > start, j < s.count, s[j] == ";", let decoded = namedReferences[string(s, start, j)] else { return nil }
        return (decoded, j + 1)
    }

    private static func digitValue(_ scalar: Unicode.Scalar, hex: Bool) -> UInt32? {
        switch scalar {
        case "0"..."9": return scalar.value - 0x30
        case "a"..."f" where hex: return scalar.value - 0x61 + 10
        case "A"..."F" where hex: return scalar.value - 0x41 + 10
        default: return nil
        }
    }

    /// Named references worth decoding: those that can spell part of a scheme or separate it
    /// (`colon`, `Tab`, `NewLine`, punctuation) and common typographic ones. Decoding is for
    /// fidelity only: an unknown name stays literal and is escaped on output, so the browser
    /// never decodes anything the scheme check did not see.
    static let namedReferences: [String: Unicode.Scalar] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}",
        "Tab": "\t", "NewLine": "\n", "colon": ":", "sol": "/", "bsol": "\\", "quest": "?", "num": "#",
        "period": ".", "plus": "+", "comma": ",", "excl": "!", "equals": "=", "percnt": "%", "commat": "@",
        "lowbar": "_", "lpar": "(", "rpar": ")", "lsqb": "[", "rsqb": "]", "lbrack": "[", "rbrack": "]",
        "lcub": "{", "rcub": "}", "lbrace": "{", "rbrace": "}", "semi": ";", "ast": "*", "dollar": "$",
        "grave": "`", "Hat": "^", "verbar": "|", "vert": "|", "tilde": "\u{2DC}",
        "copy": "\u{A9}", "reg": "\u{AE}", "trade": "\u{2122}", "hellip": "\u{2026}", "mdash": "\u{2014}",
        "ndash": "\u{2013}", "lsquo": "\u{2018}", "rsquo": "\u{2019}", "ldquo": "\u{201C}", "rdquo": "\u{201D}",
        "laquo": "\u{AB}", "raquo": "\u{BB}", "middot": "\u{B7}", "bull": "\u{2022}", "deg": "\u{B0}",
        "times": "\u{D7}", "divide": "\u{F7}", "para": "\u{B6}", "sect": "\u{A7}", "euro": "\u{20AC}",
        "pound": "\u{A3}", "yen": "\u{A5}", "cent": "\u{A2}", "larr": "\u{2190}", "rarr": "\u{2192}",
        "uarr": "\u{2191}", "darr": "\u{2193}", "eacute": "\u{E9}", "egrave": "\u{E8}", "aacute": "\u{E1}",
        "agrave": "\u{E0}", "uuml": "\u{FC}", "ouml": "\u{F6}", "auml": "\u{E4}", "szlig": "\u{DF}",
        "ccedil": "\u{E7}", "ntilde": "\u{F1}",
    ]

    // MARK: Scalars

    private static func string(_ s: [Unicode.Scalar], _ start: Int, _ end: Int) -> String {
        String(String.UnicodeScalarView(s[start..<end]))
    }

    private static func index(of scalar: Unicode.Scalar, in s: [Unicode.Scalar], from start: Int) -> Int? {
        guard start < s.count else { return nil }
        return s[start...].firstIndex(of: scalar)
    }

    private static func hasPrefix(_ s: [Unicode.Scalar], at i: Int, _ prefix: String) -> Bool {
        var j = i
        for scalar in prefix.unicodeScalars {
            guard j < s.count, s[j] == scalar else { return false }
            j += 1
        }
        return true
    }

    /// HTML's ASCII whitespace: tab, line feed, form feed, carriage return, space.
    private static func isSpace(_ c: Unicode.Scalar) -> Bool {
        c == " " || c == "\t" || c == "\n" || c == "\u{0C}" || c == "\r"
    }

    private static func isASCIIAlpha(_ c: Unicode.Scalar) -> Bool {
        (c >= "a" && c <= "z") || (c >= "A" && c <= "Z")
    }

    private static func isASCIIAlphanumeric(_ c: Unicode.Scalar) -> Bool {
        isASCIIAlpha(c) || (c >= "0" && c <= "9")
    }

    private static func lowerASCII(_ c: Unicode.Scalar) -> Unicode.Scalar {
        (c >= "A" && c <= "Z") ? Unicode.Scalar(UInt8(c.value + 32)) : c
    }
}
