import CMD4C

/// Turns md4c's callbacks into `Block` and `Inline` values.
///
/// md4c reports a document as nested enter/leave events. The builder keeps a
/// stack of open blocks and a stack of open inline spans; leaving one turns
/// it into a value and appends that to whatever encloses it. Block and span
/// types the model has no case for are transparent: their contents are kept
/// and the wrapper is dropped.
final class ModelBuilder {
    /// md4c's callbacks, forwarding to the `ModelBuilder` passed as `userdata`.
    static func makeParser(flags: UInt32) -> MD_PARSER {
        MD_PARSER(
            abi_version: 0,
            flags: flags,
            enter_block: { type, detail, userdata in
                builder(userdata).enterBlock(type, detail)
                return 0
            },
            leave_block: { type, _, userdata in
                builder(userdata).leaveBlock(type)
                return 0
            },
            enter_span: { type, detail, userdata in
                builder(userdata).enterSpan(type, detail)
                return 0
            },
            leave_span: { type, _, userdata in
                builder(userdata).leaveSpan(type)
                return 0
            },
            text: { type, text, size, userdata in
                let count = Int(size)
                guard let text, count > 0 else { return 0 }
                text.withMemoryRebound(to: UInt8.self, capacity: count) { start in
                    builder(userdata).text(type, UnsafeBufferPointer(start: start, count: count))
                }
                return 0
            },
            debug_log: nil,
            syntax: nil
        )
    }

    // MARK: State

    /// Open blocks, innermost last. The bottom frame is the document root
    /// and is never popped.
    private var blocks: [BlockFrame] = [BlockFrame(kind: .container)]
    /// Open inline spans, innermost last.
    private var spans: [SpanFrame] = []
    private var headingCount = 0
    /// Column alignments of the table being built, read from its header
    /// cells. Tables cannot nest, so one list is enough.
    private var tableAlignments: [ColumnAlignment] = []
    private var isInTableHead = false

    // MARK: Events

    func enterBlock(_ type: MD_BLOCKTYPE, _ detail: UnsafeMutableRawPointer?) {
        closeImplicitParagraph()
        let kind: BlockFrame.Kind
        switch type {
        case MD_BLOCK_P:
            kind = .paragraph
        case MD_BLOCK_H:
            let level = detail.map { Int($0.load(as: MD_BLOCK_H_DETAIL.self).level) } ?? 1
            kind = .heading(level: level, headingIndex: headingCount)
            headingCount += 1
        case MD_BLOCK_UL:
            let isTight = detail.map { $0.load(as: MD_BLOCK_UL_DETAIL.self).is_tight != 0 } ?? true
            kind = .list(ordered: false, start: 0, isTight: isTight)
        case MD_BLOCK_OL:
            let ol = detail?.load(as: MD_BLOCK_OL_DETAIL.self)
            kind = .list(ordered: true, start: Int(ol?.start ?? 1), isTight: (ol?.is_tight ?? 1) != 0)
        case MD_BLOCK_LI:
            kind = .listItem
        case MD_BLOCK_QUOTE:
            kind = .blockQuote
        case MD_BLOCK_CODE:
            let language = detail.map { decode($0.load(as: MD_BLOCK_CODE_DETAIL.self).lang) }
            kind = .codeBlock(language: language?.isEmpty == false ? language : nil)
        case MD_BLOCK_HTML:
            kind = .html
        case MD_BLOCK_TABLE:
            tableAlignments = []
            kind = .table
        case MD_BLOCK_THEAD:
            isInTableHead = true
            kind = .container
        case MD_BLOCK_TR:
            kind = .tableRow(isHeader: isInTableHead)
        case MD_BLOCK_TH:
            let align = detail.map { $0.load(as: MD_BLOCK_TD_DETAIL.self).align } ?? MD_ALIGN_DEFAULT
            tableAlignments.append(ColumnAlignment(align))
            kind = .tableCell
        case MD_BLOCK_TD:
            kind = .tableCell
        case MD_BLOCK_HR:
            kind = .thematicBreak
        default:
            kind = .container
        }
        blocks.append(BlockFrame(kind: kind))
    }

