import CMD4C
import Foundation

/// Public entry point for parsing Markdown.
public enum MarkdownParser {
    /// CommonMark plus GitHub's autolinks, tables, strikethrough and task
    /// lists. Admonitions and footnotes are deliberately left out. The first
    /// three flags are what `MD_FLAG_PERMISSIVEAUTOLINKS` expands to; Swift
    /// cannot import that macro because it is parenthesised.
    static let flags = UInt32(
        MD_FLAG_PERMISSIVEEMAILAUTOLINKS | MD_FLAG_PERMISSIVEURLAUTOLINKS | MD_FLAG_PERMISSIVEWWWAUTOLINKS
            | MD_FLAG_TABLES | MD_FLAG_STRIKETHROUGH | MD_FLAG_TASKLISTS
    )

    /// The most bytes md4c can take after a byte-order mark: its sizes are
    /// 32-bit.
    static let maximumParsedByteCount = Int(MD_SIZE.max)

    /// The UTF-8 byte-order mark. md4c does not recognise it, so it is
    /// skipped before parsing and counted back into every offset.
    static let byteOrderMark: [UInt8] = [0xEF, 0xBB, 0xBF]

    /// Parses UTF-8 Markdown into a document. Never fails and never traps,
    /// whatever the bytes: ill-formed UTF-8 reads as U+FFFD, and if md4c
    /// stops early the document holds the blocks built up to that point.
    /// Input too large for md4c gives a document with no blocks.
    public static func parse(_ bytes: Data) -> Document {
        parse(bytes, maximumParsedByteCount: maximumParsedByteCount)
    }

    /// `parse(_:)` with the size limit as a parameter, so the limit can be
    /// tested without allocating gigabytes.
    static func parse(_ bytes: Data, maximumParsedByteCount: Int) -> Document {
        bytes.withUnsafeBytes { raw in
            raw.withMemoryRebound(to: UInt8.self) { parse($0, maximumParsedByteCount: maximumParsedByteCount) }
        }
    }

    /// Parses `source`, which is valid only for the duration of the call.
    private static func parse(_ source: UnsafeBufferPointer<UInt8>, maximumParsedByteCount: Int) -> Document {
        let skipped = source.starts(with: byteOrderMark) ? byteOrderMark.count : 0
        let builder = ModelBuilder(source: source, skippedPrefix: skipped)
        let parsed = UnsafeBufferPointer(rebasing: source[skipped...])
        if !parsed.isEmpty, parsed.count <= maximumParsedByteCount {
            var parser = ModelBuilder.makeParser(flags: flags)
            withExtendedLifetime(builder) {
                parsed.withMemoryRebound(to: CChar.self) { text in
                    _ = md_parse(
                        text.baseAddress,
                        MD_SIZE(text.count),
                        &parser,
                        Unmanaged.passUnretained(builder).toOpaque()
                    )
                }
            }
        }
        // Nothing may read the bytes once this function returns.
        builder.detachSource()
        return builder.finish()
    }
}
