import Foundation

public struct SavedPosition: Codable, Equatable, Sendable {
    /// Source line of the element at the top of the view.
    public var line: Int
    /// Points scrolled past that element's top.
    public var offset: Double

    public init(line: Int, offset: Double) {
        self.line = line
        self.offset = offset
    }
}
