import AppKit
import Foundation

/// Where `c` sends a copied code block.
enum CopyRoute: Equatable, Sendable {
    /// This Mac's general pasteboard.
    case pasteboard
    /// The terminal the reader is looking at, with OSC 52: over SSH this Mac's pasteboard is not
    /// the reader's, so the text goes back through the connection to the terminal on their side.
    case terminal
}

/// Where copied text goes.
struct Clipboard: Sendable {
    /// Copies the text; false when it could not.
    var copy: @Sendable (String) -> Bool

    /// The Mac's general pasteboard. When `MDPREVIEW_CLIPBOARD_FILE` is set to a path, the text is
    /// written to that file instead, so tests can read it without touching the real clipboard.
    static let system = Clipboard { text in
        if let path = ProcessInfo.processInfo.environment["MDPREVIEW_CLIPBOARD_FILE"], !path.isEmpty {
            return (try? Data(text.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)) != nil
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    /// `.terminal` when the viewer runs over SSH (sshd sets `SSH_TTY` for a session with a
    /// terminal and `SSH_CONNECTION` for every session; either one not empty), otherwise
    /// `.pasteboard`. tmux alone changes nothing: a local tmux still shares this Mac's pasteboard.
    static func route(environment: [String: String]) -> CopyRoute {
        let overSSH = ["SSH_TTY", "SSH_CONNECTION"].contains { !(environment[$0] ?? "").isEmpty }
        return overSSH ? .terminal : .pasteboard
    }

    // MARK: - OSC 52

    /// The most bytes of base64 sent in one OSC 52 sequence. Text that needs more is refused,
    /// never cut short: a truncated copy would paste as something the reader did not choose.
    ///
    /// What the target terminals document (checked 8 Dec 2026), none of which sets a smaller limit:
    /// - xterm (ctlseqs, "Manipulate Selection Data"): `OSC 52 ; Pc ; Pd ST`, `c` the clipboard,
    ///   Pd "a string encoded in base64 (RFC-4648)"; Pd that is not base64 clears the selection.
    ///   No size limit is stated.
    /// - iTerm2 (Preferences > General > Selection): writes are allowed only with "Applications in
    ///   terminal may access clipboard" on. No size limit is stated.
    /// - kitty (kitty.conf): `clipboard_control` allows `write-clipboard` by default;
    ///   `clipboard_max_size` is 512 MB.
    /// - Ghostty (config reference): `clipboard-write` allows writing unconditionally by default.
    ///   No size limit is stated.
    /// - WezTerm (escape sequences): OSC 52 "allows setting or clearing the clipboard"; queries are
    ///   ignored. No size limit is stated.
    /// - Terminal.app: Apple documents no OSC 52 support, and it is not known to have any.
    /// - tmux passes it on only with `set-clipboard on` (the default, `external`, forbids
    ///   applications from setting the clipboard) and drops any single input over its
    ///   `input-buffer-size`, at least 1,048,576 bytes.
    /// 100,000 is also the default of Emacs's `xterm-max-cut-length`, which caps what Emacs sends
    /// this way because some terminals mishandle overly long sequences.
    static let osc52Limit = 100_000

    /// `ESC ] 52 ; c ; <base64> ESC \`, which asks the terminal to put `text` on its clipboard;
    /// nil when the base64 would pass `osc52Limit` bytes. The text travels only as base64
    /// (`A-Z a-z 0-9 + / =`), so an ESC, BEL or ST in it can never end the sequence early or reach
    /// the terminal as a control. The plain sequence is sent, not wrapped for tmux's passthrough
    /// (which needs `allow-passthrough`): with `set-clipboard on`, tmux forwards it itself.
    static func osc52Sequence(for text: String) -> String? {
        let base64 = Data(text.utf8).base64EncodedString()
        guard base64.utf8.count <= osc52Limit else { return nil }
        return "\u{1B}]52;c;" + base64 + "\u{1B}\\"
    }
}
