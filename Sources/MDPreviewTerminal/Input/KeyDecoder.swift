/// Turns the raw bytes a terminal sends into `Key` values.
///
/// An explicit state machine (ground, escape, CSI, SS3, UTF-8 continuation) so that
/// a sequence split across reads is completed by the next `feed`.
///
/// Sequences follow xterm's published control sequences and the terminfo entries for
/// `xterm-256color`: cursor keys are `CSI A-D` (normal mode) or `SS3 A-D` (application
/// mode), Home/End are `CSI H`/`CSI F`, `SS3 H`/`SS3 F`, `CSI 1~`/`CSI 4~` or (rxvt)
/// `CSI 7~`/`CSI 8~`, Page Up/Down
/// are `CSI 5~`/`CSI 6~`, Shift-Tab is `CSI Z`, and SGR mouse reports (mode 1006) are
/// `CSI < button ; column ; row M` (press) or `m` (release). With bracketed paste on (mode
/// 2004), pasted text arrives between `CSI 200~` and `CSI 201~` (terminfo `PS` and `PE`) and is
/// delivered as one `Key.paste`, never as keys.
struct KeyDecoder: Sendable {
    /// How long to wait after a lone ESC before treating it as the Escape key.
    static let escapeDelay: Duration = .milliseconds(50)

    /// The most bytes of one paste kept; the rest, up to the end marker, is discarded.
    static let maximumPasteBytes = 65_536

    /// `CSI 201~`, which ends a bracketed paste.
    private static let pasteEnd: [UInt8] = [0x1B, 0x5B, 0x32, 0x30, 0x31, 0x7E]

    /// The longest CSI sequence kept. Longer ones are abandoned without producing keys.
    private static let maximumCSILength = 64

    private enum State: Sendable {
        case ground
        case escape
        case csi(body: [UInt8])
        /// A CSI that outgrew the limit: skip to its final byte and produce nothing.
        case csiDiscard
        case ss3
        case utf8(bytes: [UInt8], remaining: Int)
        /// Inside a bracketed paste, its text so far in `pastedText`: how many bytes of the end
        /// marker have just been seen.
        case paste(matched: Int)
    }

    private var state: State = .ground
    /// The text of the paste in progress, at most `maximumPasteBytes`. Kept outside `state` so
    /// adding to it never copies it.
    private var pastedText: [UInt8] = []

    init() {}

    /// Feed bytes as they arrive; returns the keys completed so far.
    mutating func feed(_ bytes: [UInt8]) -> [Key] {
        var keys: [Key] = []
        for byte in bytes {
            // A byte that cannot continue the current sequence abandons it and is
            // handled again from the ground state.
            while !step(byte, into: &keys) {}
        }
        return keys
    }

    /// True between the start of a bracketed paste and its end.
    var isInPaste: Bool {
        if case .paste = state { true } else { false }
    }

    /// Call when no more bytes arrived within the escape delay: a lone pending ESC
    /// becomes `.escape`. Any other half-received sequence is dropped, an unterminated paste
    /// included.
    mutating func flush() -> [Key] {
        defer {
            state = .ground
            pastedText = []
        }
        if case .escape = state { return [.escape] }
        return []
    }

    // MARK: - State machine

    /// Consumes `byte`. Returns false when the byte must be processed again from the ground state.
    private mutating func step(_ byte: UInt8, into keys: inout [Key]) -> Bool {
        switch state {
        case .ground:
            ground(byte, into: &keys)
        case .escape:
            switch byte {
            case 0x5B: state = .csi(body: [])
            case 0x4F: state = .ss3
            case 0x1B: keys.append(.escape)  // Stay in escape for the second ESC.
            default:
                // Not a known sequence (Alt-x is sent as ESC x): Escape, then the key.
                keys.append(.escape)
                state = .ground
                return false
            }
        case .csi(var body):
            switch byte {
            case 0x1B:
                state = .escape  // The sequence was cut short by a new one.
            case 0x20...0x3F:
                body.append(byte)
                state = body.count >= Self.maximumCSILength ? .csiDiscard : .csi(body: body)
            case 0x40...0x7E:
                state = .ground
                if Self.isPasteStart(body: body, final: byte) {
                    state = .paste(matched: 0)
                } else if let key = Self.decodeCSI(body: body, final: byte) {
                    keys.append(key)
                }
            default:
                state = .ground  // A control or 8-bit byte inside a CSI: abandon it.
                return false
            }
        case .csiDiscard:
            switch byte {
            case 0x1B: state = .escape
            case 0x40...0x7E: state = .ground
            case 0x20...0x3F: break
            default:
                state = .ground
                return false
            }
        case .ss3:
            state = .ground
            guard (0x40...0x7E).contains(byte) else {
                // Not an SS3 final byte, so this cannot be an SS3 sequence: give Escape and O,
                // then handle this byte again from the ground state. A byte in 0x40...0x7E is
                // still taken as the final byte (a known one decodes, an unknown one is
                // dropped), so Alt-O followed by such a key remains ambiguous and reads as SS3.
                keys.append(.escape)
                keys.append(.character("O"))
                return false
            }
            if let key = Self.decodeFinal(byte) { keys.append(key) }
        case .utf8(var bytes, let remaining):
            guard byte & 0xC0 == 0x80 else {
                state = .ground  // Truncated character: drop it and reprocess this byte.
                return false
            }
            bytes.append(byte)
            if remaining > 1 {
                state = .utf8(bytes: bytes, remaining: remaining - 1)
            } else {
                state = .ground
                if let key = Self.decodeCharacter(bytes) { keys.append(key) }
            }
        case .paste(var matched):
            if byte == Self.pasteEnd[matched] {
                matched += 1
                if matched == Self.pasteEnd.count {
                    state = .ground
                    keys.append(.paste(String(decoding: pastedText, as: UTF8.self)))
                    pastedText = []
                    return true
                }
            } else {
                // The marker's first byte is ESC, which occurs nowhere else in it, so a mismatch
                // makes what matched so far text, and this byte may start the marker afresh.
                appendPasted(Self.pasteEnd[..<matched])
                if byte == Self.pasteEnd[0] {
                    matched = 1
                } else {
                    matched = 0
                    appendPasted(CollectionOfOne(byte))
                }
            }
            state = .paste(matched: matched)
        }
        return true
    }

