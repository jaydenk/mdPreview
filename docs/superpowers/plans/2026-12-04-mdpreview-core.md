# mdPreview Core Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build the shared Swift package that parses Markdown into a document model, ticks a task-list checkbox in a file with a one-byte in-place write, watches a file for changes, and highlights code into tokens.

**Architecture:** One Swift package at the repository root. A C target vendors md4c; a Swift library, `MDPreviewCore`, drives md4c's callbacks to build an immutable value-type document model, and offers three small services around it (toggle, watch, highlight). No UI code. The terminal tool and Mac app are later plans and only consume this library's public interface.

**Tech Stack:** Swift 6.4 (Swift 6 language mode), SwiftPM, Swift Testing (`import Testing`), md4c v0.6.0 (C, vendored), highlight.js 11.12.0 (JavaScript, vendored, run in JavaScriptCore), CoreServices FSEvents.

**Spec:** `docs/superpowers/specs/2026-12-04-markdown-viewer-design.md` (sections 5, 6, 9, 10). Read it before starting. This is plan 1 of 4; plans for the terminal tool, the Mac app and release follow.

## Global Constraints

- Minimum system macOS 27; `swift-tools-version: 6.2` or later; Swift 6 language mode with no concurrency warnings.
- Third-party code is limited to md4c and highlight.js, both vendored in the repository. No package dependencies.
- No network access anywhere in the core.
- All public model types are `Sendable` value types and `Equatable`.
- Line numbers are 1-based. Offsets are byte offsets into the file as it is on disk (a byte-order mark counts).
- A tick changes exactly one byte. The file is never re-serialised from the model.
- Display text, comments and documentation in Australian English.
- Licence is MIT. md4c (MIT) and highlight.js (BSD 3-Clause) notices live in `THIRD-PARTY-NOTICES.md`.
- Work on a branch named `core`, not `main`. Commit messages carry no co-author or session trailers. Never `git add` `TODO.md`. Update `README.md` in any commit that changes how to build or test.
- Fixtures are written for this repository. Never copy files from outside the repository into it.
- Before using an md4c, JavaScriptCore, FSEvents or SwiftPM API, check it against the vendored header or Apple's documentation; do not rely on memory.

## Review Focus

Conditions the spec implies that are most likely to hurt a reader, each pinned by a test in the task named:

1. A file whose content shifted between display and click (lines inserted above the task): the tick must be refused, not land on another checkbox. Task 7.
2. An editor that saves by rename while the document is open: the watcher must keep reporting later saves, and a tick after such a save must hit the new file. Tasks 7 and 8.
3. Checkbox-shaped text that is not a task (inside fenced code, inline code, a link label such as `[x]`, an indented code block): must never be offered as a task. Task 4.
4. Files that are not clean UTF-8 or carry a byte-order mark or Windows line endings: must display, with correct offsets, and never crash. Task 5.
5. Two headings with identical text, or a document with no headings at all: tasks must attach to the right section and anchors must stay unique. Tasks 3 and 4.

---

## File Structure

```
Package.swift
LICENSE
THIRD-PARTY-NOTICES.md
README.md
Sources/
  CMD4C/
    md4c.c  md4c.h  entity.c  entity.h      vendored, unmodified
    include/CMD4C.h                         umbrella: #include "../md4c.h"
  MDPreviewCore/
    Model/Document.swift                    Document, Block, Inline
    Model/Heading.swift                     Heading, anchors
    Model/TaskItem.swift                    TaskItem, TaskReference, Stop
    Parsing/LineIndex.swift                 byte offset -> line number
    Parsing/MarkdownParser.swift            public entry point
    Parsing/ModelBuilder.swift              md4c callbacks -> model
    Files/FileIdentity.swift                device, inode, size, mtime
    Files/DocumentLoader.swift              read + parse a file
    Files/TaskToggler.swift                 the one-byte write
    Files/FileWatcher.swift                 FSEvents on the parent folder
    Highlighting/Highlighter.swift          JavaScriptCore + highlight.js
    Resources/highlight.min.js              vendored
    Resources/languages/*.min.js            vendored extras
Tests/
  MDPreviewCoreTests/
    Support/TempFile.swift                  temp-directory helpers
    Fixtures/*.md                           written for this repo
    ParserBlockTests.swift  ParserPositionTests.swift  TaskTests.swift
    RobustnessTests.swift  LoaderTests.swift  TogglerTests.swift
    WatcherTests.swift  HighlighterTests.swift
```

