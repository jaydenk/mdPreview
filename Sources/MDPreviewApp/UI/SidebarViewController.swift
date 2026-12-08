import AppKit
import MDPreviewCore

/// One heading in the sidebar.
struct SidebarRow: Equatable {
    var headingIndex: Int
    var title: String
    /// The heading's level less the shallowest level in the document, so the outline starts at 0.
    var depth: Int
    /// "done/total" of the tasks under the heading and its subheadings; nil when there are none.
    var progress: String?

    /// What VoiceOver reads: "TITLE, 2 of 5 done", or the title alone.
    var accessibilityLabel: String {
        guard let counts = progress.flatMap(SidebarModel.counts(inProgressLabel:)) else { return title }
        return "\(title), \(counts.done) of \(counts.total) done"
    }
}

/// The sidebar and toolbar texts, worked out from a document. No AppKit.
enum SidebarModel {
    static let untitled = "Untitled"

    static func rows(for document: Document) -> [SidebarRow] {
        let shallowest = document.headings.map(\.level).min() ?? 1
        return document.headings.map { heading in
            let trimmed = neutralised(heading.text).trimmingCharacters(in: .whitespacesAndNewlines)
            let title = trimmed.isEmpty ? untitled : trimmed
            let (done, total) = document.progress(in: heading.rolledUpTasks)
            return SidebarRow(
                headingIndex: heading.index,
                title: title,
                depth: heading.level - shallowest,
                progress: progressLabel(done: done, total: total))
        }
    }

    /// Heading text is the document's: its control and bidirectional characters
    /// (`ControlCharacters`) would otherwise reach the row, what VoiceOver reads and what
    /// type-select matches. Those that separate words (a tab, a line separator) become a space;
    /// the rest are dropped.
    private static func neutralised(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if !ControlCharacters.contains(scalar) {
                scalars.append(scalar)
            } else if scalar.properties.isWhitespace {
                scalars.append(" ")
            }
        }
        return String(scalars)
    }

    /// "2/5"; nil when there are no tasks.
    static func progressLabel(done: Int, total: Int) -> String? {
        total == 0 ? nil : "\(done)/\(total)"
    }

    /// The numbers in a label made by `progressLabel`; nil for anything else.
    static func counts(inProgressLabel label: String) -> (done: Int, total: Int)? {
        let parts = label.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let done = Int(parts[0]), let total = Int(parts[1]) else { return nil }
        return (done, total)
    }

    /// What typing a heading's first letters is matched against: the heading text alone, without
    /// its indent or task count.
    static func typeSelectString(for row: SidebarRow) -> String {
        row.title
    }

    /// The first row from `start` that `search` picks, wrapping past the last row; nil for none.
    /// The range is AppKit's (`tableView(_:nextTypeSelectMatchFromRow:toRow:for:)` in
    /// `NSTableView.h`): `start` is included and `end` is not, `end` is below `start` when the
    /// search wraps, and `start == end` (as AppKit asks with nothing selected) means every row.
    ///
    /// A row matches as AppKit matches when this is not implemented: its first characters, as many
    /// UTF-16 units as `search` has, compare equal ignoring case and accents. "resu" and "RÉS"
    /// both find "Résumé"; "strass" does not find "Straße", as in AppKit.
    static func nextTypeSelectMatch(_ search: String, in rows: [SidebarRow], from start: Int, to end: Int) -> Int? {
        guard rows.indices.contains(start), !search.isEmpty else { return nil }
        let searchLength = (search as NSString).length
        var row = start
        repeat {
            let text = typeSelectString(for: rows[row]) as NSString
            if text.length >= searchLength,
               text.compare(search, options: [.caseInsensitive, .diacriticInsensitive],
                            range: NSRange(location: 0, length: searchLength)) == .orderedSame
            {
                return row
            }
            row = (row + 1) % rows.count
        } while row != end && row != start
        return nil
    }

    /// "3 / 12 ✓"; nil when the document has no tasks.
    static func toolbarProgress(for document: Document) -> String? {
        let (done, total) = document.progress
        return total == 0 ? nil : "\(done) / \(total) ✓"
    }
}

