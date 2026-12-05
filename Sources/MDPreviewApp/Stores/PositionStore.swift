import Foundation
import os

/// Remembers where each document was scrolled to, in one JSON file:
/// `{"version": 1, "entries": [{"path", "line", "offset", "saved"}]}`, oldest save first, `saved` in
/// UTC seconds since 1970.
///
/// There is no in-memory cache: every call reads the file and every save rewrites it, atomically
/// (temporary file, then rename), so a reader never sees a partial file. Saves from stores in this
/// process are serialised, so none is lost. Two processes saving at the same instant can lose one
/// update, which is acceptable for reading positions.
///
/// Failures never surface. A missing, empty, corrupt or newer-version file reads as empty; a file
/// with a higher `version` than this code understands is never overwritten; a save that cannot
/// complete is logged and does nothing. Values read from the file are untrusted and are clamped:
/// `line` to `0...Int32.max`, `offset` to `offsetRange` (it may be negative).
public final class PositionStore: @unchecked Sendable {
    public static let maximumEntries = 500

    private static let formatVersion = 1
    private static let lock = NSLock()   // shared: every store in the process writes one file at a time
    private static let log = Logger(subsystem: "mdpreview.app", category: "positions")

    private let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func position(for document: URL) -> SavedPosition? {
        Self.lock.withLock {
            guard case .entries(let entries) = load() else { return nil }
            let key = Self.key(for: document)
            return entries.last { $0.path == key }?.position
        }
    }

    public func save(_ position: SavedPosition, for document: URL) {
        Self.lock.withLock {
            let existing: [Entry]
            switch load() {
            case .entries(let entries): existing = entries
            case .untouchable:
                Self.log.error("Not saving a position: \(self.fileURL.path, privacy: .private) cannot be read or is not version 1")
                return
            }
            let key = Self.key(for: document)
            var entries = existing.filter { $0.path != key }
            entries.append(Entry(
                path: key,
                position: SavedPosition(line: Self.clampLine(Double(position.line)), offset: Self.clampOffset(position.offset)),
                saved: Date().timeIntervalSince1970
            ))
            if entries.count > Self.maximumEntries {
                entries.removeFirst(entries.count - Self.maximumEntries)
            }
            write(entries)
        }
    }

    // MARK: Keys and clamping

    private static func key(for document: URL) -> String {
        document.standardizedFileURL.path
    }

    /// `0...Int32.max`; anything not a finite number becomes 0.
    private static func clampLine(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        return Int(min(max(value, 0), Double(Int32.max)))
    }

    /// The range an offset is kept in. An offset is how far the element at the top of the view
    /// is scrolled past the top; it is negative when the element sits below the top, as the first
    /// one does at the top of the document (below the page's padding).
    static let offsetRange: ClosedRange<Double> = -100_000...1e9

    /// Clamped to `offsetRange`; anything not a finite number becomes 0.
    private static func clampOffset(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, offsetRange.lowerBound), offsetRange.upperBound)
    }

    // MARK: File format

    private struct Entry {
        var path: String
        var position: SavedPosition
        var saved: TimeInterval
    }

    private enum Loaded {
        case entries([Entry])
        /// The file is valid JSON we do not understand, or exists but cannot be read: leave it alone.
        case untouchable
    }

    /// Decodes one entry, tolerating bad numbers. Throws only when the path is unusable.
    private struct StoredEntry: Decodable {
        let entry: Entry?

        private enum CodingKeys: String, CodingKey { case path, line, offset, saved }

        init(from decoder: any Decoder) throws {
            // A malformed element is dropped rather than failing the whole file.
            guard let container = try? decoder.container(keyedBy: CodingKeys.self),
                  let path = try? container.decode(String.self, forKey: .path),
                  !path.isEmpty
            else { entry = nil; return }
            // Decoded as Double so a huge integer or float cannot overflow Int on the way in.
            guard let line = try? container.decode(Double.self, forKey: .line) else { entry = nil; return }
            let offset = (try? container.decode(Double.self, forKey: .offset)) ?? 0
            let saved = (try? container.decode(Double.self, forKey: .saved)) ?? 0
            entry = Entry(
                path: path,
                position: SavedPosition(line: PositionStore.clampLine(line), offset: PositionStore.clampOffset(offset)),
                saved: saved.isFinite ? saved : 0
            )
        }
    }

    /// `version` is nil unless it is a JSON number that is exactly an integer (so `"2"`, `2.5`, `1e30`,
    /// `true` and `null` all read as nil).
    private struct Header: Decodable {
        let version: Int?
        private enum CodingKeys: String, CodingKey { case version }
        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try? container.decode(Int.self, forKey: .version)
        }
    }
    private struct Body: Decodable { let entries: [StoredEntry] }

    private func load() -> Loaded {
        // No file is an ordinary empty store; a file that exists but cannot be read is not.
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .entries([]) }
        guard let data = try? Data(contentsOf: fileURL) else { return .untouchable }
        // Empty, invalid or non-object JSON is corrupt: it reads empty and may be replaced.
        guard let header = try? JSONDecoder().decode(Header.self, from: data) else { return .entries([]) }
        // Anything but the integer 1 (a newer number, text, a float, a boolean, null, missing) is not ours.
        guard header.version == Self.formatVersion else { return .untouchable }
        guard let body = try? JSONDecoder().decode(Body.self, from: data) else { return .entries([]) }

        // Later duplicates win.
        var seen = Set<String>()
        var entries: [Entry] = []
        for stored in body.entries.reversed() {
            guard let entry = stored.entry, seen.insert(entry.path).inserted else { continue }
            entries.append(entry)
        }
        entries.reverse()
        // Oldest first by `saved` (stable, so equal stamps keep file order), then keep the newest.
        entries = entries.enumerated()
            .sorted { ($0.element.saved, $0.offset) < ($1.element.saved, $1.offset) }
            .map(\.element)
        if entries.count > Self.maximumEntries { entries.removeFirst(entries.count - Self.maximumEntries) }
        return .entries(entries)
    }

    private func write(_ entries: [Entry]) {
        let objects: [[String: Any]] = entries.map {
            ["path": $0.path, "line": $0.position.line, "offset": $0.position.offset, "saved": $0.saved]
        }
        let root: [String: Any] = ["version": Self.formatVersion, "entries": objects]
        do {
            let data = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try data.write(to: fileURL, options: .atomic)
        } catch {
            Self.log.error("Could not save positions to \(self.fileURL.path, privacy: .private): \(error.localizedDescription, privacy: .private)")
        }
    }
}
