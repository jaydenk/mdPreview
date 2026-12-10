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
    /// (symbolic links and Finder aliases followed) that is Markdown, by the app's extensions
    /// (`LinkTarget.markdownExtensions`, the same list `Info.plist` declares for the Markdown type)
    /// or by its content type conforming to Markdown, as the Dock and File ▸ Open accept. A
    /// folder, app or package with a Markdown name is not a regular file; a link or alias counts
    /// only if what it points at would, whatever its own name.
    static func openableFiles(_ urls: [URL]) -> [URL] {
        urls.filter(isOpenable)
    }

    /// What a drop of `urls` opens: the file each one points at (symbolic links and aliases
    /// resolved, as the Open panel hands files over), if all of them may be opened and there are at
    /// most `maximumFiles`; otherwise nil, and nothing is opened.
    static func filesToOpen(_ urls: [URL]) -> [URL]? {
        guard !urls.isEmpty, urls.count <= maximumFiles else { return nil }
        var files: [URL] = []
        for url in urls {
            guard let file = openableTarget(of: url) else { return nil }
            files.append(file)
        }
        return files
    }

    /// What a drop carrying `pasteboard` opens (`fileURLs(on:)`, then `filesToOpen(_:)`).
    static func filesToOpen(on pasteboard: NSPasteboard) -> [URL]? {
        fileURLs(on: pasteboard).flatMap(filesToOpen)
    }

    private static func isOpenable(_ url: URL) -> Bool { openableTarget(of: url) != nil }

    /// How many links and aliases are followed, one after another, before giving up.
    private static let maximumHops = 8

    /// The regular Markdown file `url` is or points at, or nil.
    ///
    /// A Finder alias is a regular file of its own, so it is followed first, as the Open panel does,
    /// with `URL(resolvingAliasFileAt:options:)` (`URLByResolvingAliasFileAtURL:options:error:`,
    /// `NSURL.h`) and the options that forbid any UI and mounting any volume
    /// (`NSURLBookmarkResolutionWithoutUI`, `…WithoutMounting`). An alias that cannot be followed
    /// that way is refused.
    private static func openableTarget(of url: URL) -> URL? {
        guard url.isFileURL else { return nil }
        var target = url.resolvingSymlinksInPath()
        for _ in 0..<maximumHops {
            guard let values = try? target.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey, .contentTypeKey])
            else { return nil }
            if values.isSymbolicLink == true { return nil }
            if values.isAliasFile == true {
                guard let resolved = try? URL(resolvingAliasFileAt: target, options: [.withoutUI, .withoutMounting]),
                      resolved.isFileURL, resolved != target
                else { return nil }
                target = resolved.resolvingSymlinksInPath()
                continue
            }
            guard values.isRegularFile == true else { return nil }
            let isMarkdown = LinkTarget.markdownExtensions.contains(target.pathExtension.lowercased())
                || values.contentType?.conforms(to: .markdown) == true
            return isMarkdown ? target : nil
        }
        return nil
    }
}

/// Judges a drag once: the first time a drag is seen (by `draggingSequenceNumber`), and answers
/// every later question about the same drag from that, so moving the pointer reads no pasteboard
/// and checks no file. Forgotten when the drag leaves, ends or drops.
@MainActor final class DropEvaluator {
    /// How many times a drag was judged; tests read it.
    private(set) var evaluations = 0
    private var judged: (sequence: Int, operation: NSDragOperation, files: [URL]?)?

    /// The operation to answer `info` with, and the files a drop would open (nil when refused).
    ///
    /// Taken when the source allows a copy, a generic operation or a move (Finder offers only a move
    /// for a Command-drag, which the Dock accepts too); the answer is the first of those the source
    /// allows, so the system shows its usual badge. Nothing is ever moved or changed: the files are
    /// only opened.
    func judge(_ info: any NSDraggingInfo) -> (operation: NSDragOperation, files: [URL]?) {
        if let judged, judged.sequence == info.draggingSequenceNumber { return (judged.operation, judged.files) }
        evaluations += 1
        let mask = info.draggingSourceOperationMask
        let operation: NSDragOperation = [NSDragOperation.copy, .generic, .move].first { mask.contains($0) } ?? []
        let files = operation.isEmpty ? nil : DropPolicy.filesToOpen(on: info.draggingPasteboard)
        let answer: NSDragOperation = files == nil ? [] : operation
        judged = (info.draggingSequenceNumber, answer, files)
        return (answer, files)
    }

    /// Forgets the drag judged last.
    func forget() {
        judged = nil
    }
}
