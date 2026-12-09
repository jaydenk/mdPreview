import Foundation
import Testing

@testable import MDPreviewApp

/// Every variable a theme sets, without the `--mdp-` prefix.
private let themeVariables = [
    "font-body", "font-heading", "font-mono", "font-size", "line-height", "content-width",
    "color-background", "color-text", "color-text-secondary", "color-heading", "color-link",
    "color-accent", "color-border", "color-selection", "color-code-background",
    "color-table-header", "color-table-stripe", "color-notice-background", "color-notice-text",
    "code-text", "code-keyword", "code-string", "code-comment", "code-number", "code-type",
    "code-function", "code-variable", "code-meta", "code-addition", "code-deletion",
]

/// The text and border variables (borders also draw rules) the System theme takes from the High
/// Contrast theme when Increase Contrast is on.
private let increaseContrastVariables = [
    "color-text", "color-text-secondary", "color-heading", "color-notice-text", "code-text", "color-border",
]

private let builtInFiles = ["system", "github", "reading", "high-contrast"]

/// A temporary folder that removes itself.
private final class TemporaryFolder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appending(path: "ThemeCatalogTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func write(_ name: String, _ text: String) throws -> URL {
        try write(name, Data(text.utf8))
    }

    @discardableResult
    func write(_ name: String, _ data: Data) throws -> URL {
        let file = url.appending(path: name, directoryHint: .notDirectory)
        try data.write(to: file)
        return file
    }
}

private let minimalTheme = ":root { --mdp-color-text: #222; }\n"

// MARK: - CSS helpers used by the tests

