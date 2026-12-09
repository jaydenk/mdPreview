import AppKit
import Foundation
import Testing

@testable import MDPreviewApp
@testable import MDPreviewCore

/// The Help document (Help ▸ mdPreview Help): bundled with the app, opened in mdPreview itself,
/// and kept honest against the real menu bar, so a menu change that the Help does not follow
/// fails here instead of leaving the Help stale.
@MainActor @Suite struct HelpDocumentTests {
    /// The package's resource bundle for the app library (SwiftPM names it after the package and
    /// the target); `Scripts/release.sh` looks for the Help inside it in the built app.
    static let resourceBundleName = "MDPreviewCore_MDPreviewApp.bundle"

    /// The bundled copy, as the app finds it.
    static func helpURL() throws -> URL { try #require(AppDelegate.bundledHelpURL) }
    static func helpText() throws -> String { try String(contentsOf: helpURL(), encoding: .utf8) }

    /// One row of a table under the Help's "Menus" heading: the menu (its `###` heading), the path
    /// to the item within it (`Find ▸ Find Next` is two steps) and the keys the Help gives.
    struct Row: Equatable, CustomStringConvertible {
        let menu: String
        let path: [String]
        let keys: String
        var description: String { "\(menu) ▸ \(path.joined(separator: " ▸ ")) [\(keys)]" }
    }

    /// The rows of every table between `## Menus` and the next `##` heading. The first column is
    /// the command, the second its keys (empty for none).
    static func menuRows(_ text: String) -> [Row] {
        var rows: [Row] = []
        var inMenus = false
        var menu: String?
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("## ") {
                inMenus = line == "## Menus"
                menu = nil
            } else if inMenus, line.hasPrefix("### ") {
                menu = String(line.dropFirst(4))
            } else if inMenus, let menu, line.hasPrefix("|") {
                let cells = tableCells(line)
                guard cells.count >= 2, cells[0] != "Command", !cells[0].allSatisfy({ "-: ".contains($0) })
                else { continue }
                rows.append(Row(menu: menu, path: cells[0].components(separatedBy: " ▸ "), keys: cells[1]))
            }
        }
        return rows
    }

    static func tableCells(_ line: String) -> [String] {
        var cells = line.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if cells.first == "" { cells.removeFirst() }
        if cells.last == "" { cells.removeLast() }
        return cells
    }

    /// The keys of a menu item as the Help writes them: modifiers in the Mac's order, then the key
    /// (letters in capitals, arrows as arrows, minus as the minus sign menus show).
    static func keys(of item: NSMenuItem) -> String {
        guard !item.keyEquivalent.isEmpty else { return "" }
        let mask = item.keyEquivalentModifierMask
        var text = ""
        if mask.contains(.control) { text += "⌃" }
        if mask.contains(.option) { text += "⌥" }
        if mask.contains(.shift) { text += "⇧" }
        if mask.contains(.command) { text += "⌘" }
        switch item.keyEquivalent {
        case String(UnicodeScalar(NSUpArrowFunctionKey)!): text += "↑"
        case String(UnicodeScalar(NSDownArrowFunctionKey)!): text += "↓"
        case "-": text += "−"
        default: text += item.keyEquivalent.uppercased()
        }
        return text
    }

    /// The menu bar as the app builds it, with the editor unnamed ("Open in Editor") and a stand-in
    /// for the document controller's Share item.
    static func menuBar() -> NSMenu {
        let share = NSMenuItem(title: "Share", action: nil, keyEquivalent: "")
        share.submenu = NSMenu(title: "Share")
        let themes = [Theme(id: "builtin:system", name: "System", appearance: .auto, isBuiltIn: true)]
        return MainMenu.build(themes: themes, selectedThemeID: "builtin:system", editorName: nil, shareItem: share)
    }