`entity.c`/`entity.h` are included only if `md4c.c` at v0.6.0 needs them to link; check the upstream `src/` folder.

---

### Task 1: Package, vendored md4c, licence

**Files:**
- Create: `Package.swift`, `LICENSE`, `THIRD-PARTY-NOTICES.md`, `README.md`
- Create: `Sources/CMD4C/` (vendored files and `include/CMD4C.h`)
- Create: `Sources/MDPreviewCore/Parsing/MarkdownParser.swift` (placeholder namespace only)
- Test: `Tests/MDPreviewCoreTests/VendoredParserTests.swift`

**Interfaces:**
- Produces: module `CMD4C` exposing `md_parse`, `MD_PARSER`, `MD_BLOCK_LI_DETAIL` and the `MD_FLAG_*` constants; library product `MDPreviewCore`; test target `MDPreviewCoreTests`.

- [ ] **Step 1: Create branch `core`** and vendor md4c from `https://github.com/mity/md4c` at tag `v0.6.0`, files from `src/`, unmodified. Record the tag and commit hash in `THIRD-PARTY-NOTICES.md` with md4c's MIT notice.

- [ ] **Step 2: Write `Package.swift`**: platforms `[.macOS("27.0")]`; targets `CMD4C` (C), `MDPreviewCore` (depends on `CMD4C`), `MDPreviewCoreTests` (depends on both, `resources: [.copy("Fixtures")]`); `swiftLanguageModes: [.v6]`.

- [ ] **Step 3: Write the failing test**

```swift
import Testing
import CMD4C

@Test func vendoredParserReportsTaskMarkOffset() {
    // "- [x] a": the mark character is at byte 3.
    #expect(firstTaskMarkOffset(in: "- [x] a\n") == 3)
    // Inside a block quote and after multi-byte text on an earlier line.
    #expect(firstTaskMarkOffset(in: "é\n\n> - [ ] b\n") == 9)
}
```

`firstTaskMarkOffset(in:)` is a test-local helper that calls `md_parse` with flags `MD_FLAG_TASKLISTS` and an `enter_block` callback reading `MD_BLOCK_LI_DETAIL.task_mark_offset`.

- [ ] **Step 4: Run** `swift test --filter vendoredParser`. Expected: fails to compile until the helper and umbrella header exist, then PASS.

- [ ] **Step 5: Write `LICENSE`** (MIT, year 2026, holder "Jayden Kerr") and `README.md` (what mdPreview is, in two sentences; `swift build`; `swift test`; a line that the terminal tool and app are not built yet).

- [ ] **Step 6: Commit** `Add Swift package with vendored md4c`.

---

### Task 2: Document model and block/inline parsing

**Files:**
- Create: `Model/Document.swift`, `Parsing/ModelBuilder.swift`
- Modify: `Parsing/MarkdownParser.swift`
- Test: `ParserBlockTests.swift`

**Interfaces:**
- Produces:

```swift
public enum MarkdownParser {
    public static func parse(_ bytes: Data) -> Document
}

public struct Document: Sendable, Equatable {
    public var blocks: [Block]
    public var headings: [Heading]        // Task 3
    public var tasks: [TaskItem]          // Task 4
    public var preambleTasks: Range<Int>  // Task 4
    public var stops: [Stop]              // Task 4
    public var byteCount: Int
    public var isValidUTF8: Bool          // Task 5
}

public struct Block: Sendable, Equatable {
    public var line: Int                  // Task 3; 0 until then
    public var kind: Kind
    public var children: [Block]
    public enum Kind: Sendable, Equatable {
        case heading(level: Int, content: [Inline], headingIndex: Int)
        case paragraph([Inline])
        case list(ordered: Bool, start: Int, isTight: Bool)   // children: listItem
        case listItem(taskIndex: Int?)
        case blockQuote
        case codeBlock(language: String?, text: String)
        case table(alignments: [ColumnAlignment])             // children: tableRow
        case tableRow(isHeader: Bool)                         // children: tableCell
        case tableCell([Inline])
        case thematicBreak
        case html(String)
    }
}
public enum ColumnAlignment: Sendable, Equatable { case none, left, center, right }

public indirect enum Inline: Sendable, Equatable {
    case text(String), softBreak, lineBreak, code(String), html(String)
    case emphasis([Inline]), strong([Inline]), strikethrough([Inline])
    case link(destination: String, title: String?, content: [Inline])
    case image(source: String, title: String?, alt: String)
}
extension Array where Element == Inline { public var plainText: String { get } }
```

