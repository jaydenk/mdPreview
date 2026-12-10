import AppKit
import MDPDocumentBase
import MDPreviewCore
import Synchronization
import os

/// A Markdown file open in a window: the `NSDocument` the Info.plist names.
///
/// mdPreview is a viewer. The only change it makes to a file is a tick, which the window's session
/// writes through the core's checked one-byte write, never through `NSDocument`. So this class
/// switches off everything `NSDocument` offers an editor: the change count, undo, autosave, drafts,
/// versions, iCloud, and every save, duplicate, rename, move and lock. A window never shows as
/// edited and closing it never asks to save.
///
/// Isolation: `NSDocument` is main-actor isolated, but `read(from:ofType:)`, `fileURL` and the write
/// methods are not (the SDK marks them `NS_SWIFT_NONISOLATED`), because AppKit calls them off the
/// main thread. With `canConcurrentlyReadDocuments` true, the document controller makes the whole
/// document on a background thread, `-init` included, although the SDK declares `-init`
/// main-actor isolated: the initialiser Swift emits for this class would check for the main actor
/// there and trap. `MDPDocumentBase` declares `-init` non-isolated, so `init()` here is too.
/// Nothing else is overridden on that path: `preservesVersions` keeps NSDocument's default (it
/// follows `autosavesInPlace`, false here) because AppKit reads it off the main thread while
/// setting the file URL. The loaded file is kept behind a lock and handed to the main actor as a
/// `Sendable` value.
@objc(MDPMarkdownDocument)
public final class MarkdownDocument: MDPDocumentBase {
    private nonisolated static let log = Logger(subsystem: "mdpreview.app", category: "document")

    /// The actions of the commands that would write, duplicate, rename, move, lock or revert.
    private static let refusedActions: Set<Selector> = [
        #selector(NSDocument.save(_:)),
        #selector(NSDocument.saveAs(_:)),
        #selector(NSDocument.saveTo(_:)),
        #selector(NSDocument.revertToSaved(_:)),
        #selector(NSDocument.duplicate(_:)),
        #selector(NSDocument.rename(_:)),
        #selector(NSDocument.move(_:)),
        #selector(NSDocument.moveToUbiquityContainer(_:)),
        #selector(NSDocument.lock(_:)),
        #selector(NSDocument.unlock(_:)),
        #selector(NSDocument.browseVersions(_:)),
    ]

    /// Written by `read(from:ofType:)`, possibly on a background thread.
    private nonisolated let loaded = Mutex<LoadedDocument?>(nil)

    /// The file as last read by `read(from:ofType:)`.
    nonisolated var loadedDocument: LoadedDocument? { loaded.withLock { $0 } }

    /// Runs on whichever thread the document controller makes the document on; see the class note.
    nonisolated override public init() {
        super.init()
    }

    /// The name the window title, its tab, the Window menu and AppKit's own alerts show: the file's
    /// name with its control and bidirectional characters taken out (`ControlCharacters.neutralised`),
    /// since the file may have been named to look like something else. Setting it is unchanged
    /// (`NSDocument.h`: `displayName` is `copy, null_resettable`; nothing here sets it). Non-isolated,
    /// as `MDPDocumentBase` declares it: AppKit reads it on the thread it reads the document on.
    nonisolated override public var displayName: String! {
        get { super.displayName.map(ControlCharacters.neutralised) }
        set { super.displayName = newValue }
    }

    private var windowController: DocumentWindowController? {
        windowControllers.lazy.compactMap { $0 as? DocumentWindowController }.first
    }

    // MARK: - Reading

    override public class func canConcurrentlyReadDocuments(ofType typeName: String) -> Bool { true }

    override public nonisolated func read(from url: URL, ofType typeName: String) throws {
        let document: LoadedDocument
        do {
            document = try DocumentLoader.load(url)
        } catch {
            Self.log.notice("Open failed (\(String(describing: error), privacy: .public)) for \(url.path, privacy: .private)")
            throw Self.error(for: error, url: url)
        }
        loaded.withLock { $0 = document }
    }