    /// Every item the Help must list: what the reader sees and can choose, by its path. Separators
    /// and hidden items are skipped, as are the theme choices (the themes installed vary); a
    /// submenu the app fills (Find, Speech, Theme) is listed through its items, and one the system
    /// fills (Services, Share) as itself.
    static func listedItems(in menu: NSMenu, path: [String] = []) -> [(path: [String], item: NSMenuItem)] {
        menu.items.flatMap { item -> [(path: [String], item: NSMenuItem)] in
            guard !item.isSeparatorItem, !item.isHidden, item.action != #selector(AppDelegate.chooseTheme(_:))
            else { return [] }
            if let submenu = item.submenu, !submenu.items.isEmpty {
                return listedItems(in: submenu, path: path + [item.title])
            }
            return [(path + [item.title], item)]
        }
    }

    /// Follows `path` from a top-level menu's items to an item, skipping hidden ones.
    static func item(at path: [String], in menu: NSMenu) -> NSMenuItem? {
        guard let first = path.first,
              let found = menu.items.first(where: { !$0.isHidden && !$0.isSeparatorItem && $0.title == first })
        else { return nil }
        if path.count == 1 { return found }
        return found.submenu.flatMap { item(at: Array(path.dropFirst()), in: $0) }
    }

    // MARK: - Honest against the menus

    /// Every command the Help names is in the menu it is listed under, with exactly the keys the
    /// Help gives (or none, when it gives none).
    @Test func everyCommandTheHelpNamesIsInItsMenuWithItsKeys() throws {
        let rows = Self.menuRows(try Self.helpText())
        #expect(rows.count > 40, "found \(rows.count) rows")
        let bar = Self.menuBar()
        for row in rows {
            guard let menu = bar.items.first(where: { $0.title == row.menu })?.submenu else {
                Issue.record("no menu called \(row.menu) for \(row)")
                continue
            }
            guard let item = Self.item(at: row.path, in: menu) else {
                Issue.record("\(row) is not in the menu bar")
                continue
            }
            #expect(Self.keys(of: item) == row.keys, "\(row): the menu has \(Self.keys(of: item))")
        }
    }

    /// Every command in the menus, and above all every one with keys, is in the Help with its keys.
    @Test func helpListsEveryMenuCommandWithAKey() throws {
        let rows = Self.menuRows(try Self.helpText())
        var keyed = 0
        for top in Self.menuBar().items {
            guard let menu = top.submenu else { continue }
            for (path, item) in Self.listedItems(in: menu) {
                let row = rows.first { $0.menu == top.title && $0.path == path }
                #expect(row != nil, "the Help does not list \(top.title) ▸ \(path.joined(separator: " ▸ "))")
                if !item.keyEquivalent.isEmpty {
                    keyed += 1
                    #expect(row?.keys == Self.keys(of: item), "\(path): the Help gives \(row?.keys ?? "nothing")")
                }
            }
        }
        #expect(keyed > 30)
    }

    /// Each menu's table follows the menu's own order, so the Help reads like the menu bar.
    @Test func helpListsEachMenuInTheMenusOrder() throws {
        let rows = Self.menuRows(try Self.helpText())
        let bar = Self.menuBar()
        #expect(Array(NSOrderedSet(array: rows.map(\.menu))) as? [String] == bar.items.map(\.title))
        for top in bar.items {
            guard let menu = top.submenu else { continue }
            let listed = Self.listedItems(in: menu).map(\.path)
            #expect(rows.filter { $0.menu == top.title }.map(\.path) == listed, "\(top.title)")
        }
    }

    // MARK: - What the document holds

    @Test func helpIsAustralianEnglish() throws {
        // Code (fenced blocks and spans) is left out: `--color` is the terminal tool's option.
        var prose = try Self.helpText()
        prose = prose.replacingOccurrences(of: "(?s)```.*?```", with: "", options: .regularExpression)
        prose = prose.replacingOccurrences(of: "`[^`\n]*`", with: "", options: .regularExpression)
        for word in ["customize", "customizing", "color", "colors", "colored", "license", "minimize", "behavior",
                     "favorite", "center", "centered", "organize", "recognize", "gray", "canceled", "dialog"]
        {
            let found = prose.range(of: "\\b\(word)\\b", options: [.regularExpression, .caseInsensitive])
            #expect(found == nil, "the Help says \(word)")
        }
        #expect(prose.contains("Customise Toolbar…"))
        #expect(prose.contains("colour"))
    }

