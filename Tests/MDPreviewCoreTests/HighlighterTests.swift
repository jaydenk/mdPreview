import Foundation
import Testing
@testable import MDPreviewCore

@Suite struct HighlighterTests {
    static let samples: [(language: String, code: String)] = [
        ("bash", "#!/bin/bash\nset -e\nif [ -f \"$1\" ]; then echo \"found\"; fi\n"),
        ("swift", "import Foundation\nlet x = \"hi\"\nfunc greet() -> Int { return 42 }\n"),
        ("python", "import os\ndef f(x):\n    return \"a\" + str(x)\n"),
        ("typescript", "const a: number = 1;\ninterface P { n: string }\nexport function f(): void {}\n"),
        ("csharp", "using System;\nclass A { static void Main() { var s = \"x\"; } }\n// done\n"),
        ("go", "package main\nimport \"fmt\"\nfunc main() { fmt.Println(\"hi\") }\n"),
        ("yaml", "name: demo\nitems:\n  - one: 1\n"),
        ("json", "{\n  \"a\": [1, 2, true],\n  \"b\": null\n}\n"),
        ("css", "body {\n  color: #fff;\n  margin: 0 auto;\n}\n"),
        ("powershell", "$x = Get-Item -Path 'a'\nif ($x) { Write-Host \"hi\" }\n# done\n"),
        ("dockerfile", "FROM swift:latest\nRUN echo hi\nCOPY . /app\n"),
    ]

    private func joined(_ tokens: [HighlightToken]) -> String {
        tokens.map(\.text).joined()
    }

    @Test(arguments: samples)
    func samplesTokeniseAndRoundTrip(sample: (language: String, code: String)) throws {
        let tokens = try #require(Highlighter().highlight(sample.code, language: sample.language))
        #expect(tokens.contains { $0.kind != nil })
        #expect(joined(tokens) == sample.code)
    }

    @Test func swiftLetAndString() throws {
        let tokens = try #require(Highlighter().highlight("let x = \"hi\"", language: "swift"))
        #expect(tokens.contains(HighlightToken(kind: "keyword", text: "let")))
        #expect(tokens.contains(HighlightToken(kind: "string", text: "\"hi\"")))
    }

    @Test(arguments: [
        ("sh", "bash"), ("shell", "bash"), ("zsh", "bash"),
        ("ts", "typescript"), ("tsx", "typescript"),
        ("js", "javascript"), ("jsx", "javascript"),
        ("c#", "csharp"), ("cs", "csharp"),
        ("py", "python"), ("yml", "yaml"),
        ("ps1", "powershell"), ("pwsh", "powershell"),
        ("svelte", "xml"), ("html", "xml"), ("vue", "xml"),
        ("Swift", "swift"), ("SWIFT", "swift"),
    ])
    func tagMapping(tag: String, expected: String) {
        #expect(Highlighter.canonicalLanguage(for: tag) == expected)
    }

    @Test(arguments: ["text", "plain", "", "nosuchlang", "plaintext"])
    func unmappedTags(tag: String) {
        #expect(Highlighter.canonicalLanguage(for: tag) == nil)
    }

    @Test func unknownLanguageReturnsNil() {
        #expect(Highlighter().highlight("let x = 1", language: "nosuchlang") == nil)
        #expect(Highlighter().highlight("", language: "nosuchlang") == nil)
    }

    @Test func overLimitReturnsNil() {
        let big = String(repeating: "a", count: Highlighter.maximumByteCount + 1)
        #expect(Highlighter().highlight(big, language: "swift") == nil)
    }

    @Test func atLimitIsAccepted() {
        let line = "let a = 1\n"
        let code = String(repeating: line, count: Highlighter.maximumByteCount / line.utf8.count)
        #expect(code.utf8.count <= Highlighter.maximumByteCount)
        #expect(Highlighter().highlight(code, language: "swift") != nil)
    }

    @Test func emptyCodeReturnsEmptyList() {
        #expect(Highlighter().highlight("", language: "swift") == [])
    }

    @Test(arguments: ["swift", "javascript", "bash", "python"])
    func hostileCodeReachesJavaScriptAsAValue(language: String) throws {
        let code = "</script> `tick` ${1 + 1} \\ \" ' \u{0} end\n"
        let tokens = try #require(Highlighter().highlight(code, language: language))
        #expect(joined(tokens) == code)
    }

    @Test func nestedScopeIsInnermost() throws {
        let code = "let s = \"a \\(b) c\"\n"
        let tokens = try #require(Highlighter().highlight(code, language: "swift"))
        #expect(joined(tokens) == code)
        #expect(tokens.contains(HighlightToken(kind: "subst", text: "\\(b)")))
        #expect(tokens.contains(HighlightToken(kind: "string", text: "\"a ")))
    }

    @Test func dockerfileSubLanguageRoundTrips() throws {
        let code = "RUN echo \"hi\" && ls\n"
        let tokens = try #require(Highlighter().highlight(code, language: "dockerfile"))
        #expect(joined(tokens) == code)
        #expect(tokens.allSatisfy { $0.kind?.hasPrefix("language:") != true })
    }

    @Test func secondCallReusesEngine() throws {
        let highlighter = Highlighter()
        let code = (1...100).map { "let value\($0) = \"text \($0)\" + other(\($0))" }.joined(separator: "\n")
        _ = try #require(highlighter.highlight(code, language: "swift"))
        var best = Duration.seconds(10)
        for _ in 0..<3 {
            let clock = ContinuousClock()
            var result: [HighlightToken]?
            let elapsed = clock.measure { result = highlighter.highlight(code, language: "swift") }
            #expect(result != nil)
            best = min(best, elapsed)
        }
        #expect(best < .milliseconds(20))
    }
}
