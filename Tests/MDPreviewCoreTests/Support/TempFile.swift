import Foundation

/// Creates a unique temporary directory, runs `body` with it, then removes it.
///
/// Throws if the directory cannot be created, so a test never runs against a
/// directory that is not there. Removal also happens when `body` throws.
/// Permissions are restored on everything beneath the directory first, so a
/// test that made an entry unreadable cannot stop the cleanup.
func withTempDirectory<T>(_ body: (URL) throws -> T) throws -> T {
    let fileManager = FileManager.default
    let directory = fileManager.temporaryDirectory
        .appendingPathComponent("MDPreviewCoreTests-\(UUID().uuidString)", isDirectory: true)
    try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    defer {
        restorePermissions(under: directory)
        try? fileManager.removeItem(at: directory)
    }
    return try body(directory)
}

private func restorePermissions(under directory: URL) {
    let fileManager = FileManager.default
    func restore(_ url: URL, isDirectory: Bool) {
        let mode: Int = isDirectory ? 0o700 : 0o600
        try? fileManager.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }
    restore(directory, isDirectory: true)
    guard let entries = fileManager.enumerator(atPath: directory.path) else { return }
    for case let relative as String in entries {
        let url = directory.appendingPathComponent(relative)
        var isDirectory: ObjCBool = false
        // fileExists follows symlinks; a dangling link is skipped, which is fine.
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
        // Do not chmod through a symlink: that would alter a target outside the directory.
        let attributes = try? fileManager.attributesOfItem(atPath: url.path)
        if (attributes?[.type] as? FileAttributeType) == .typeSymbolicLink { continue }
        restore(url, isDirectory: isDirectory.boolValue)
    }
}

/// For async tests, which cannot use `withTempDirectory`'s synchronous body:
/// a unique temporary folder the caller removes with `removeTempDirectory`.
/// It sits behind the /var symbolic link on macOS, which is exactly what the
/// watcher's path resolution has to cope with.
func makeTempDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("MDPreviewCoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

func removeTempDirectory(_ directory: URL) {
    try? FileManager.default.removeItem(at: directory)
}