    /// Nothing in the Help reaches outside it: no images (local or remote), no HTML, and every link
    /// either goes to a heading in the Help itself or to the project's page on GitHub.
    @Test func helpHasNoImagesOrHTMLAndLinksOnlyToItselfOrTheProject() throws {
        let url = try Self.helpURL()
        let document = MarkdownParser.parse(try Data(contentsOf: url))
        let anchors = Set(document.headings.map(\.anchor))
        var anchorLinks = 0
        var webLinks = 0
        func visit(_ inlines: [Inline]) {
            for inline in inlines {
                switch inline {
                case .html(let html): Issue.record("inline HTML: \(html)")
                case .image(let source, _, _): Issue.record("an image: \(source)")
                case .link(let destination, _, let content):
                    switch LinkTarget.classify(destination, relativeTo: url) {
                    case .anchor(let anchor):
                        anchorLinks += 1
                        #expect(anchors.contains(anchor), "no heading for #\(anchor)")
                    case .web(let web):
                        webLinks += 1
                        #expect(web.scheme == "https" && web.host == "github.com"
                            && web.path.hasPrefix("/jaydenk/mdPreview"), "\(web)")
                    default:
                        Issue.record("a link the Help should not have: \(destination)")
                    }
                    visit(content)
                case .emphasis(let content), .strong(let content), .strikethrough(let content):
                    visit(content)
                default:
                    break
                }
            }
        }
        func visit(_ blocks: [Block]) {
            for block in blocks {
                switch block.kind {
                case .html(let html): Issue.record("an HTML block: \(html)")
                case .heading(_, let content, _), .paragraph(let content), .tableCell(let content): visit(content)
                default: break
                }
                visit(block.children)
            }
        }
        visit(document.blocks)
        #expect(anchorLinks > 0)
        #expect(webLinks > 0)
    }

    /// The Help is also the sample document: it has a task list, which cannot be ticked because the
    /// Help lives inside the app, and it says so.
    @Test func helpHasATaskListAndSaysItCannotBeTicked() throws {
        let document = MarkdownParser.parse(try Data(contentsOf: try Self.helpURL()))
        #expect(document.tasks.count >= 2)
        #expect(document.tasks.contains { $0.isChecked } && document.tasks.contains { !$0.isChecked })
        #expect(try Self.helpText().contains("cannot be ticked"))
    }

    /// The terminal keys the Help lists are checked against `KeyHelp.entries` by the terminal
    /// tool's tests (`ArgumentsTests.helpDocumentListsEveryKey`), which can see that list.

    // MARK: - Where it lives

    /// The Help is in the app library's resource bundle, which the app carries in its Resources
    /// (`Scripts/release.sh` checks the built app for it at the path below).
    @Test func helpIsInTheLibrarysResourceBundle() throws {
        let url = try Self.helpURL()
        #expect(url.lastPathComponent == "mdPreview Help.md")
        #expect(url.deletingLastPathComponent().lastPathComponent == "Help")
        #expect(url.pathComponents.contains(Self.resourceBundleName))
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    /// Where the app carries the Help, Open Recent leaves it out and the live rule counts it as
    /// inside the app's bundle (which turns off ticking, restoration, Reveal in Finder and the editor).
    @Test func helpInsideTheAppIsNotRecent() {
        let app = URL(fileURLWithPath: "/Applications/mdPreview.app", isDirectory: true)
        let help = app.appending(path: "Contents/Resources/\(Self.resourceBundleName)/Contents/Resources/Help/mdPreview Help.md")
        #expect(!DocumentController.isRecent(help, appBundle: app))
        #expect(DocumentSession.Environment.isInsideAppBundle(
            Bundle.main.bundleURL.appending(path: "Contents/Resources/\(Self.resourceBundleName)/Contents/Resources/Help/mdPreview Help.md")))
    }

    /// Ticking a box in the Help is refused before anything is written: the boxes are drawn
    /// disabled, and a click that arrives anyway never reaches the toggler. The Help is judged by
    /// the same rule the app uses (`BundlePath.isInside`), against the resource bundle it is in,
    /// which in the app is inside the app's bundle. Nothing is ever written to the bundle.
    @Test func helpsTasksCannotBeTicked() throws {
        let url = try Self.helpURL()
        let components = url.pathComponents
        let index = try #require(components.firstIndex(of: Self.resourceBundleName))
        let resourceBundle = URL(fileURLWithPath: NSString.path(withComponents: Array(components[...index])))
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "mdpreview-help-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suiteName = "mdpreview.tests.help.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer {
            UserDefaults().removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: folder)
        }
        let toggles = Counter()
        let page = PatchRecorder()
        let session = DocumentSession(
            url: url, loaded: try DocumentLoader.load(url), page: page, settings: AppSettings(defaults: defaults),
            positions: PositionStore(fileURL: folder.appending(path: "positions.json")),
            highlights: HighlightCache(highlighter: Highlighter()), undoManager: UndoManager(),
            environment: DocumentSession.Environment(
                toggle: { _, _ throws(ToggleError) in
                    toggles.count += 1
                    throw ToggleError.notWritable
                },
                writeClipboard: { _ in }, open: { _ in },
                isInsideAppBundle: { BundlePath.isInside($0, bundle: resourceBundle) }))
        defer { session.stop() }
        let before = try Data(contentsOf: url)
        session.start()
        session.handle(.ready)
        let html = try #require(page.lastPatch).insert.joined()
        let boxes = html.matches(of: /<input type="checkbox"[^>]*>/).map { String($0.output) }
        #expect(boxes.count == session.document.tasks.count)
        for box in boxes { #expect(box.contains(" disabled"), "\(box)") }
        for task in session.document.tasks.indices {
            session.handle(.toggle(task: task, revision: page.lastPatch?.revision ?? 0))
        }
        #expect(toggles.count == 0)
        #expect(try Data(contentsOf: url) == before)
    }

    // MARK: - Opening it

    /// The Help is opened as a document in mdPreview itself, by the same path a file opened from
    /// Finder takes, whatever windows there are or are not.
    @Test func helpOpensWithNoWindowOpen() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let opened = URLRecorder()
        let delegate = AppDelegate(services: fixture.services, acknowledgementsURL: nil, documentWindows: { [] },
                                   openDocument: { opened.urls.append($0) }, presentOpenPanel: {})
        let item = NSMenuItem(title: "mdPreview Help", action: #selector(AppDelegate.openHelp(_:)), keyEquivalent: "")
        #expect(delegate.validateMenuItem(item))
        delegate.openHelp(nil)
        #expect(opened.urls == [try Self.helpURL()])
        #expect(delegate.helpDocumentURL == AppDelegate.bundledHelpURL)
    }

    /// Chosen while the Open panel is up, as it is when the app starts with nothing to open: the
    /// panel is non-modal (`NSDocumentController.h`), so the Help opens beside it, and the panel is
    /// neither asked for again nor used to open it.
    @Test func helpOpensWhileTheOpenPanelIsShowing() async throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let opened = URLRecorder()
        let panels = Counter()
        let delegate = AppDelegate(services: fixture.services, acknowledgementsURL: nil, documentWindows: { [] },
                                   openDocument: { opened.urls.append($0) }, presentOpenPanel: { panels.count += 1 })
        #expect(!delegate.applicationShouldOpenUntitledFile(NSApplication.shared))
        #expect(await eventually { panels.count == 1 })
        delegate.openHelp(nil)
        #expect(opened.urls == [try Self.helpURL()])
        #expect(panels.count == 1)
    }

    /// Without a bundled Help (it is missing from the build) the item is greyed out and does nothing.
    @Test func helpIsDisabledWhenItIsNotBundled() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let opened = URLRecorder()
        let item = NSMenuItem(title: "mdPreview Help", action: #selector(AppDelegate.openHelp(_:)), keyEquivalent: "")
        for url in [nil, fixture.folder.appending(path: "missing.md")] {
            let delegate = AppDelegate(services: fixture.services, acknowledgementsURL: nil, helpDocumentURL: url,
                                       documentWindows: { [] }, openDocument: { opened.urls.append($0) },
                                       presentOpenPanel: {})
            #expect(!delegate.validateMenuItem(item))
            if url == nil { delegate.openHelp(nil) }
        }
        #expect(opened.urls.isEmpty)
    }

    /// Acknowledgements opens the notices the same way.
    @Test func acknowledgementsOpenAsADocument() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let opened = URLRecorder()
        let delegate = AppDelegate(services: fixture.services, acknowledgementsURL: fixture.file,
                                   documentWindows: { [] }, openDocument: { opened.urls.append($0) },
                                   presentOpenPanel: {})
        delegate.showAcknowledgements(nil)
        #expect(opened.urls == [fixture.file])
    }
}

