/// How many terminal cells text occupies.
///
/// Uses only the Unicode properties built into the standard library; no Unicode data files are
/// vendored. Tabs and control characters are never measured: `Sanitiser.clean` removes them first.
extension Character {
    /// The number of cells this character occupies: 0, 1 or 2.
    var displayWidth: Int {
        let scalars = unicodeScalars
        if scalars.allSatisfy(DisplayWidth.isZeroWidth) { return 0 }
        // A variation selector U+FE0F after a base character asks for emoji presentation.
        if scalars.dropFirst().contains(DisplayWidth.emojiPresentationSelector) { return 2 }
        if scalars.contains(where: DisplayWidth.isWide) { return 2 }
        return 1
    }
}

extension StringProtocol {
    /// The number of cells this text occupies.
    var displayWidth: Int {
        reduce(0) { $0 + $1.displayWidth }
    }
}

private enum DisplayWidth {
    static let emojiPresentationSelector: Unicode.Scalar = "\u{FE0F}"

    /// Code points that East Asian scripts and emoji draw two cells wide.
    static let wideRanges: [ClosedRange<UInt32>] = [
        0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF,
        0x4E00...0x9FFF, 0xA000...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF,
        0xFE10...0xFE19,  // Vertical forms.
        0xFE30...0xFE4F, 0xFF00...0xFF60, 0xFFE0...0xFFE6,
        0x17000...0x18AFF,  // Tangut and Tangut Components.
        0x1B000...0x1B16F,  // Kana Supplement, Kana Extended-A and Small Kana Extension.
        0x1F300...0x1F64F, 0x1F900...0x1F9FF, 0x20000...0x3FFFD,
    ]
    static let regionalIndicators: ClosedRange<UInt32> = 0x1F1E6...0x1F1FF
    static let emojiModifiers: ClosedRange<UInt32> = 0x1F3FB...0x1F3FF

    static func isZeroWidth(_ scalar: Unicode.Scalar) -> Bool {
        let properties = scalar.properties
        if properties.isVariationSelector { return true }
        switch properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format: return true
        default: return false
        }
    }

    static func isWide(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        if scalar.properties.isEmojiPresentation { return true }
        if regionalIndicators.contains(value) || emojiModifiers.contains(value) { return true }
        return wideRanges.contains { $0.contains(value) }
    }
}
