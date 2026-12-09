import Foundation
import MDPreviewCore

/// The built-in themes plus the valid stylesheets in the user's Themes folder.
///
/// The catalogue keeps no state beyond the folder: every call looks at the disk again, so a theme
/// that is deleted, replaced or broken while selected is noticed the next time it is asked for.
public struct ThemeCatalog: Sendable {
    public static let defaultID = "builtin:system"
    /// Largest user theme accepted, in bytes.
    public static let maximumByteCount = 1024 * 1024
    /// Longest theme name kept, in characters.
    static let maximumNameLength = 60

    private static let builtInPrefix = "builtin:"
    private static let userPrefix = "user:"

    /// Built-in themes in menu order, with the bundled file each one reads.
    private static let builtIns: [(theme: Theme, file: String)] = [
        (Theme(id: "builtin:system", name: "System", appearance: .auto, isBuiltIn: true), "system.css"),
        (Theme(id: "builtin:github", name: "GitHub", appearance: .auto, isBuiltIn: true), "github.css"),
        (Theme(id: "builtin:reading", name: "Reading", appearance: .auto, isBuiltIn: true), "reading.css"),
        (Theme(id: "builtin:high-contrast", name: "High Contrast", appearance: .auto, isBuiltIn: true), "high-contrast.css"),
    ]

    private let userFolder: URL

    public init(userFolder: URL) {
        self.userFolder = userFolder
    }

