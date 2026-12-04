import Testing
import CMD4C

/// Collects the task mark offset of the first task list item md4c reports.
private final class TaskMarkCollector {
    var offset: Int?
}

/// Parses `markdown` with `MD_FLAG_TASKLISTS` and returns the byte offset of
/// the first task mark character, or nil if there is no task item.
private func firstTaskMarkOffset(in markdown: String) -> Int? {
    let collector = TaskMarkCollector()
    var parser = MD_PARSER(
        abi_version: 0,
        flags: UInt32(MD_FLAG_TASKLISTS),
        enter_block: { type, detail, userdata in
            guard type == MD_BLOCK_LI, let detail, let userdata else { return 0 }
            let collector = Unmanaged<TaskMarkCollector>.fromOpaque(userdata).takeUnretainedValue()
            let li = detail.assumingMemoryBound(to: MD_BLOCK_LI_DETAIL.self).pointee
            if li.is_task != 0, collector.offset == nil {
                collector.offset = Int(li.task_mark_offset)
            }
            return 0
        },
        leave_block: { _, _, _ in 0 },
        enter_span: { _, _, _ in 0 },
        leave_span: { _, _, _ in 0 },
        text: { _, _, _, _ in 0 },
        debug_log: nil,
        syntax: nil
    )
    let bytes = Array(markdown.utf8)
    let result = withExtendedLifetime(collector) {
        bytes.withUnsafeBufferPointer { buffer in
            buffer.withMemoryRebound(to: CChar.self) { chars in
                md_parse(
                    chars.baseAddress,
                    MD_SIZE(chars.count),
                    &parser,
                    Unmanaged.passUnretained(collector).toOpaque()
                )
            }
        }
    }
    return result == 0 ? collector.offset : nil
}

@Test func vendoredParserReportsTaskMarkOffset() {
    // "- [x] a": the mark character is at byte 3.
    #expect(firstTaskMarkOffset(in: "- [x] a\n") == 3)
    // Inside a block quote and after multi-byte text on an earlier line.
    #expect(firstTaskMarkOffset(in: "é\n\n> - [ ] b\n") == 9)
}