    func leaveBlock(_ type: MD_BLOCKTYPE) {
        closeAllSpans()
        closeImplicitParagraph()
        if type == MD_BLOCK_THEAD {
            isInTableHead = false
        }
        closeBlock()
    }

    func enterSpan(_ type: MD_SPANTYPE, _ detail: UnsafeMutableRawPointer?) {
        if spans.isEmpty {
            openImplicitParagraphIfNeeded()
        }
        let kind: SpanFrame.Kind
        switch type {
        case MD_SPAN_EM:
            kind = .emphasis
        case MD_SPAN_STRONG:
            kind = .strong
        case MD_SPAN_DEL:
            kind = .strikethrough
        case MD_SPAN_CODE:
            kind = .code
        case MD_SPAN_A:
            let a = detail?.load(as: MD_SPAN_A_DETAIL.self)
            kind = .link(destination: a.map { decode($0.href) } ?? "", title: a.flatMap { decodeOptional($0.title) })
        case MD_SPAN_IMG:
            let img = detail?.load(as: MD_SPAN_IMG_DETAIL.self)
            kind = .image(source: img.map { decode($0.src) } ?? "", title: img.flatMap { decodeOptional($0.title) })
        default:
            kind = .transparent
        }
        spans.append(SpanFrame(kind: kind))
    }

    func leaveSpan(_ type: MD_SPANTYPE) {
        closeSpan()
    }

    func text(_ type: MD_TEXTTYPE, _ bytes: UnsafeBufferPointer<UInt8>) {
        if spans.isEmpty, blocks[blocks.count - 1].kind.isVerbatim {
            if type == MD_TEXT_NULLCHAR {
                blocks[blocks.count - 1].verbatim.append(contentsOf: replacementCharacter)
            } else {
                blocks[blocks.count - 1].verbatim.append(contentsOf: bytes)
            }
            return
        }
        switch type {
        case MD_TEXT_NULLCHAR:
            appendToContent { $0.appendText(replacementCharacter) }
        case MD_TEXT_BR:
            appendToContent { $0.append(.lineBreak) }
        case MD_TEXT_SOFTBR:
            appendToContent { $0.append(.softBreak) }
        case MD_TEXT_ENTITY:
            appendToContent { $0.appendText(decodeEntity(bytes)) }
        case MD_TEXT_HTML:
            appendToContent { $0.append(.html(String(decoding: bytes, as: UTF8.self))) }
        default:
            appendToContent { $0.appendText(bytes) }
        }
    }

    /// Closes anything still open and returns the document's blocks. md4c
    /// leaves frames open when it stops early; they are kept, not lost.
    func finish() -> [Block] {
        closeAllSpans()
        while blocks.count > 1 {
            closeImplicitParagraph()
            if blocks.count > 1 {
                closeBlock()
            }
        }
        return blocks[0].children
    }

    // MARK: Frames

    /// Runs `body` on the content of the innermost open span, or of the
    /// innermost block if no span is open, opening an implicit paragraph
    /// when that block cannot hold inlines itself.
    private func appendToContent(_ body: (inout InlineContent) -> Void) {
        if !spans.isEmpty {
            body(&spans[spans.count - 1].content)
            return
        }
        openImplicitParagraphIfNeeded()
        body(&blocks[blocks.count - 1].content)
    }

    /// md4c sends the text of a tight list item straight to the item, with no
    /// paragraph around it. Such text is wrapped in a paragraph here.
    private func openImplicitParagraphIfNeeded() {
        guard !blocks[blocks.count - 1].kind.holdsInlines else { return }
        blocks.append(BlockFrame(kind: .paragraph, isImplicit: true))
    }

    private func closeImplicitParagraph() {
        if blocks.count > 1, blocks[blocks.count - 1].isImplicit {
            closeBlock()
        }
    }

