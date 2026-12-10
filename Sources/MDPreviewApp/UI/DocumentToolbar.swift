import AppKit

extension DocumentWindowController {
    /// Offered in the customisation palette, not shown at first: Share, Open in Editor and Reveal
    /// in Finder.
    static let shareItem = NSToolbarItem.Identifier("mdPreview.share")
    static let editorItem = NSToolbarItem.Identifier("mdPreview.editor")
    static let revealItem = NSToolbarItem.Identifier("mdPreview.reveal")
}

/// A document window's toolbar: its items, what the reader may add, and the views of the items in
/// it now (the task counter, the match count and the Find field), which the window controller
/// writes to through this.
///
/// The reader may customise it (View ▸ Customise Toolbar…). AppKit asks for a new item each time,
/// and also for items for the customisation palette (`NSToolbar.h`), so every request gets new
/// views, and only the items actually going into the toolbar (`toolbarWillAddItem(_:)`) become the
/// ones written to. Open in Editor and Reveal in Finder send File's own actions up the responder
/// chain, so they act on the window's document as the menu items do; Share hands AppKit the
/// document itself, which then shares through its own `share(with:completionHandler:)`.
@MainActor final class DocumentToolbar: NSObject, NSToolbarDelegate, NSSharingServicePickerToolbarItemDelegate {
    let toolbar: NSToolbar
    /// The Find field's delegate: the window controller.
    weak var searchDelegate: (any NSSearchFieldDelegate)?
    /// What Share shares: the window's document, or nothing while it has none.
    var shareItems: @MainActor () -> [Any] = { [] }

    /// The counter's text and what VoiceOver reads for it; nil when the document has no tasks.
    private(set) var progress: (text: String, accessibilityLabel: String)?
    /// The words beside the Find field; empty with no search.
    private(set) var findStatus = ""
    private weak var progressLabel: NSTextField?
    private weak var findStatusLabel: NSTextField?
    /// The Find field's item in the toolbar. Kept after the reader takes it out, so Find Next still
    /// has the search; one put back takes over its text.
    private(set) var searchItem: NSSearchToolbarItem?

    /// `autosaves` is false only in tests: the reader's configuration (items, order, display mode)
    /// is then not saved to the defaults, nor a saved one read, and the toolbar has a name of its
    /// own. AppKit keeps every toolbar with the same name in step ("All toolbars with the same name
    /// will share the same display attributes, and item order", `NSToolbar.h`), which in the app makes
    /// a customisation reach every window, but would let one test's changes reach another's window.
    init(autosaves: Bool) {
        let name = DocumentWindowController.toolbarIdentifier
        toolbar = NSToolbar(identifier: autosaves ? name : "\(name).\(UUID().uuidString)")
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        // Last: turning it on takes the saved configuration, over the settings above.
        toolbar.autosavesConfiguration = autosaves
    }

    // MARK: What the window shows

    func showProgress(_ text: String?, accessibilityLabel: String?) {
        progress = text.map { ($0, accessibilityLabel ?? $0) }
        if let progressLabel { apply(progress: progressLabel) }
    }

    func showFindStatus(_ text: String) {
        findStatus = text
        if let findStatusLabel { apply(findStatus: findStatusLabel) }
    }

    private func apply(progress label: NSTextField) {
        label.stringValue = progress?.text ?? ""
        // Hidden, not just empty, so VoiceOver finds no blank element.
        label.isHidden = progress == nil
        label.setAccessibilityLabel(progress?.accessibilityLabel)
    }

    private func apply(findStatus label: NSTextField) {
        label.stringValue = findStatus
        label.isHidden = findStatus.isEmpty
    }

    /// Makes sure the reader can see the Find field: shows a hidden toolbar, and puts the field back
    /// at the end if it was taken out (with the search it held). Only the field: the match count
    /// and the rest stay as the reader left them. Called before anything is searched for. True when
    /// the field was put back, which AppKit places in the window only after this turn.
    @discardableResult
    func revealSearchField() -> Bool {
        if !toolbar.isVisible { toolbar.isVisible = true }
        guard !toolbar.items.contains(where: { $0.itemIdentifier == DocumentWindowController.searchItem }) else {
            return false
        }
        toolbar.insertItem(withItemIdentifier: DocumentWindowController.searchItem, at: toolbar.items.count)
        return true
    }

    // MARK: Items

