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

    /// Parses UTF-8 Markdown into a document. Never fails: if md4c stops
    /// early, the document holds the blocks built up to that point.
    public static func parse(_ bytes: Data) -> Document {
        let builder = ModelBuilder()
        if !bytes.isEmpty {
            var parser = ModelBuilder.makeParser(flags: flags)
            withExtendedLifetime(builder) {
                bytes.withUnsafeBytes { raw in
                    let text = raw.bindMemory(to: CChar.self)
                    _ = md_parse(
                        text.baseAddress,
                        MD_SIZE(text.count),
                        &parser,
                        Unmanaged.passUnretained(builder).toOpaque()
                    )
                }
            }
        }
        return Document(blocks: builder.finish(), byteCount: bytes.count)
    }
}