- [ ] **Step 1: Write failing tests** in `ParserBlockTests.swift`, one `@Test` per construct, each parsing a short literal and comparing `blocks` (ignoring `line`) with an expected value. Required cases: ATX and setext headings; paragraph with emphasis, strong, strikethrough, inline code, a link with a title, a bare `https://` URL becoming a link; hard and soft breaks; bullet list tight and loose; ordered list starting at 3; nested list; block quote containing a list; fenced code with language `swift` and with no language; indented code; a 3-column table with left/centre/right alignment and an inline-code cell; thematic break; an HTML block (`<details>`); inline HTML (`<kbd>`); an image with alt text containing emphasis (alt is flattened to plain text); entities (`&amp;`, `&copy;`) decoded to characters.

- [ ] **Step 2: Run** `swift test --filter ParserBlock`. Expected: FAIL (types missing).

- [ ] **Step 3: Implement.** `MarkdownParser.parse` calls `md_parse` with flags `MD_FLAG_PERMISSIVEAUTOLINKS | MD_FLAG_TABLES | MD_FLAG_STRIKETHROUGH | MD_FLAG_TASKLISTS` (not `MD_DIALECT_GITHUB`: admonitions and footnotes are out of scope). `ModelBuilder` is a final class passed as `userdata` through `Unmanaged`; it keeps a stack of open blocks and a stack of open inline containers. Rules the tests do not fully determine:
  - Adjacent `MD_TEXT_NORMAL` runs merge into one `.text`.
  - `MD_TEXT_NULLCHAR` becomes U+FFFD.
  - Entity text is decoded using the entity table md4c ships; an unknown entity is kept literally.
  - Any block or span type not listed in the model is treated as a transparent container: its children are kept, the wrapper dropped.
  - A list is tight when md4c's `MD_BLOCK_UL_DETAIL`/`MD_BLOCK_OL_DETAIL` says so.
  - Strings are made from byte slices with `String(decoding:as: UTF8.self)`.
  - A non-zero return from `md_parse` yields a document with the blocks built so far; it never traps.

- [ ] **Step 4: Run** `swift test --filter ParserBlock`. Expected: PASS.

- [ ] **Step 5: Commit** `Parse Markdown blocks and inlines into a document model`.

---

### Task 3: Source lines, headings and anchors

**Files:**
- Create: `Parsing/LineIndex.swift`, `Model/Heading.swift`
- Modify: `Parsing/ModelBuilder.swift`
- Test: `ParserPositionTests.swift`

**Interfaces:**
- Produces:

```swift
struct LineIndex {                       // internal
    init(_ bytes: UnsafeBufferPointer<UInt8>)
    func line(atOffset offset: Int) -> Int          // 1-based
    func lineRange(containing offset: Int) -> Range<Int>   // excludes the line ending
}

public struct Heading: Sendable, Equatable {
    public var index: Int
    public var level: Int            // 1...6
    public var text: String          // plain text
    public var anchor: String        // unique in the document
    public var line: Int
    public var ownTasks: Range<Int>        // Task 4
    public var rolledUpTasks: Range<Int>   // Task 4
}
```

