import AppKit
import Foundation
import WebKit
import os

extension PageMessage {
    /// The largest index or line a message may carry. No document comes near it; anything larger is malformed.
    private static let maximumIndex = Double(Int32.max)

    /// Decodes a body posted by the page's script: a dictionary with a string `type`. Returns nil
    /// for anything malformed or unknown.
    init?(body: Any) {
        guard let fields = body as? [String: Any], let type = fields["type"] as? String else { return nil }
        switch type {
        case "ready":
            self = .ready
        case "toggle":
            guard let task = Self.index(fields["task"]), let revision = Self.index(fields["revision"]) else { return nil }
            self = .toggle(task: task, revision: revision)
        case "copy":
            guard let text = fields["text"] as? String else { return nil }
            self = .copy(text)
        case "scroll":
            guard let line = Self.index(fields["line"]),
                  let offset = Self.number(fields["offset"])?.doubleValue, offset.isFinite
            else { return nil }
            var heading: Int?
            if let raw = fields["heading"], !(raw is NSNull) {
                guard let index = Self.index(raw) else { return nil }
                heading = index
            }
            self = .scroll(position: SavedPosition(line: line, offset: offset), heading: heading)
        case "loadRemoteImages":
            self = .loadRemoteImages
        default:
            return nil
        }
    }

    /// A number that is not a boolean (WebKit hands both over as `NSNumber`).
    private static func number(_ value: Any?) -> NSNumber? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number
    }

    /// A whole, non-negative number no larger than `maximumIndex`.
    private static func index(_ value: Any?) -> Int? {
        guard let double = number(value)?.doubleValue, double.isFinite, double >= 0, double <= maximumIndex,
              double.rounded(.towardZero) == double
        else { return nil }
        return Int(double)
    }
}

/// The web view showing one document, and the two-way channel to its page script.
///
/// The page is the fixed shell served by `ResourceServer`. Swift changes it only through the
/// functions of `window.mdp`, called with arguments rather than script text, and queued until the
/// script reports `ready`. The page sends back the messages `PageMessage` describes, plus the raw
/// `href` of a clicked link, which goes to `onLink`, and of the link under a secondary click, which
/// the context menu's Open Link and Copy Link act on. Nothing else may load: the shell is loaded
/// once and every other navigation is cancelled.
@MainActor
public final class DocumentPage: NSObject, PageSink {
    public let webView: WKWebView
    var onMessage: ((PageMessage) -> Void)?
    /// The raw `href` of a clicked link.
    var onLink: ((String) -> Void)?
    /// The raw `href` of the link the context menu's Copy Link was chosen on.
    var onCopyLink: ((String) -> Void)?
    /// The raw `href` of the link under the last secondary click, or nil when it was not on a link.
    private(set) var contextLink: String?
    /// Called when the web content process ends; the page is blank and must be recreated.
    var onTerminate: (() -> Void)?

    static let openLinkItem = NSUserInterfaceItemIdentifier("WKMenuItemIdentifierOpenLink")
    static let copyLinkItem = NSUserInterfaceItemIdentifier("WKMenuItemIdentifierCopyLink")

    static let shareItem = NSUserInterfaceItemIdentifier("WKMenuItemIdentifierShareMenu")

    /// The context-menu items kept, by WebKit's identifiers: Open Link and Copy Link (which
    /// `prepareContextMenu` aims at the app), Copy, Look Up, Translate, Speech and Share (only in a
    /// menu that is not for a link; see `trimContextMenu`). Translate and Speech act on the selected
    /// text. Services has no identifier and needs none: AppKit adds it while the menu opens, after
    /// `willOpenMenu(_:with:)`, for the selected text.
    static let keptMenuItems: Set<NSUserInterfaceItemIdentifier> = [
        openLinkItem,
        copyLinkItem,
        NSUserInterfaceItemIdentifier("WKMenuItemIdentifierCopy"),
        NSUserInterfaceItemIdentifier("WKMenuItemIdentifierLookUp"),
        NSUserInterfaceItemIdentifier("WKMenuItemIdentifierTranslate"),
        NSUserInterfaceItemIdentifier("WKMenuItemIdentifierSpeechMenu"),
        shareItem,
    ]

    private static let log = Logger(subsystem: "mdpreview.app", category: "page")
    private static let messageHandlerName = "mdp"

    private let schemeHandler: SchemeHandler
    private var isReady = false
    private var loadRequested = false
    private var hasStartedLoading = false
    private var queued: [(body: String, arguments: [String: Any])] = []

