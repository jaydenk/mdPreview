/// A heading in a document's outline.
public struct Heading: Sendable, Equatable {
    /// The heading's position among all headings in the document, from 0;
    /// the same as the `headingIndex` of its block.
    public var index: Int
    /// 1 to 6.
    public var level: Int
    /// The heading's text without formatting.
    public var text: String
    /// A link target derived from `text`, unique in the document.
    public var anchor: String
    /// The 1-based source line the heading starts on.
    public var line: Int
    /// The tasks under this heading before the next heading of any level, as
    /// a range of task indices.
    public var ownTasks: Range<Int>
    /// The tasks under this heading and all its subheadings, as a range of
    /// task indices.
    public var rolledUpTasks: Range<Int>
}

/// Gives each heading of one document its anchor, following GitHub's rule.
struct AnchorGenerator {
    private var used: Set<String> = []

    /// The anchor for the next heading with plain text `text`: the text
    /// lowercased, every character that is not a letter, a number, a space,
    /// `-` or `_` dropped, and each space replaced by `-`. If that was already
    /// used in the document, `-1`, `-2` and so on is appended, choosing the
    /// first unused.
    mutating func anchor(for text: String) -> String {
        let base = Self.slug(text)
        var anchor = base
        var suffix = 0
        while used.contains(anchor) {
            suffix += 1
            anchor = "\(base)-\(suffix)"
        }
        used.insert(anchor)
        return anchor
    }

    static func slug(_ text: String) -> String {
        var slug = ""
        for character in text.lowercased() {
            if character == " " {
                slug.append("-")
            } else if character.isLetter || character.isNumber || character == "-" || character == "_" {
                slug.append(character)
            }
        }
        return slug
    }
}
