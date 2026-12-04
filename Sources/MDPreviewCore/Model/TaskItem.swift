/// A task-list item: a list item whose text starts with `[ ]`, `[x]` or `[X]`.
public struct TaskItem: Sendable, Equatable {
    /// The task's position among all tasks in the document, from 0.
    public var index: Int
    /// True for `[x]` and `[X]`, false for `[ ]`.
    public var isChecked: Bool
    /// The byte offset, in the parsed bytes, of the mark between `[` and `]`.
    public var markOffset: Int
    /// The 1-based source line the mark is on.
    public var line: Int
    /// The whole source line the mark is on, without its line ending.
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
public struct TaskReference: Sendable, Equatable {
    public var index: Int
    public var isChecked: Bool
    /// The 1-based source line the mark is on.
    public var line: Int
    public var lineText: String
}

/// A place in the document to move between: a heading or a task, each
/// identified by its index.
public enum Stop: Sendable, Equatable {
    case heading(Int)
    case task(Int)
}
