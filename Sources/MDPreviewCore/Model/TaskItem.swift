/// A task-list item: a list item whose text starts with `[ ]`, `[x]` or `[X]`.
public struct TaskItem: Sendable, Equatable {
    /// The task's position among all tasks in the document, from 0.
    public var index: Int
    /// True for `[x]` and `[X]`, false for `[ ]`.
    public var isChecked: Bool
    /// The byte offset of the mark between `[` and `]`, in the file as it is
    /// on disk: a byte-order mark counts.
    public var markOffset: Int
    /// The 1-based source line the mark is on.
    public var line: Int
    /// The whole source line the mark is on, without its line ending, and
    /// without a byte-order mark if it is the first line.
    public var lineText: String
    /// The index of the most recent heading before the task, or nil if the
    /// task comes before the first heading.
    public var headingIndex: Int?

    /// What identifies the task to someone acting on it, such as ticking it.
    public var reference: TaskReference {
        TaskReference(index: index, isChecked: isChecked, line: line, lineText: lineText)
    }
}

/// A task as last seen: its index, its state, its line number and the text of
/// that line.
///
/// A reference is stale after its own tick, since its state no longer matches
/// the file. After ticking, mark the result's identity as seen on the watcher
/// and reload to get fresh references.
public struct TaskReference: Sendable, Equatable {
    public var index: Int
    public var isChecked: Bool
    /// The 1-based source line the mark is on.
    public var line: Int
    public var lineText: String

    public init(index: Int, isChecked: Bool, line: Int, lineText: String) {
        self.index = index
        self.isChecked = isChecked
        self.line = line
        self.lineText = lineText
    }
}

/// A place in the document to move between: a heading or a task, each
/// identified by its index.
public enum Stop: Sendable, Equatable {
    case heading(Int)
    case task(Int)
}