/// What a test's stand-in opener was asked to open.
@MainActor final class URLRecorder {
    var urls: [URL] = []
}

@MainActor final class Counter {
    var count = 0
}

/// Keeps the last patch a session sent its page.
@MainActor private final class PatchRecorder: PageSink {
    private(set) var lastPatch: PagePatch?
    func apply(_ patch: PagePatch) { lastPatch = patch }
    func setChecked(task: Int, _ isChecked: Bool) {}
    func scroll(to position: SavedPosition) {}
    func scrollToHeading(_ index: Int) {}
    func scrollToEdge(bottom: Bool) {}
    func setTheme(id: String, revision: String) {}
    func showNotice(_ text: String) {}
    func setRemoteImageNotice(count: Int) {}
}

// MARK: - The Help and other bundled documents in a window

extension MenuCommandTests {
    /// A document inside the app's bundle (the Help, the notices) is not reopened at the next
    /// launch: the bundle may have moved or been replaced by then (an update), and a restored
    /// window could show a copy from the old app. Choosing it again opens the current one.
    @Test func documentsInsideTheAppBundleAreNotRestored() throws {
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        let ordinary = try fixture.makeController()
        defer { ordinary.stop() }
        #expect(ordinary.window?.isRestorable == true)
        fixture.insideAppBundle = true
        let bundled = try fixture.makeController()
        defer { bundled.stop() }
        #expect(bundled.window?.isRestorable == false)
    }

