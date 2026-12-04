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
    /// For each slug already used, the suffix to try next. Suffixes below it
    /// are taken, so many headings with the same text cost linear time.
    private var nextSuffix: [String: Int] = [:]

    /// The anchor for the next heading with plain text `text`: the text
    /// lowercased, every character that is not a letter, a number, a space,
    /// `-` or `_` dropped, and each space replaced by `-`. If that was already
    /// used in the document, `-1`, `-2` and so on is appended, choosing the
    /// first unused.
    mutating func anchor(for text: String) -> String {
        let base = Self.slug(text)
        var anchor = base
        if used.contains(base) {
            // A heading whose own text ends in `-n` may hold a suffixed slot
            // already, so each candidate is still checked.
            var suffix = nextSuffix[base, default: 1]
            repeat {
                anchor = "\(base)-\(suffix)"
                suffix += 1
            } while used.contains(anchor)
            nextSuffix[base] = suffix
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