- [ ] **Step 1: Write failing tests.**
  - `LineIndex`: offsets at a line start, mid-line, on the `\n`, at end of file with and without a trailing newline; `\r\n` endings (the `\r` belongs to the line it ends; `lineRange` excludes both `\r` and `\n`).
  - Block lines, on a fixture `Fixtures/positions.md` whose expected line for every block is listed in the test: heading, paragraph, each list item of a nested list, block quote, each table row, fenced code with a language (line of the opening fence), fenced code without a language (line of the opening fence), indented code, a paragraph after a blank-line gap.
  - Headings: `# A`, `## B`, `# A` gives anchors `a`, `b`, `a-1`.
  - Anchor rule cases: `Hello, World!` → `hello-world`; `Task 1: Parser` → `task-1-parser`; `snake_case & kebab-case` → `snake_case--kebab-case`; `Čaj 茶` → `čaj-茶`; a heading that is only punctuation → empty base, made unique as `-1`, `-2` on repeats (first stays empty string).

- [ ] **Step 2: Run** `swift test --filter ParserPosition`. Expected: FAIL.

- [ ] **Step 3: Implement source lines.** md4c reports no block positions, so derive them from pointers it hands back:

```text
An "in-source pointer" is any text or attribute pointer p with
base <= p < base + size. Its offset is p - base. Pointers outside the
buffer (md4c's static strings) are ignored.

Every open block has line == 0 until resolved.
On each text callback:
  if the pointer is in-source:
      L = lineIndex.line(atOffset: offset)
      for each open block with line == 0, innermost outwards: line = L
      lastLine = L
On entering a list item with is_task: resolve from task_mark_offset first.
A fenced code block (fence_char != 0) is resolved by its first code text
to L - 1, the line of the opening fence. Any enclosing block still
unresolved at that moment (a block quote or list item that begins with the
code block) also takes L - 1.
On leaving a block still at line == 0 (thematic break, empty block):
  line = max(lastLine, line of the previous sibling) + 1, capped at the
  last line of the file. This is an approximation and is documented as such.
```

