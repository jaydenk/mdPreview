import Darwin
import Foundation
import Testing

/// Overwrites bytes at `offset` in the file at `url` on a descriptor of its own,
/// keeping the file's inode and length. With `keepingModificationTime`, the
/// access and modification times are then set back to what they were before,
/// to nanosecond precision, the way a careless tool might.
///
/// Records an issue rather than throwing, so it can run inside `beforeWrite`.
func overwriteInPlace(
    _ text: String, at offset: Int, in url: URL, keepingModificationTime: Bool = false,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    let descriptor = open(url.path, O_WRONLY)
    #expect(descriptor >= 0, sourceLocation: sourceLocation)
    defer { close(descriptor) }
    var info = stat()
    #expect(fstat(descriptor, &info) == 0, sourceLocation: sourceLocation)
    let bytes = Array(text.utf8)
    #expect(pwrite(descriptor, bytes, bytes.count, off_t(offset)) == bytes.count, sourceLocation: sourceLocation)
    if keepingModificationTime {
        let times = [info.st_atimespec, info.st_mtimespec]
        #expect(futimens(descriptor, times) == 0, sourceLocation: sourceLocation)
    }
}