    /// Adds pasted bytes, keeping no more than `maximumPasteBytes`.
    private mutating func appendPasted(_ bytes: some Collection<UInt8>) {
        let room = Self.maximumPasteBytes - pastedText.count
        guard room > 0 else { return }
        pastedText += bytes.prefix(room)
    }

    private mutating func ground(_ byte: UInt8, into keys: inout [Key]) {
        switch byte {
        case 0x1B: state = .escape
        case 0x09: keys.append(.tab)
        case 0x0A, 0x0D: keys.append(.enter)
        case 0x08, 0x7F: keys.append(.backspace)
        case 0x01...0x1A:
            keys.append(.control(Character(Unicode.Scalar(byte + 0x60))))
        case 0x20...0x7E: keys.append(.character(Character(Unicode.Scalar(byte))))
        case 0xC2...0xDF: state = .utf8(bytes: [byte], remaining: 1)
        case 0xE0...0xEF: state = .utf8(bytes: [byte], remaining: 2)
        case 0xF0...0xF4: state = .utf8(bytes: [byte], remaining: 3)
        default: break  // NUL, 0x1C-0x1F, stray continuation and invalid lead bytes.
        }
    }

    // MARK: - Decoding

    /// Whether `CSI body final` is `CSI 200~`, the start of a bracketed paste.
    private static func isPasteStart(body: [UInt8], final: UInt8) -> Bool {
        final == 0x7E && body == [0x32, 0x30, 0x30]
    }

    private static func decodeCharacter(_ bytes: [UInt8]) -> Key? {
        guard let string = String(validating: bytes, as: UTF8.self),
            let scalar = string.unicodeScalars.first,
            scalar.properties.generalCategory != .control
        else { return nil }
        return .character(Character(scalar))
    }

    /// The final bytes shared by `CSI A` and `SS3 A` style cursor keys.
    private static func decodeFinal(_ final: UInt8) -> Key? {
        switch final {
        case 0x41: .up
        case 0x42: .down
        case 0x43: .right
        case 0x44: .left
        case 0x48: .home
        case 0x46: .end
        default: nil
        }
    }

    private static func decodeCSI(body: [UInt8], final: UInt8) -> Key? {
        if body.first == 0x3C {  // "<": SGR mouse report.
            return decodeMouse(parameters: body.dropFirst(), final: final)
        }
        let parameters = String(decoding: body, as: UTF8.self)
        switch (parameters, final) {
        case ("", _): return decodeFinal(final) ?? (final == 0x5A ? .backTab : nil)
        case ("1", 0x7E): return .home
        case ("4", 0x7E): return .end
        case ("7", 0x7E): return .home  // rxvt
        case ("8", 0x7E): return .end  // rxvt
        case ("5", 0x7E): return .pageUp
        case ("6", 0x7E): return .pageDown
        default: return nil
        }
    }

    /// SGR mouse: `button ; column ; row` then `M` (press) or `m` (release), 1-based.
    private static func decodeMouse(parameters: ArraySlice<UInt8>, final: UInt8) -> Key? {
        guard final == 0x4D else { return nil }  // Releases produce nothing.
        let fields = parameters.split(separator: 0x3B, omittingEmptySubsequences: false)
            .map { Int(String(decoding: $0, as: UTF8.self)) }
        guard fields.count == 3, let button = fields[0], let column = fields[1],
            let row = fields[2], column >= 1, row >= 1
        else { return nil }
        // Bits 4, 8 and 16 are Shift, Meta and Control; ignore them. Bit 32 (motion)
        // is left in so that motion reports match no button.
        switch button & ~(4 | 8 | 16) {
        case 0: return .mouseDown(column: column - 1, row: row - 1)
        case 64: return .scrollUp
        case 65: return .scrollDown
        default: return nil
        }
    }
}
