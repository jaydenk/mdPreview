import MDPreviewCore

/// The window title while a file is shown: its name, put back as it was when the viewer leaves.
///
/// Sequences are xterm's (ctlseqs): `CSI 22 ; 0 t` saves the icon and window title on the
/// terminal's title stack, `OSC 2 ; text ST` sets the window title and `CSI 23 ; 0 t` restores
/// the saved titles. A terminal without the stack would keep the file name after the viewer has
/// gone, so the title is set only where push and pop are known to work. Checked against each
/// terminal's source, since none documents the stack:
/// - iTerm2 (`TERM_PROGRAM=iTerm.app`): `VT100Terminal.m` handles `XTERMCC_PUSH_TITLE` and
///   `XTERMCC_POP_TITLE`, parameter 0 meaning both titles.
/// - kitty (`TERM=xterm-kitty`): `vt-parser.c` passes `CSI 22 t` and `CSI 23 t` to
///   `screen_manipulate_title_stack`, which keeps a stack of ten titles (`window.py`).
/// - Left out: Ghostty and WezTerm parse both sequences but ignore them, as does anything not
///   listed (Terminal.app, for one). Never inside tmux (`TMUX` set) or GNU screen (`STY` set, in
///   every window it starts: screen(1), "ENVIRONMENT"), which have their own idea of the title,
///   nor with `TERM=dumb`.
enum TerminalTitle {
    static let push = "\u{1B}[22;0t"
    static let pop = "\u{1B}[23;0t"

    /// The most characters of the file name shown.
    static let maximumLength = 200

    /// What to write on entering (save the titles, set the file name) and on leaving (restore
    /// them), or nil where the title is not set.
    static func sequences(
        forFileName fileName: String, environment: [String: String]
    ) -> (enter: String, leave: String)? {
        guard environment["TMUX"] == nil, environment["STY"] == nil, environment["TERM"] != "dumb" else { return nil }
        guard environment["TERM_PROGRAM"] == "iTerm.app" || environment["TERM"] == "xterm-kitty" else { return nil }
        return (push + set(fileName), pop)
    }

    /// Sets the window title to the file name, without saving the one before (for a new file shown
    /// while the title saved on entering is still on the stack).
    static func set(_ fileName: String) -> String {
        "\u{1B}]2;" + text(forFileName: fileName) + "\u{1B}\\"
    }

    /// The file name without control or bidirectional characters (`ControlCharacters`), cut to
    /// `maximumLength` characters. ESC is among those dropped, so the text cannot end the OSC early.
    static func text(forFileName fileName: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: fileName.unicodeScalars.filter { !ControlCharacters.contains($0) })
        return String(String(scalars).prefix(maximumLength))
    }
}
