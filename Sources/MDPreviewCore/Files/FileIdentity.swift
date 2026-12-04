import Foundation

/// Why a file could not be loaded.
public enum LoadError: Error, Equatable, Sendable {
    /// The path, or a folder on the way to it, does not exist.
    case missing
    /// The file exists but cannot be opened or read.
    case unreadable
    /// The path resolves to something other than a regular file.
    case notAFile
    /// The file is larger than `DocumentLoader.maximumByteCount`.
    case tooLarge
}

/// A snapshot of a file's identity: which file it is and the state it was in.
///
/// Two snapshots are equal only if the same file (device and inode) has the
/// same size, modification time and change time. Replacing a file by renaming
/// a new one over it changes the inode; editing it in place changes the size
/// or times. The change time matters because, unlike the modification time, it
/// cannot be set back from user space, so an edit that keeps the size and
/// restores the modification time is still seen.
public struct FileIdentity: Sendable, Equatable {
    public var device: UInt64
    public var inode: UInt64
    public var size: Int64
    public var modifiedSeconds: Int
    public var modifiedNanoseconds: Int
    public var changedSeconds: Int
    public var changedNanoseconds: Int

    /// Reads the identity of an open file with `fstat`.
    public init(descriptor: Int32) throws(LoadError) {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw LoadError.from(errno: errno) }
        try self.init(info)
    }

    /// Reads the identity of the file at `path` with `stat`, following symbolic links.
    public init(path: String) throws(LoadError) {
        var info = stat()
        guard stat(path, &info) == 0 else { throw LoadError.from(errno: errno) }
        try self.init(info)
    }

    private init(_ info: stat) throws(LoadError) {
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw LoadError.notAFile }
        device = UInt64(truncatingIfNeeded: info.st_dev)
        inode = UInt64(info.st_ino)
        size = Int64(info.st_size)
        modifiedSeconds = Int(info.st_mtimespec.tv_sec)
        modifiedNanoseconds = Int(info.st_mtimespec.tv_nsec)
        changedSeconds = Int(info.st_ctimespec.tv_sec)
        changedNanoseconds = Int(info.st_ctimespec.tv_nsec)
    }
}

extension LoadError {
    /// Maps a failed system call's `errno` to a load error. Anything that is not
    /// plainly "not there" or "not allowed" is reported as unreadable.
    static func from(errno code: Int32) -> LoadError {
        switch code {
        case ENOENT, ENOTDIR: .missing
        default: .unreadable
        }
    }
}
