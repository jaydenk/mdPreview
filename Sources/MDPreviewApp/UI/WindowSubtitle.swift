/// The document window's subtitle: the lasting states of the file, in short words, or nothing.
///
/// Every word is the app's own; no part comes from the document or its file name, so there is
/// nothing to neutralise.
enum WindowSubtitle {
    static let missing = "File removed"
    static let readOnly = "Read-only"
    static let notUTF8 = "Not valid UTF-8"
    static let separator = " · "

    /// The states that hold, joined; empty when none does. A file inside the app's own bundle (the
    /// bundled notices) shows none: it is never ticked, and saying why would only be noise.
    static func text(isMissing: Bool, isReadOnly: Bool, isValidUTF8: Bool, isInsideAppBundle: Bool) -> String {
        guard !isInsideAppBundle else { return "" }
        var states: [String] = []
        if isMissing { states.append(missing) }
        if isReadOnly { states.append(readOnly) }
        if !isValidUTF8 { states.append(notUTF8) }
        return states.joined(separator: separator)
    }
}
