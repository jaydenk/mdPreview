import Foundation

/// Why a task could not be ticked. In every case the file is left untouched.
public enum ToggleError: Error, Equatable, Sendable {
    /// The file is no longer what the caller last saw: the task's index, state,
    /// line number or line text differs, the file changed while the tick was in
    /// progress, or it is now larger than `DocumentLoader.maximumByteCount` (the
    /// loader would not have shown it).
    case fileChanged
    /// The path, or a folder on the way to it, does not exist.
    case fileMissing
    /// The file cannot be opened for writing, or the write failed.
    case notWritable
    /// The file is not valid UTF-8, so its offsets cannot be trusted.
    case notUTF8
    /// The path resolves to something other than a regular file.
    case notAFile
}

/// The outcome of a successful tick.
public struct ToggleResult: Sendable, Equatable {
    /// The task's new state.
    public var isChecked: Bool
    /// The file's identity straight after the write, read with `fstat` on the
    /// descriptor that wrote it. Hand it to `FileWatcher.markSeen(_:)`.
    public var identity: FileIdentity
}

/// The one write the core makes: flipping a task-list checkbox in place.
///
/// A tick changes exactly one byte, the mark between `[` and `]`, with a single
/// `pwrite` on a descriptor opened for reading and writing. The file is never
/// truncated, replaced or re-serialised, so its inode, permissions, extended
/// attributes and every other byte are kept. The tick is refused unless the
/// file still holds the task exactly as the caller last saw it.
public enum TaskToggler {
    /// Flips the task and returns its new state and the file's new identity.
    ///
    /// After a successful tick, call `watcher.markSeen(result.identity)` so the
    /// tick is not reported back as an outside change, then reload the file (or
    /// update the model). The `TaskReference` used is stale from now on: its
    /// state no longer matches the file, so ticking it again is refused.
    @discardableResult
    public static func toggle(_ task: TaskReference, at url: URL) throws(ToggleError) -> ToggleResult {
        try toggle(task, at: url, beforeWrite: {}, afterIdentityCheck: {})
    }

    /// Flips the task, calling `beforeWrite` after the file has been read and
    /// verified and before the identity is checked again, and
    /// `afterIdentityCheck` after that check and before the final re-read of the
    /// mark. Tests use them to change the file at the last moment.
    static func toggle(
        _ task: TaskReference, at url: URL, beforeWrite: () -> Void, afterIdentityCheck: () -> Void = {}
    ) throws(ToggleError) -> ToggleResult {
        let path = url.path
        // O_NONBLOCK and O_NOCTTY stop a FIFO or device blocking the open or
        // becoming the controlling terminal before fstat refuses it. Neither
        // affects a regular file.
        let descriptor = open(path, O_RDWR | O_CLOEXEC | O_NONBLOCK | O_NOCTTY)
        guard descriptor >= 0 else { throw ToggleError.fromOpen(errno: errno) }
        defer { close(descriptor) }

        let before: FileIdentity
        do {
            before = try FileIdentity(descriptor: descriptor)
        } catch {
            throw error == .notAFile ? .notAFile : .notWritable
        }
        // The caller only holds tasks from a file the loader accepted, so a file
        // over its limit has changed since; refuse it before reading it.
        guard before.size <= Int64(DocumentLoader.maximumByteCount) else { throw .fileChanged }

        let bytes = try readAll(descriptor)
        guard isValidUTF8(bytes) else { throw .notUTF8 }

        let document = MarkdownParser.parse(bytes)
        guard document.tasks.indices.contains(task.index) else { throw .fileChanged }
        let current = document.tasks[task.index]
        guard current.line == task.line, current.lineText == task.lineText, current.isChecked == task.isChecked
        else {
            throw .fileChanged
        }
        let offset = current.markOffset
        guard hasMark(isChecked: task.isChecked, in: bytes, at: offset) else { throw .fileChanged }

        beforeWrite()

        guard (try? FileIdentity(descriptor: descriptor)) == before,
            (try? FileIdentity(path: path)) == before
        else { throw .fileChanged }

        afterIdentityCheck()

        // The identity can miss a same-size edit within the volume's timestamp
        // granule, so read back the bytes around the mark one last time.
        let expected = bytes[bytes.startIndex + offset - 1 ... bytes.startIndex + offset + 1]
        guard try readBytes(3, from: descriptor, at: offset - 1) == Array(expected) else { throw .fileChanged }

        let isChecked = !task.isChecked
        try writeByte(UInt8(ascii: isChecked ? "x" : " "), to: descriptor, at: offset)
        // fstat on a descriptor that has just been read and written does not fail
        // in practice; if it ever did, the byte is written and the caller is told
        // the file could not be written, so it reloads rather than trusting its model.
        guard let identity = try? FileIdentity(descriptor: descriptor) else { throw .notWritable }
        return ToggleResult(isChecked: isChecked, identity: identity)
    }

