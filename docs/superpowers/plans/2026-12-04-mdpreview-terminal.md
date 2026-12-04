# mdPreview Terminal Tool Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build `mdpreview`, a full-screen terminal Markdown viewer for macOS that renders a file readably, moves between headings and checkboxes with Tab, ticks checkboxes, and reloads without losing position when the file changes.

**Architecture:** A library target, `MDPreviewTerminal`, holds everything testable: pure layout (document → styled lines), a pure view-state reducer (key → state change and effects), a key decoder, and thin terminal input/output. A tiny executable target, `mdpreview`, calls into it. All run-time state lives on the main actor; input, resize, file-watch and highlight results all arrive on the main queue. No terminal UI framework: the tool writes escape sequences directly and redraws the whole frame inside a synchronised-output bracket.

**Tech Stack:** Swift 6.4 (Swift 6 language mode), SwiftPM, Swift Testing, `MDPreviewCore` (this repository), Darwin termios and pseudo-terminals, AppKit for the clipboard only.

**Spec:** `docs/superpowers/specs/2026-12-04-markdown-viewer-design.md` (sections 8, 9 and 10 govern this plan; section 6 describes the core it builds on). Read it first. This is plan 2 of 4; the core (plan 1) is merged. Read `README.md` for the core's parts, limits and known gaps.

## Global Constraints

- Mac only, macOS 27 minimum; Swift 6 language mode with no warnings.
- No third-party code beyond what the core already vendors. No package dependencies. No terminal UI framework.
- No network access.
- Ships as a single executable file with no resource bundle.
- The only change the tool may make to a document is a tick through `TaskToggler.toggle`. It never writes a document any other way.
- Text from a document is never written to the terminal raw: control characters are neutralised first (Task 2).
- The terminal is restored on every exit path: quit, Ctrl-C, a signal, a crash, a closed pane.
- Default colours are the terminal's own 16 colours plus bold, dim, italic, underline, strikethrough and reverse. No true-colour themes. `NO_COLOR` set to any non-empty value removes colour but keeps the other attributes.
- Optional terminal features are detected or harmless when unsupported; never assumed.
- Must be comfortable at 60 to 100 columns; must not crash at any size, including 1 × 1.
- Display text in Australian English. Logging through `os.Logger`, subsystem `mdpreview.terminal`; paths logged as private.
- State is kept in the tool's own file; it shares nothing with the Mac app.
- Version string: `0.1.0`.
- Work on a branch named `terminal`. Commit messages carry no co-author or session trailers. Never `git add` `TODO.md`. Update `README.md` in any commit that changes how to build, run or test.
- Before using a termios, pseudo-terminal, signal or escape-sequence detail, check it against the system headers, `man` pages or the terminal's published documentation; do not rely on memory.
- Load tests, if any, never leave background processes running.

## Review Focus

1. A document containing escape sequences or control characters (ESC, CSI, OSC, BEL, C1 controls) in text, code, link text or link destinations: nothing from the document may reach the terminal as a control sequence. Tasks 2 and 3.
2. The terminal left in raw mode or on the alternate screen after Ctrl-C, SIGTERM, SIGHUP, a crash or a suspended-and-resumed session. Task 10.
3. Tiny or changing terminal sizes (1 × 1, 10 × 3, a resize while an overlay is open): no crash, no negative widths, no endless loop in wrapping. Tasks 3, 4, 8.
4. Wide and combining characters (CJK, emoji with joiners, accents) in wrapped text and table cells: columns stay aligned and no line exceeds the pane. Tasks 2, 3, 4.
5. The file replaced, removed, made read-only or changed between display and a tick while the tool is open: position kept, a clear notice shown, never a crash and never a write the reader did not ask for. Task 11.

---

## File Structure

```
Package.swift                                   add two targets and a test target
Sources/
  mdpreview/main.swift                          calls MDPreviewTerminal.run
  MDPreviewTerminal/
    Run.swift                                   entry point: arguments, mode choice
    Arguments.swift                             command-line parsing, help text
    Text/DisplayWidth.swift                     width of characters and strings in cells
    Text/Sanitiser.swift                        neutralise control characters
    Text/Style.swift                            Style, Span, StyledLine, ANSI encoding
    Layout/RenderedLine.swift                   a laid-out line and its metadata
    Layout/DocumentLayout.swift                 Document -> [RenderedLine]
    Layout/InlineLayout.swift                   inline content -> wrapped spans
    Layout/TableLayout.swift                    column fitting and cell wrapping
    Layout/Palette.swift                        which style each element and token uses
    Highlight/HighlightStore.swift              cache of highlighted code blocks
    Input/Key.swift  Input/KeyDecoder.swift     bytes -> keys
    View/ViewState.swift                        state and reducer
    View/Frame.swift                            viewport, status bar and overlays -> lines
    Terminal/Terminal.swift                     raw mode, screens, size, restore
    Terminal/Signals.swift                      signal handling
    State/PositionStore.swift                   remembered positions
    App/Controller.swift                        wires everything at run time
    App/Clipboard.swift                         copy to the Mac clipboard
Tests/MDPreviewTerminalTests/
    Support/Snapshot.swift                      render-to-text helpers
    Support/PseudoTerminal.swift                run the real binary under a pty
    one test file per source area
```

Task dependencies: 1 → 2 → 3 → 4 → 5 → 6. Task 7 needs only 1. Task 8 needs 3. Task 9 needs only 1. Task 10 needs 1 and 7. Task 11 needs all. Tasks 7, 9 and 10 can run alongside 3 to 6.

---

### Task 1: Targets, arguments and help

**Files:**
- Modify: `Package.swift`, `README.md`
- Create: `Sources/mdpreview/main.swift`, `Sources/MDPreviewTerminal/Run.swift`, `Arguments.swift`
- Test: `Tests/MDPreviewTerminalTests/ArgumentsTests.swift`

**Interfaces:**
- Produces:

```swift
public enum ColourChoice: Sendable, Equatable { case auto, always, never }
public enum Input: Sendable, Equatable { case file(URL), standardInput }
public enum Command: Sendable, Equatable {
    case view(input: Input, colour: ColourChoice, width: Int?)
    case help, version
}
public struct UsageError: Error, Equatable { public var message: String }
public enum Arguments {
    public static func parse(_ arguments: [String]) throws(UsageError) -> Command
    public static let helpText: String
    public static let version = "0.1.0"
}
/// Returns the process exit status.
@MainActor public func run(arguments: [String]) async -> Int32
```

- [ ] **Step 1: Add targets** to `Package.swift`: library target `MDPreviewTerminal` (depends on `MDPreviewCore`), executable target `mdpreview` (depends on `MDPreviewTerminal`), test target `MDPreviewTerminalTests` (depends on `MDPreviewTerminal`, `MDPreviewCore` and `mdpreview`). Add an executable product `mdpreview`.

- [ ] **Step 2: Write failing tests** for `Arguments.parse` (arguments exclude the program name): `["a.md"]` → view of that file, colour auto, width nil; `["-"]` → standard input; `["--color=always", "a.md"]` and `["--colour=never", "a.md"]` (both spellings accepted); `["--width", "72", "a.md"]` and `["--width=72", "a.md"]`; `["--help"]`, `["-h"]` → help; `["--version"]` → version; `["--", "-odd.md"]` → file named `-odd.md`; errors with these exact messages: `[]` → `no file given`; `["a.md", "b.md"]` → `only one file can be opened`; `["--width", "0", "a.md"]` and a non-number → `--width needs a whole number of 1 or more`; `["--bogus"]` → `unknown option --bogus`; `["--color=sometimes", "a.md"]` → `--color must be auto, always or never`. A relative file path is resolved against the current directory.

- [ ] **Step 3: Run** `swift test --filter Arguments`. Expected: FAIL.

- [ ] **Step 4: Implement.** `helpText` lists usage (`mdpreview [options] FILE`, `mdpreview -`), the options, and the key table from spec section 8.3, in Australian English. `run` handles `help` (print, return 0), `version` (print `mdpreview 0.1.0`, return 0), a usage error (print `mdpreview: <message>` and a hint to try `--help` on standard error, return 64), and for `view` prints `not built yet` and returns 70 until Task 6 and Task 11 replace it. `main.swift` calls `run` with `CommandLine.arguments.dropFirst()` and exits with its result.

- [ ] **Step 5: Run** `swift test --filter Arguments` and `swift run mdpreview --version`. Expected: PASS, and `mdpreview 0.1.0`.

- [ ] **Step 6: Commit** `Add the mdpreview command with argument parsing`.

---

### Task 2: Display width, sanitising and styled text

**Files:**
- Create: `Text/DisplayWidth.swift`, `Text/Sanitiser.swift`, `Text/Style.swift`
- Test: `DisplayWidthTests.swift`, `SanitiserTests.swift`, `StyleTests.swift`

**Interfaces:**
- Produces:

```swift
extension Character { var displayWidth: Int { get } }        // 0, 1 or 2
extension StringProtocol { var displayWidth: Int { get } }

enum Sanitiser {
    /// Makes document text safe to print: see rules below.
    static func clean(_ text: String) -> String
    /// A destination safe to place inside an OSC 8 hyperlink, or nil.
    static func cleanLinkDestination(_ destination: String) -> String?
}

enum Colour: Sendable, Equatable { case black, red, green, yellow, blue, magenta, cyan, white
    case brightBlack, brightRed, brightGreen, brightYellow, brightBlue, brightMagenta, brightCyan, brightWhite }
struct Style: Sendable, Equatable {
    var foreground: Colour?
    var isBold = false, isDim = false, isItalic = false, isUnderlined = false
    var isStruckThrough = false, isReversed = false
    var link: String?              // already cleaned destination
    static let plain: Style
}
struct Span: Sendable, Equatable { var text: String; var style: Style }
struct StyledLine: Sendable, Equatable {
    var spans: [Span]
    var displayWidth: Int { get }
    var plainText: String { get }
    /// Cuts to at most `width` cells without splitting a character.
    func truncated(to width: Int) -> StyledLine
    /// Drops the first `cells` cells (for sideways scrolling).
    func droppingFirst(_ cells: Int) -> StyledLine
}
struct ANSIEncoder: Sendable {
    var usesColour: Bool
    var usesHyperlinks: Bool
    /// One line as escape sequences, ending with a full reset.
    func encode(_ line: StyledLine) -> String
}
```