    private static let defaultItems: [NSToolbarItem.Identifier] = [
        .toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, DocumentWindowController.progressItem,
        DocumentWindowController.findStatusItem, DocumentWindowController.searchItem,
    ]

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.defaultItems }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Self.defaultItems + [
            DocumentWindowController.shareItem, DocumentWindowController.editorItem,
            DocumentWindowController.revealItem, .space,
        ]
    }

    /// The separator that keeps the toggle over the sidebar stays put.
    func toolbarImmovableItemIdentifiers(_ toolbar: NSToolbar) -> Set<NSToolbarItem.Identifier> {
        [.sidebarTrackingSeparator]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem?
    {
        switch itemIdentifier {
        case DocumentWindowController.progressItem:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            let label = Self.makeLabel(size: NSFont.systemFontSize)
            // In the palette, an example of what it shows.
            if !flag { label.stringValue = "3 / 12" }
            item.view = label
            item.label = "Progress"
            item.paletteLabel = "Task Progress"
            item.toolTip = "Tasks done"
            return item
        case DocumentWindowController.findStatusItem:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            let label = Self.makeLabel(size: NSFont.smallSystemFontSize)
            if !flag { label.stringValue = "3 matches" } else { label.isHidden = true }
            item.view = label
            item.label = "Matches"
            item.toolTip = "Matches for the search"
            return item
        case DocumentWindowController.searchItem:
            let item = NSSearchToolbarItem(itemIdentifier: itemIdentifier)
            // Set up before it is given to the item, as `NSSearchToolbarItem.h` asks.
            let field = FindField()
            field.placeholderString = "Find"
            field.sendsWholeSearchString = true
            field.setAccessibilityLabel("Find in document")
            item.searchField = field
            item.label = "Find"
            item.toolTip = "Find in this document"
            return item
        case DocumentWindowController.shareItem:
            // AppKit's own item, with the system's Share image.
            let item = NSSharingServicePickerToolbarItem(itemIdentifier: itemIdentifier)
            item.delegate = self
            item.label = "Share"
            item.paletteLabel = "Share"
            item.toolTip = "Share this file"
            return item
        case DocumentWindowController.editorItem:
            return Self.commandItem(
                itemIdentifier, label: "Editor", paletteLabel: "Open in Editor", symbol: "square.and.pencil",
                toolTip: "Open this file in your editor", action: #selector(DocumentWindowController.openInEditor(_:)))
        case DocumentWindowController.revealItem:
            return Self.commandItem(
                itemIdentifier, label: "Reveal", paletteLabel: "Reveal in Finder", symbol: "folder",
                toolTip: "Show this file in Finder", action: #selector(DocumentWindowController.revealInFinder(_:)))
        default:
            return nil
        }
    }

    /// An item that sends `action` to the first responder that answers it (no target): from a
    /// document window, its controller, as File's item does. VoiceOver reads its label, and the
    /// image says the same.
    private static func commandItem(_ identifier: NSToolbarItem.Identifier, label: String, paletteLabel: String,
                                    symbol: String, toolTip: String, action: Selector) -> NSToolbarItem
    {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = label
        item.paletteLabel = paletteLabel
        item.toolTip = toolTip
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: paletteLabel)
        item.isBordered = true
        item.action = action
        return item
    }

    private static func makeLabel(size: CGFloat) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.textColor = .secondaryLabelColor
        label.font = .monospacedDigitSystemFont(ofSize: size, weight: .regular)
        label.isSelectable = false
        label.alignment = .right
        return label
    }

    // MARK: Items going in and out

    /// `NSToolbar.h`: "the best place to notice a new item is going into the toolbar", which is
    /// when its views become the ones the window writes to.
    func toolbarWillAddItem(_ notification: Notification) {
        guard let item = notification.userInfo?["item"] as? NSToolbarItem else { return }
        switch item.itemIdentifier {
        case DocumentWindowController.progressItem:
            guard let label = item.view as? NSTextField else { return }
            progressLabel = label
            apply(progress: label)
        case DocumentWindowController.findStatusItem:
            guard let label = item.view as? NSTextField else { return }
            findStatusLabel = label
            apply(findStatus: label)
        case DocumentWindowController.searchItem:
            guard let search = item as? NSSearchToolbarItem else { return }
            if let previous = searchItem { search.searchField.stringValue = previous.searchField.stringValue }
            search.searchField.delegate = searchDelegate
            searchItem = search
        default:
            break
        }
    }

    func toolbarDidRemoveItem(_ notification: Notification) {
        guard let item = notification.userInfo?["item"] as? NSToolbarItem else { return }
        if item.view === progressLabel { progressLabel = nil }
        if item.view === findStatusLabel { findStatusLabel = nil }
    }

    // MARK: Share

    /// The window's document, the only item: AppKit's picker then calls the document's
    /// `share(with:completionHandler:)` rather than performing the service itself (`NSDocument.h`),
    /// which shares the file and never the page or an internal address.
    func items(for pickerToolbarItem: NSSharingServicePickerToolbarItem) -> [Any] {
        shareItems()
    }
}