- [ ] **Step 4: Implement headings.** Anchor rule (GitHub's): lowercase the plain text; drop every character that is not a letter, a number, a space, `-` or `_` (Unicode letters and numbers are kept); replace each space with `-`; if the result was already used in this document, append `-1`, `-2`, … choosing the first unused.

- [ ] **Step 5: Run** `swift test --filter ParserPosition`. Expected: PASS.

- [ ] **Step 6: Commit** `Track source lines and build the headings outline`.

---

### Task 4: Tasks, sections, roll-up and navigation stops

**Files:**
- Create: `Model/TaskItem.swift`
- Modify: `Parsing/ModelBuilder.swift`, `Model/Document.swift`
- Test: `TaskTests.swift`

**Interfaces:**
- Produces:

```swift
public struct TaskItem: Sendable, Equatable {
    public var index: Int             // among all tasks, document order
    public var isChecked: Bool
    public var markOffset: Int        // byte offset of the char between [ and ]
    public var line: Int
    public var lineText: String       // the whole source line, no line ending
    public var headingIndex: Int?     // nil before the first heading
    public var reference: TaskReference { get }
}
public struct TaskReference: Sendable, Equatable {
    public var index: Int
    public var isChecked: Bool
    public var lineText: String
}
public enum Stop: Sendable, Equatable { case heading(Int), task(Int) }

extension Document {
    public func progress(in range: Range<Int>) -> (done: Int, total: Int)
    public var progress: (done: Int, total: Int) { get }
}
```

- [ ] **Step 1: Write failing tests.**
  - Recognised as tasks, with `markOffset` asserted by checking the byte at that offset in the source and the bytes either side are `[` and `]`: `- [ ]`, `* [x]`, `+ [X]`, `1. [ ]`, `2) [x]`, nested two levels, inside a block quote, inside a block quote inside a list, a task whose text contains `[x]` later on the line (state must be unchecked).
  - Not tasks (Review Focus 3): `- [ ]` inside a fenced code block; inside an indented code block; `` `- [ ]` `` in inline code; `- [x](http://example.com)`; `- [] no space`; `[ ] not a list item`. Assert `tasks.isEmpty`.
  - `lineText` for a CRLF file excludes `\r`.
  - Sections, on this fixture:

```markdown
- [ ] p0
# A
- [x] a0
## A1
- [ ] a1
- [x] a2
## A2
# B
- [ ] b0
```

  Expect `preambleTasks == 0..<1`; `A.ownTasks == 1..<2`, `A.rolledUpTasks == 1..<4`; `A1.ownTasks == 2..<4`, `A1.rolledUpTasks == 2..<4`; `A2` both empty at `4..<4`; `B` both `4..<5`; `tasks[2].headingIndex == 1`; `progress(in: A.rolledUpTasks) == (2, 3)`; `progress == (2, 5)`.
  - Stops for that fixture: `task 0, heading 0, task 1, heading 1, task 2, task 3, heading 2, heading 3, task 4`.
  - Two headings with the same text each own only the tasks beneath themselves (Review Focus 5).
  - A document with tasks and no headings: every `headingIndex` is nil, `preambleTasks` covers all, `stops` is all tasks.

- [ ] **Step 2: Run** `swift test --filter TaskTests`. Expected: FAIL.

- [ ] **Step 3: Implement.** A task belongs to the most recent heading before it. `rolledUpTasks` for a heading of level *n* runs to the first later heading of level ≤ *n*, or to the end. `Block.Kind.listItem(taskIndex:)` is set for task items.

- [ ] **Step 4: Run** `swift test --filter TaskTests`. Expected: PASS.

- [ ] **Step 5: Commit** `Model task items, section roll-up and navigation stops`.

---

### Task 5: Hostile and unusual input

**Files:**
- Modify: `Parsing/MarkdownParser.swift`, `Parsing/ModelBuilder.swift`
- Create: `Tests/MDPreviewCoreTests/Fixtures/` (a varied set written for this repo: a plan-style checklist, a README with badges and raw HTML, a table-heavy document, a code-heavy document)
- Test: `RobustnessTests.swift`

**Interfaces:**
- Produces: `Document.isValidUTF8`; a parser that never traps on any byte sequence.

- [ ] **Step 1: Write failing tests.**
  - Byte-order mark: `EF BB BF` then `- [ ] a\n` gives one task with `markOffset == 6`, and the first block's line is 1.
  - CRLF document: same blocks as its LF twin; every task's `markOffset` points at its mark byte.
  - Invalid UTF-8 (`0xFF 0xFE` mid-paragraph, and a truncated multi-byte sequence at end of file): `isValidUTF8 == false`, parse completes, text contains U+FFFD. Valid input gives `true`.
  - Each returns without trapping: empty data; only whitespace; a lone `\r`; an unterminated code fence; a table with ragged rows; a 200,000-character single line; lists nested 100 deep; 10,000 block quote markers on one line; a NUL byte in text.
  - Invariant test over every file in `Fixtures/`: for each task, the byte at `markOffset` is one of space, `x`, `X` with `[` before and `]` after; `lineIndex.line(atOffset: markOffset) == task.line`; `stops.count == headings.count + tasks.count`; block lines are non-decreasing in document order.
  - Mutation test: for each fixture, 500 deterministic single-byte mutations (seeded generator; overwrite, insert, delete); each mutated buffer parses without trapping and satisfies the same task invariant.
  - Local corpus test, skipped unless the environment variable `MDPREVIEW_CORPUS` names a directory: every `.md` file under it (skipping `node_modules`, `.git`, `.build`) parses and satisfies the task invariant. Reports the file count.

- [ ] **Step 2: Run** `swift test --filter Robustness`. Expected: FAIL on the byte-order mark and `isValidUTF8` cases at least.

- [ ] **Step 3: Implement.** md4c has no byte-order-mark handling: when the buffer starts with `EF BB BF`, hand md4c the buffer from byte 3 and add 3 to every offset it returns. `isValidUTF8` is a validation pass over the whole buffer. Fix whatever else the tests expose in the builder; do not modify md4c.

- [ ] **Step 4: Run** `swift test`. Expected: all PASS. Also run once with `MDPREVIEW_CORPUS=$HOME/Documents/Development swift test --filter corpus` and note the count in the commit body.

- [ ] **Step 5: Commit** `Harden parsing against unusual and malformed input`.

---

### Task 6: File identity and loading

**Files:**
- Create: `Files/FileIdentity.swift`, `Files/DocumentLoader.swift`, `Tests/MDPreviewCoreTests/Support/TempFile.swift`
- Test: `LoaderTests.swift`

**Interfaces:**
- Produces:

```swift
public struct FileIdentity: Sendable, Equatable {
    public var device: UInt64
    public var inode: UInt64
    public var size: Int64
    public var modifiedSeconds: Int
    public var modifiedNanoseconds: Int
    public init(descriptor: Int32) throws(LoadError)   // fstat
    public init(path: String) throws(LoadError)        // stat, follows symlinks
}
public enum LoadError: Error, Equatable, Sendable {
    case missing, unreadable, notAFile, tooLarge
}
public struct LoadedDocument: Sendable, Equatable {
    public var document: Document
    public var identity: FileIdentity
}
public enum DocumentLoader {
    public static let maximumByteCount = 100 * 1024 * 1024
    public static func load(_ url: URL) throws(LoadError) -> LoadedDocument
}
// Test support:
func withTempDirectory<T>(_ body: (URL) throws -> T) rethrows -> T
```

- [ ] **Step 1: Write failing tests:** loads a file and returns its parsed document and identity; missing path → `.missing`; a directory → `.notAFile`; a file with mode 000 → `.unreadable`; a symlink to a file loads the target and reports the target's inode; identity changes after an append (size) and after replace-by-rename (inode); identity is equal for two reads with no change between.

- [ ] **Step 2: Run** `swift test --filter Loader`. Expected: FAIL.

- [ ] **Step 3: Implement** with `open`/`fstat`/`read` on one descriptor so identity and bytes describe the same file. Files over `maximumByteCount` throw `.tooLarge` before reading.

- [ ] **Step 4: Run** `swift test --filter Loader`. Expected: PASS.

- [ ] **Step 5: Commit** `Load documents with a file identity snapshot`.

---

### Task 7: Ticking a checkbox

**Files:**
- Create: `Files/TaskToggler.swift`
- Test: `TogglerTests.swift`

**Interfaces:**
- Consumes: `MarkdownParser.parse`, `TaskReference`, `FileIdentity`.
- Produces:

```swift
public enum ToggleError: Error, Equatable, Sendable {
    case fileChanged, fileMissing, notWritable, notUTF8, notAFile
}
public enum TaskToggler {
    /// Flips the task and returns its new state.
    @discardableResult
    public static func toggle(_ task: TaskReference, at url: URL) throws(ToggleError) -> Bool
}
// Internal, for tests:
static func toggle(_ task: TaskReference, at url: URL,
                   beforeWrite: () -> Void) throws(ToggleError) -> Bool
```

- [ ] **Step 1: Write a test helper** `assertSingleByteDifference(before: Data, after: Data, at offset: Int, from: UInt8, to: UInt8)` that fails unless the two buffers have equal length and differ at exactly that offset with exactly those bytes.

- [ ] **Step 2: Write failing tests.** Every success case uses the helper.
  - Tick `- [ ] a` → byte becomes `x`; untick `- [x] a` → space; untick `- [X] a` → space; returns the new state.
  - Each list form from Task 4's recognised cases, ticking the last task in a 50-task file.
  - CRLF file; file with a byte-order mark; multi-byte text before the task.
  - Preserved after a tick: inode; POSIX permissions (set 0640 first); an extended attribute set with `setxattr`; a symlink stays a symlink and its target is the file edited.
  - `.fileChanged`, file bytes untouched (Review Focus 1): reference's `lineText` differs from the file; reference's `isChecked` differs; `index` beyond the task count; a line inserted above so the same index now holds different text; the same text now at a different index.
  - `.fileChanged` when `beforeWrite` appends a byte to the file; and when `beforeWrite` replaces the file by rename (Review Focus 2). In both, the file on disk afterwards is exactly what `beforeWrite` left.
  - `.fileMissing` for a deleted path; `.notWritable` for mode 0444; `.notAFile` for a directory; `.notUTF8` for a file containing `0xFF`, bytes untouched.
  - After replace-by-rename with unchanged content, a tick using a reference from before the rename succeeds and edits the new file.

- [ ] **Step 3: Run** `swift test --filter Toggler`. Expected: FAIL.

- [ ] **Step 4: Implement.** The order is the contract:

```text
1. fd = open(path, O_RDWR)        ENOENT -> fileMissing
                                  EACCES, EPERM, EROFS -> notWritable
                                  EISDIR -> notAFile
2. before = fstat(fd)             not a regular file -> notAFile
3. bytes = read whole file from fd
4. invalid UTF-8 -> notUTF8
5. document = parse(bytes)
6. t = document.tasks[task.index] if in range, else fileChanged
   require t.lineText == task.lineText and t.isChecked == task.isChecked
   require bytes[t.markOffset - 1] == '[' and bytes[t.markOffset + 1] == ']'
   require bytes[t.markOffset] in {' ', 'x', 'X'}
   any failure -> fileChanged
7. beforeWrite()
8. require fstat(fd) == before and stat(path) == before, else fileChanged
9. pwrite(fd, one byte, t.markOffset): 'x' to tick, ' ' to untick
   short write or error -> notWritable
10. close(fd) on every path
```

No temporary file, no `Data.write`, no `FileManager` replace.

- [ ] **Step 5: Run** `swift test --filter Toggler`. Expected: PASS.

- [ ] **Step 6: Commit** `Tick task checkboxes with a verified one-byte write`.

---

### Task 8: Watching a file

**Files:**
- Create: `Files/FileWatcher.swift`
- Test: `WatcherTests.swift`

**Interfaces:**
- Consumes: `FileIdentity`.
- Produces:

```swift
public final class FileWatcher: @unchecked Sendable {
    public enum Event: Sendable, Equatable { case changed, removed }
    public init(url: URL,
                settleDelay: Duration = .milliseconds(75),
                queue: DispatchQueue = .main,
                onEvent: @escaping @Sendable (Event) -> Void)
    public func start()
    public func stop()            // idempotent; also runs on deinit
    /// Treat the file's current state as already seen, so the caller's own
    /// write does not come back as a change.
    public func markSeen()
}
```

- [ ] **Step 1: Write failing tests** (each uses a private queue, a short `settleDelay`, and waits on an expectation with a 5-second timeout):
  - an append produces one `.changed`;
  - replace-by-rename produces `.changed`, and a second replace-by-rename produces another (Review Focus 2);
  - five writes within 10 ms produce exactly one `.changed`;
  - delete produces `.removed` once; re-creating the file then produces `.changed`;
  - a change to a sibling file in the same folder produces nothing within 500 ms;
  - a write followed immediately by `markSeen()` produces nothing within 500 ms, and a later write produces `.changed`;
  - `touch` that alters only the modification time produces `.changed`;
  - after `stop()`, a write produces nothing.

- [ ] **Step 2: Run** `swift test --filter Watcher`. Expected: FAIL.

- [ ] **Step 3: Implement.** An FSEvents stream on the file's parent directory with file-level events, delivered on `queue`. Every event for the folder (re)starts a `settleDelay` timer; when it fires, take `FileIdentity(path:)`: failure with a previously present file → `.removed`; an identity different from the last seen → `.changed`; otherwise nothing. The decision rests on the identity comparison, not on which paths FSEvents reported, so coalesced or renamed-path events cannot be missed. Resolve the parent directory's real path once at `start()`.

- [ ] **Step 4: Run** `swift test --filter Watcher` five times in a row. Expected: PASS every time (these tests are timing-sensitive; a flake is a failure to fix, not to retry).

- [ ] **Step 5: Commit** `Watch a file through its parent folder`.

---

### Task 9: Code highlighting

**Files:**
- Create: `Highlighting/Highlighter.swift`, `Sources/MDPreviewCore/Resources/highlight.min.js`, `Resources/languages/powershell.min.js`, `Resources/languages/dockerfile.min.js`
- Modify: `Package.swift` (resources), `THIRD-PARTY-NOTICES.md`, `README.md`
- Test: `HighlighterTests.swift`

**Interfaces:**
- Produces:

```swift
public struct HighlightToken: Sendable, Equatable {
    public var kind: String?     // highlight.js scope, e.g. "keyword", "string",
                                 // "title.function"; nil for plain text
    public var text: String
}
/// Not thread-safe: create and use on one thread or actor.
public final class Highlighter {
    public static let maximumByteCount = 500_000
    public init()
    /// nil when the language is unknown or the code is over the limit.
    public func highlight(_ code: String, language tag: String) -> [HighlightToken]?
    /// The highlight.js language name for a fence tag, or nil.
    public static func canonicalLanguage(for tag: String) -> String?
}
```

- [ ] **Step 1: Vendor highlight.js 11.12.0** from `https://github.com/highlightjs/cdn-release` at tag `11.12.0`: `build/highlight.min.js` (the common-languages build) plus `build/languages/powershell.min.js` and `build/languages/dockerfile.min.js`. Add its BSD 3-Clause notice, tag and commit hash to `THIRD-PARTY-NOTICES.md`.

- [ ] **Step 2: Add the scripts as embedded resources** so a command-line tool linking the library stays a single file: use SwiftPM's `.embedInCode` resource rule. Confirm the rule and the generated accessor's name in the SwiftPM documentation for the installed toolchain first; if it is unavailable, generate a Swift source file holding the bytes with a package plugin. Do not use a resource bundle.

- [ ] **Step 3: Write failing tests.**
  - For each of `bash`, `swift`, `python`, `typescript`, `csharp`, `go`, `yaml`, `json`, `css`, `powershell`: a three-line sample returns non-nil and contains at least one token with a non-nil `kind`.
  - Invariant for each sample: joining every token's `text` equals the input exactly.
  - `let x = "hi"` as `swift` contains a token `("keyword", "let")` and a token of kind `"string"` whose text is `"hi"` including the quotes.
  - Tag mapping: `sh`, `shell`, `zsh` → `bash`; `ts` → `typescript`; `tsx` → `typescript`; `js`, `jsx` → `javascript`; `c#`, `cs` → `csharp`; `py` → `python`; `yml` → `yaml`; `ps1`, `pwsh` → `powershell`; `svelte`, `html`, `vue` → `xml`; `Swift` (any case) → `swift`; `text`, `plain`, `` (empty) and `nosuchlang` → nil.
  - Unknown language returns nil; code over `maximumByteCount` returns nil; empty code returns `[]`.
  - Code containing `</script>`, backticks, `${}` and a NUL character round-trips through the invariant (the code must reach JavaScript as a value, never by string interpolation into script).
  - Nested scopes: a Swift string with interpolation yields tokens whose texts still join to the input; a nested token's `kind` is the innermost scope.
  - Two calls on one `Highlighter` reuse the loaded engine (second call under 20 ms for a 100-line sample).

- [ ] **Step 4: Run** `swift test --filter Highlighter`. Expected: FAIL.

- [ ] **Step 5: Implement.** One `JSContext`, created lazily on first use; evaluate the common build, then each extra language file (check in highlight.js's documentation how a separately built language file registers itself when loaded after the core). Call `hljs.highlight(code, {language, ignoreIllegals: true})` by setting `code` as a context value. Read tokens by walking the result's emitter tree (`result._emitter.rootNode`: nodes have `scope` and `children`, leaves are strings) depth-first, emitting one token per string leaf with the nearest enclosing scope. This property is semi-private; it is acceptable because the library version is vendored and pinned, and the round-trip invariant test will fail loudly if an upgrade changes it. A JavaScript exception returns nil.

- [ ] **Step 6: Run** `swift test`. Expected: all PASS. Then `swift build -c release` and record in the commit body the size the library adds and the time of a first highlight.

- [ ] **Step 7: Update `README.md`** with a short "What the core provides" list (parse, tick, watch, highlight) and the `MDPREVIEW_CORPUS` test switch.

- [ ] **Step 8: Commit** `Highlight code into tokens with vendored highlight.js`.

---

## After the last task

Run `swift test` and `swift build -c release` from a clean checkout of the branch; both must succeed with no warnings. The branch then goes through the finishing-a-development-branch step before plan 2 (the terminal tool) is written.
