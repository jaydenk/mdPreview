/// The viewer's keys: the one list that the help box, `--help`, the README and the man page all
/// describe. The help box and `--help` are drawn from it; a test checks the man page's KEYS
/// section against it (`ArgumentsTests.manPageListsEveryKey`).
enum KeyHelp {
    struct Entry: Sendable, Equatable {
        /// The keys as the reader types them, such as `n / N`.
        let keys: String
        /// What they do, short enough that the help box shows the entry whole in a terminal of 60
        /// columns (at most 35 characters beside the widest keys) and `--help` keeps it on one line.
        let action: String
    }

    static let entries: [Entry] = [
        Entry(keys: "Tab / Shift-Tab", action: "Next / previous heading or checkbox"),
        Entry(keys: "] / [", action: "Next / previous heading"),
        Entry(keys: "l / L", action: "Next / previous link"),
        Entry(keys: "Space or Enter", action: "Tick the box or follow the link"),
        Entry(keys: "Backspace", action: "Back to the document you came from"),
        Entry(keys: "Up / Down, j / k", action: "Scroll a line"),
        Entry(keys: "d / u", action: "Scroll half a page down / up"),
        Entry(keys: "PageUp / PageDown", action: "Scroll a page (or Ctrl-B / Ctrl-F)"),
        Entry(keys: "g / G", action: "Top / bottom (also Home / End)"),
        Entry(keys: "Left / Right", action: "Scroll a wide table sideways"),
        Entry(keys: "/", action: "Search; Enter to find"),
        Entry(keys: "n / N", action: "Next / previous match"),
        Entry(keys: "Escape", action: "Clear the search and the link focus"),
        Entry(keys: "o", action: "Headings outline; pick one to jump"),
        Entry(keys: "c", action: "Copy the code block in view"),
        Entry(keys: "e", action: "Edit in your editor at this line"),
        Entry(keys: "A", action: "Open the file in the mdPreview app"),
        Entry(keys: "F", action: "Reveal the file in Finder"),
        Entry(keys: "m", action: "Turn mouse support on or off"),
        Entry(keys: "?", action: "Help; j / k or the wheel scrolls it"),
        Entry(keys: "Ctrl-L", action: "Redraw the screen"),
        Entry(keys: "Ctrl-Z", action: "Suspend; fg comes back"),
        Entry(keys: "q or Ctrl-C", action: "Quit"),
    ]

    /// How many entries the help box shows in a terminal of `rows` rows: the box, like the
    /// outline, is at most the document area less one row above and below, and two of its rows
    /// are borders. 0 when the terminal is too short for a box.
    static func shownCount(rows: Int) -> Int {
        max(0, min(entries.count, rows - 4))
    }

    /// The largest first row the help box can scroll to in a terminal of `rows` rows.
    static func lastFirstRow(rows: Int) -> Int {
        max(0, entries.count - shownCount(rows: rows))
    }
}
