import AppKit

/// The toolbar's Find field. While it is being edited, Command-Up and Command-Down move its caret
/// to the start and end of its text, as in any text field, instead of reaching Go ▸ Top and Bottom,
/// whose key equivalents they are.
///
/// A key equivalent goes first down the key window's views and only then to the menu bar (Apple's
/// "Handling Key Events": "If no object in the view hierarchy handles the key equivalent, NSApp then
/// sends performKeyEquivalent: to the menus in the menu bar"), so the field answers before the menu.
/// Not being edited, it leaves the keys alone and the menu scrolls the page.
final class FindField: NSSearchField {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let editor = currentEditor() as? NSTextView, let command = Self.caretCommand(for: event) {
            // Straight to the editor: through `doCommand(by:)` the search field takes the move to the
            // end for itself and leaves the caret where it was.
            editor.perform(command, with: nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// The caret move for Command-Up (`moveToBeginningOfDocument:`) or Command-Down
    /// (`moveToEndOfDocument:`) with no other modifier; nil for any other key. These are the keys of
    /// Go ▸ Top and Bottom, which the page's web view also leaves to the menu bar (`PageWebView`).
    static func caretCommand(for event: NSEvent) -> Selector? {
        guard event.type == .keyDown,
              event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
              let key = event.charactersIgnoringModifiers?.unicodeScalars.first.map({ Int($0.value) })
        else { return nil }
        switch key {
        case NSUpArrowFunctionKey: return #selector(NSResponder.moveToBeginningOfDocument(_:))
        case NSDownArrowFunctionKey: return #selector(NSResponder.moveToEndOfDocument(_:))
        default: return nil
        }
    }
}
