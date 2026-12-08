import Foundation

/// Where the reader was in a document, so reopening it returns to the same place.
struct SavedPosition: Sendable, Equatable, Codable {
    var sourceLine: Int
    var focusKind: String?        // "heading" or "task"
    var focusIndex: Int?
    var focusText: String?        // heading text or task line text, to re-find it

    /// The position with its numbers brought into a sane range: `sourceLine` to
    /// `1...Int32.max` and `focusIndex` to `0...Int32.max`. The positions file is input that
    /// anyone can edit, and no document has more lines or stops than that, so arithmetic on a
    /// clamped position can never overflow.
    func clamped() -> SavedPosition {
        let limit = Int(Int32.max)
        var position = self
        position.sourceLine = min(max(sourceLine, 1), limit)
        position.focusIndex = focusIndex.map { min(max($0, 0), limit) }
        return position
    }
}

/// Remembers one `SavedPosition` per document in the tool's own JSON file.
///
/// The store is a value type with no in-memory cache: every call reads the file and every save
/// rewrites it. A save is an atomic replace (write a temporary file in the same directory, then
/// rename it over the store), so a reader never sees a partial file. It is not a transaction:
/// if two processes save at the same moment, one of the two updates may be lost. That is
/// acceptable for reading positions.
///
/// Failures never surface. An unreadable, missing, corrupt or newer-version file reads as "no
/// entries", and a save that cannot complete does nothing.
struct PositionStore: Sendable {
    static let maximumEntries = 500

    /// The version written to, and required of, the store file.
    private static let formatVersion = 1
    private static let fileName = "terminal-positions.json"

    /// `MDPREVIEW_STATE_DIR/terminal-positions.json` when that variable is set and non-empty,
    /// otherwise `~/Library/Application Support/mdPreview/terminal-positions.json`.
    static let defaultURL: URL = stateFileURL(environment: ProcessInfo.processInfo.environment)

    /// The store location for a given environment. Separate from `defaultURL` so tests can
    /// supply an environment without changing the process's own.
    static func stateFileURL(environment: [String: String]) -> URL {
        if let directory = environment["MDPREVIEW_STATE_DIR"], !directory.isEmpty {
            return URL(fileURLWithPath: directory, isDirectory: true).appending(path: fileName)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
                .appending(path: "Library/Application Support", directoryHint: .isDirectory)
        return support
            .appending(path: "mdPreview", directoryHint: .isDirectory)
            .appending(path: fileName)
    }

    private let fileURL: URL
    private let now: @Sendable () -> Date

    /// - Parameter now: the clock used to stamp saves; injectable so tests are deterministic.
    init(fileURL: URL = PositionStore.defaultURL, now: @escaping @Sendable () -> Date = Date.init) {
        self.fileURL = fileURL
        self.now = now
    }

    /// The saved position, clamped (see `SavedPosition.clamped()`), or nil when there is none.
    /// `resolvingSymbolicLinks` as for `save`.
    func position(for document: URL, resolvingSymbolicLinks: Bool = true) -> SavedPosition? {
        load().entries[Self.key(for: document, resolvingSymbolicLinks: resolvingSymbolicLinks)]?.position.clamped()
    }

    /// Saves the position under the document's real path, or, with `resolvingSymbolicLinks`
    /// false, under its standardised path with symbolic links left as they are, so the file never
    /// records where a link points.
    func save(_ position: SavedPosition, for document: URL, resolvingSymbolicLinks: Bool = true) {
        var file = load()
        file.entries[Self.key(for: document, resolvingSymbolicLinks: resolvingSymbolicLinks)] = Entry(position: position, savedAt: now().timeIntervalSinceReferenceDate)
        if file.entries.count > Self.maximumEntries {
            // Least recently saved first; the key breaks ties so the choice is deterministic.
            let oldest = file.entries
                .sorted { ($0.value.savedAt, $0.key) < ($1.value.savedAt, $1.key) }
                .prefix(file.entries.count - Self.maximumEntries)
            for (key, _) in oldest { file.entries.removeValue(forKey: key) }
        }
        write(file)
    }

    // MARK: Keys

    /// The document's real path: symbolic links resolved when it exists (and
    /// `resolvingSymbolicLinks`), otherwise its standardised absolute path.
    private static func key(for document: URL, resolvingSymbolicLinks: Bool) -> String {
        let standardised = document.standardizedFileURL
        if resolvingSymbolicLinks, FileManager.default.fileExists(atPath: standardised.path) {
            return standardised.resolvingSymlinksInPath().path
        }
        return standardised.path
    }

    // MARK: File format

    private struct Entry: Codable {
        var position: SavedPosition
        /// UTC, as seconds since the reference date.
        var savedAt: TimeInterval
    }

    private struct StoreFile: Codable {
        var version: Int = PositionStore.formatVersion
        var entries: [String: Entry] = [:]
    }

    private func load() -> StoreFile {
        guard let data = try? Data(contentsOf: fileURL),
              let file = try? JSONDecoder().decode(StoreFile.self, from: data),
              file.version == Self.formatVersion
        else { return StoreFile() }
        return file
    }

    private func write(_ file: StoreFile) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(file) else { return }

        let directory = fileURL.deletingLastPathComponent()
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: directory.path) {
            do {
                try fileManager.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            } catch { return }
        }

        let temporary = directory.appending(path: ".\(fileURL.lastPathComponent).\(UUID().uuidString).tmp")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return }
        var succeeded = false
        defer {
            if !succeeded { unlink(temporary.path) }
        }

        let written = data.withUnsafeBytes { buffer -> Bool in
            var offset = 0
            while offset < buffer.count {
                let count = Foundation.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if count < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += count
            }
            return true
        }
        let closed = close(descriptor) == 0
        guard written, closed else { return }
        succeeded = rename(temporary.path, fileURL.path) == 0
    }
}
