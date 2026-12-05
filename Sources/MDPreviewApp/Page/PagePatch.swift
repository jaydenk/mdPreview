import Foundation

/// The difference between two chunk lists: the page keeps the first `keep`
/// chunks, drops the next `remove`, and puts `insert` in their place. The
/// three metadata arrays describe every chunk of the new page.
public struct PagePatch: Equatable, Sendable, Encodable {
    /// Leading chunks left alone.
    public var keep: Int
    /// Chunks removed after them.
    public var remove: Int
    /// HTML of the chunks put in their place.
    public var insert: [String]
    /// For every chunk of the new page: its source line.
    public var lines: [Int]
    /// For every chunk of the new page: its first task index.
    public var firstTasks: [Int]
    /// For every chunk of the new page: its first heading index.
    public var firstHeadings: [Int]
    /// Which page this patch makes. The page sends it back with each toggle, so a click on
    /// content that has since been replaced can be recognised. Set by the sender; 0 from `between`.
    public var revision: Int = 0

    /// Trims the longest common prefix, then the longest common suffix of what
    /// is left, comparing chunks by `html` only. Returns nil when the two lists
    /// are equal in every field.
    public static func between(_ old: [Chunk], _ new: [Chunk]) -> PagePatch? {
        if old == new { return nil }

        let limit = min(old.count, new.count)
        var prefix = 0
        while prefix < limit, old[prefix].html == new[prefix].html {
            prefix += 1
        }
        // The suffix may not reach into the prefix on either side.
        let suffixLimit = limit - prefix
        var suffix = 0
        while suffix < suffixLimit, old[old.count - 1 - suffix].html == new[new.count - 1 - suffix].html {
            suffix += 1
        }

        return PagePatch(
            keep: prefix,
            remove: old.count - prefix - suffix,
            insert: new[prefix..<(new.count - suffix)].map(\.html),
            lines: new.map(\.line),
            firstTasks: new.map(\.firstTask),
            firstHeadings: new.map(\.firstHeading)
        )
    }
}