    private func closeBlock() {
        guard blocks.count > 1 else { return }
        var frame = blocks.removeLast()
        let kind: Block.Kind
        switch frame.kind {
        case .container:
            blocks[blocks.count - 1].children += frame.children
            return
        case .paragraph:
            kind = .paragraph(frame.content.finish())
        case let .heading(level, headingIndex):
            kind = .heading(level: level, content: frame.content.finish(), headingIndex: headingIndex)
        case let .list(ordered, start, isTight):
            kind = .list(ordered: ordered, start: start, isTight: isTight)
        case .listItem:
            kind = .listItem(taskIndex: nil)
        case .blockQuote:
            kind = .blockQuote
        case .codeBlock(let language):
            kind = .codeBlock(language: language, text: String(decoding: frame.verbatim, as: UTF8.self))
        case .html:
            kind = .html(String(decoding: frame.verbatim, as: UTF8.self))
        case .table:
            kind = .table(alignments: tableAlignments)
        case .tableRow(let isHeader):
            kind = .tableRow(isHeader: isHeader)
        case .tableCell:
            kind = .tableCell(frame.content.finish())
        case .thematicBreak:
            kind = .thematicBreak
        }
        blocks[blocks.count - 1].children.append(Block(line: 0, kind: kind, children: frame.children))
    }

    private func closeSpan() {
        guard var frame = spans.popLast() else { return }
        let content = frame.content.finish()
        let inlines: [Inline]
        switch frame.kind {
        case .transparent:
            inlines = content
        case .emphasis:
            inlines = [.emphasis(content)]
        case .strong:
            inlines = [.strong(content)]
        case .strikethrough:
            inlines = [.strikethrough(content)]
        case .code:
            inlines = [.code(content.plainText)]
        case let .link(destination, title):
            inlines = [.link(destination: destination, title: title, content: content)]
        case let .image(source, title):
            inlines = [.image(source: source, title: title, alt: content.plainText)]
        }
        appendToContent { sink in
            for inline in inlines {
                sink.append(inline)
            }
        }
    }

    private func closeAllSpans() {
        while !spans.isEmpty {
            closeSpan()
        }
    }
}

/// The builder md4c hands back as `userdata`. A free function, because a C
/// callback may not capture context, not even `Self`.
private func builder(_ userdata: UnsafeMutableRawPointer?) -> ModelBuilder {
    Unmanaged<ModelBuilder>.fromOpaque(userdata!).takeUnretainedValue()
}

// MARK: - Frame types

private struct BlockFrame {
    enum Kind {
        /// The document root, or a block type the model does not represent.
        case container
        case paragraph
        case heading(level: Int, headingIndex: Int)
        case list(ordered: Bool, start: Int, isTight: Bool)
        case listItem
        case blockQuote
        case codeBlock(language: String?)
        case html
        case table
        case tableRow(isHeader: Bool)
        case tableCell
        case thematicBreak

        var holdsInlines: Bool {
            switch self {
            case .paragraph, .heading, .tableCell: true
            default: false
            }
        }

        var isVerbatim: Bool {
            switch self {
            case .codeBlock, .html: true
            default: false
            }
        }
    }

    var kind: Kind
    /// True for a paragraph the builder opened around tight list item text.
    var isImplicit = false
    var children: [Block] = []
    var content = InlineContent()
    /// Raw bytes of a code or HTML block.
    var verbatim: [UInt8] = []
}

private struct SpanFrame {
    enum Kind {
        /// A span type the model does not represent.
        case transparent
        case emphasis
        case strong
        case strikethrough
        case code
        case link(destination: String, title: String?)
        case image(source: String, title: String?)
    }

    var kind: Kind
    var content = InlineContent()
}

/// Inline values being collected for one block or span. Consecutive text,
/// including decoded entities, is gathered as bytes and becomes a single
/// `.text`; consecutive raw HTML pieces become a single `.html`.
private struct InlineContent {
    private var inlines: [Inline] = []
    private var pendingText: [UInt8] = []

