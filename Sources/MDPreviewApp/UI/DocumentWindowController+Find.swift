import AppKit

// MARK: - Search

/// The Find field, its match count and the find pasteboard, and the Find menu's commands. Its
/// state (`seenFindPasteboardChange`, `countTask`, `statusQuery`, `findPasteboardSearchCache`) is
/// stored in `DocumentWindowController.swift`, since an extension cannot hold stored properties.
extension DocumentWindowController {
    var searchField: NSSearchField? { documentToolbar.searchItem?.searchField }
    /// What the search field holds: what Find Next and Find Previous look for.
    var searchText: String { searchField?.stringValue ?? "" }
    /// The words beside the search field: how many matches, or "Not found"; empty with no search.
    var findStatusText: String { documentToolbar.findStatus }

    /// Find… also offers a search made elsewhere since this window last looked. A hidden toolbar
    /// (View ▸ Hide Toolbar) is shown, and a Find field the reader took out of it is put back, so the
    /// field can take the keyboard.
    @objc func focusSearch(_ sender: Any?) {
        // A field just put back is in the window only once the toolbar is laid out again, which
        // would otherwise wait for the next display pass; until then it cannot take the keyboard.
        if documentToolbar.revealSearchField() { window?.layoutIfNeeded() }
        takeFindPasteboard()
        documentToolbar.searchItem?.beginSearchInteraction()
    }

    /// Return finds the next match, Shift-Return the previous one.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        searchCommand(commandSelector, text: control.stringValue, modifiers: NSApp.currentEvent?.modifierFlags ?? [])
    }

    /// The count follows the field as the reader types.
    func controlTextDidChange(_ notification: Notification) {
        updateMatchCount()
    }

    /// Handles a command from the search field: Return finds forwards, Shift-Return backwards.
    /// True when the command was handled.
    func searchCommand(_ command: Selector, text: String, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard command == #selector(NSResponder.insertNewline(_:)) else { return false }
        find(text, backwards: modifiers.contains(.shift))
        return true
    }

    /// Finds `text`, shares it on the find pasteboard (a committed search, as other apps do), and
    /// counts again at once.
    fileprivate func find(_ text: String, backwards: Bool) {
        guard !text.isEmpty else { return }
        shareSearch(text)
        updateMatchCount(immediately: true)
        let page = page
        let findInPage = findInPage
        let beep = beep
        Task { @MainActor in
            if await !findInPage(page, text, backwards) { beep() }
        }
    }

    /// Puts the find pasteboard's search in the field, if it has one this window has not taken
    /// (or written) yet; with `evenIfSeen`, whenever it has one.
    @discardableResult
    func takeFindPasteboard(evenIfSeen: Bool = false) -> Bool {
        let change = findPasteboard.changeCount
        guard let searchField, evenIfSeen || change != seenFindPasteboardChange else { return false }
        seenFindPasteboardChange = change
        guard let text = findPasteboardSearch else { return false }
        if searchField.stringValue != text {
            searchField.stringValue = text
            updateMatchCount(immediately: true)
        }
        return true
    }

    /// The find pasteboard's search (`FindPasteboard.searchString(from:)`), read again only when
    /// the pasteboard has changed.
    var findPasteboardSearch: String? {
        let change = findPasteboard.changeCount
        if let cache = findPasteboardSearchCache, cache.change == change { return cache.search }
        let search = FindPasteboard.searchString(from: findPasteboard)
        findPasteboardSearchCache = (change, search)
        return search
    }

    /// Writes `text` to the find pasteboard unless it already holds that search.
    fileprivate func shareSearch(_ text: String) {
        if findPasteboardSearch != text { FindPasteboard.write(text, to: findPasteboard) }
        seenFindPasteboardChange = findPasteboard.changeCount
    }

    /// Counts the field's search in the page and shows the result beside the field: after
    /// `countDelay` without another change (typing), or `immediately` (a committed search). A newer
    /// count cancels this one, and the page stops a superseded count of its own. Until the page is
    /// ready nothing is shown; its first render counts again. While a new search waits, the old
    /// search's count is not left beside it.
    func updateMatchCount(immediately: Bool = false) {
        countTask?.cancel()
        countTask = nil
        let query = searchText
        if query != statusQuery { showFindStatus("", for: query) }
        if query.isEmpty {
            // Nothing to count for: the page may let go of the text it folded.
            let page = page
            Task { await page.releaseCount() }
        }
        guard !query.isEmpty, page.isReady, !isStopped else {
            showFindStatus("", for: query)
            return
        }
        let page = page
        let countInPage = countInPage
        let wait = waitBeforeCount
        countTask = Task { @MainActor [weak self] in
            if !immediately {
                await wait(Self.countDelay)
                guard !Task.isCancelled else { return }
            }
            let count = await countInPage(page, query)
            guard !Task.isCancelled, let self, page === self.page, self.searchText == query else { return }
            self.showFindStatus(FindStatus.text(count: count, query: query), for: query)
        }
    }

    /// Cancels any count waiting or running, and lets the page drop what it keeps for counting
    /// (stopping a count still running there). Called as the window closes and as a page is
    /// retired, so neither starts a count nor keeps a page alive for one.
    func stopCounting() {
        countTask?.cancel()
        countTask = nil
        let page = page
        Task { await page.releaseCount() }
    }

    private func showFindStatus(_ text: String, for query: String) {
        statusQuery = query
        documentToolbar.showFindStatus(text)
    }

    /// With an empty field, Find Next and Find Previous look for the find pasteboard's search.
    /// Each puts the Find field back in view first (`DocumentToolbar.revealSearchField()`): the
    /// reader sees what is being searched for.
    @objc func findNextMatch(_ sender: Any?) {
        documentToolbar.revealSearchField()
        if searchText.isEmpty { takeFindPasteboard(evenIfSeen: true) }
        find(searchText, backwards: false)
    }

    @objc func findPreviousMatch(_ sender: Any?) {
        documentToolbar.revealSearchField()
        if searchText.isEmpty { takeFindPasteboard(evenIfSeen: true) }
        find(searchText, backwards: true)
    }

    /// Puts the page's selected text (its first line, as for any search) in the search field and
    /// on the find pasteboard, so other apps offer it too.
    @objc func useSelectionForFind(_ sender: Any?) {
        let page = page
        let beep = beep
        Task { @MainActor [weak self] in
            let selected = await page.selectedText()
            guard let self, let text = FindPasteboard.searchString(in: selected) else {
                beep()
                return
            }
            self.documentToolbar.revealSearchField()
            self.searchField?.stringValue = text
            self.shareSearch(text)
            self.updateMatchCount(immediately: true)
        }
    }

    /// Jump to Selection: scrolls the page so its selection is in view, in the middle. With nothing
    /// selected (a caret included) it beeps and does nothing.
    @objc override func centerSelectionInVisibleArea(_ sender: Any?) {
        let page = page
        let beep = beep
        Task { @MainActor in
            if await !page.revealSelection() { beep() }
        }
    }
}
