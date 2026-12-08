import AppKit
import MDPreviewCore
import UniformTypeIdentifiers

/// What may be dropped on a document window: Markdown files, opened as File ▸ Open opens them.
/// Anything else (text, web addresses, promised files, folders, apps, other files) is refused.
enum DropPolicy {
    /// The most files one drop opens. A larger drop is refused whole rather than opened in part.
    static let maximumFiles = 20

    /// The file URLs carried by `pasteboard`, one per item, read only from each item's file-URL
    /// type (`NSPasteboardTypeFileURL`, `NSPasteboard.h`). Nil unless every item carries one: a
    /// string that looks like a path, a web address and a promised file are not file URLs, and any
    /// such item refuses the whole drop.
    static func fileURLs(on pasteboard: NSPasteboard) -> [URL]? {
        guard let items = pasteboard.pasteboardItems, !items.isEmpty else { return nil }
        var urls: [URL] = []
        for item in items {
            guard let string = item.string(forType: .fileURL), let url = URL(string: string), url.isFileURL else {
                return nil
            }
            urls.append(url)
        }
        return urls
    }

    /// The files in `urls` that may be opened, in order: file URLs naming a regular file on disk
    /// (symbolic links followed) that is Markdown, by the app's extensions
    /// (`LinkTarget.markdownExtensions`, the same list `Info.plist` declares for the Markdown type)
    /// or by its content type conforming to Markdown. A folder, app or package with a Markdown name
    /// is not a regular file; a link counts only if what it points at would.
    static func openableFiles(_ urls: [URL]) -> [URL] {
        urls.filter(isOpenable)
    }

    /// What a drop of `urls` opens: every file, symbolic links resolved (as the Open panel hands
    /// files over), if all of them may be opened and there are at most `maximumFiles`; otherwise
    /// nil, and nothing is opened.
    static func filesToOpen(_ urls: [URL]) -> [URL]? {
        guard !urls.isEmpty, urls.count <= maximumFiles, openableFiles(urls).count == urls.count else { return nil }
        return urls.map { $0.resolvingSymlinksInPath() }
    }

    /// What a drop carrying `pasteboard` opens (`fileURLs(on:)`, then `filesToOpen(_:)`).
    static func filesToOpen(on pasteboard: NSPasteboard) -> [URL]? {
        fileURLs(on: pasteboard).flatMap(filesToOpen)
    }

    private static func isOpenable(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let target = url.resolvingSymlinksInPath()
        guard let values = try? target.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentTypeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true
        else { return false }
        return LinkTarget.markdownExtensions.contains(target.pathExtension.lowercased())
            || values.contentType?.conforms(to: .markdown) == true
    }
}