/// Removes `/* … */` comments.
private func strippingComments(_ css: String) -> String {
    css.replacing(/\/\*[\s\S]*?\*\//, with: " ")
}

/// The range of the `{ … }` block that follows the first match of `prelude`, braces included.
private func blockRange(after prelude: some RegexComponent, in css: String) -> Range<String.Index>? {
    guard let match = css.firstRange(of: prelude),
          let open = css[match.upperBound...].firstIndex(of: "{")
    else { return nil }
    var depth = 0
    var index = open
    while index < css.endIndex {
        switch css[index] {
        case "{": depth += 1
        case "}":
            depth -= 1
            if depth == 0 { return match.lowerBound..<css.index(after: index) }
        default: break
        }
        index = css.index(after: index)
    }
    return nil
}

/// Splits a theme into what comes before its dark media query and the body of that query.
private func lightAndDark(_ css: String) -> (light: String, dark: String)? {
    let text = strippingComments(css)
    guard let range = blockRange(after: /@media\s*\(\s*prefers-color-scheme\s*:\s*dark\s*\)/, in: text) else {
        return nil
    }
    return (String(text[..<range.lowerBound]), String(text[range]))
}

/// The value given to `--mdp-NAME` in a declaration block.
private func value(of name: String, in css: String) -> String? {
    let pattern = try! Regex<(Substring, Substring)>("--mdp-\(name)\\s*:\\s*([^;}]+)")
    return css.firstMatch(of: pattern).map { String($0.output.1).trimmingCharacters(in: .whitespaces) }
}

/// Replaces every `var(--mdp-…)` with a placeholder, balancing parentheses.
private func removingVariableReferences(_ css: String) -> String {
    var result = ""
    var index = css.startIndex
    while index < css.endIndex {
        if css[index...].hasPrefix("var(--mdp-") {
            var depth = 0
            var end = index
            while end < css.endIndex {
                if css[end] == "(" { depth += 1 }
                if css[end] == ")" {
                    depth -= 1
                    if depth == 0 { break }
                }
                end = css.index(after: end)
            }
            result += " VAR "
            index = end < css.endIndex ? css.index(after: end) : end
        } else {
            result.append(css[index])
            index = css.index(after: index)
        }
    }
    return result
}

/// All CSS named colours (CSS Color Module Level 4), lower case.
private let namedColours: Set<String> = [
    "aliceblue", "antiquewhite", "aqua", "aquamarine", "azure", "beige", "bisque", "black",
    "blanchedalmond", "blue", "blueviolet", "brown", "burlywood", "cadetblue", "chartreuse",
    "chocolate", "coral", "cornflowerblue", "cornsilk", "crimson", "cyan", "darkblue", "darkcyan",
    "darkgoldenrod", "darkgray", "darkgreen", "darkgrey", "darkkhaki", "darkmagenta",
    "darkolivegreen", "darkorange", "darkorchid", "darkred", "darksalmon", "darkseagreen",
    "darkslateblue", "darkslategray", "darkslategrey", "darkturquoise", "darkviolet", "deeppink",
    "deepskyblue", "dimgray", "dimgrey", "dodgerblue", "firebrick", "floralwhite", "forestgreen",
    "fuchsia", "gainsboro", "ghostwhite", "gold", "goldenrod", "gray", "green", "greenyellow",
    "grey", "honeydew", "hotpink", "indianred", "indigo", "ivory", "khaki", "lavender",
    "lavenderblush", "lawngreen", "lemonchiffon", "lightblue", "lightcoral", "lightcyan",
    "lightgoldenrodyellow", "lightgray", "lightgreen", "lightgrey", "lightpink", "lightsalmon",
    "lightseagreen", "lightskyblue", "lightslategray", "lightslategrey", "lightsteelblue",
    "lightyellow", "lime", "limegreen", "linen", "magenta", "maroon", "mediumaquamarine",
    "mediumblue", "mediumorchid", "mediumpurple", "mediumseagreen", "mediumslateblue",
    "mediumspringgreen", "mediumturquoise", "mediumvioletred", "midnightblue", "mintcream",
    "mistyrose", "moccasin", "navajowhite", "navy", "oldlace", "olive", "olivedrab", "orange",
    "orangered", "orchid", "palegoldenrod", "palegreen", "paleturquoise", "palevioletred",
    "papayawhip", "peachpuff", "peru", "pink", "plum", "powderblue", "purple", "rebeccapurple",
    "red", "rosybrown", "royalblue", "saddlebrown", "salmon", "sandybrown", "seagreen", "seashell",
    "sienna", "silver", "skyblue", "slateblue", "slategray", "slategrey", "snow", "springgreen",
    "steelblue", "tan", "teal", "thistle", "tomato", "turquoise", "violet", "wheat", "white",
    "whitesmoke", "yellow", "yellowgreen",
]

/// Colour literals (`#hex`, colour functions, named colours) found in `css`.
private func colourLiterals(in css: String) -> [String] {
    var found = css.matches(of: /#[0-9a-fA-F]{3,8}\b/).map { String($0.output) }
    found += css.matches(of: /\b(?:rgba?|hsla?|hwb|lab|lch|oklab|oklch)\(/).map { String($0.output) }
    // Whole identifiers, hyphens included, so `white-space` is not mistaken for `white`.
    for match in css.matches(of: /[a-zA-Z_][\w-]*/) {
        let word = String(match.output).lowercased()
        if namedColours.contains(word) { found.append(word) }
    }
    return found
}

/// WCAG 2 relative luminance of `#rrggbb` or `#rgb`.
private func luminance(_ hex: String) -> Double? {
    var digits = hex.trimmingCharacters(in: .whitespaces)
    guard digits.hasPrefix("#") else { return nil }
    digits.removeFirst()
    if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
    guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
    func channel(_ shift: UInt32) -> Double {
        let c = Double((value >> shift) & 0xFF) / 255
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
}

/// Whether `selector` begins a compound selector in `css`: preceded by the start, white space, `,`
/// or `}`, and followed by white space, `,`, `{`, `:`, `.` or `[`.
private func hasSelector(_ selector: String, in css: String) -> Bool {
    let escaped = NSRegularExpression.escapedPattern(for: selector)
    guard let pattern = try? NSRegularExpression(pattern: "(?:^|[\\s,}])\(escaped)(?=[\\s,{:.\\[])") else {
        return false
    }
    return pattern.firstMatch(in: css, range: NSRange(css.startIndex..., in: css)) != nil
}

/// `#rrggbb` for `amount` of `top` composited over `bottom`, mixing in sRGB as `color-mix` does.
private func blend(_ top: String, over bottom: String, amount: Double) -> String? {
    func channels(_ hex: String) -> [Double]? {
        guard hex.hasPrefix("#"), hex.count == 7, let v = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return [Double(v >> 16 & 0xFF), Double(v >> 8 & 0xFF), Double(v & 0xFF)]
    }
    guard let t = channels(top), let b = channels(bottom) else { return nil }
    let mixed = zip(t, b).map { Int(($0 * amount + $1 * (1 - amount)).rounded()) }
    return "#" + mixed.map { String(format: "%02x", $0) }.joined()
}

private func contrast(_ a: String, _ b: String) -> Double? {
    guard let la = luminance(a), let lb = luminance(b) else { return nil }
    return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
}

private func bundledText(_ name: String, in folder: String) throws -> String {
    let url = try #require(ThemeCatalog.bundledFile(named: name, in: folder))
    return try String(contentsOf: url, encoding: .utf8)
}

// MARK: - Tests

@Suite struct ThemeCatalogTests {
    @Test func builtInsComeFirstInOrder() throws {
        let folder = try TemporaryFolder()
        try folder.write("aardvark.css", minimalTheme)
        let themes = ThemeCatalog(userFolder: folder.url).themes()
        #expect(themes.prefix(4).map(\.id) == [
            "builtin:system", "builtin:github", "builtin:reading", "builtin:high-contrast",
        ])
        #expect(themes.prefix(4).map(\.name) == ["System", "GitHub", "Reading", "High Contrast"])
        #expect(themes.prefix(4).allSatisfy { $0.isBuiltIn && $0.appearance == .auto })
        #expect(themes.dropFirst(4).map(\.id) == ["user:aardvark.css"])
        #expect(ThemeCatalog.defaultID == "builtin:system")
    }

    @Test(arguments: builtInFiles)
    func everyBuiltInSetsEveryVariableInLightAndDark(file: String) throws {
        let css = try bundledText("\(file).css", in: "Themes")
        let parts = try #require(lightAndDark(css), "\(file).css has no dark media query")
        for name in themeVariables {
            #expect(value(of: name, in: parts.light) != nil, "\(file).css light lacks --mdp-\(name)")
            #expect(value(of: name, in: parts.dark) != nil, "\(file).css dark lacks --mdp-\(name)")
        }
    }

    @Test func builtInThemesAreReadable() throws {
        let catalog = ThemeCatalog(userFolder: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"))
        for theme in catalog.themes() {
            let data = try #require(catalog.css(for: theme))
            #expect(String(data: data, encoding: .utf8)?.contains("--mdp-") == true)
        }
    }

    /// With Increase Contrast on, the System theme takes the High Contrast theme's text colours and
    /// its border colour (which also draws rules), light and dark; the rest stays the System theme's.
    @Test func systemThemeAnswersIncreaseContrast() throws {
        let system = strippingComments(try bundledText("system.css", in: "Themes"))
        let highContrast = try #require(lightAndDark(try bundledText("high-contrast.css", in: "Themes")))
        let lightRange = try #require(blockRange(
            after: /@media\s*\(\s*prefers-contrast\s*:\s*more\s*\)(?!\s*and)/, in: system),
            "system.css has no prefers-contrast: more block")
        let darkRange = try #require(blockRange(
            after: /@media\s*\(\s*prefers-contrast\s*:\s*more\s*\)\s*and\s*\(\s*prefers-color-scheme\s*:\s*dark\s*\)/,
            in: system), "system.css has no dark prefers-contrast: more block")
        let light = String(system[lightRange])
        let dark = String(system[darkRange])
        // Both come after the plain dark block, so they win over it.
        let plainDark = try #require(blockRange(after: /@media\s*\(\s*prefers-color-scheme\s*:\s*dark\s*\)/, in: system))
        #expect(lightRange.lowerBound > plainDark.lowerBound)
        #expect(darkRange.lowerBound > lightRange.lowerBound)
        for name in increaseContrastVariables {
            let wantLight = try #require(value(of: name, in: highContrast.light))
            let wantDark = try #require(value(of: name, in: highContrast.dark))
            #expect(value(of: name, in: light) == wantLight, "light --mdp-\(name)")
            #expect(value(of: name, in: dark) == wantDark, "dark --mdp-\(name)")
        }
        // Only those: links, backgrounds and code colours stay the System theme's.
        for name in themeVariables where !increaseContrastVariables.contains(name) {
            #expect(value(of: name, in: light) == nil, "light block sets --mdp-\(name)")
            #expect(value(of: name, in: dark) == nil, "dark block sets --mdp-\(name)")
        }
    }

    @Test func highContrastReachesSevenToOneInBothVariants() throws {
        let css = try bundledText("high-contrast.css", in: "Themes")
        let parts = try #require(lightAndDark(css))
        let pairs: [(foreground: String, background: String)] = [
            ("color-text", "color-background"),
            ("color-text-secondary", "color-background"),
            ("color-heading", "color-background"),
            ("color-link", "color-background"),
            ("color-notice-text", "color-notice-background"),
            ("color-text", "color-table-header"),
            ("color-text", "color-table-stripe"),
            ("color-text", "color-code-background"),
            ("code-text", "color-code-background"),
            ("code-keyword", "color-code-background"),
            ("code-string", "color-code-background"),
            ("code-comment", "color-code-background"),
            ("code-number", "color-code-background"),
            ("code-type", "color-code-background"),
            ("code-function", "color-code-background"),
            ("code-variable", "color-code-background"),
            ("code-meta", "color-code-background"),
            ("code-addition", "color-code-background"),
            ("code-deletion", "color-code-background"),
        ]
        for (variant, block) in [("light", parts.light), ("dark", parts.dark)] {
            for pair in pairs {
                let fg = try #require(value(of: pair.foreground, in: block))
                let bg = try #require(value(of: pair.background, in: block))
                let ratio = try #require(contrast(fg, bg), "\(variant) \(pair.foreground) is not #hex")
                #expect(ratio >= 7, "\(variant): \(pair.foreground) \(fg) on \(bg) is \(ratio):1")
            }
        }
    }

    /// Diff lines are drawn over a tint of their own colour (see `.tok-addition` in base.css).
    @Test func highContrastDiffLinesReachSevenToOneOnTheirTint() throws {
        let base = strippingComments(try bundledText("base.css", in: "Web"))
        let parts = try #require(lightAndDark(try bundledText("high-contrast.css", in: "Themes")))
        for kind in ["addition", "deletion"] {
            let pattern = try Regex<(Substring, Substring)>(
                "background:\\s*color-mix\\(in srgb, var\\(--mdp-code-\(kind)[^)]*\\) (\\d+(?:\\.\\d+)?)%, transparent\\)")
            let percent = try #require(base.firstMatch(of: pattern).flatMap { Double($0.output.1) },
                                       ".tok-\(kind) tint not found")
            for (variant, block) in [("light", parts.light), ("dark", parts.dark)] {
                let fg = try #require(value(of: "code-\(kind)", in: block))
                let ground = try #require(value(of: "color-code-background", in: block))
                let tint = try #require(blend(fg, over: ground, amount: percent / 100))
                let ratio = try #require(contrast(fg, tint))
                #expect(ratio >= 7, "\(variant): \(kind) \(fg) on \(tint) is \(ratio):1")
            }
        }
    }

    @Test func baseStylesheetUsesNoColourLiteralsOutsideFallbacksAndPrint() throws {
        var css = strippingComments(try bundledText("base.css", in: "Web"))
        let print = try #require(blockRange(after: /@media\s+print/, in: css), "base.css has no print block")
        css.removeSubrange(print)
        let leftovers = colourLiterals(in: removingVariableReferences(css))
        #expect(leftovers.isEmpty, "colour literals outside var(--mdp-…): \(leftovers)")
    }

    @Test func baseStylesheetGivesEveryVariableAFallbackAndUsesOnlyKnownOnes() throws {
        let css = strippingComments(try bundledText("base.css", in: "Web"))
        var used = Set<String>()
        for match in css.matches(of: /var\(\s*--mdp-([a-z-]+)\s*(.)/) {
            let name = String(match.output.1)
            used.insert(name)
            #expect(match.output.2 == ",", "var(--mdp-\(name)) has no fallback")
        }
        #expect(used == Set(themeVariables), "unknown: \(used.subtracting(themeVariables)), unused: \(Set(themeVariables).subtracting(used))")
    }

    @Test func baseStylesheetCoversThePageContract() throws {
        let css = strippingComments(try bundledText("base.css", in: "Web"))
        let selectors = [
            "#doc", ".chunk", "#mdp-notice", "#mdp-remote-images", "[data-stop]:focus", "li.task",
            ".code", ".copy", "pre", ".table-wrap", ".al-left", ".al-center", ".al-right",
            ".mdp-blocked-image", "blockquote", "hr", "details", "summary", "kbd", "mark", "del",
            "sub", "sup", "img", ".tok-keyword", ".tok-string", ".tok-comment", ".tok-number",
            ".tok-type", ".tok-title-function", ".tok-variable", ".tok-meta", ".tok-addition",
            ".tok-deletion", "[hidden]",
        ]
        for selector in selectors {
            #expect(hasSelector(selector, in: css), "base.css does not style \(selector)")
        }
        let print = try #require(blockRange(after: /@media\s+print/, in: css))
        let printCSS = String(css[print])
        for selector in [".copy", "#mdp-notice", "#mdp-remote-images", ".code", "pre", "tr"] {
            #expect(hasSelector(selector, in: printCSS), "print block lacks \(selector)")
        }
        for needle in ["break-inside: avoid", "#fff"] {
            #expect(printCSS.contains(needle), "print block lacks \(needle)")
        }
    }

    @Test func selectorMatchingIgnoresWordsThatMerelyContainTheSelector() {
        let css = "@media (prefers-color-scheme: dark) { .model, .subtle, .hrule { color: x } }"
        for selector in ["pre", "del", "sub", "hr", "dark"] {
            #expect(!hasSelector(selector, in: css), "\(selector) wrongly matched")
        }
        #expect(hasSelector(".model", in: css))
        #expect(hasSelector(".subtle", in: css))
    }

    @Test func printForcesALightColourSchemeWhateverTheOrder() throws {
        let css = strippingComments(try bundledText("base.css", in: "Web"))
        let print = try #require(blockRange(after: /@media\s+print/, in: css))
        #expect(css[print].contains(/color-scheme\s*:\s*light\s*!important/))
    }

    @Test func linkUnderlinesAreFullStrength() throws {
        let css = strippingComments(try bundledText("base.css", in: "Web"))
        let rule = try #require(blockRange(after: /(?:^|\})\s*a\s*\{/, in: css))
        let body = String(css[rule])
        #expect(body.contains("text-decoration: underline"))
        if let match = body.firstMatch(of: /text-decoration-color\s*:\s*([^;]+);/) {
            #expect(match.output.1.lowercased() == "currentcolor")
        }
        #expect(!css.contains(/a:hover\s*\{[^}]*text-decoration-color/), "hover still changes the underline colour")
    }

    @Test func stylesheetsMakeNoOutsideReferences() throws {
        var sheets = [try bundledText("base.css", in: "Web")]
        for file in builtInFiles { sheets.append(try bundledText("\(file).css", in: "Themes")) }
        for css in sheets.map(strippingComments) {
            #expect(!css.contains("@import"))
            #expect(!css.contains("url("))
        }
    }

    @Test func userThemeIsListedWithItsName() throws {
        let folder = try TemporaryFolder()
        try folder.write("Solarised Night.css", minimalTheme)
        let catalog = ThemeCatalog(userFolder: folder.url)
        let user = try #require(catalog.themes().last)
        #expect(user.id == "user:Solarised Night.css")
        #expect(user.name == "Solarised Night")
        #expect(!user.isBuiltIn)
        #expect(catalog.rejectedFiles().isEmpty)
        #expect(catalog.css(for: user) == Data(minimalTheme.utf8))
    }

    @Test func userThemesAreSortedByName() throws {
        let folder = try TemporaryFolder()
        try folder.write("b.css", "/* @name Zebra */\n" + minimalTheme)
        try folder.write("a.css", "/* @name apple */\n" + minimalTheme)
        try folder.write("c.css", "/* @name Mango */\n" + minimalTheme)
        let names = ThemeCatalog(userFolder: folder.url).themes().dropFirst(4).map(\.name)
        #expect(names == ["apple", "Mango", "Zebra"])
    }

    @Test func metadataHeaderIsRead() {
        let css = """
        /*
         * @name   Night Owl
         * @appearance dark
         */
        :root { --mdp-color-text: #eee; }
        """
        let meta = ThemeCatalog.metadata(in: css, fileName: "owl.css")
        #expect(meta.name == "Night Owl")
        #expect(meta.appearance == .dark)

        let single = ThemeCatalog.metadata(in: "/* @name Paper @appearance light */ :root{}", fileName: "p.css")
        #expect(single.name == "Paper")
        #expect(single.appearance == .light)

        let auto = ThemeCatalog.metadata(in: "\u{FEFF}  /* @appearance auto */", fileName: "x.css")
        #expect(auto.name == "x")
        #expect(auto.appearance == .auto)
    }

    @Test func metadataOutsideTheLeadingCommentIsIgnored() {
        let css = ":root { --mdp-color-text: #222; }\n/* @name Late @appearance dark */"
        let meta = ThemeCatalog.metadata(in: css, fileName: "late.css")
        #expect(meta.name == "late")
        #expect(meta.appearance == .light)
    }

    @Test func appearanceIsInferred() {
        let plain = ThemeCatalog.metadata(in: ":root { --mdp-color-text: #222; }", fileName: "plain.css")
        #expect(plain.name == "plain")
        #expect(plain.appearance == .light)

        let both = ThemeCatalog.metadata(
            in: ":root{} @media (prefers-color-scheme: dark) { :root{} }", fileName: "both.css")
        #expect(both.appearance == .auto)

        let bogus = ThemeCatalog.metadata(in: "/* @appearance purple */ :root{}", fileName: "b.css")
        #expect(bogus.appearance == .light)
    }

    @Test func binaryFileIsRejected() throws {
        let folder = try TemporaryFolder()
        var bytes = Data([0xFF, 0xFE, 0x00, 0xC3, 0x28])
        bytes.append(Data("--mdp-color-text: #000;".utf8))
        bytes.append(contentsOf: [0x80, 0x81])
        try folder.write("binary.css", bytes)
        let catalog = ThemeCatalog(userFolder: folder.url)
        #expect(catalog.themes().count == 4)
        #expect(catalog.rejectedFiles() == ["binary.css"])
    }

    @Test func oversizeFileIsRejected() throws {
        let folder = try TemporaryFolder()
        var text = minimalTheme
        text += String(repeating: " ", count: ThemeCatalog.maximumByteCount + 1 - text.utf8.count)
        #expect(text.utf8.count == 1024 * 1024 + 1)
        try folder.write("big.css", text)
        let exact = String(text.dropLast())
        try folder.write("exact.css", exact)
        let catalog = ThemeCatalog(userFolder: folder.url)
        #expect(catalog.themes().dropFirst(4).map(\.id) == ["user:exact.css"])
        #expect(catalog.rejectedFiles() == ["big.css"])
    }

    @Test func fileWithoutVariablesIsRejected() throws {
        let folder = try TemporaryFolder()
        try folder.write("plain.css", "body { color: red; }")
        let catalog = ThemeCatalog(userFolder: folder.url)
        #expect(catalog.themes().count == 4)
        #expect(catalog.rejectedFiles() == ["plain.css"])
    }

    @Test func fileThatOnlyMentionsVariablesIsRejected() throws {
        let folder = try TemporaryFolder()
        try folder.write("comment.css", "/* sets --mdp-color-text: #000; one day */ body { color: red; }")
        try folder.write("uses.css", "body { color: var(--mdp-color-text); }")
        try folder.write("unterminated.css", "body {} /* --mdp-color-text: #000;")
        try folder.write("declares.css", "/* x */ :root{--mdp-color-text:#000}")
        let catalog = ThemeCatalog(userFolder: folder.url)
        #expect(catalog.themes().dropFirst(4).map(\.id) == ["user:declares.css"])
        #expect(catalog.rejectedFiles() == ["comment.css", "unterminated.css", "uses.css"])
    }

    @Test func hiddenAndNonCSSFilesAreIgnored() throws {
        let folder = try TemporaryFolder()
        try folder.write(".hidden.css", minimalTheme)
        try folder.write("notes.txt", minimalTheme)
        try folder.write("README", "hello")
        try FileManager.default.createDirectory(
            at: folder.url.appending(path: ".git", directoryHint: .isDirectory),
            withIntermediateDirectories: true)
        let catalog = ThemeCatalog(userFolder: folder.url)
        #expect(catalog.themes().count == 4)
        #expect(catalog.rejectedFiles().isEmpty)
    }

    @Test func symlinkToADirectoryIsRejected() throws {
        let folder = try TemporaryFolder()
        let target = folder.url.appending(path: "target", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: folder.url.appending(path: "link.css"), withDestinationURL: target)
        try FileManager.default.createDirectory(
            at: folder.url.appending(path: "folder.css", directoryHint: .isDirectory),
            withIntermediateDirectories: true)
        let catalog = ThemeCatalog(userFolder: folder.url)
        #expect(catalog.themes().count == 4)
        #expect(catalog.rejectedFiles() == ["folder.css", "link.css"])
    }

    @Test func symlinkToAThemeFileIsAccepted() throws {
        let folder = try TemporaryFolder()
        let real = try folder.write("real.txt", minimalTheme)
        try FileManager.default.createSymbolicLink(
            at: folder.url.appending(path: "linked.css"), withDestinationURL: real)
        let catalog = ThemeCatalog(userFolder: folder.url)
        let theme = try #require(catalog.themes().last)
        #expect(theme.id == "user:linked.css")
        #expect(catalog.css(for: theme) == Data(minimalTheme.utf8))
    }

    @Test func resolveFindsAnExistingTheme() throws {
        let folder = try TemporaryFolder()
        try folder.write("mine.css", minimalTheme)
        let catalog = ThemeCatalog(userFolder: folder.url)
        let builtIn = catalog.resolve(id: "builtin:reading")
        #expect(builtIn.theme.name == "Reading")
        #expect(!builtIn.fellBack)
        let user = catalog.resolve(id: "user:mine.css")
        #expect(user.theme.name == "mine")
        #expect(!user.fellBack)
    }

    @Test func resolveFallsBackWhenTheThemeHasGone() throws {
        let folder = try TemporaryFolder()
        let file = try folder.write("gone.css", minimalTheme)
        let catalog = ThemeCatalog(userFolder: folder.url)
        #expect(!catalog.resolve(id: "user:gone.css").fellBack)
        try FileManager.default.removeItem(at: file)
        let resolved = catalog.resolve(id: "user:gone.css")
        #expect(resolved.fellBack)
        #expect(resolved.theme.id == ThemeCatalog.defaultID)
    }

    @Test func resolveFallsBackWhenTheThemeHasBecomeInvalid() throws {
        let folder = try TemporaryFolder()
        try folder.write("broken.css", minimalTheme)
        let catalog = ThemeCatalog(userFolder: folder.url)
        try folder.write("broken.css", "body {}")
        let resolved = catalog.resolve(id: "user:broken.css")
        #expect(resolved.fellBack)
        #expect(resolved.theme.id == ThemeCatalog.defaultID)
    }

    @Test(arguments: ["builtin:nope", "user:", "user:../escape.css", "user:sub/x.css", "", "nonsense"])
    func resolveUnknownIDFallsBack(id: String) throws {
        let folder = try TemporaryFolder()
        let resolved = ThemeCatalog(userFolder: folder.url).resolve(id: id)
        #expect(resolved.fellBack)
        #expect(resolved.theme.id == ThemeCatalog.defaultID)
    }

    @Test func missingUserFolderGivesBuiltInsOnly() throws {
        let folder = try TemporaryFolder()
        let missing = folder.url.appending(path: "Themes", directoryHint: .isDirectory)
        let catalog = ThemeCatalog(userFolder: missing)
        #expect(catalog.themes().map(\.id) == [
            "builtin:system", "builtin:github", "builtin:reading", "builtin:high-contrast",
        ])
        #expect(catalog.rejectedFiles().isEmpty)
        try catalog.ensureUserFolderExists()
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: missing.path, isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)
        try catalog.ensureUserFolderExists()
    }

    @Test func cssForADeletedUserThemeIsNil() throws {
        let folder = try TemporaryFolder()
        let file = try folder.write("temp.css", minimalTheme)
        let catalog = ThemeCatalog(userFolder: folder.url)
        let theme = try #require(catalog.themes().last)
        try FileManager.default.removeItem(at: file)
        #expect(catalog.css(for: theme) == nil)
    }

    @Test func cssForAThemeThatGrewTooLargeIsNil() throws {
        let folder = try TemporaryFolder()
        try folder.write("grow.css", minimalTheme)
        let catalog = ThemeCatalog(userFolder: folder.url)
        let theme = try #require(catalog.themes().last)
        try folder.write("grow.css", minimalTheme + String(repeating: " ", count: ThemeCatalog.maximumByteCount))
        #expect(catalog.css(for: theme) == nil)
    }

    @Test func themeNameLosesFormatAndControlCharacters() {
        let name = "\u{202E}Ev\u{200B}il\u{200F} \u{2066}Theme\u{2069}\u{0007}"
        let meta = ThemeCatalog.metadata(in: "/* @name \(name) */", fileName: "evil.css")
        #expect(meta.name == "Evil Theme")
    }

    /// Line and paragraph separators (and the other characters `ControlCharacters` takes out of
    /// the app's chrome) do not reach a menu title, whether the name is declared or the file's.
    @Test func themeNameLosesLineSeparators() {
        // A declared name ends at a line separator, as at any line break.
        let meta = ThemeCatalog.metadata(in: "/* @name Dark\u{2028}Mode\u{2029}Two */", fileName: "dark.css")
        #expect(meta.name == "Dark")
        let fromFile = ThemeCatalog.metadata(in: "", fileName: "a\u{202E}b\u{2028}c.css")
        #expect(fromFile.name == "ab c")
    }

    @Test func themeNameOfOnlyInvisibleCharactersFallsBackToTheFileName() {
        let meta = ThemeCatalog.metadata(in: "/* @name \u{200B}\u{202E} \u{2060} */", fileName: "blank.css")
        #expect(meta.name == "blank")
    }

    @Test func themeNameIsCappedAtSixtyCharacters() {
        let long = String(repeating: "abcdefghij", count: 8)
        let meta = ThemeCatalog.metadata(in: "/* @name \(long) */", fileName: "long.css")
        #expect(meta.name == String(long.prefix(60)))

        let spaced = String(repeating: "x", count: 59) + "  tail"
        #expect(ThemeCatalog.metadata(in: "/* @name \(spaced) */", fileName: "s.css").name
            == String(repeating: "x", count: 59))
    }

    @Test func themeNameIsNotTrustedAsMarkup() throws {
        let folder = try TemporaryFolder()
        try folder.write("x.css", "/* @name <b>Bold</b> & \"Co\" */\n" + minimalTheme)
        let theme = try #require(ThemeCatalog(userFolder: folder.url).themes().last)
        #expect(theme.name == "<b>Bold</b> & \"Co\"")
    }

    // MARK: Revisions

    @Test func editingTheChosenUserThemeChangesItsRevision() throws {
        let folder = try TemporaryFolder()
        let file = try folder.write("night.css", minimalTheme)
        let catalog = ThemeCatalog(userFolder: folder.url)
        let theme = catalog.resolve(id: "user:night.css").theme
        let first = catalog.revision(of: theme)
        #expect(!first.isEmpty)
        #expect(catalog.revision(of: theme) == first, "unchanged while the file is unchanged")

        // An edit that changes the size.
        try folder.write("night.css", minimalTheme + ":root { --mdp-color-link: #00f; }\n")
        let second = catalog.revision(of: theme)
        #expect(second != first)

        // An edit of the same size, saved later.
        try folder.write("night.css", minimalTheme.replacingOccurrences(of: "#222", with: "#333")
            + ":root { --mdp-color-link: #00f; }\n")
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: file.path)
        #expect(catalog.revision(of: theme) != second)
    }

    /// `cp -p` or `touch -r` can put back the size and modification time; the change time still moves.
    @Test func anEditThatKeepsSizeAndModificationTimeChangesTheRevision() throws {
        let folder = try TemporaryFolder()
        let file = try folder.write("night.css", minimalTheme)
        let stamp: [FileAttributeKey: Any] = [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)]
        try FileManager.default.setAttributes(stamp, ofItemAtPath: file.path)
        let catalog = ThemeCatalog(userFolder: folder.url)
        let theme = catalog.resolve(id: "user:night.css").theme
        let before = catalog.revision(of: theme)

        try folder.write("night.css", minimalTheme.replacingOccurrences(of: "#222", with: "#333"))
        try FileManager.default.setAttributes(stamp, ofItemAtPath: file.path)
        #expect(catalog.revision(of: theme) != before)
    }

    @Test func builtInThemesHaveNoRevision() {
        let catalog = ThemeCatalog(userFolder: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"))
        for theme in catalog.themes() {
            #expect(catalog.revision(of: theme) == "", "\(theme.id)")
        }
    }
}