    /// For a document inside the app's bundle, Reveal in Finder (which would open a Finder window
    /// inside the app) and Open in Editor (an editor must not change a file in a signed app) are
    /// greyed out, in the menu and the toolbar. Copy Path still copies its path (for `mdpreview`,
    /// say), and Share still offers the file, which is only ever copied.
    @Test func revealAndEditorAreDisabledForDocumentsInsideTheAppBundle() throws {
        let apps = try FakeApps()
        defer { apps.cleanUp() }
        let fixture = try WindowFixture()
        defer { fixture.cleanUp() }
        fixture.services.settings.editorURL = try apps.app("TextMate", id: "com.example.textmate")
        let reveal = NSMenuItem(title: "Reveal in Finder",
                                action: #selector(DocumentWindowController.revealInFinder(_:)), keyEquivalent: "")
        let editor = NSMenuItem(title: "Open in Editor",
                                action: #selector(DocumentWindowController.openInEditor(_:)), keyEquivalent: "")
        let copyPath = NSMenuItem(title: "Copy Path",
                                  action: #selector(DocumentWindowController.copyPath(_:)), keyEquivalent: "")
        let revealTool = NSToolbarItem(itemIdentifier: DocumentWindowController.revealItem)
        revealTool.action = #selector(DocumentWindowController.revealInFinder(_:))
        let editorTool = NSToolbarItem(itemIdentifier: DocumentWindowController.editorItem)
        editorTool.action = #selector(DocumentWindowController.openInEditor(_:))

        let ordinary = try fixture.makeController()
        defer { ordinary.stop() }
        #expect(ordinary.validateMenuItem(reveal))
        #expect(ordinary.validateMenuItem(editor))
        #expect(ordinary.validateToolbarItem(revealTool))
        #expect(ordinary.validateToolbarItem(editorTool))

        fixture.insideAppBundle = true
        let bundled = try fixture.makeController()
        defer { bundled.stop() }
        #expect(!bundled.validateMenuItem(reveal))
        #expect(!bundled.validateMenuItem(editor))
        #expect(!bundled.validateToolbarItem(revealTool))
        #expect(!bundled.validateToolbarItem(editorTool))
        #expect(bundled.validateMenuItem(copyPath))
        bundled.copyPath(nil)
        #expect(fixture.clipboard == [fixture.file.path])
    }
}