    /// The error shown when a file cannot be opened.
    nonisolated static func error(for error: LoadError, url: URL?) -> NSError {
        let (code, message): (CocoaError.Code, String) = switch error {
        case .missing: (.fileReadNoSuchFile, "The file could not be found.")
        case .unreadable: (.fileReadUnknown, "The file could not be read.")
        case .notAFile: (.fileReadUnknown, "That is not a file.")
        case .tooLarge: (.fileReadTooLarge, "The file is larger than 16 MB, the most mdPreview opens.")
        }
        // The alert for a file that cannot be opened is AppKit's: "The document "x" could not be
        // opened." followed by the error's failure reason, which for a Cocoa error without one is
        // AppKit's own text for the code ("The item is too large."). So the message goes in both.
        // The recovery suggestion says what to try instead.
        var userInfo: [String: Any] = [
            NSLocalizedDescriptionKey: message, NSLocalizedFailureReasonErrorKey: message,
            NSLocalizedRecoverySuggestionErrorKey: recoverySuggestion(for: error),
        ]
        if let url { userInfo[NSURLErrorKey] = url }
        return NSError(domain: NSCocoaErrorDomain, code: code.rawValue, userInfo: userInfo)
    }

    /// A way out of an open error, shown under the message in AppKit's alert.
    nonisolated static func recoverySuggestion(for error: LoadError) -> String {
        switch error {
        case .tooLarge: "Open it in a text editor instead, or split it into smaller files."
        case .missing: "It may have been moved or renamed. Choose File ▸ Open… to find it."
        case .unreadable: "Check that you can read it: select it in Finder and choose File ▸ Get Info."
        case .notAFile: "Choose a Markdown file instead."
        }
    }

    // MARK: - Windows

    override public func makeWindowControllers() {
        guard let services = (NSApp.delegate as? AppDelegate)?.services,
              let url = fileURL, let loadedDocument
        else {
            Self.log.fault("A document window was asked for without the app's services or a loaded file")
            return
        }
        addWindowController(DocumentWindowController(
            url: url, loaded: loadedDocument, services: services,
            findPasteboard: DocumentWindowController.liveFindPasteboard, announce: DocumentPage.liveAnnounce,
            beep: { NSSound.beep() }, opener: .live))
        presentShareError = { [weak self] error in self?.presentOnWindow(error) }
    }

    /// `NSDocument` sets this when the file is moved or renamed while open (possibly off the main
    /// thread), and once while opening, before any window exists.
    override public nonisolated var fileURL: URL? {
        didSet {
            Task { @MainActor [weak self] in self?.fileURLChanged() }
        }
    }

    private func fileURLChanged() {
        guard let url = fileURL, let windowController, windowController.session.url != url else { return }
        windowController.fileMoved(to: url)
    }

    override public func close() {
        for controller in windowControllers.compactMap({ $0 as? DocumentWindowController }) {
            controller.stop()
        }
        super.close()
    }

    // MARK: - Sharing

    /// File ▸ Share is offered for a document with a file. AppKit's default follows
    /// `autosavesInPlace`, which is false here (`allowsDocumentSharing`, `NSDocument.h`).
    override public var allowsDocumentSharing: Bool { fileURL != nil }

    /// The relay for the share in progress; the service holds its delegate weakly.
    private var shareRelay: ShareRelay?

    /// Shows why a share failed, as AppKit's own sharing does. In the app it is the document's
    /// usual error presentation (`presentOnWindow(_:)`), set when its window is made; until then,
    /// and in tests, which replace it with a recorder, it shows nothing, so no alert ever appears
    /// from a test.
    var presentShareError: @MainActor (any Error) -> Void = { _ in }

    /// Shares the document's file (its file URL, the only item) with `sharingService`, which is what
    /// AppKit's own version does, but without its first step of saving the document (autosaving or
    /// a save panel): mdPreview never saves, and the file on disk is the document. It is never the
    /// rendered page or an internal address. A delegate the service already had still hears how
    /// the share went, and is given back afterwards.
    override public func share(with sharingService: NSSharingService,
                               completionHandler: ((Bool) -> Void)? = nil)
    {
        guard let url = fileURL, sharingService.canPerform(withItems: [url]) else {
            completionHandler?(false)
            return
        }
        let previous = sharingService.delegate
        let relay = ShareRelay(forwardingTo: previous)
        relay.onFinish = { [weak self, weak sharingService] error in
            sharingService?.delegate = previous
            self?.shareRelay = nil
            if let error, !Self.isCancellation(error) { self?.presentShareError(error) }
            completionHandler?(error == nil)
        }
        shareRelay = relay
        sharingService.delegate = relay
        sharingService.perform(withItems: [url])
    }

