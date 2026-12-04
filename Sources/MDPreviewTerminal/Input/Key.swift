/// A key press or mouse event, decoded from the bytes a terminal sends.
enum Key: Sendable, Equatable {
    /// A printable character, including space.
    case character(Character)
    case tab, backTab, enter, escape, backspace
    case up, down, left, right, pageUp, pageDown, home, end
    /// Control plus a letter. The letter is lowercase: `control("c")` is byte 0x03.
    case control(Character)
    /// A left-button press. Column and row are 0-based.
    case mouseDown(column: Int, row: Int)
    case scrollUp, scrollDown
    /// Text the terminal delivered as one bracketed paste, as it was sent (decoded as UTF-8).
    case paste(String)
}