    init(server: ResourceServer) {
        schemeHandler = SchemeHandler(server: server)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: ResourceServer.scheme)
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let contentController = WKUserContentController()
        configuration.userContentController = contentController
        let view = PageWebView(frame: .zero, configuration: configuration)
        view.allowsLinkPreview = false
        view.allowsBackForwardNavigationGestures = false
        webView = view
        super.init()
        view.page = self
        // The content controller keeps its handler alive; the relay holds this page weakly so the
        // page, its web view and the controller do not keep one another.
        contentController.add(MessageRelay(page: self), contentWorld: .page, name: Self.messageHandlerName)
        webView.navigationDelegate = self
        webView.uiDelegate = self
    }

    /// Loads the shell. Only the first call has any effect.
    func load() {
        // A second load, even one the navigation policy refuses, would stop the first.
        guard !loadRequested else { return }
        loadRequested = true
        webView.load(URLRequest(url: ResourceServer.shellURL))
    }

    /// Finds the next (or previous) match, wrapping, ignoring case; selects and reveals it.
    func find(_ text: String, backwards: Bool) async -> Bool {
        let configuration = WKFindConfiguration()
        configuration.backwards = backwards
        configuration.caseSensitive = false
        configuration.wraps = true
        guard let result = try? await webView.find(text, configuration: configuration) else { return false }
        return result.matchFound
    }

    /// How many times `text` appears in the page, counted as WebKit's find (`find(_:backwards:)`)
    /// matches. WebKit's find reports only whether there is a match (`WKFindResult.matchFound`), so
    /// the page's rendered text is searched here by a script of the app's own, in the app's content
    /// world, apart from the page's script. `text` is handed over as an argument (data), never
    /// written into the script.
    ///
    /// The matching folds what WebKit's case-insensitive find was seen to fold (pinned by
    /// `countMatchesFollowsWebKitsMatching`): compatibility forms (ligatures, full-width letters),
    /// case, katakana as hiragana, curly quotes as straight ones and the soft hyphen away. Accents
    /// follow WebKit's rule: a search letter without one matches the letter with any; a search
    /// letter with one matches only that. ß, æ and œ are treated the same way, as "ss", "ae" and
    /// "oe" carrying a mark (the combining grapheme joiner, U+034F), so "strasse" finds "Straße"
    /// but "straße" does not find "strasse", as in WebKit. Matches do not overlap.
    func countMatches(_ text: String) async -> Int {
        guard !text.isEmpty else { return 0 }
        let result = try? await webView.callAsyncJavaScript(
            Self.countScript, arguments: ["query": text], in: nil, contentWorld: .defaultClient)
        return (result as? NSNumber)?.intValue ?? 0
    }

    private static let countScript = """
        const fold = (s) => s.replace(/\\u00AD/g, '')
            .replace(/[\\u2018\\u2019\\u201A\\u201B]/g, "'")
            .replace(/[\\u201C\\u201D\\u201E\\u201F]/g, '"')
            .normalize('NFKD').toLowerCase().normalize('NFKD')
            .replace(/ß/g, 's\\u034Fs\\u034F').replace(/æ/g, 'a\\u034Fe\\u034F').replace(/œ/g, 'o\\u034Fe\\u034F')
            .replace(/ς/g, 'σ')
            .replace(/ø/g, 'o\\u0338').replace(/ł/g, 'l\\u0337').replace(/đ/g, 'd\\u0335').replace(/ħ/g, 'h\\u0335')
            .replace(/[\\u3041-\\u30FF][\\u3099\\u309A]/g, (pair) => pair.normalize('NFC'))
            .replace(/[\\u30A1-\\u30F6]/g, (c) => String.fromCharCode(c.charCodeAt(0) - 0x60));
        const marks = /\\p{M}/gu;
        const isMark = (c) => /\\p{M}/u.test(c);
        const target = fold(String(query));
        const source = fold(document.body ? document.body.innerText : '');
        if (!target) return 0;
        let count = 0;
        if (![...target].some(isMark)) {
            const bare = source.replace(marks, '');
            for (let at = bare.indexOf(target); at !== -1; at = bare.indexOf(target, at + target.length)) count++;
            return count;
        }
        // Letters, each with the accents after it.
        const split = (s) => {
            const letters = [];
            for (const c of s) {
                if (isMark(c) && letters.length) letters[letters.length - 1].marks += c;
                else letters.push({ base: c, marks: '' });
            }
            return letters;
        };
        const text = split(source);
        const wanted = split(target);
        for (let i = 0; i + wanted.length <= text.length;) {
            const matches = wanted.every((w, j) =>
                w.base === text[i + j].base && (!w.marks || w.marks === text[i + j].marks));
            if (matches) { count++; i += wanted.length; } else { i++; }
        }
        return count;
        """

    /// Scrolls the page so the selection is in the middle of the view (Jump to Selection). False
    /// when nothing is selected.
    func revealSelection() async -> Bool {
        let script = """
            const selection = window.getSelection();
            if (!selection || selection.rangeCount === 0) return false;
            const rect = selection.getRangeAt(0).getBoundingClientRect();
            window.scrollTo({ left: window.scrollX,
                top: window.scrollY + (rect.top + rect.bottom) / 2 - window.innerHeight / 2, behavior: 'instant' });
            return true;
            """
        let result = try? await webView.callAsyncJavaScript(script, contentWorld: .defaultClient)
        return result as? Bool ?? false
    }

    /// The text selected in the page, or "" when nothing is. WebKit offers no public way to read
    /// the selection, so it is read in the app's own content world, apart from the page's script.
    func selectedText() async -> String {
        let result = try? await webView.callAsyncJavaScript(
            "return String(window.getSelection() || '')", contentWorld: .defaultClient)
        return result as? String ?? ""
    }

    /// Scrolls to the top of the document, or to its bottom.
    func scrollToEdge(bottom: Bool) {
        call("window.scrollTo({ left: 0, top: bottom ? document.documentElement.scrollHeight : 0, behavior: 'instant' })",
             ["bottom": bottom])
    }

    /// Returns once the page has drawn what it was sent before this call: the theme stylesheet
    /// has loaded (or failed) and two frames have passed. Calls reach the page in the order made,
    /// so this waits behind every earlier call. Gives up after a second, and at once if the page
    /// has gone, so a stalled page never keeps its window blank.
    func waitUntilDrawn() async {
        let script = """
            const link = document.getElementById('mdp-theme');
            const loaded = (link && link.getAttribute('href') && !link.sheet)
                ? new Promise((resolve) => {
                    link.addEventListener('load', resolve, { once: true });
                    link.addEventListener('error', resolve, { once: true });
                })
                : Promise.resolve();
            const drawn = loaded.then(() => new Promise((resolve) => {
                requestAnimationFrame(() => requestAnimationFrame(resolve));
            }));
            await Promise.race([drawn, new Promise((resolve) => setTimeout(resolve, 1000))]);
            """
        _ = try? await webView.callAsyncJavaScript(script, contentWorld: .page)
    }

    /// Runs `script` as the body of an async function in the page.
    func evaluateForTesting(_ script: String) async throws -> Any? {
        try await webView.callAsyncJavaScript(script, contentWorld: .page)
    }

    // MARK: PageSink

    public func apply(_ patch: PagePatch) {
        call("mdp.apply(patch)", ["patch": [
            "keep": patch.keep,
            "remove": patch.remove,
            "insert": patch.insert,
            "lines": patch.lines,
            "firstTasks": patch.firstTasks,
            "firstHeadings": patch.firstHeadings,
            "revision": patch.revision,
        ] as [String: Any]])
    }

    public func setChecked(task: Int, _ isChecked: Bool) {
        call("mdp.setChecked(task, checked)", ["task": task, "checked": isChecked])
    }

    public func scroll(to position: SavedPosition) {
        guard position.offset.isFinite else { return }
        call("mdp.scrollTo(position)", ["position": ["line": position.line, "offset": position.offset] as [String: Any]])
    }

    public func scrollToHeading(_ index: Int) {
        call("mdp.scrollToHeading(index)", ["index": index])
    }

    public func setTheme(id: String, revision: String) {
        call("mdp.setTheme(id, revision)", ["id": id, "revision": revision])
    }

    public func showNotice(_ text: String) {
        call("mdp.notice(text)", ["text": text])
    }

    public func setRemoteImageNotice(count: Int) {
        call("mdp.setRemoteImageNotice(count)", ["count": count])
    }

    // MARK: Calls

    private func call(_ body: String, _ arguments: [String: Any]) {
        guard isReady else {
            queued.append((body, arguments))
            return
        }
        // The completion-handler form sends at once, so calls reach the page in the order made.
        webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { result in
            if case .failure(let error) = result {
                Self.log.error("Page call failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    fileprivate func receive(_ message: WKScriptMessage) {
        // Only the shell itself may talk to the app.
        guard message.frameInfo.isMainFrame,
              message.frameInfo.securityOrigin.protocol == ResourceServer.scheme
        else { return }
        if let fields = message.body as? [String: Any] {
            switch fields["type"] as? String {
            case "link":
                if let href = fields["href"] as? String { onLink?(href) }
                return
            case "contextLink":
                contextLink = fields["href"] as? String
                return
            default:
                break
            }
        }
        guard let decoded = PageMessage(body: message.body) else {
            Self.log.error("Malformed page message ignored")
            return
        }
        if decoded == .ready {
            guard !isReady else { return }
            isReady = true
            let pending = queued
            queued = []
            for call in pending { self.call(call.body, call.arguments) }
        }
        onMessage?(decoded)
    }

    // MARK: Context menu

    /// Trims the menu WebKit built, then aims Open Link and Copy Link at this page, so they act on
    /// the link's `href` as written and go through the app's link rules, as a click does. WebKit's
    /// own actions would use the `href` resolved against the shell's address
    /// (`mdpreview-app://doc/…`), which loses what it said (`../x.md`, `#x`), and Copy Link would
    /// put that address on the clipboard.
    ///
    /// The two items are greyed out when the page reported no link under the click. WebKit's menu
    /// does not enable items automatically, so this is set here rather than by validation. The page
    /// reports the link from its `contextmenu` handler, before WebKit asks for the menu, and both
    /// messages come over the same connection from the web content process, in order.
    func prepareContextMenu(_ menu: NSMenu) {
        Self.trimContextMenu(menu)
        for item in menu.items {
            switch item.identifier {
            case Self.openLinkItem:
                item.target = self
                item.action = #selector(openContextLink(_:))
                item.isEnabled = contextLink != nil
            case Self.copyLinkItem:
                item.target = self
                item.action = #selector(copyContextLink(_:))
                item.isEnabled = contextLink != nil
            default:
                break
            }
        }
    }

    @objc private func openContextLink(_ sender: Any?) {
        if let contextLink { onLink?(contextLink) }
    }

    @objc private func copyContextLink(_ sender: Any?) {
        if let contextLink { onCopyLink?(contextLink) }
    }

    /// Keeps only the items in `keptMenuItems`, in their order, and the separators between them.
    /// A menu for a link (one with Open Link or Copy Link) also loses Share: WebKit would share the
    /// link's address resolved against the shell (`mdpreview-app://doc/…`) for a relative or `#` link.
    static func trimContextMenu(_ menu: NSMenu) {
        let isForLink = menu.items.contains { $0.identifier == openLinkItem || $0.identifier == copyLinkItem }
        for item in menu.items where !item.isSeparatorItem {
            if let id = item.identifier, keptMenuItems.contains(id), !(isForLink && id == shareItem) { continue }
            menu.removeItem(item)
        }
        var previousWasSeparator = true
        for item in menu.items {
            if item.isSeparatorItem && previousWasSeparator { menu.removeItem(item) } else { previousWasSeparator = item.isSeparatorItem }
        }
        if let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
    }
}

// MARK: Navigation

extension DocumentPage: WKNavigationDelegate, WKUIDelegate {
    public func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        if !hasStartedLoading, navigationAction.targetFrame?.isMainFrame == true,
           navigationAction.request.url == ResourceServer.shellURL
        {
            hasStartedLoading = true
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
        // The page script reports link clicks itself, with the raw href, and prevents their
        // navigation; a link activation that still arrives here is passed on as WebKit resolved it.
        if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
            onLink?(url.absoluteString)
        }
    }

    public func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        nil
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Self.log.error("The page's web content process ended")
        onTerminate?()
    }
}

/// Forwards script messages to a page it does not keep alive.
private final class MessageRelay: NSObject, WKScriptMessageHandler {
    private weak var page: DocumentPage?

    init(page: DocumentPage) {
        self.page = page
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated { page?.receive(message) }
    }
}

/// Prepares the context menu WebKit builds before it opens, and leaves Jump to Selection to the
/// window controller.
private final class PageWebView: WKWebView {
    weak var page: DocumentPage?

    /// WKWebView answers `centerSelectionInVisibleArea:` itself, but validates it through its web
    /// content process, so the item is disabled until that answer arrives and a first Command-J
    /// can be lost. Not answering it here lets the action travel on to the window controller,
    /// which reveals the selection with a script of its own.
    override func responds(to selector: Selector!) -> Bool {
        selector == #selector(NSResponder.centerSelectionInVisibleArea(_:)) ? false : super.responds(to: selector)
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        if let page {
            page.prepareContextMenu(menu)
        } else {
            DocumentPage.trimContextMenu(menu)
        }
    }
}
