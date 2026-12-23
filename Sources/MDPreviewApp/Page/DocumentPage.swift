import AppKit
import Foundation
import MDPreviewCore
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
            var byPage = false
            if let raw = fields["byPage"] {
                guard let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
                byPage = number.boolValue
            }
            self = .scroll(position: SavedPosition(line: line, offset: offset), heading: heading, byPage: byPage)
        case "loadRemoteImages":
            self = .loadRemoteImages
        case "hover":
            // null when there is no link to show. Any length is passed on: `LinkStatus` shows a
            // fixed text for one over `LinkLimit.maximumLength`.
            switch fields["href"] {
            case is NSNull:
                self = .hover(nil)
            case let href as String:
                self = .hover(href)
            default:
                return nil
            }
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
/// script reports `ready`. The page sends back the messages `PageMessage` describes (among them the
/// raw `href` of the link under the pointer, for the window's link status), plus the raw `href` of a
/// clicked link, which goes to `onLink`, and of the link under a secondary click, which the context
/// menu's Open Link and Copy Link act on. Nothing else may load: the shell is loaded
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
    /// Called after new content is sent to the page (`apply(_:)`), once it is ready.
    var onApply: (() -> Void)?
    /// Called when the page threw on a patch, so it no longer shows what its session thinks it does
    /// and every later patch and click would go wrong: it must be recreated.
    var onRefusePatch: (() -> Void)?
    /// The Markdown files dropped on the page (`DropPolicy.filesToOpen(on:)`), to be opened as
    /// documents. A drop of anything else never gets here, nor to WebKit.
    var onDropFiles: (([URL]) -> Void)?
    /// Judges each drag over the page once (`PageWebView`).
    let drops = DropEvaluator()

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
    private let announce: @MainActor (String) -> Void
    /// The remote-image count last announced; 0 while the bar is hidden.
    private var announcedRemoteImages = 0
    /// Whether the page script has reported ready; calls made before are queued.
    private(set) var isReady = false
    private var loadRequested = false
    private var hasStartedLoading = false
    private var queued: [(body: String, arguments: [String: Any], onException: (@MainActor () -> Void)?)] = []

    /// `announce` asks VoiceOver to speak a notice or the remote-images bar's words
    /// (`liveAnnounce` in the app; a recorder in tests, so no test reaches the real accessibility
    /// system).
    init(server: ResourceServer, announce: @escaping @MainActor (String) -> Void) {
        self.announce = announce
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
        // Pinch and smart zoom (a two-finger double-tap) magnify the page, as in Safari: WebKit
        // scales the view without reflowing it, between 1x and 3x for a gesture. Off by default
        // (`allowsMagnification`, `WKWebView.h`). Each window keeps its own magnification and
        // nothing saves it; Actual Size and printing reset it (`DocumentWindowController`).
        view.allowsMagnification = true
        // WebKit registers its own types (text, HTML, URLs, file names and more); the page answers
        // every drag itself (`PageWebView`), and file URLs are the only thing it takes.
        view.registerForDraggedTypes([.fileURL])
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

    /// What one count did in the page, for the status beside the Find field and for tests.
    struct MatchCountReport: Equatable {
        /// The number of matches, at most `FindStatus.countLimit + 1` (counting stops there); nil
        /// when it is not known: abandoned, over its work budget, or the document is too large.
        var count: Int?
        /// Steps taken: characters folded, characters scanned and letters compared.
        var work: Int
        /// The length of the document's text as read for this count (0 when it was not read).
        var textLength = 0
        /// A newer count started (or counting was released), so this one stopped at its next pause.
        var abandoned = false
        /// The count stopped at `countBudget(forLength:)` steps.
        var exceededBudget = false
        /// The document's text is longer than `countSizeLimit`, so it was not counted.
        var tooLarge = false
        /// The page's text was folded afresh for this count (it had changed, or was never folded).
        var foldedText = false
    }

    /// The most steps a count may take over `length` characters of text, folding included: a few
    /// passes over the text and a million steps for checking the hits, whatever the search.
    nonisolated static func countBudget(forLength length: Int) -> Int {
        budgetPerCharacter * length + budgetBase
    }

    private nonisolated static let budgetPerCharacter = 8
    private nonisolated static let budgetBase = 1_000_000

    /// Documents whose text is longer than this many characters are not counted at all (the
    /// status beside the Find field stays empty; Find itself still works). Folding holds several
    /// copies of the text at once (as read, normalised, folded and without accents) and an entry
    /// for each accented letter, so a very large document would cost many times its size in the
    /// page's memory, kept for as long as the search is. Tests lower it.
    var countSizeLimit = 1_000_000

    /// How often (in characters folded, or hits checked) a count pauses, letting a newer count or
    /// a release stop it. Tests lower it.
    var countChunk = 65_536

    /// How many times `text` appears in the document, counted as WebKit's find (`find(_:backwards:)`)
    /// matches; at most `FindStatus.countLimit + 1`. Nil when it is not known: the page is not
    /// ready, the script failed, a newer count replaced this one, it ran out of its budget, or the
    /// document is too large to count.
    func countMatches(_ text: String) async -> Int? {
        await countReport(text)?.count
    }

    /// Counts `text` in the document and says what that took; nil when the page is not ready or
    /// the script failed.
    ///
    /// WebKit's find reports only whether there is a match (`WKFindResult.matchFound`), so the
    /// document's rendered text is searched by a script of the app's own, in the app's content
    /// world, apart from the page's script. `text` is handed over as an argument (data), never
    /// written into the script.
    ///
    /// The text is the document's own content element (`#doc`) only: its `innerText`, in which one
    /// block or table cell never runs into the next, as in WebKit's find, and the text of collapsed
    /// `<details>`, which WebKit's find searches and opens. The app's notice and remote-images bar
    /// draw their text as generated content, which WebKit's find does not search either.
    ///
    /// The matching folds what WebKit's case-insensitive find was seen to fold (pinned by
    /// `countMatchesFollowsWebKitsMatching`): compatibility forms (ligatures, full-width letters),
    /// case, katakana as hiragana, curly quotes as straight ones and the soft hyphen away. Accents
    /// follow WebKit's rule: a search letter without one matches the letter with any; a search
    /// letter with one matches only that. ß, æ and œ are treated the same way, as "ss", "ae" and
    /// "oe" carrying a mark (the combining grapheme joiner, U+034F), so "strasse" finds "Straße"
    /// but "straße" does not find "strasse", as in WebKit. Matches do not overlap.
    ///
    /// Cost. A document longer than `countSizeLimit` characters is measured (its text read once)
    /// and not counted. Otherwise the folded text is kept in the page and folded again only after
    /// the page changes (a mutation observer marks it stale; a fold that overlapped a change is
    /// done again), one pass in chunks of `countChunk` characters. Each count then searches the
    /// accent-free text with `indexOf` and checks the accent rule only at the hits. It stops one
    /// match past `FindStatus.countLimit`, and gives up (unknown) after `countBudget(forLength:)`
    /// steps, folding included, so the worst case, a 1,000-letter accented search whose bare
    /// letters match everywhere, costs about eight passes over at most a million characters. At
    /// every pause it stops if a newer count has started or counting was released.
    func countReport(_ text: String) async -> MatchCountReport? {
        guard isReady else { return nil }
        guard !text.isEmpty else { return MatchCountReport(count: 0, work: 0) }
        countGeneration += 1
        let result = try? await webView.callAsyncJavaScript(
            Self.countScript,
            arguments: ["query": text, "generation": countGeneration, "limit": FindStatus.countLimit,
                        "chunk": max(countChunk, 1), "sizeLimit": countSizeLimit,
                        "budgetPerCharacter": Self.budgetPerCharacter, "budgetBase": Self.budgetBase],
            in: nil, contentWorld: .defaultClient)
        guard let fields = result as? [String: Any], let work = (fields["work"] as? NSNumber)?.intValue else { return nil }
        let flag = { (name: String) in (fields[name] as? Bool) ?? false }
        let unknown = flag("abandoned") || flag("exceeded") || flag("tooLarge")
        return MatchCountReport(
            count: unknown ? nil : (fields["count"] as? NSNumber)?.intValue, work: work,
            textLength: (fields["length"] as? NSNumber)?.intValue ?? 0, abandoned: flag("abandoned"),
            exceededBudget: flag("exceeded"), tooLarge: flag("tooLarge"), foldedText: flag("folded"))
    }

    /// Drops the folded text the page keeps for counting, and stops any count still running there
    /// at its next pause. Called when the search is cleared and when the page is retired.
    func releaseCount() async {
        guard isReady else { return }
        countGeneration += 1
        _ = try? await webView.callAsyncJavaScript(
            """
            const state = globalThis.mdpFindState;
            if (state) {
                state.latest = generation;
                state.releases = (state.releases || 0) + 1;
                state.text = null;
                state.stale = true;
                if (state.observer) { state.observer.disconnect(); state.observer = null; }
            }
            """, arguments: ["generation": countGeneration], in: nil, contentWorld: .defaultClient)
    }

    /// The size of what the page keeps for counting: the folded text's length plus its accent
    /// entries; 0 when nothing is kept.
    func countCacheSizeForTesting() async -> Int {
        let result = try? await evaluateInCountWorldForTesting("""
            const text = globalThis.mdpFindState && globalThis.mdpFindState.text;
            return text ? text.bare.length + text.marks.size : 0;
            """)
        return (result as? NSNumber)?.intValue ?? 0
    }

    /// Runs `script` as the body of an async function in the counting script's content world.
    @discardableResult
    func evaluateInCountWorldForTesting(_ script: String) async throws -> Any? {
        try await webView.callAsyncJavaScript(script, contentWorld: .defaultClient)
    }

    private var countGeneration = 0

    private static let countScript = """
        const state = globalThis.mdpFindState || (globalThis.mdpFindState = { latest: 0, text: null, stale: true });
        if (!state.releases) state.releases = 0;
        const hooks = state.hooks || null;
        if (hooks) hooks.arrivals += 1;
        const docElement = document.getElementById('doc');
        if (!state.observer && docElement) {
            state.observer = new MutationObserver(() => { state.stale = true; });
            state.observer.observe(docElement, { subtree: true, childList: true, characterData: true, attributes: true });
            state.stale = true;
        }
        state.latest = generation;
        const superseded = () => state.latest !== generation;
        const pause = async () => {
            if (hooks) hooks.pauses += 1;
            await (hooks && hooks.gate ? hooks.gate : new Promise((resolve) => setTimeout(resolve, 0)));
        };
        const isMark = (c) => /\\p{M}/u.test(c);
        const fold = (s) => s.replace(/\\u00AD/g, '')
            .replace(/[\\u2018\\u2019\\u201A\\u201B]/g, "'")
            .replace(/[\\u201C\\u201D\\u201E\\u201F]/g, '"')
            .normalize('NFKD').toLowerCase().normalize('NFKD')
            .replace(/ß/g, 's\\u034Fs\\u034F').replace(/æ/g, 'a\\u034Fe\\u034F').replace(/œ/g, 'o\\u034Fe\\u034F')
            .replace(/ς/g, 'σ')
            .replace(/ø/g, 'o\\u0338').replace(/ł/g, 'l\\u0337').replace(/đ/g, 'd\\u0335').replace(/ħ/g, 'h\\u0335')
            .replace(/[\\u3041-\\u30FF][\\u3099\\u309A]/g, (pair) => pair.normalize('NFC'))
            .replace(/[\\u30A1-\\u30F6]/g, (c) => String.fromCharCode(c.charCodeAt(0) - 0x60));
        // A folded piece without its accents, and the accents by the position of their letter.
        const strip = (folded, offset, marks) => {
            if (!/\\p{M}/u.test(folded)) return folded;
            let bare = '';
            let base = -1;
            for (const c of folded) {
                if (isMark(c)) {
                    if (base >= 0) marks.set(offset + base, (marks.get(offset + base) || '') + c);
                } else {
                    base = bare.length;
                    bare += c;
                }
            }
            return bare;
        };
        // Text of a collapsed <details>, which innerText leaves out: blocks and cells kept apart,
        // and white space outside <pre> collapsed across the whole subtree, as it is shown.
        const blocks = new Set(['P', 'DIV', 'LI', 'UL', 'OL', 'DL', 'DT', 'DD', 'PRE', 'BLOCKQUOTE', 'TABLE',
            'THEAD', 'TBODY', 'TFOOT', 'TR', 'DETAILS', 'SUMMARY', 'HR', 'SECTION', 'FIGURE',
            'H1', 'H2', 'H3', 'H4', 'H5', 'H6']);
        const space = '\\uE000';
        const plain = (node, pre) => {
            if (node.nodeType === Node.TEXT_NODE) return pre ? node.data : node.data.replace(/\\s+/g, space);
            if (node.nodeType !== Node.ELEMENT_NODE || node.hasAttribute('hidden')) return '';
            if (node.nodeName === 'BR') return '\\n';
            const inner = Array.from(node.childNodes, (child) => plain(child, pre || node.nodeName === 'PRE')).join('');
            if (node.nodeName === 'TD' || node.nodeName === 'TH') return inner + '\\t';
            return blocks.has(node.nodeName) ? '\\n' + inner + '\\n' : inner;
        };
        const collapse = (text) => text.replace(/\\uE000*([\\n\\t])\\uE000*/g, '$1').replace(/\\uE000+/g, ' ');
        const pageText = () => {
            if (!docElement) return '';
            const closed = Array.from(docElement.querySelectorAll('details:not([open])'))
                .filter((d) => !(d.parentElement && d.parentElement.closest('details:not([open])')));
            const hidden = closed.map((d) => collapse(Array.from(d.childNodes)
                .filter((n) => n.nodeName !== 'SUMMARY').map((n) => plain(n, false)).join('')));
            return [docElement.innerText].concat(hidden).join('\\n');
        };
        let work = 0;
        let folded = false;
        let length = 0;
        // Folds `raw` in pieces of at most `chunk` characters (never splitting a letter from its
        // accents), pausing between pieces.
        const released = new Error('released');
        const build = async (raw, token) => {
            const parts = [];
            const marks = new Map();
            let offset = 0;
            for (let start = 0; start < raw.length;) {
                let end = Math.min(raw.length, start + chunk);
                while (end < raw.length && (isMark(raw[end]) || /[\\uDC00-\\uDFFF]/.test(raw[end]))) end += 1;
                if (hooks && hooks.failFold) {
                    hooks.failFold = false;
                    throw new Error('fold failed (test)');
                }
                const bare = strip(fold(raw.slice(start, end)), offset, marks);
                parts.push(bare);
                offset += bare.length;
                work += end - start;
                start = end;
                if (start < raw.length) {
                    await pause();
                    // Counting was released (the search cleared, the window closing): stop here.
                    if (state.releases !== token) throw released;
                }
            }
            return { bare: parts.join(''), marks, length: raw.length };
        };
        // A document already measured as too large, and unchanged since, is not read again.
        if (!state.stale && !state.text && state.tooLarge > sizeLimit) {
            return { tooLarge: true, work, length: state.tooLarge };
        }
        // Folds again until a fold finishes with no change since it began.
        while (state.stale || !state.text) {
            if (superseded()) return { abandoned: true, work, length };
            if (!state.building) {
                state.stale = false;
                state.text = null;
                const raw = pageText();
                length = raw.length;
                if (length > sizeLimit) {
                    state.tooLarge = length;
                    return { tooLarge: true, work, length };
                }
                state.tooLarge = 0;
                folded = true;
                const token = state.releases;
                state.building = build(raw, token)
                    // Kept only if counting was not released while the fold ran.
                    .then((text) => { if (state.releases === token) state.text = text; })
                    .catch((error) => {
                        state.text = null;
                        state.stale = true;
                        if (error !== released) throw error;
                    })
                    .finally(() => {
                        state.building = null;
                        if (hooks) hooks.settled += 1;
                    });
            }
            await state.building;
        }
        if (superseded()) return { abandoned: true, work, length };
        const { bare, marks } = state.text;
        length = state.text.length;
        if (length > sizeLimit) {
            state.text = null;
            state.stale = true;
            return { tooLarge: true, work, length };
        }
        const wantedMarks = new Map();
        const wanted = strip(fold(String(query)), 0, wantedMarks);
        if (!wanted) return { count: 0, work, folded, length };
        const checks = Array.from(wantedMarks.entries());
        const budget = budgetPerCharacter * bare.length + budgetBase;
        let count = 0;
        let from = 0;
        let hits = 0;
        for (;;) {
            const at = bare.indexOf(wanted, from);
            if (at === -1) {
                work += bare.length - from;
                break;
            }
            work += (at - from) + wanted.length;
            let accepted = true;
            for (const [index, accents] of checks) {
                work += 1;
                if (marks.get(at + index) !== accents) { accepted = false; break; }
            }
            if (accepted) {
                count += 1;
                if (count > limit) break;
                from = at + wanted.length;
            } else {
                from = at + 1;
            }
            if (work > budget) return { exceeded: true, work, folded, length };
            hits += 1;
            if (hits % chunk === 0) {
                await pause();
                if (superseded()) return { abandoned: true, work, folded, length };
            }
        }
        return { count, work, folded, length };
        """

    /// Scrolls the page so the selection is in the middle of the view (Jump to Selection). False
    /// when nothing is selected, a caret included.
    func revealSelection() async -> Bool {
        let script = """
            const selection = window.getSelection();
            if (!selection || selection.rangeCount === 0 || selection.isCollapsed) return false;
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
    public func scrollToEdge(bottom: Bool) {
        call("mdp.scrollToEdge(bottom)", ["bottom": bottom])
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
        ] as [String: Any]], onException: { [weak self] in self?.onRefusePatch?() })
        if isReady { onApply?() }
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

    /// Shows `text` as a notice and announces it. The notice is not a live region (its words are
    /// generated content, which a live region might or might not notice), so the announcement is
    /// made once here, in the same neutralised words.
    public func showNotice(_ text: String) {
        let shown = String(String.UnicodeScalarView(text.unicodeScalars.filter { !ControlCharacters.contains($0) }))
        announce(shown)
        call("mdp.notice(text)", ["text": shown])
    }

    /// Shows or hides the remote-images bar. Its words are announced when it appears or its count
    /// changes, never for the same count again (each render sends the count).
    /// Tells the page the app hid the link status for a reason of its own (the window stopped being
    /// key, a menu opened), so the page forgets the link it last reported and reports the same link
    /// again when it is next pointed at or focused.
    func forgetLinkStatus() {
        call("mdp.forgetLinkStatus()", [:])
    }

    public func setRemoteImageNotice(count: Int) {
        let shown = max(count, 0)
        if shown > 0, shown != announcedRemoteImages { announce(Self.remoteImageText(count: shown)) }
        announcedRemoteImages = shown
        call("mdp.setRemoteImageNotice(count)", ["count": count])
    }

    /// The remote-images bar's words, as `page.js` shows them (`setRemoteImageNotice`); the
    /// announcement uses these, and `theBarsAreAnnouncedOncePerChange` checks the two agree.
    nonisolated static func remoteImageText(count: Int) -> String {
        count == 1
            ? "This document has 1 remote image. Loading it tells its host you opened the document."
            : "This document has \(count) remote images. Loading them tells their hosts you opened the document."
    }

    /// Asks VoiceOver (or another assistive app) to speak `text`: an announcement request posted
    /// for the application element, with the text and a medium priority, so it is spoken without
    /// cutting off what is being read (`NSAccessibilityAnnouncementRequestedNotification`,
    /// `NSAccessibilityAnnouncementKey`, `NSAccessibilityPriorityKey`, `NSAccessibilityConstants.h`).
    static let liveAnnounce: @MainActor (String) -> Void = { text in
        NSAccessibility.post(
            element: NSApplication.shared, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    // MARK: Calls

    /// `onException` is called if the script throws, but not for other failures (the web content
    /// process ending is reported by `onTerminate`).
    private func call(_ body: String, _ arguments: [String: Any], onException: (@MainActor () -> Void)? = nil) {
        guard isReady else {
            queued.append((body, arguments, onException))
            return
        }
        // The completion-handler form sends at once, so calls reach the page in the order made.
        webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { result in
            if case .failure(let error) = result {
                Self.log.error("Page call failed: \(String(describing: error), privacy: .public)")
                if (error as? WKError)?.code == .javaScriptExceptionOccurred { onException?() }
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
            for call in pending { self.call(call.body, call.arguments, onException: call.onException) }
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

/// Prepares the context menu WebKit builds before it opens, leaves Jump to Selection to the window
/// controller and Top and Bottom to the menu bar, and answers every drag dropped on the page itself.
private final class PageWebView: WKWebView {
    weak var page: DocumentPage?

    // MARK: Drops

    /// The web view is the drag destination for the whole page (its one subview registers for no
    /// types), and WKWebView implements the `NSDraggingDestination` methods (`NSDragging.h`) by
    /// handing the drag to WebKit, which would load a dropped file as a navigation or insert dropped
    /// text. None of these calls `super`, so WebKit never sees a drop: Markdown files are taken and
    /// opened as documents, and everything else is refused with no drop highlight. Dragging from the
    /// page (the source side, `NSDraggingSource`) is untouched.
    private func operation(for info: any NSDraggingInfo) -> NSDragOperation {
        page?.drops.judge(info).operation ?? []
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { operation(for: sender) }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { operation(for: sender) }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { page?.drops.forget() }
    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { !operation(for: sender).isEmpty }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let page, let files = page.drops.judge(sender).files, let open = page.onDropFiles else { return false }
        open(files)
        return true
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) { page?.drops.forget() }
    override func draggingEnded(_ sender: any NSDraggingInfo) { page?.drops.forget() }

    /// WKWebView answers `centerSelectionInVisibleArea:` itself, but validates it through its web
    /// content process, so the item is disabled until that answer arrives and a first Command-J
    /// can be lost. Not answering it here lets the action travel on to the window controller,
    /// which reveals the selection with a script of its own.
    override func responds(to selector: Selector!) -> Bool {
        selector == #selector(NSResponder.centerSelectionInVisibleArea(_:)) ? false : super.responds(to: selector)
    }

    /// Command-Up and Command-Down are Go ▸ Top and Bottom, which are jumps that Back returns from,
    /// so they are left to the menu bar. The window offers a key equivalent to its views before the
    /// menu bar (Apple's "Handling Key Events": "If no object in the view hierarchy handles the key
    /// equivalent, NSApp then sends performKeyEquivalent: to the menus in the menu bar"), and WebKit,
    /// while the page has the keyboard, takes every key equivalent for the page and says it handled
    /// it (`WebViewImpl::performKeyEquivalent`). These two are bound to `moveToBeginningOfDocument:`
    /// and `moveToEndOfDocument:`, which WebKit carries out itself by scrolling the page
    /// (`WebPage::performNonEditingBehaviorForSelector`), so the menu never saw them and no jump was
    /// recorded. While the menu item is dimmed (before the page has appeared), AppKit then sends the
    /// key to the page as a key press, and WebKit scrolls as before.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if FindField.caretCommand(for: event) != nil { return false }
        return super.performKeyEquivalent(with: event)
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