    mutating func appendText(_ bytes: some Sequence<UInt8>) {
        pendingText.append(contentsOf: bytes)
    }

    mutating func append(_ inline: Inline) {
        switch inline {
        case .text(let text):
            appendText(text.utf8)
        case .html(let html):
            flushText()
            if case .html(let previous)? = inlines.last {
                inlines[inlines.count - 1] = .html(previous + html)
            } else {
                inlines.append(inline)
            }
        default:
            flushText()
            inlines.append(inline)
        }
    }

    mutating func finish() -> [Inline] {
        flushText()
        return inlines
    }

    private mutating func flushText() {
        guard !pendingText.isEmpty else { return }
        inlines.append(.text(String(decoding: pendingText, as: UTF8.self)))
        pendingText.removeAll(keepingCapacity: true)
    }
}

// MARK: - Text decoding

/// U+FFFD REPLACEMENT CHARACTER in UTF-8.
private let replacementCharacter: [UInt8] = [0xEF, 0xBF, 0xBD]

private extension ColumnAlignment {
    init(_ align: MD_ALIGN) {
        switch align {
        case MD_ALIGN_LEFT: self = .left
        case MD_ALIGN_CENTER: self = .center
        case MD_ALIGN_RIGHT: self = .right
        default: self = .none
        }
    }
}

/// Decodes an md4c attribute (a link destination, title or code block
/// language), resolving its entities and NUL characters.
private func decode(_ attribute: MD_ATTRIBUTE) -> String {
    guard let text = attribute.text, attribute.size > 0,
          let types = attribute.substr_types, let offsets = attribute.substr_offsets
    else { return "" }
    let size = Int(attribute.size)
    var bytes: [UInt8] = []
    bytes.reserveCapacity(size)
    text.withMemoryRebound(to: UInt8.self, capacity: size) { start in
        var index = 0
        while Int(offsets[index]) < size {
            let lower = Int(offsets[index])
            let upper = min(Int(offsets[index + 1]), size)
            let piece = UnsafeBufferPointer(start: start + lower, count: upper - lower)
            switch types[index] {
            case MD_TEXT_ENTITY: bytes += decodeEntity(piece)
            case MD_TEXT_NULLCHAR: bytes += replacementCharacter
            default: bytes += piece
            }
            index += 1
        }
    }
    return String(decoding: bytes, as: UTF8.self)
}

/// Like `decode(_:)`, but nil when md4c reports no attribute at all.
private func decodeOptional(_ attribute: MD_ATTRIBUTE) -> String? {
    attribute.text == nil ? nil : decode(attribute)
}

/// Decodes one entity such as `&amp;`, `&#169;` or `&#xA9;` to UTF-8.
/// A named entity missing from md4c's table is kept literally; a numeric one
/// naming no valid scalar becomes U+FFFD, as CommonMark requires.
private func decodeEntity(_ entity: UnsafeBufferPointer<UInt8>) -> [UInt8] {
    // md4c only reports `&` [name or #digits or #x hex digits] `;`.
    guard entity.count >= 3 else { return Array(entity) }
    if entity[1] == UInt8(ascii: "#") {
        let isHex = entity[2] == UInt8(ascii: "x") || entity[2] == UInt8(ascii: "X")
        let digits = entity[(isHex ? 3 : 2)..<(entity.count - 1)]
        guard let value = UInt32(String(decoding: digits, as: UTF8.self), radix: isHex ? 16 : 10),
              value != 0, let scalar = Unicode.Scalar(value)
        else { return replacementCharacter }
        return Array(String(Character(scalar)).utf8)
    }
    let found = entity.withMemoryRebound(to: CChar.self) { name in
        entity_lookup(name.baseAddress, name.count)
    }
    guard let found else { return Array(entity) }
    var result = ""
    let (first, second) = found.pointee.codepoints
    for value in [first, second] where value != 0 {
        if let scalar = Unicode.Scalar(value) {
            result.unicodeScalars.append(scalar)
        }
    }
    return Array(result.utf8)
}
