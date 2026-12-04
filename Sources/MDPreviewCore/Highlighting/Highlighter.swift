import Foundation
import JavaScriptCore

public struct HighlightToken: Sendable, Equatable {
    /// The highlight.js scope, for example "keyword", "string" or "title.function"; nil for plain text.
    public var kind: String?
    public var text: String

    public init(kind: String?, text: String) {
        self.kind = kind
        self.text = text
    }
}

/// Turns code into tokens with highlight.js running in JavaScriptCore.
/// Not thread-safe: create and use on one thread or actor.
public final class Highlighter {
    public static let maximumByteCount = 500_000

    private var context: JSContext?
    private var tokenise: JSValue?

    public init() {}

    /// nil when the language is unknown or the code is over the limit.
    public func highlight(_ code: String, language tag: String) -> [HighlightToken]? {
        guard let language = Self.canonicalLanguage(for: tag) else { return nil }
        guard code.utf8.count <= Self.maximumByteCount else { return nil }
        if code.isEmpty { return [] }
        guard let context = loadedContext(), let tokenise else { return nil }

        // The code crosses into JavaScript as an argument value, never as script text.
        context.exception = nil
        let result = tokenise.call(withArguments: [code, language])
        if context.exception != nil {
            context.exception = nil
            return nil
        }
        guard let pairs = result?.toArray() as? [[Any]] else { return nil }

        var tokens: [HighlightToken] = []
        tokens.reserveCapacity(pairs.count)
        for pair in pairs {
            guard pair.count == 2, let text = pair[1] as? String else { return nil }
            tokens.append(HighlightToken(kind: pair[0] as? String, text: text))
        }
        return tokens
    }

    /// The highlight.js language name for a fence tag, or nil.
    public static func canonicalLanguage(for tag: String) -> String? {
        let key = tag.lowercased()
        let name = aliases[key] ?? key
        return supportedLanguages.contains(name) ? name : nil
    }

    // MARK: - Languages

    /// Languages in the common build, plus the two vendored extras. `plaintext` is left out on purpose.
    private static let supportedLanguages: Set<String> = [
        "bash", "c", "cpp", "csharp", "css", "diff", "go", "graphql", "ini", "java",
        "javascript", "json", "kotlin", "less", "lua", "makefile", "markdown",
        "objectivec", "perl", "php", "php-template", "python", "python-repl", "r",
        "ruby", "rust", "scss", "shell", "sql", "swift", "typescript", "vbnet",
        "wasm", "xml", "yaml", "powershell", "dockerfile",
    ]

    private static let aliases: [String: String] = [
        "sh": "bash", "shell": "bash", "zsh": "bash",
        "ts": "typescript", "tsx": "typescript",
        "js": "javascript", "jsx": "javascript", "mjs": "javascript", "cjs": "javascript",
        "c#": "csharp", "cs": "csharp",
        "py": "python",
        "yml": "yaml",
        "ps1": "powershell", "pwsh": "powershell",
        "svelte": "xml", "html": "xml", "vue": "xml",
        "docker": "dockerfile",
        "c++": "cpp", "h": "c", "hpp": "cpp",
        "golang": "go",
        "rs": "rust",
        "rb": "ruby",
        "kt": "kotlin",
        "md": "markdown",
        "objc": "objectivec",
        "make": "makefile",
        "patch": "diff",
    ]

    // MARK: - Engine

    /// Walks highlight.js's emitter tree depth-first and returns [scope-or-null, text] pairs,
    /// one per string leaf, using the nearest enclosing scope. The tree is semi-private API;
    /// the library is vendored and pinned, and the round-trip tests fail loudly if it changes.
    private static let walker = """
    (function (code, language) {
      var result = hljs.highlight(code, { language: language, ignoreIllegals: true });
      var out = [];
      function walk(node, scope) {
        if (typeof node === "string") { out.push([scope, node]); return; }
        var own = node.scope;
        if (typeof own === "string" && own.indexOf("language:") !== 0) {
          scope = own.replace(/_+$/, "");
        }
        for (var i = 0; i < node.children.length; i++) { walk(node.children[i], scope); }
      }
      walk(result._emitter.rootNode, null);
      return out;
    })
    """

    private func loadedContext() -> JSContext? {
        if context != nil { return context }
        guard let fresh = JSContext() else { return nil }
        let scripts = [
            PackageResources.highlight_min_js,
            PackageResources.powershell_min_js,
            PackageResources.dockerfile_min_js,
        ]
        for bytes in scripts {
            fresh.evaluateScript(String(decoding: bytes, as: UTF8.self))
            if fresh.exception != nil { return nil }
        }
        guard let function = fresh.evaluateScript(Self.walker), fresh.exception == nil,
              !function.isUndefined else { return nil }
        context = fresh
        tokenise = function
        return fresh
    }
}
