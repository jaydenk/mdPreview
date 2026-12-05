import Foundation

/// One top-level piece of the page.
public struct Chunk: Equatable, Sendable {
    /// Contains only relative positions.
    public var html: String
    /// Source line of the chunk's first block.
    public var line: Int
    /// Index of the first task at or after this chunk.
    public var firstTask: Int
    /// Index of the first heading at or after this chunk.
    public var firstHeading: Int

    public init(html: String, line: Int, firstTask: Int, firstHeading: Int) {
        self.html = html
        self.line = line
        self.firstTask = firstTask
        self.firstHeading = firstHeading
    }
}

public struct CodeKey: Hashable, Sendable {
    public var language: String
    public var text: String

    public init(language: String, text: String) {
        self.language = language
        self.text = text
    }
}

public struct RenderedDocument: Equatable, Sendable {
    public var chunks: [Chunk]
    /// Remote images left out because loading is off.
    public var blockedRemoteImages: Int
    /// Code blocks rendered plain for lack of tokens, in order, unique.
    public var wantedHighlights: [CodeKey]

    public init(chunks: [Chunk], blockedRemoteImages: Int, wantedHighlights: [CodeKey]) {
        self.chunks = chunks
        self.blockedRemoteImages = blockedRemoteImages
        self.wantedHighlights = wantedHighlights
    }
}
