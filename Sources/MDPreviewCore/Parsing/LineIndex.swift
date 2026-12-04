/// Maps byte offsets in a file to 1-based line numbers.
///
/// A line ends with `\n`, `\r\n` or a lone `\r`, as CommonMark and md4c
/// define it; the ending belongs to the line it ends. A line ending at the
/// very end of the file does not start another line, so `"a\nb\n"` has two
/// lines. The index copies what it needs and keeps no pointer to the bytes.
struct LineIndex {
    /// The offset each line starts at, ascending. Never empty.
    private var starts: [Int] = [0]
    /// The offset each line's content ends at, before its line ending.
    private var ends: [Int] = []
    private let byteCount: Int

    init(_ bytes: UnsafeBufferPointer<UInt8>) {
        byteCount = bytes.count
        var offset = 0
        while offset < bytes.count {
            let byte = bytes[offset]
            guard byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") else {
                offset += 1
                continue
            }
            ends.append(offset)
            offset += 1
            if byte == UInt8(ascii: "\r"), offset < bytes.count, bytes[offset] == UInt8(ascii: "\n") {
                offset += 1
            }
            if offset < bytes.count {
                starts.append(offset)
            }
        }
        if ends.count < starts.count {
            ends.append(bytes.count)
        }
    }

    /// The number of lines; 1 for an empty file.
    var lineCount: Int {
        starts.count
    }

    /// The 1-based line that `offset` falls on. Offsets outside the file are
    /// clamped to it, so the end of the file is on the last line.
    func line(atOffset offset: Int) -> Int {
        let offset = min(max(offset, 0), byteCount)
        // The number of line starts at or before `offset`.
        var low = 0
        var high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] <= offset {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low
    }

    /// Like `line(atOffset:)`, but first tries the line `hint` and the one
    /// after it, which is constant time when offsets are looked up roughly in
    /// order, as md4c reports them. Any hint gives the same answer.
    func line(atOffset offset: Int, near hint: Int) -> Int {
        let offset = min(max(offset, 0), byteCount)
        if hint >= 1, hint <= starts.count, starts[hint - 1] <= offset {
            if hint == starts.count || offset < starts[hint] {
                return hint
            }
            // Here offset >= starts[hint], so the next line starts at or before it.
            if hint + 1 == starts.count || offset < starts[hint + 1] {
                return hint + 1
            }
        }
        return line(atOffset: offset)
    }

    /// The byte range of the line that `offset` falls on, without its line
    /// ending.
    func lineRange(containing offset: Int) -> Range<Int> {
        let index = line(atOffset: offset) - 1
        return starts[index]..<ends[index]
    }
}