- [ ] **Step 1: Write failing tests.**
  - Width: `a` 1; `é` (precomposed) 1; `e` + U+0301 as one character 1; `界` 2; `한` 2; `Ａ` (fullwidth) 2; `😀` 2; family emoji joined with U+200D 2; `❤️` (with U+FE0F) 2; flag `🇦🇺` 2; U+200B alone 0; tab is never passed in (the sanitiser expands it); `"a界b"` 4.
  - Sanitiser `clean`: ESC (U+001B), BEL, backspace, DEL, every other C0 control except tab and newline, and all C1 controls (U+0080–U+009F) are replaced by U+FFFD; tab becomes four spaces; `\r` is removed; U+2028 and U+2029 become a space; bidirectional override and isolate controls (U+202A–U+202E, U+2066–U+2069) are removed; ordinary text, CJK and emoji are unchanged. The string `"\u{1B}[2J\u{1B}]0;x\u{07}"` cleans to text with no U+001B and no U+0007.
  - `cleanLinkDestination`: `https://example.com/a?b=c` unchanged; a destination containing ESC, BEL, a space or any control character → nil; empty → nil; longer than 2,000 bytes → nil; `javascript:alert(1)` is allowed through unchanged (the terminal decides what to open) but must contain no controls.
  - `truncated(to:)`: never splits a wide character (a 2-cell character that would straddle the limit is dropped); `truncated(to: 0)` is empty; styles are kept on the remaining spans.
  - `droppingFirst`: dropping 1 cell from a line starting with a 2-cell character drops the whole character and pads with one space so later columns stay aligned.
  - `ANSIEncoder`: plain text has no escapes except the final reset `ESC[0m`; bold red text emits SGR `1` and `31`; bright colours use 90–97; with `usesColour` false the colour code is absent and bold remains; a span with a link emits `ESC]8;;<destination>ESC\` before and `ESC]8;;ESC\` after only when `usesHyperlinks` is true; adjacent spans with equal styles emit one set of codes.

- [ ] **Step 2: Run** `swift test --filter "DisplayWidth|Sanitiser|Style"`. Expected: FAIL.

- [ ] **Step 3: Implement.** Width of a `Character`: 0 if every scalar is a combining mark, format control or variation selector (use `Unicode.Scalar.Properties.generalCategory`); 2 if any scalar has default emoji presentation, or is followed by U+FE0F, or is a regional indicator, or falls in one of these ranges: U+1100–115F, 2E80–303E, 3041–33FF, 3400–4DBF, 4E00–9FFF, A000–A4CF, AC00–D7A3, F900–FAFF, FE30–FE4F, FF00–FF60, FFE0–FFE6, 1F300–1F64F, 1F900–1F9FF, 20000–3FFFD; otherwise 1. No Unicode data files are vendored.

- [ ] **Step 4: Run** the same filter. Expected: PASS.

- [ ] **Step 5: Commit** `Add display width, text sanitising and styled lines`.

---

### Task 3: Laying out text blocks

**Files:**
- Create: `Layout/RenderedLine.swift`, `Layout/InlineLayout.swift`, `Layout/DocumentLayout.swift`, `Layout/Palette.swift`, `Tests/MDPreviewTerminalTests/Support/Snapshot.swift`
- Test: `LayoutTests.swift`, `Tests/MDPreviewTerminalTests/Fixtures/*.md` (written for this repository)

**Interfaces:**
- Consumes: `Document`, `Block`, `Inline`, `Heading`, `TaskItem`, `Stop` from `MDPreviewCore`; Task 2's types.
- Produces:

```swift
struct RenderedLine: Sendable, Equatable {
    var content: StyledLine          // excludes the 2-cell gutter
    var sourceLine: Int              // line of the block it came from
    var stop: Stop?                  // set on the FIRST line of a heading or task
    var codeBlock: Int?              // index among code blocks, on every line of one
    var table: Int?                  // index among tables, on every line of one
    var scrollsSideways: Bool        // true only for lines of a table too wide to fit
}
struct LayoutOptions: Sendable, Equatable {
    var width: Int                   // cells available for content, after the gutter
    static let gutterWidth = 2
    static let maximumContentWidth = 100
}
struct CodeBlock: Sendable, Equatable { var language: String?; var text: String }
struct LaidOutDocument: Sendable, Equatable {
    var lines: [RenderedLine]
    var codeBlocks: [CodeBlock]
    var widestTableOverflow: Int     // cells the widest sideways table exceeds the width by
    func lineIndex(of stop: Stop) -> Int?
    func firstLineIndex(atOrAfterSourceLine line: Int) -> Int
}
enum DocumentLayout {
    static func layOut(_ document: Document, options: LayoutOptions,
                       highlights: [Int: [HighlightToken]] = [:]) -> LaidOutDocument
}
enum Palette {       // every style decision in one place
    static func heading(level: Int) -> Style
    static let inlineCode, link, quoteBar, codeBar, rule, taskDone, taskOpen, listMarker, htmlText: Style
    static func token(kind: String?) -> Style        // Task 5 fills the mapping
}
// Test support:
func snapshot(_ markdown: String, width: Int) -> String    // plain text, one line per rendered line
func styledSnapshot(_ markdown: String, width: Int) -> String   // with [b]..[/b]-style markers
```

- [ ] **Step 1: Write failing tests**, each comparing `snapshot` (or `styledSnapshot` where style is the point) with an exact expected string:
  - Paragraph wrapping at word boundaries at width 20; a word longer than the width is split at the width; wrapping counts cells, so a line of CJK text at width 10 holds five characters.
  - Soft break → space; hard break → new line.
  - Headings: H1 is bold with a line of `═` beneath it the width of the content; H2 bold with `─` beneath; H3–H6 bold with no rule (H5 and H6 also dim). A blank line follows every block except inside tight lists.
  - Bullet list markers by depth: `•`, `◦`, `▪`, then `•` again; ordered lists show their numbers starting at the list's start value; continuation lines are indented under the text.
  - Task items: `[ ] text` and `[x] text` in place of the bullet; nested tasks indent; the first line of each carries `stop == .task(n)`; headings carry `.heading(n)`.
  - Block quote: each line prefixed with `│ `; nested quotes `│ │ `.
  - Code block without highlights: each line prefixed with `│ `, no wrapping of the code's own spaces, lines longer than the width wrap at the width with the continuation prefixed `│ ` as well; an empty code block renders one `│ ` line; every line has `codeBlock` set.
  - Thematic break: `─` repeated to the content width.
  - Raw HTML block and inline HTML are shown as their literal text, dim.
  - Link: text underlined with the cleaned destination on the span's `link`; a link whose destination fails cleaning renders as underlined text with no link attached. Image: `[image: alt]` linked to its source.
  - Sanitising (Review Focus 1): a paragraph, a heading, a code block, link text and a link destination each containing `\u{1B}[31m` produce no U+001B in any span's text and no link carrying it.
  - Width (Review Focus 3 and 4): for each fixture and each width in 1, 2, 5, 10, 60, 100, 200, every rendered line's `content.displayWidth` is ≤ the width unless `scrollsSideways`, and layout returns. Fixtures include one with CJK, emoji with joiners and combining accents.
  - `maximumContentWidth`: at width 200 a paragraph wraps at 100.
  - `sourceLine` is non-decreasing down the lines; `firstLineIndex(atOrAfterSourceLine:)` returns the count minus one when the line is past the end; `lineIndex(of:)` finds each stop in `document.stops`.

- [ ] **Step 2: Run** `swift test --filter Layout`. Expected: FAIL.

- [ ] **Step 3: Implement.** All document text passes through `Sanitiser.clean` at the point it becomes a `Span`. Effective width is `min(options.width, maximumContentWidth)`, and never less than 1. Tables are left as a single placeholder line `[table]` until Task 4.

- [ ] **Step 4: Run** `swift test --filter Layout`. Expected: PASS.

- [ ] **Step 5: Commit** `Lay out headings, text, lists, quotes and code for the terminal`.

---

### Task 4: Tables

**Files:**
- Create: `Layout/TableLayout.swift`
- Modify: `Layout/DocumentLayout.swift`
- Test: `TableLayoutTests.swift`

**Interfaces:**
- Produces:

```swift
enum TableLayout {
    static let minimumColumnWidth = 8
    /// Column widths that fit `available` cells, or nil when the table must scroll sideways.
    static func fit(naturalWidths: [Int], available: Int) -> [Int]?
}
```

- [ ] **Step 1: Write failing tests.**
  - `fit`: natural `[5, 5, 5]` in 40 → unchanged; `[10, 40, 10]` in 50 → `[10, 30, 10]` (only the widest shrinks); `[30, 30, 4]` in 50 → `[23, 23, 4]` (the two widest shrink together; any odd cell goes to the earlier column); `[20, 20, 20]` in 20 → nil; a column narrower than `minimumColumnWidth` never shrinks, so `[6, 6]` in 10 → nil; empty input → `[]`.
  - `available` for a table of *n* columns is the content width minus the borders: *n* + 1 separators and one space of padding each side of every cell.
  - Rendering at width 40: header row bold, a `├─┼─┤`-style rule under it, `│` between cells, top and bottom borders; cell text wraps inside its column and the row grows taller; alignment (left, centre, right) honoured on each wrapped line; inline code and links inside cells keep their styles.
  - A table that cannot fit renders at natural widths capped at 40 cells per column (cells wrap inside that cap), every line has `scrollsSideways == true`, and `widestTableOverflow` is the amount by which it exceeds the content width.
  - Cells containing CJK and emoji keep the right-hand border aligned on every line (Review Focus 4).
  - A ragged table (rows with fewer cells than the header) pads missing cells; a table with zero body rows renders header only.
  - Widths 1 to 10 return without crashing (Review Focus 3).
  - Every line of a table has `table` set and `sourceLine` equal to its row's line.

- [ ] **Step 2: Run** `swift test --filter TableLayout`. Expected: FAIL.

- [ ] **Step 3: Implement** `fit` as "take from the widest first":

```text
if sum(natural) <= available: return natural
floor[i] = min(natural[i], minimumColumnWidth)
if sum(floor) > available: return nil
widths = natural
while sum(widths) > available:
    w = the largest width among columns still above their floor
    reduce by one cell every column whose width == w and is above its floor,
    earliest column last, stopping the moment the sum fits
return widths
```

- [ ] **Step 4: Run** `swift test --filter "TableLayout|Layout"`. Expected: PASS (the Task 3 width test now covers tables, with `scrollsSideways` exempt).

- [ ] **Step 5: Commit** `Fit tables to the pane and scroll the ones that cannot fit`.

---

### Task 5: Coloured code

**Files:**
- Create: `Highlight/HighlightStore.swift`
- Modify: `Layout/Palette.swift`, `Layout/DocumentLayout.swift`
- Test: `HighlightTests.swift`

**Interfaces:**
- Consumes: `Highlighter`, `HighlightToken` from `MDPreviewCore`.
- Produces:

```swift
@MainActor final class HighlightStore {
    init(highlighter: Highlighter = Highlighter())
    /// Tokens already known for these code blocks, keyed by code block index.
    func known(for blocks: [CodeBlock]) -> [Int: [HighlightToken]]
    /// Highlights blocks not yet known, one at a time; calls `onUpdate` after
    /// each one that produced tokens. Cancels work for a previous document.
    func request(_ blocks: [CodeBlock], onUpdate: @escaping @MainActor () -> Void)
}
```

- [ ] **Step 1: Write failing tests.**
  - `Palette.token(kind:)`: `keyword` → magenta; `string` → green; `comment` → bright black; `number` and `literal` → yellow; `title`, `title.function` → blue; `type`, `built_in`, `title.class` → cyan; `attr`, `attribute`, `variable` → cyan; `meta` → bright black; `deletion` → red; `addition` → green; nil and anything unknown → plain. A dotted kind falls back to its first component (`string.special` → green).
  - Layout with `highlights[0]` supplied colours the first code block's spans and leaves its text, line breaks and wrapping identical to the unhighlighted layout (compare `snapshot` output); tokens spanning a newline are split across lines; if the tokens' joined text differs from the block's text, the tokens are ignored.
  - `HighlightStore`: after `request` for a Swift block, `onUpdate` is called and `known` returns its tokens; the same text and language in a later document is returned by `known` without another request (cached by language and text); a block with no language or an unknown one never calls `onUpdate`; a second `request` for a different document stops reporting for the first.

- [ ] **Step 2: Run** `swift test --filter Highlight`. Expected: FAIL.

- [ ] **Step 3: Implement.** The cache holds at most 200 entries, dropping the oldest. Token text is sanitised like all other text.

- [ ] **Step 4: Run** `swift test --filter "Highlight|Layout"`. Expected: PASS.

- [ ] **Step 5: Commit** `Colour code blocks from the core's highlighter`.

---

### Task 6: Plain output when not in a terminal

**Files:**
- Modify: `Run.swift`
- Test: `PlainOutputTests.swift`

**Interfaces:**
- Produces: `mdpreview FILE` and `mdpreview -` work whenever standard output is not a terminal.

- [ ] **Step 1: Write failing tests** against an internal function `renderPlain(input: Input, colour: ColourChoice, width: Int?, standardInput: FileHandle) async -> (output: String, status: Int32, error: String?)`:
  - a fixture file renders to the same text as `snapshot(…, width: 80)`, each line with its 2-cell gutter as spaces and trailing spaces removed;
  - `width: 40` wraps at 40;
  - colour `auto` and `never` produce no U+001B at all; `always` produces SGR codes and, for a Swift code block, coloured tokens (the function waits for highlighting, at most the highlighter's default timeout per block);
  - standard input containing `# Hi` renders the heading;
  - a missing file → status 66 and error `mdpreview: no such file: <path>`; a directory → 66 and `mdpreview: not a file: <path>`; unreadable → 66 and `mdpreview: cannot read: <path>`; over the core's size limit → 66 and `mdpreview: file is larger than 16 MB: <path>`;
  - invalid UTF-8 still renders.

- [ ] **Step 2: Run** `swift test --filter PlainOutput`. Expected: FAIL.

- [ ] **Step 3: Implement.** `run` chooses this path when `isatty(STDOUT_FILENO)` is 0. Width is the `--width` value, else 80. Standard input is read to its end, capped at `DocumentLoader.maximumByteCount` (over the cap → status 66, `mdpreview: input is larger than 16 MB`).

- [ ] **Step 4: Run** `swift test --filter PlainOutput`, then `swift run mdpreview README.md | head -20`. Expected: PASS, and readable output.

- [ ] **Step 5: Update `README.md`** with a "Terminal tool" section: build, `mdpreview FILE`, piping. **Commit** `Print a rendered document when output is not a terminal`.

---

### Task 7: Decoding keys

**Files:**
- Create: `Input/Key.swift`, `Input/KeyDecoder.swift`
- Test: `KeyDecoderTests.swift`

**Interfaces:**
- Produces:

```swift
enum Key: Sendable, Equatable {
    case character(Character)            // printable, including space
    case tab, backTab, enter, escape, backspace
    case up, down, left, right, pageUp, pageDown, home, end
    case control(Character)              // control("c") for 0x03, and so on
    case mouseDown(column: Int, row: Int)        // 0-based
    case scrollUp, scrollDown
}
struct KeyDecoder: Sendable {
    init()
    /// Feed bytes as they arrive; returns the keys completed so far.
    mutating func feed(_ bytes: [UInt8]) -> [Key]
    /// Call when no more bytes arrived within the escape delay: a lone
    /// pending ESC becomes `.escape`.
    mutating func flush() -> [Key]
    static let escapeDelay: Duration = .milliseconds(50)
}
```

- [ ] **Step 1: Write failing tests** (byte sequences in hex): `09` → tab; `1B 5B 5A` → backTab; `0D` and `0A` → enter; `7F` and `08` → backspace; `20` → character(" "); `1B 5B 41/42/43/44` → up/down/right/left; `1B 4F 41` (application mode) → up; `1B 5B 35 7E` / `36 7E` → pageUp/pageDown; `1B 5B 48`, `1B 5B 31 7E`, `1B 4F 48` → home; `1B 5B 46`, `1B 5B 34 7E`, `1B 4F 46` → end; `03` → control("c"); `1A` → control("z"); `0C` → control("l"); UTF-8 `C3 A9` → character("é"); a 4-byte emoji → one character; SGR mouse `1B 5B 3C 30 3B 31 30 3B 35 4D` → mouseDown(column: 9, row: 4); the matching release (`6D` final) → nothing; `1B 5B 3C 36 34 3B …4D` → scrollUp, `36 35` → scrollDown.
  - Split delivery: `1B` then `5B 41` in a second `feed` → one `up`, no escape; a UTF-8 character split across feeds → one character.
  - A lone `1B` returns nothing from `feed` and `.escape` from `flush`; `1B 1B 5B 41` → escape then up.
  - Unknown CSI sequences (for example `1B 5B 32 30 30 7E`, bracketed paste start) are consumed whole and produce nothing; a CSI longer than 64 bytes is abandoned without producing keys.
  - Invalid UTF-8 bytes produce nothing and do not stall later input.
  - 10,000 random bytes from a fixed seed never trap.

- [ ] **Step 2: Run** `swift test --filter KeyDecoder`. Expected: FAIL.

- [ ] **Step 3: Implement** as an explicit state machine (ground, escape, CSI, SS3, UTF-8 continuation).

- [ ] **Step 4: Run** `swift test --filter KeyDecoder`. Expected: PASS.

- [ ] **Step 5: Commit** `Decode terminal input into keys`.

---

### Task 8: View state and frames

**Files:**
- Create: `View/ViewState.swift`, `View/Frame.swift`
- Test: `ViewStateTests.swift`, `FrameTests.swift`

**Interfaces:**
- Consumes: `LaidOutDocument`, `RenderedLine`, `Key`, `Document`.
- Produces:

```swift
enum Effect: Sendable, Equatable {
    case toggle(taskIndex: Int)
    case copyCodeBlock(Int)
    case setMouseReporting(Bool)
    case suspend, quit
}
enum Mode: Sendable, Equatable {
    case reading
    case search(text: String)                 // typing a search
    case outline(selected: Int)               // headings overlay
    case copyChoice(blocks: [Int])            // several code blocks visible, awaiting a letter
}
struct TerminalSize: Sendable, Equatable { var columns: Int; var rows: Int }
struct ViewState: Sendable, Equatable {
    var top = 0                               // index of the first visible rendered line
    var focus: Stop?
    var sideways = 0                          // cells scrolled for sideways tables
    var mode: Mode = .reading
    var searchText: String?                   // the active search, after Enter
    var isMouseOn = false
    var notice: String?
    var size: TerminalSize

    /// Rows available for the document (rows minus the status bar), at least 0.
    var viewportHeight: Int { get }

    mutating func handle(_ key: Key, document: Document, layout: LaidOutDocument) -> [Effect]
    /// Re-fit after a resize or a new layout, keeping `sourceLine` at the top
    /// and the focus where it still exists.
    mutating func adopt(layout: LaidOutDocument, document: Document,
                        keepingSourceLine line: Int, previousFocus: (stop: Stop, text: String)?)
    /// The source line currently at the top of the view.
    func topSourceLine(in layout: LaidOutDocument) -> Int
}
enum Frame {
    /// Exactly `size.rows` lines, each at most `size.columns` cells wide.
    static func compose(state: ViewState, document: Document, layout: LaidOutDocument,
                        title: String, canTick: Bool) -> [StyledLine]
}
```

- [ ] **Step 1: Write failing tests** for `handle` in `.reading` (a fixture with three headings and five tasks, laid out at 60 × 20 unless stated):
  - `tab` from no focus focuses the first stop; repeated `tab` walks `document.stops` in order and stops at the last (no wrap); `backTab` walks back and stops at the first; `]` and `[` move to the next and previous heading, skipping tasks.
  - Moving focus to a stop outside the view scrolls so its line is the third row from the top (or as near as the document's ends allow); a stop already visible does not scroll.
  - `character(" ")` and `enter` on a focused task → `[.toggle(taskIndex:)]`; on a focused heading or no focus → no effect.
  - `down`/`j`, `up`/`k` scroll one line; `pageDown` or `control("f")`, and `pageUp` or `control("b")`, scroll by `viewportHeight - 1`; `g`/`home` to the top; `G`/`end` to the bottom; scrolling never passes either end; `scrollUp`/`scrollDown` scroll three lines.
  - `right`/`left` change `sideways` by 8 cells, clamped to 0 and to `layout.widestTableOverflow`; they do nothing when no table scrolls sideways.
  - `/` enters `.search("")`; characters append; `backspace` removes; `enter` with text sets `searchText`, returns to reading and moves `top` to the first match at or after the current top (case-insensitive, plain text of rendered lines); `enter` with empty text clears `searchText`; `escape` cancels. `n` and `N` move to the next and previous match, wrapping, and set `notice` to `No matches` when there are none.
  - `o` enters `.outline(selected:)` at the heading of the section at the top of the view; `up`/`down`/`j`/`k` move, clamped; `enter` focuses that heading, scrolls to it and returns to reading; `escape` or `o` closes. With no headings, `o` sets `notice` to `No headings`.
  - `c` with exactly one code block visible → `[.copyCodeBlock(n)]`; with several → `.copyChoice` listing them in order, and a following `a`, `b`, … → the matching effect and back to reading; any other key cancels; with none visible → `notice` `No code block in view`.
  - `m` toggles `isMouseOn` and returns `[.setMouseReporting(newValue)]`; `mouseDown` on the first line of a task focuses it and returns its toggle; on any other row does nothing.
  - `q`, `control("c")` → `[.quit]`; `control("z")` → `[.suspend]`; `control("l")` → no effect (the controller redraws on every key).
  - Any key clears a previous `notice`.
  - `adopt`: after a layout at a different width, the line whose `sourceLine` matches is at the top; focus on `.task(2)` survives when the new document's task 2 has the same text, moves to the nearest stop at or after the same source line when it does not, and becomes nil for an empty document; `top` is clamped when the document shrank.
  - Sizes (Review Focus 3): with size 1 × 1, 10 × 3 and 0 × 0, every key in a fixed list of 30 returns without trapping, and `viewportHeight` is never negative.

- [ ] **Step 2: Write failing tests** for `Frame.compose` (snapshot style):
  - the focused stop's first line shows `> ` in the gutter and other lines two spaces; the focus line is bold;
  - the last row is the status bar in reverse video: file title, ` › ` and the current section's heading text (the section at the top of the view), then right-aligned `done/total done` for the whole document and the position as a percentage; with no tasks the count is omitted; a `notice` replaces the left part; when `canTick` is false the status bar ends with `read-only`;
  - the status bar is truncated to the width and never wraps; at 20 columns it still shows the percentage;
  - in `.search`, the status bar shows `/` and the text typed; active search matches are shown in reverse video;
  - `.outline` draws a bordered box over the document listing headings indented by level with `done/total` for sections that have tasks (rolled up), the selected one reversed, scrolled to keep the selection visible, sized to at most the terminal less two cells each way;
  - `.copyChoice` shows a bracketed letter at the right end of each listed code block's first visible line;
  - lines with `scrollsSideways` are shifted by `state.sideways`; other lines are not;
  - every returned line is at most `size.columns` cells, and exactly `size.rows` lines are returned, for sizes 1 × 1, 10 × 3, 60 × 20 and 200 × 50, in every mode.

- [ ] **Step 3: Run** `swift test --filter "ViewState|Frame"`. Expected: FAIL.

- [ ] **Step 4: Implement.** `ViewState` and `Frame` are pure: no input/output, no clocks.

- [ ] **Step 5: Run** the same filter. Expected: PASS.

- [ ] **Step 6: Commit** `Add the viewer's state machine and frame composition`.

---

### Task 9: Remembering positions

**Files:**
- Create: `State/PositionStore.swift`
- Test: `PositionStoreTests.swift`

**Interfaces:**
- Produces:

```swift
struct SavedPosition: Sendable, Equatable, Codable {
    var sourceLine: Int
    var focusKind: String?        // "heading" or "task"
    var focusIndex: Int?
    var focusText: String?        // heading text or task line text, to re-find it
}
struct PositionStore: Sendable {
    /// Default: ~/Library/Application Support/mdPreview/terminal-positions.json
    init(fileURL: URL = PositionStore.defaultURL)
    static let maximumEntries = 500
    func position(for document: URL) -> SavedPosition?
    func save(_ position: SavedPosition, for document: URL)
}
```

- [ ] **Step 1: Write failing tests** (each with a store in a temporary directory): save then read returns the position; documents are keyed by their real path (a symlink and its target share one entry); saving a 501st document drops the least recently saved; a missing store file → nil and no error; a corrupt store file → nil, and the next save replaces it; the store's directory is created if absent with mode 0700 and the file written with mode 0600; a save is atomic (a reader never sees a partial file: write to a temporary file in the same directory, then rename); an unwritable location makes `save` do nothing rather than throw or trap; standard input has no entry (callers do not save for it).

- [ ] **Step 2: Run** `swift test --filter PositionStore`. Expected: FAIL.

- [ ] **Step 3: Implement** with `JSONEncoder`/`JSONDecoder`. The store file holds a version number (1) so its shape can change later. This file is the tool's own state, so an atomic replace is correct here; the rule against replacing files applies to documents only.

- [ ] **Step 4: Run** `swift test --filter PositionStore`. Expected: PASS.

- [ ] **Step 5: Commit** `Remember the reading position for each document`.

---

### Task 10: The terminal itself

**Files:**
- Create: `Terminal/Terminal.swift`, `Terminal/Signals.swift`, `Tests/MDPreviewTerminalTests/Support/PseudoTerminal.swift`
- Test: `TerminalTests.swift`

**Interfaces:**
- Consumes: `KeyDecoder`, `Key`.
- Produces:

```swift
@MainActor final class Terminal {
    /// Opens /dev/tty for input and output (so piped standard input still
    /// leaves the keyboard usable). Nil when there is no controlling terminal.
    init?()
    var size: TerminalSize { get }             // defined in Task 8; if this task runs first, define it here
    /// Raw mode, alternate screen, hidden cursor. Idempotent.
    func enter()
    /// Undoes `enter`. Idempotent, and safe to call from `atexit`.
    func leave()
    func setMouseReporting(_ on: Bool)
    /// Writes one whole frame inside a synchronised-output bracket.
    func draw(_ lines: [String])
    /// Calls back on the main actor for each key, and for each size change.
    func start(onKey: @escaping @MainActor (Key) -> Void, onResize: @escaping @MainActor () -> Void)
    /// Leave, stop the process as Ctrl-Z would, and re-enter on continue.
    func suspend()
    var supportsColour: Bool { get }         // false when NO_COLOR is set or TERM is "dumb"
}
// Test support:
final class PseudoTerminal {
    /// Runs the built `mdpreview` with these arguments under a pty of this size.
    init(arguments: [String], columns: Int, rows: Int, environment: [String: String] = [:]) throws
    func send(_ bytes: String)
    /// Everything written to the pty so far.
    func waitForOutput(containing text: String, timeout: Duration) async throws -> String
    func resize(columns: Int, rows: Int)
    func signal(_ signal: Int32)
    func waitForExit(timeout: Duration) async throws -> Int32
    /// The pty's terminal settings, to check they were restored.
    var isInCanonicalEchoMode: Bool { get }
}
```

- [ ] **Step 1: Write the `PseudoTerminal` helper** using `openpty` and `posix_spawn` (or `Process` with the pty's secondary as all three standard streams), locating the built `mdpreview` beside the test bundle. Confirm how SwiftPM exposes a built executable to a test target on this toolchain before choosing.

- [ ] **Step 2: Write failing tests** using a hidden diagnostic mode, `mdpreview --terminal-check`, added in this task (not listed in help), which enters the terminal, draws one frame containing the text `READY <columns>x<rows>`, echoes each key it receives as a line `KEY <description>`, and quits on `q`:
  - output contains the enter sequences (alternate screen on, cursor hidden) before `READY 80x24` and, after `q`, the leave sequences (cursor shown, alternate screen off) in that order; exit status 0; the pty is back in canonical echo mode;
  - sending the bytes for Tab, Shift-Tab, an arrow key and `é` yields the matching `KEY` lines;
  - a lone ESC yields `KEY escape` after the escape delay;
  - `resize` to 100 × 30 yields `READY 100x30`;
  - Review Focus 2, each ending with the leave sequences present and canonical echo mode restored: Ctrl-C (byte `03`) → exit status 0; `SIGTERM` → exit status 143; `SIGHUP` → 129; `SIGINT` sent as a signal → 130; a deliberate trap triggered by the diagnostic key `!` → the process dies from its signal after restoring;
  - Ctrl-Z (byte `1A`) leaves the alternate screen and stops the process; `SIGCONT` re-enters and redraws `READY`;
  - with `TERM=dumb` or `NO_COLOR=1` in the environment the diagnostic reports `COLOUR off`, otherwise `COLOUR on`;
  - with no controlling terminal (spawned without a pty), `--terminal-check` exits with status 70 and the message `mdpreview: no terminal available`.

- [ ] **Step 3: Run** `swift test --filter Terminal`. Expected: FAIL.

- [ ] **Step 4: Implement.**
  - Sequences: enter `ESC[?1049h` (alternate screen), `ESC[?25l` (hide cursor), `ESC[?7l` (no auto-wrap); leave is the reverse, plus mouse reporting off (`ESC[?1000l ESC[?1006l`) and `ESC[0m`. Mouse on: `ESC[?1000h ESC[?1006h`. A frame is `ESC[?2026h`, cursor home, each line followed by erase-to-end-of-line, `ESC[?2026l`.
  - Raw mode with `cfmakeraw`-equivalent flags, saving the original `termios`; `leave` restores exactly what was saved.
  - Input: a `DispatchSource` read source on the tty descriptor, on the main queue; after each read schedule `flush` after `KeyDecoder.escapeDelay` unless more bytes arrive.
  - Size: `ioctl(TIOCGWINSZ)`; a zero result falls back to 80 × 24. Resize: a `DispatchSource` signal source for `SIGWINCH`.
  - Termination signals `SIGTERM`, `SIGHUP`, `SIGINT`, `SIGQUIT`: dispatch signal sources that call `leave` and exit with 128 + the signal number.
  - Crash signals `SIGSEGV`, `SIGBUS`, `SIGILL`, `SIGTRAP`, `SIGABRT`, `SIGFPE`: a `sigaction` handler that uses only async-signal-safe calls (`write` of a pre-built byte string, `tcsetattr` with the saved settings), then restores the default action and re-raises. The byte string and saved settings live in storage prepared before the handler is installed.
  - `atexit` calls the same restore.

- [ ] **Step 5: Run** `swift test --filter Terminal` five times in a row. Expected: PASS every time.

- [ ] **Step 6: Commit** `Drive the terminal: raw mode, frames, resize and guaranteed restore`.

---

### Task 11: The running viewer

**Files:**
- Create: `App/Controller.swift`, `App/Clipboard.swift`
- Modify: `Run.swift`, `README.md`
- Test: `ViewerTests.swift` (pseudo-terminal, end to end)

**Interfaces:**
- Consumes: everything above; from the core `DocumentLoader`, `FileWatcher`, `TaskToggler`, `MarkdownParser`.
- Produces: the finished tool.

```swift
@MainActor final class Controller {
    init(input: Input, terminal: Terminal, colour: ColourChoice,
         positions: PositionStore = PositionStore(), clipboard: Clipboard = .system)
    /// Runs until the reader quits; returns the exit status.
    func run() async -> Int32
}
struct Clipboard: Sendable { var copy: @Sendable (String) -> Void; static let system: Clipboard }
```

- [ ] **Step 1: Write failing end-to-end tests** with `PseudoTerminal` at 80 × 24 on temporary copies of fixtures (`MDPREVIEW_STATE_DIR` in the environment points the position store at a temporary directory; the controller honours that variable):
  - opening a fixture shows its first heading and a status bar with the file name and `0/3 done`;
  - Tab, Tab, Space ticks the first task: the file on disk differs from the original in exactly one byte (`[ ]` → `[x]`), the screen shows `[x]`, the status bar shows `1/3 done`, and focus stays on that task;
  - Space again unticks it and the file is byte-identical to the original;
  - Review Focus 5:
    - another process appends a task to the file: within 2 s the screen shows it and the top line is unchanged;
    - the file is replaced by rename with different content: the screen updates;
    - the file is replaced between display and Space such that the focused task's line moved: no byte of the new file changes, and the status bar shows `File changed — try again`;
    - the file is made read-only then Space: unchanged file, status bar `Cannot tick: file is read-only`;
    - the file is deleted: status bar `File removed`, the document stays on screen, and re-creating the file shows the new content;
  - resize to 40 × 10 while scrolled: the heading that was at the top is still at the top;
  - quitting and reopening the same file returns to the same top line and focus; reopening after the file lost that task falls back to the saved line;
  - `mdpreview -` with a document piped on standard input displays it, accepts keys from the pty, shows `read-only` in the status bar, and Space on a task shows `Cannot tick: reading from standard input`;
  - a file with invalid UTF-8 displays, and Space shows `Cannot tick: file is not valid UTF-8`;
  - `c` on a view with one code block passes that block's exact text to the clipboard (tests set `MDPREVIEW_CLIPBOARD_FILE`, which makes the system clipboard write to that file instead) and shows `Copied 3 lines`;
  - a Swift code block appears first without colour and gains colour codes within the highlighter's timeout, with no change to the line at the top;
  - `m` then a mouse-down sequence on a task's row ticks it; after `m` again the same sequence does nothing;
  - opening a missing file prints `mdpreview: no such file: <path>` on standard error without entering the alternate screen, status 66;
  - with `NO_COLOR=1` the output contains no colour codes (30–37, 90–97) but does contain bold.

- [ ] **Step 2: Run** `swift test --filter Viewer`. Expected: FAIL.

- [ ] **Step 3: Implement the controller.** Everything runs on the main actor.
  - Start-up order: load (or read standard input) → if that fails, report and return 66 before touching the terminal → `terminal.enter()` → lay out at `terminal.size` → restore the saved position → draw → `watcher.start(baseline: loaded.identity)` → `terminal.start`.
  - Every key: `state.handle` → perform effects → compose → encode → `terminal.draw`.
  - Layout width is `columns - LayoutOptions.gutterWidth`.
  - Tick: `TaskToggler.toggle(document.tasks[i].reference, at: url)`; on success `watcher.markSeen(result.identity)` and reload; on `.fileChanged` reload and set the notice `File changed — try again`; `.notWritable` → `Cannot tick: file is read-only`; `.fileMissing` → `File removed`; `.notUTF8` → `Cannot tick: file is not valid UTF-8`; `.notAFile` → `Cannot tick: not a file`.
  - Reload (after a tick or a watcher `.changed`): load; on failure keep the current document and set a notice (`Cannot read file`); on success, skip everything if the new document equals the current one, otherwise lay out, `state.adopt(…, keepingSourceLine: state.topSourceLine, previousFocus:)`, request highlights, draw. Then `watcher.markSeen(loaded.identity)`.
  - Watcher `.removed` → notice `File removed`; the document stays.
  - Highlights: `HighlightStore.request` with an update callback that lays out again with `known(for:)`, keeps the top source line, and draws.
  - Resize: lay out again at the new width, `adopt`, draw.
  - Notices clear on the next key, or after 4 seconds, whichever comes first.
  - Quit: save the position (not for standard input), `watcher.stop()`, `terminal.leave()`, return 0. `suspend` → `terminal.suspend()` then a full redraw.
  - `Clipboard.system` uses `NSPasteboard.general`; when `MDPREVIEW_CLIPBOARD_FILE` is set it writes the text to that path instead.
  - Colour: `usesColour` is true for `always`, false for `never`, and `terminal.supportsColour` for `auto`. Hyperlinks are emitted unless `TERM` is `dumb`.
  - `run(arguments:)` picks this path when standard output is a terminal and a `Terminal` can be opened; otherwise the plain path from Task 6.

- [ ] **Step 4: Run** `swift test --filter Viewer` three times, then the whole suite. Expected: PASS every time, no warnings, and no `mdpreview` processes left running (`pgrep mdpreview` prints nothing).

- [ ] **Step 5: Try it by hand** in a real terminal on `docs/superpowers/plans/2026-12-04-mdpreview-terminal.md`: Tab through tasks, tick one and untick it, `/` search, `o` outline, resize the window, Ctrl-Z and `fg`, `q`. Record what was tried and anything odd in the report. Restore the plan file to its committed state afterwards.

- [ ] **Step 6: Update `README.md`**: the key table, standard input, `--color`, `--width`, `NO_COLOR`, where positions are stored, and the tool's known limits (no images, colours follow the terminal, mouse off by default). **Commit** `Run the interactive viewer: reload, tick, search, outline and copy`.

---

## After the last task

From a clean checkout of the branch: `swift build -c release` with no warnings; `swift test` passes; `ls -l .build/release/mdpreview` shows a single executable (note its size in the final report); `.build/release/mdpreview --version` prints `mdpreview 0.1.0`. Packaging, signing and Homebrew are plan 4.
