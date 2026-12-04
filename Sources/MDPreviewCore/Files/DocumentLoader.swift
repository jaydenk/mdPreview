import Foundation

/// A parsed document together with the identity of the file it was read from.
public struct LoadedDocument: Sendable, Equatable {
    public var document: Document
    public var identity: FileIdentity
}

public enum DocumentLoader {
    /// Files larger than this (16 MiB) are refused before any byte is read.
    /// Parsing needs many times the file's size in memory, so the cap keeps a
    /// stray huge file from taking gigabytes.
    public static let maximumByteCount = 16 * 1024 * 1024

    /// Reads and parses the Markdown file at `url`.
    ///
    /// The identity and the bytes come from one open descriptor, so they
    /// describe the same file even if the path is replaced while loading.
    public static func load(_ url: URL) throws(LoadError) -> LoadedDocument {
        // O_NONBLOCK stops open(2) hanging on a FIFO; it has no effect on regular files.
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw LoadError.from(errno: errno) }
        defer { close(descriptor) }

        let identity = try FileIdentity(descriptor: descriptor)
        guard identity.size <= Int64(maximumByteCount) else { throw LoadError.tooLarge }

        let bytes = try readAll(descriptor, expectedCount: Int(identity.size))
        return LoadedDocument(document: MarkdownParser.parse(bytes), identity: identity)
    }

    /// Reads to end of file. The file may have grown since `fstat`, so the limit is
    /// enforced on what is actually read as well.
    private static func readAll(_ descriptor: Int32, expectedCount: Int) throws(LoadError) -> Data {
        var data = Data()
        data.reserveCapacity(expectedCount)
        let chunkSize = 64 * 1024
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        while true {
            let count = chunk.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, chunkSize) }
            if count < 0 {
                if errno == EINTR { continue }
                throw LoadError.from(errno: errno)
            }
            if count == 0 { return data }
            guard data.count + count <= maximumByteCount else { throw LoadError.tooLarge }
            data.append(contentsOf: chunk[0..<count])
        }
    }
}