    /// Whether `error` only says the reader cancelled, which is never shown.
    private static func isCancellation(_ error: any Error) -> Bool {
        let error = error as NSError
        return error.domain == NSCocoaErrorDomain && error.code == CocoaError.userCancelled.rawValue
    }

    /// The live way to show a share error: as a sheet on the document's window, else app-modal.
    private func presentOnWindow(_ error: any Error) {
        if let window = windowForSheet {
            presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil)
        } else {
            _ = presentError(error)
        }
    }

    // MARK: - Never edited

    override public var isDocumentEdited: Bool { false }
    override public var hasUnautosavedChanges: Bool { false }
    /// Ticks are counted by no one: the change count never moves, so nothing is ever marked
    /// edited and no autosave is scheduled.
    override public func updateChangeCount(_ change: NSDocument.ChangeType) {}
    override public func updateChangeCount(withToken changeCountToken: Any, for saveOperation: NSDocument.SaveOperationType) {}
    override public func scheduleAutosaving() {}

    /// The window controller owns the undo manager the ticks use; the document has none, so
    /// nothing ties undo to the change count.
    override public var hasUndoManager: Bool {
        get { false }
        set {}
    }

    override public var undoManager: UndoManager? {
        get { nil }
        set {}
    }

    override public nonisolated class var autosavesInPlace: Bool { false }
    override public class var autosavesDrafts: Bool { false }

    override public func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if let action = item.action, Self.refusedActions.contains(action) { return false }
        return super.validateUserInterfaceItem(item)
    }

    // MARK: - Never written

    /// What every write and save reports.
    private nonisolated static var refusal: NSError {
        NSError(domain: NSCocoaErrorDomain, code: CocoaError.featureUnsupported.rawValue,
                userInfo: [NSLocalizedDescriptionKey: "mdPreview does not save documents."])
    }

    override public nonisolated func write(to url: URL, ofType typeName: String) throws { throw Self.refusal }

    override public nonisolated func writeSafely(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType) throws {
        throw Self.refusal
    }

    override public nonisolated func write(
        to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType, originalContentsURL absoluteOriginalContentsURL: URL?
    ) throws {
        throw Self.refusal
    }

    override public func data(ofType typeName: String) throws -> Data { throw Self.refusal }
    override public func fileWrapper(ofType typeName: String) throws -> FileWrapper { throw Self.refusal }

    override public func save(
        to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        completionHandler(Self.refusal)
    }

    override public func autosave(withImplicitCancellability autosavingIsImplicitlyCancellable: Bool, completionHandler: @escaping ((any Error)?) -> Void) {
        completionHandler(Self.refusal)
    }

    override public func duplicate() throws -> NSDocument { throw Self.refusal }

    override public func move(to url: URL, completionHandler: (((any Error)?) -> Void)? = nil) {
        completionHandler?(Self.refusal)
    }

    override public func lock(completionHandler: (((any Error)?) -> Void)? = nil) { completionHandler?(Self.refusal) }
    override public func unlock(completionHandler: (((any Error)?) -> Void)? = nil) { completionHandler?(Self.refusal) }
}

/// Hears how a share went, tells the document, and passes every delegate message on to the
/// delegate the sharing service had before (as `NSDocument.h` says AppKit's own sharing does).
@MainActor private final class ShareRelay: NSObject, NSSharingServiceDelegate {
    /// Set once, in `init`; read by the runtime's `responds(to:)` and `forwardingTarget(for:)`,
    /// which are not main-actor isolated, so it is not isolated either.
    nonisolated(unsafe) private weak var forwardee: (any NSSharingServiceDelegate)?
    /// Called once with nil when the share succeeded, or the error it failed with.
    var onFinish: (((any Error)?) -> Void)?

    init(forwardingTo forwardee: (any NSSharingServiceDelegate)?) {
        self.forwardee = forwardee
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (forwardee?.responds(to: selector) ?? false)
    }

    override func forwardingTarget(for selector: Selector!) -> Any? { forwardee }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        forwardee?.sharingService?(sharingService, didShareItems: items)
        finish(nil)
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: any Error) {
        forwardee?.sharingService?(sharingService, didFailToShareItems: items, error: error)
        finish(error)
    }

    private func finish(_ error: (any Error)?) {
        let onFinish = onFinish
        self.onFinish = nil
        onFinish?(error)
    }
}
