/// The viewer's keys: the one list that the help box, `--help`, the README and the man page all
/// describe.
enum KeyHelp {
    struct Entry: Sendable, Equatable {
        /// The keys as the reader types them, such as `n / N`.
        let keys: String
        /// What they do, short enough that `--help` keeps each entry on one line of 79 columns.
        let action: String
    }

    static let entries: [Entry] = [
        Entry(keys: "Tab / Shift-Tab", action: "Next / previous stop (heading or checkbox)"),
        Entry(keys: "] / [", action: "Next / previous heading, skipping checkboxes"),
        Entry(keys: "l / L", action: "Next / previous link"),
        Entry(keys: "Space or Enter", action: "Tick the focused checkbox, or follow the link"),
        Entry(keys: "Backspace", action: "Back to the document a link came from"),
        Entry(keys: "Up / Down, j / k", action: "Scroll a line"),
        Entry(keys: "d / u", action: "Scroll half a page down / up"),
        Entry(keys: "PageUp / PageDown", action: "Scroll a page (also Ctrl-B / Ctrl-F)"),
        Entry(keys: "g / G", action: "Top / bottom (also Home / End)"),
        Entry(keys: "Left / Right", action: "Scroll a wide table sideways"),
        Entry(keys: "/", action: "Search; Enter to find; a capital makes case count"),
        Entry(keys: "n / N", action: "Next / previous match"),
        Entry(keys: "Escape", action: "Cancel or clear the search; leave the link"),
        Entry(keys: "o", action: "Headings outline; pick one to jump"),
        Entry(keys: "c", action: "Copy a code block; a letter picks one of several"),
        Entry(keys: "e", action: "Edit in VISUAL or EDITOR at this line"),
        Entry(keys: "A", action: "Open the file in the mdPreview app"),
        Entry(keys: "F", action: "Reveal the file in Finder"),
        Entry(keys: "m", action: "Turn mouse support on or off"),
        Entry(keys: "?", action: "Show or close this help"),
        Entry(keys: "Ctrl-L", action: "Redraw the screen"),
        Entry(keys: "Ctrl-Z", action: "Suspend; fg comes back"),
        Entry(keys: "q", action: "Quit"),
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