    /// Built-ins in their fixed order, then valid user themes sorted by name.
    public func themes() -> [Theme] {
        let user = scan().valid.sorted { lhs, rhs in
            switch lhs.name.localizedStandardCompare(rhs.name) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: lhs.id < rhs.id
            }
        }
        return Self.builtIns.map(\.theme) + user
    }

    /// Names of `.css` files in the user folder that cannot be used, sorted.
    public func rejectedFiles() -> [String] {
        scan().rejected.sorted()
    }

    /// The theme for `id`, or the default with `fellBack` set when `id` is unknown or no longer loads.
    public func resolve(id: String) -> (theme: Theme, fellBack: Bool) {
        if let builtIn = Self.builtIns.first(where: { $0.theme.id == id }) {
            return (builtIn.theme, false)
        }
        if id.hasPrefix(Self.userPrefix) {
            let fileName = String(id.dropFirst(Self.userPrefix.count))
            if case .valid(let theme, _) = load(fileName: fileName) {
                return (theme, false)
            }
        }
        return (Self.builtIns[0].theme, true)
    }

    /// The stylesheet for `theme`, read now; nil if it can no longer be read or is no longer valid.
    public func css(for theme: Theme) -> Data? {
        if let builtIn = Self.builtIns.first(where: { $0.theme.id == theme.id }) {
            guard let url = Self.bundledFile(named: builtIn.file, in: "Themes") else { return nil }
            return try? Data(contentsOf: url)
        }
        guard theme.id.hasPrefix(Self.userPrefix) else { return nil }
        if case .valid(_, let data) = load(fileName: String(theme.id.dropFirst(Self.userPrefix.count))) {
            return data
        }
        return nil
    }

    /// What changes when `theme`'s stylesheet is edited: "" for a built-in theme (it only changes
    /// with the app); for a user theme, its file's inode, change time, modification time and size
    /// ("" if it cannot be read). The change time moves on every write, even one that puts the
    /// modification time back (`cp -p`, `touch -r`), and the inode changes when a file is replaced.
    /// The page puts it in the stylesheet's address, so an edited theme is fetched again.
    public func revision(of theme: Theme) -> String {
        guard theme.id.hasPrefix(Self.userPrefix),
              let path = userThemePath(fileName: String(theme.id.dropFirst(Self.userPrefix.count)))
        else { return "" }
        // stat follows a symbolic link, as reading the theme does, so an edit to its target counts.
        var status = stat()
        guard stat(path, &status) == 0 else { return "" }
        let changed = status.st_ctimespec
        let modified = status.st_mtimespec
        return "\(status.st_ino)-\(changed.tv_sec).\(changed.tv_nsec)-\(modified.tv_sec).\(modified.tv_nsec)-\(status.st_size)"
    }

    public func ensureUserFolderExists() throws {
        try FileManager.default.createDirectory(at: userFolder, withIntermediateDirectories: true)
    }

    /// Reads the optional header comment.
    ///
    /// Only a comment at the very start of the file counts (after a byte order mark and white space).
    /// `@name` runs to the end of its line, the next key or the end of the comment.
    static func metadata(in css: String, fileName: String) -> (name: String, appearance: Theme.Appearance) {
        var name: String?
        var declared: Theme.Appearance?

        // `@name …` or `@appearance …`, the value ending before another key or at the end of the line.
        // A local, because `Regex` is not `Sendable` and so cannot be a global constant.
        let headerKey = /@(name|appearance)\b[ \t]*(.*?)(?=[ \t]+@(?:name|appearance)\b|$)/

        let start = css.drop { $0 == "\u{FEFF}" || $0.isWhitespace }
        if start.hasPrefix("/*") {
            let body = start.dropFirst(2)
            let comment = body.firstRange(of: "*/").map { body[..<$0.lowerBound] } ?? body
            for rawLine in comment.split(whereSeparator: \.isNewline) {
                let line = rawLine.drop { $0.isWhitespace || $0 == "*" }
                for match in line.matches(of: headerKey) {
                    let value = String(match.output.2).trimmingCharacters(in: .whitespaces)
                    if match.output.1 == "name", name == nil {
                        name = cleanedName(value)
                    } else if match.output.1 == "appearance", declared == nil {
                        declared = Theme.Appearance(rawValue: value.lowercased())
                    }
                }
            }
        }

        let fileStem = fileName.lowercased().hasSuffix(".css") ? String(fileName.dropLast(4)) : fileName
        let fallbackName = cleanedName(fileStem) ?? "Untitled"
        let appearance = declared ?? (css.contains("prefers-color-scheme") ? .auto : .light)
        return (name ?? fallbackName, appearance)
    }

    /// `raw` without control (Cc) or format (Cf) characters, and fit for the app's chrome
    /// (`ControlCharacters.neutralised`: line and paragraph separators become spaces), trimmed and
    /// capped; nil if nothing is left.
    ///
    /// Format characters include bidirectional overrides and zero-width characters, which could make
    /// a name in a menu read differently from what it is.
    private static func cleanedName(_ raw: String) -> String? {
        let visible = String(String.UnicodeScalarView(ControlCharacters.neutralised(raw).unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format: false
            default: true
            }
        }))
        let capped = visible.trimmingCharacters(in: .whitespaces).prefix(maximumNameLength)
        let result = capped.trimmingCharacters(in: .whitespaces)
        return result.isEmpty ? nil : result
    }

    /// Whether `css` declares at least one `--mdp-` custom property outside comments.
    static func declaresVariable(_ css: String) -> Bool {
        var rest = Substring(css)
        var code = ""
        while let open = rest.firstRange(of: "/*") {
            code += rest[..<open.lowerBound]
            code += " "
            guard let close = rest[open.upperBound...].firstRange(of: "*/") else {
                rest = ""
                break
            }
            rest = rest[close.upperBound...]
        }
        code += rest
        return code.contains(/--mdp-[A-Za-z0-9_-]+\s*:/)
    }

    /// A file shipped in the app's resource bundle, such as `Themes/system.css` or `Web/base.css`.
    static func bundledFile(named name: String, in folder: String) -> URL? {
        Bundle.module.url(forResource: name, withExtension: nil, subdirectory: folder)
    }

    // MARK: - User folder

    private enum Loaded {
        /// Not a theme candidate at all: hidden, not `.css`, or not a plain file name.
        case ignored
        case rejected
        case valid(Theme, Data)
    }

    private func scan() -> (valid: [Theme], rejected: [String]) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: userFolder.path) else {
            return ([], [])
        }
        var valid: [Theme] = []
        var rejected: [String] = []
        for name in names {
            switch load(fileName: name) {
            case .ignored: break
            case .rejected: rejected.append(name)
            case .valid(let theme, _): valid.append(theme)
            }
        }
        return (valid, rejected)
    }

    /// The path of `fileName` in the user folder, or nil when the name cannot be a theme: empty,
    /// hidden, not `.css`, or not a plain file name.
    private func userThemePath(fileName: String) -> String? {
        guard !fileName.isEmpty, !fileName.hasPrefix("."), !fileName.contains("/"),
              fileName.lowercased().hasSuffix(".css")
        else { return nil }
        return userFolder.appending(path: fileName, directoryHint: .notDirectory).path
    }

    private func load(fileName: String) -> Loaded {
        guard let path = userThemePath(fileName: fileName) else { return .ignored }
        guard let data = Self.readRegularFile(atPath: path, limit: Self.maximumByteCount),
              let text = String(validating: data, as: UTF8.self),
              Self.declaresVariable(text)
        else { return .rejected }

        let meta = Self.metadata(in: text, fileName: fileName)
        let theme = Theme(id: Self.userPrefix + fileName, name: meta.name, appearance: meta.appearance, isBuiltIn: false)
        return .valid(theme, data)
    }

    /// The contents of the regular file at `path` (symbolic links followed), or nil if it is missing,
    /// is not a regular file, or holds more than `limit` bytes.
    ///
    /// The checks are made on the opened descriptor, so the file cannot be swapped between check and
    /// read, and `O_NONBLOCK` keeps a FIFO from stalling the open.
    private static func readRegularFile(atPath path: String, limit: Int) -> Data? {
        let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)

        var status = stat()
        guard fstat(descriptor, &status) == 0,
              status.st_mode & S_IFMT == S_IFREG,
              status.st_size <= off_t(limit)
        else { return nil }

        guard let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return data
    }
}
