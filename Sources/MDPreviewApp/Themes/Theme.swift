import Foundation

/// A stylesheet of `--mdp-` variables the page can wear.
public struct Theme: Equatable, Sendable, Identifiable {
    /// Which system appearance a theme is drawn for.
    public enum Appearance: String, Sendable {
        /// Light only.
        case light
        /// Dark only.
        case dark
        /// Has light and dark variants and follows the system setting.
        case auto
    }

    /// `builtin:<key>` for a bundled theme, `user:<file name>` for one in the user's Themes folder.
    public var id: String
    /// Display name. Plain text from the theme file; never treat it as markup.
    public var name: String
    public var appearance: Appearance
    public var isBuiltIn: Bool

    public init(id: String, name: String, appearance: Appearance, isBuiltIn: Bool) {
        self.id = id
        self.name = name
        self.appearance = appearance
        self.isBuiltIn = isBuiltIn
    }
}