    /// Reads from the descriptor's current position to end of file. A file that
    /// grows past the loader's limit while being read has changed.
    private static func readAll(_ descriptor: Int32) throws(ToggleError) -> Data {
        var data = Data()
        let chunkSize = 64 * 1024
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        while true {
            let count = chunk.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, chunkSize) }
            if count < 0 {
                if errno == EINTR { continue }
                throw .notWritable
            }
            if count == 0 { return data }
            guard data.count + count <= DocumentLoader.maximumByteCount else { throw .fileChanged }
            data.append(contentsOf: chunk[0..<count])
        }
    }

    /// True if every byte belongs to a well-formed UTF-8 sequence: no overlong
    /// forms, surrogates, values past U+10FFFF or truncated sequences.
    private static func isValidUTF8(_ bytes: Data) -> Bool {
        var iterator = bytes.makeIterator()
        var parser = Unicode.UTF8.ForwardParser()
        while true {
            switch parser.parseScalar(from: &iterator) {
            case .valid: continue
            case .emptyInput: return true
            case .error: return false
            }
        }
    }

    /// True if `offset`, counted from the start of `bytes`, holds the mark for
    /// `isChecked` (a space when false, `x` or `X` when true) with `[` before it
    /// and `]` after it. Guards against a wrong offset from the parser.
    static func hasMark(isChecked: Bool, in bytes: Data, at offset: Int) -> Bool {
        guard offset >= 1, offset + 1 < bytes.count else { return false }
        let start = bytes.startIndex
        guard bytes[start + offset - 1] == UInt8(ascii: "["), bytes[start + offset + 1] == UInt8(ascii: "]") else {
            return false
        }
        let mark = bytes[start + offset]
        return isChecked ? (mark == UInt8(ascii: "x") || mark == UInt8(ascii: "X")) : mark == UInt8(ascii: " ")
    }

    /// Reads up to `count` bytes at `offset` without moving the file position.
    /// Fewer are returned if the file now ends sooner.
    private static func readBytes(_ count: Int, from descriptor: Int32, at offset: Int) throws(ToggleError) -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: count)
        var filled = 0
        while filled < count {
            let read = buffer.withUnsafeMutableBytes {
                pread(descriptor, $0.baseAddress! + filled, count - filled, off_t(offset + filled))
            }
            if read < 0 {
                if errno == EINTR { continue }
                throw .notWritable
            }
            if read == 0 { break }
            filled += read
        }
        return Array(buffer[0..<filled])
    }

    private static func writeByte(_ byte: UInt8, to descriptor: Int32, at offset: Int) throws(ToggleError) {
        var byte = byte
        while true {
            let count = pwrite(descriptor, &byte, 1, off_t(offset))
            if count == 1 { return }
            if count < 0, errno == EINTR { continue }
            throw .notWritable
        }
    }
}

extension ToggleError {
    /// Maps a failed `open(2)` to a toggle error. Anything that is not plainly
    /// "not there" or "not a file" means the file cannot be written.
    static func fromOpen(errno code: Int32) -> ToggleError {
        switch code {
        case ENOENT, ENOTDIR: .fileMissing
        case EISDIR: .notAFile
        default: .notWritable
        }
    }
}