/// The headings outline: a one-column source list. It shows what it is given and reports which
/// heading the reader picked; it knows nothing of the session.
@MainActor final class SidebarViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    /// The reader picked a heading. `byClick` is true for a mouse click, false for the keyboard.
    var onSelectHeading: ((_ headingIndex: Int, _ byClick: Bool) -> Void)?

    static let indentPerLevel: CGFloat = 12

    private(set) var rows: [SidebarRow] = []
    private let tableView = NSTableView()
    private let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("heading"))
    /// Set while the selection is changed in code, so that change is not taken for the reader's.
    private var isSelectingInCode = false

    override func loadView() {
        column.isEditable = false
        column.resizingMask = .autoresizingMask
        column.minWidth = 40
        column.width = 40   // widened to fit in viewDidLayout
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .sourceList
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = false
        tableView.allowsColumnReordering = false
        tableView.allowsColumnResizing = false
        // The focus ring is left to the system, so keyboard navigation shows where the keyboard is.
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(rowClicked(_:))
        tableView.setAccessibilityLabel("Headings")

        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        // Hiding the scroller does not stop a sideways swipe from scrolling; this does.
        scrollView.horizontalScrollElasticity = .none
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        view = scrollView
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // The column has no width of its own; keep it exactly as wide as the visible area.
        tableView.sizeLastColumnToFit()
    }

    /// Shows `rows` (reloading only when they changed) and selects the row for `selectedHeading`.
    func update(rows newRows: [SidebarRow], selectedHeading: Int?) {
        if newRows != rows {
            rows = newRows
            isSelectingInCode = true
            tableView.reloadData()
            isSelectingInCode = false
        }
        select(heading: selectedHeading)
    }

    private func select(heading: Int?) {
        let row = heading.flatMap { index in rows.firstIndex { $0.headingIndex == index } }
        guard row != (tableView.selectedRow >= 0 ? tableView.selectedRow : nil) else { return }
        isSelectingInCode = true
        if let row {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            tableView.scrollRowToVisible(row)
        } else {
            tableView.deselectAll(nil)
        }
        isSelectingInCode = false
    }

    // MARK: Reader's choices

    @objc private func rowClicked(_ sender: Any?) {
        let row = tableView.clickedRow
        guard rows.indices.contains(row) else { return }
        let heading = rows[row].headingIndex
        // The table view sends this action from inside its mouse-down handling and takes the
        // keyboard for itself when that handling ends. A click hands the keyboard to the document,
        // so the choice is reported once the click is over; reported now, the table would take the
        // keyboard straight back.
        DispatchQueue.main.async { [weak self] in
            self?.onSelectHeading?(heading, true)
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        // A click is handled by `rowClicked`; only a keyboard move is handled here.
        guard !isSelectingInCode, NSApp.currentEvent?.type == .keyDown else { return }
        let row = tableView.selectedRow
        guard rows.indices.contains(row) else { return }
        onSelectHeading?(rows[row].headingIndex, false)
    }

    // MARK: Data source and delegate

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = (tableView.makeView(withIdentifier: HeadingCell.identifier, owner: self) as? HeadingCell) ?? HeadingCell()
        cell.configure(with: rows[row])
        return cell
    }

    // MARK: Type-select (typing a heading's first letters selects it, a keyboard move)

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        rows.indices.contains(row) ? SidebarModel.typeSelectString(for: rows[row]) : nil
    }

    func tableView(_ tableView: NSTableView, nextTypeSelectMatchFromRow startRow: Int, toRow endRow: Int,
                   for searchString: String) -> Int
    {
        SidebarModel.nextTypeSelectMatch(searchString, in: rows, from: startRow, to: endRow) ?? -1
    }
}

/// A heading title, indented by depth and truncated at the tail, with its progress at the right.
@MainActor final class HeadingCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("HeadingCell")

    let titleLabel = NSTextField(labelWithString: "")
    let progressLabel = NSTextField(labelWithString: "")
    private var leading: NSLayoutConstraint!

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.cell?.usesSingleLineMode = true
        // Willing to shrink, so the trailing constraints win and the tail is truncated.
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        progressLabel.translatesAutoresizingMaskIntoConstraints = false
        progressLabel.alignment = .right
        progressLabel.textColor = .secondaryLabelColor
        progressLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize(for: .small), weight: .regular)
        progressLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        progressLabel.setContentHuggingPriority(.required, for: .horizontal)

        addSubview(titleLabel)
        addSubview(progressLabel)
        textField = titleLabel

        leading = titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2)
        leading.priority = .defaultHigh
        // Not required: the table lays a cell out once at a placeholder width before the column
        // is sized, and required edges would conflict there.
        let trailing = progressLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4)
        trailing.priority = .defaultHigh
        let gap = progressLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 6)
        gap.priority = .defaultHigh
        NSLayoutConstraint.activate([
            leading, trailing, gap,
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            progressLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(with row: SidebarRow) {
        titleLabel.stringValue = row.title
        progressLabel.stringValue = row.progress ?? ""
        progressLabel.isHidden = row.progress == nil
        leading.constant = 2 + CGFloat(row.depth) * SidebarViewController.indentPerLevel
        // VoiceOver reads the row as one element.
        setAccessibilityElement(true)
        setAccessibilityRole(.cell)
        setAccessibilityLabel(row.accessibilityLabel)
        titleLabel.setAccessibilityElement(false)
        progressLabel.setAccessibilityElement(false)
    }
}
