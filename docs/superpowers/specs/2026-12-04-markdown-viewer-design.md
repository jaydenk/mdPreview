# Markdown viewer for Mac and terminal: design

Date: 2026-12-04
Status: approved 2026-12-04

Names: the project and the Mac app are **mdPreview**. The terminal command
is `mdpreview`, lower case as commands conventionally are. In this document
"the app" means the Mac app.

## 1. Intent

Markdown documents such as plans, TODO lists, specs and READMEs are
currently read in BBEdit, nano or `cat`, which all show raw source. That is
a poor fit for reading, and worse for following instructions step by step.

This project builds two separate tools for people reading Markdown:

- a native Mac app, opened from Finder or with `open`;
- a terminal tool, typically run in a split pane.

Both are viewers. The only change either can make to a file is ticking or
unticking a task-list checkbox. They are for any Markdown file, not just
one author's, and will be published free on GitHub or a personal website.

The main use is following a long checklist document: reading down it,
running the commands in it, ticking steps off and not losing your place.

## 2. Goals, non-goals, anti-goals

### Goals

- Render GitHub-flavoured Markdown readably: headings, lists, task lists,
  tables, fenced code with syntax highlighting, block quotes, links,
  strikethrough, images (app only).
- Tick and untick checkboxes, written back to the file safely.
- Keep your place: through live reloads, through ticking, and between
  sessions.
- Fast navigation in long documents by heading and by checkbox.
- The app feels like a first-class Mac app and supports several themes,
  including user-supplied ones.
- Both tools stay small and start quickly.

### Non-goals (first version)

- Any editing other than checkboxes.
- Mermaid diagrams, maths, footnote rendering beyond plain text.
- A file browser, project list or library.
- Linux or Windows support for the terminal tool.
- Images drawn inside the terminal.
- A Quick Look extension.
- App Store distribution.

### Anti-goals

These would make the project a failure even if everything else worked:

- Changing any byte of a file other than the one checkbox character.
- Overwriting a change another program made to the file.
- Ticking the wrong checkbox.
- Losing the reader's position when the file reloads.
- Growing into an editor.

## 3. What was learnt beforehand

A survey of about 1,430 plan, TODO, progress and README files in the
author's projects found:

| Feature | Share of files |
|---|---|
| Fenced code blocks | about 65% (mostly bash and Swift, then Python, TypeScript, C#) |
| Tables | about 54% |
| Checkboxes | about 39%, with up to 895 in one file |
| Nested checkboxes | 25 files |
| Raw HTML tags | 61 files |
| Images, Mermaid, maths, footnotes | close to none |

Half the files are over 300 lines, one in ten over 1,800, and the longest
is 6,253. Published use widens this: other people's READMEs commonly have
images and raw HTML.

Research results that shaped the design are cited where they apply. Figures
were measured once, on one Mac running macOS 27.2.1, in quick tests. Treat
them as indicative and re-measure during the build.

## 4. Approaches considered

### How the app draws the document

1. **Web view inside a native window (chosen).** Themes are CSS files.
   Tables, images, selection, Look Up, printing and accessibility come with
   the web view. Measured cost: about 70 MB of memory for a 300-line
   document and about 95 MB for 6,000 lines, across the app and three
   helper processes, and 0.4 to 0.8 seconds to first display.
2. **Native text drawing.** Leanest: a plain-text baseline measured about
   25 MB. Apple's modern text system still cannot lay out tables on
   macOS 27 (using a table forces the older system for the whole view), so
   tables, and selection and find across them, would be custom work. Themes
   would be a custom format. One existing app proves it is possible, with a
   large custom engine.
3. **Ready-made SwiftUI Markdown libraries.** Ruled out: the leading one
   has an open crash at about 2,500 lines and no updates since June 2026.

The author chose option 1, accepting the memory cost for CSS themes,
dependable tables and much less custom code.

### The terminal tool

1. **Swift, sharing a core with the app (chosen).** The checkbox write is
   implemented and tested once. No mature Swift terminal UI library exists,
   so the terminal layer is written directly.
2. **Go or Rust with an established terminal UI library.** Mature drawing
   and highlighting, but a second implementation of parsing and write-back,
   which is where an existing tool's bugs clustered.
3. **Use an existing tool (treemd).** It already toggles checkboxes and
   reloads, but lacks the wanted Tab navigation and sideways table
   scrolling. The author chose to build their own.

## 5. Shape of the solution

Three parts in one repository:

```
core (Swift package, no UI)
 ├─ parse Markdown into a document model
 ├─ toggle a checkbox in a file
 ├─ watch a file for changes
 └─ highlight code into tokens
        │
        ├── mdpreview (terminal tool: draws the model with terminal escapes)
        └── app   (Mac app: turns the model into HTML for a web view)
```

The two tools are independent products. Neither launches or depends on the
other. Everything about *what the document contains* and *how a checkbox is
changed* lives in the core, so both behave identically there.

## 6. The core

### 6.1 Parsing

- Parser: **md4c**, vendored as C source in the package (it ships no Swift
  package manifest), using its GitHub dialect.
- Why not Apple's swift-markdown: in testing it failed to recognise task
  items inside block quotes, and reported `- [ ] see [x] here` as ticked.
  Both are bugs in the underlying cmark-gfm task-list code with fixes open
  but unmerged. md4c handled both correctly and reports the exact byte
  offset of each checkbox's mark character.
- md4c is callback-based and produces no tree. The core builds its own
  document model from the callbacks.

### 6.2 Document model

The model must carry at least:

- an ordered list of blocks (heading, paragraph, list, list item, table,
  code block, block quote, thematic break, raw HTML block), with inline
  content (text, emphasis, strong, strikethrough, code, link, image);
- for every block, including each list item and table row, its starting
  source line, used to restore position after a reload (top-level blocks
  alone are too coarse: an 895-item list is one block);
- for every heading: level, text, a GitHub-compatible anchor, source line;
- for every task item: its index among all tasks in the document, ticked
  state, the byte offset of the mark character, the full text of its source
  line, and the heading it sits under;
- for every code block: language tag and raw text.

A "section" is a heading plus everything up to the next heading of any
level. A task belongs to the nearest heading above it. Tasks before the
first heading belong to an implicit top section.

Task counts shown against a heading **roll up**: they include the tasks in
its own section and in every subheading beneath it, so an H2 whose tasks
all sit under H3s still shows a total. Roll-up affects counts only, not
navigation order.

### 6.3 Ticking a checkbox

Input: the path, plus the task's index, expected state and source line text
as they were when the document was last displayed.

Steps:

1. Open the file and read it afresh.
2. Parse it again.
3. Confirm the task at that index exists, has the same line text and the
   expected state, and that the bytes around its offset are `[`, then a
   space or `x`/`X`, then `]`.
4. If anything differs, write nothing. Report "the file changed" so the
   tool reloads and the reader can try again.
5. Otherwise write a single byte at that offset, in place: `x` to tick, a
   space to untick.

The whole sequence uses one open file descriptor, and immediately before
the write the core re-checks the file's identity, size and modification
time against what it read in step 1; any difference is treated as "file
changed".

**Known limit.** No method available on the Mac makes this fully atomic
against another program writing the same file at the same instant: most
editors and all shell tools ignore file locks and coordination. The window
left is the few microseconds between the last check and the one-byte write.
This best-effort guarantee is accepted. The worst outcome inside that
window is one byte written at a stale position.

Why in place: a tick never changes the file's length. In testing, a
one-byte in-place write was the only method that kept the file's identity,
extended attributes and symlinks intact. Atomic replace created a new file,
lost attributes and replaced a symlink with a regular file.

The file is never re-serialised from the model.

Failure cases the core must report distinctly, so each tool can say
something useful: file changed, file missing, no write permission, file not
valid UTF-8, input was not a file (standard input).

### 6.4 Watching for changes

- Watch the **containing folder** using the system file-events service,
  filtered to the file's name, with a short settle delay (around 50 to
  100 ms) before reloading.
- Why: many editors save by writing a new file and renaming it over the
  old one. In testing, a watcher attached to the file itself fired once and
  then went permanently silent.
- After a tool's own tick, the resulting change event must not cause a
  visible reload flicker or a position jump.

### 6.5 Code highlighting

- Engine: **highlight.js** run inside JavaScriptCore, bundled as a resource.
  Measured: about 1 MB for the full build, about 30 ms to load, about 7 ms
  for a first highlight.
- The core returns a list of (kind, text) tokens. The app maps kinds to CSS
  classes; `mdpreview` maps them to terminal colours.
- Loaded only when a document has a code block with a recognised language.
- The script is embedded in the binary so `mdpreview` ships as a single file.
- Rejected: tree-sitter, at 14 MB or more of grammars for the needed
  languages, with per-language query files to maintain.
- Svelte has no maintained grammar; fall back to HTML highlighting.
  Unknown languages are shown unhighlighted.

### 6.6 Input robustness

Published software opens files it has never seen. The core must not crash
on: empty files, a byte-order mark, Windows line endings, tabs, very long
lines, deeply nested lists, malformed tables, unterminated code fences, or
invalid UTF-8. Invalid UTF-8 is displayed on a best-effort basis with
ticking disabled. Very large files (builder to pick a threshold) may be
shown with highlighting turned off.

## 7. The Mac app

### 7.1 Opening and windows

- Standard document-based Mac app, in the viewer role: one document per
  window, system window tabs, Open Recent, window restoration, drag a file
  onto the Dock icon.
- Declares itself able to open Markdown files (`.md`, `.markdown` and the
  common variants) without claiming to be the default. The user can set it
  as default in Finder.
- No sandbox, since it is distributed outside the App Store. It is signed
  with a Developer ID and notarised.
- Minimum system: macOS 27.

### 7.2 Layout

```
┌──────────────────────────────────────────────────────────────┐
│ ● ● ●   ▢ sidebar    plan.md                  3 / 12 ✓    ⌕  │
├───────────────┬──────────────────────────────────────────────┤
│ Overview      │  Task 1: Parser                              │
│ Task 1    2/5 │                                              │
│ Task 2    0/4 │  ☑ Vendor the C sources                      │
│ Task 3    1/3 │  ☑ Add the package target                    │
│ Notes         │  ☐ Build the document model                  │
│               │                                              │
│               │  ┌────────────────────────────── copy ┐      │
│               │  │ swift build                        │      │
│               │  └────────────────────────────────────┘      │
└───────────────┴──────────────────────────────────────────────┘
```

- **Sidebar:** headings outline, indented by level, showing done/total
  where a section has tasks. Clicking scrolls to the heading. The current
  section is highlighted as you scroll. Can be hidden.
- **Toolbar:** sidebar toggle, document title, overall task progress,
  search.
- **Document area:** the web view.

### 7.3 Behaviour

- **Ticking:** click a checkbox. The box changes only after the write
  succeeds. If the file changed underneath, the view reloads and a brief
  notice says so. Undo and Redo reverse a tick through the same checked
  write path.
- **Live reload:** when the file changes, only the changed parts of the
  page are replaced. The page is never reloaded wholesale, so there is no
  flash and the scroll position holds. Position is anchored to the source
  line of the block at the top of the view.
- **Remembering position:** reopening a document returns to where it was
  left.
- **Keyboard:** Tab and Shift-Tab move through headings and checkboxes in
  the same order as `mdpreview` (section 8.3); Space ticks the focused checkbox.
  Option-Tab and Option-Shift-Tab move through every focusable item,
  adding links and copy buttons, following Safari's convention. This keeps
  everything reachable from the keyboard and by VoiceOver without diluting
  the plain Tab order. Standard scrolling keys, Find (⌘F, ⌘G), text size
  (⌘+, ⌘−, ⌘0).
- **Code blocks:** a copy button on each block.
- **Links:** web links open in the default browser. Links to other
  Markdown files open in the app. Links to headings scroll.
- **Print and Export as PDF** through the standard menu items.
- **Standard niceties** expected of a Mac app: complete menu bar, Settings
  window, light and dark mode, full keyboard access, VoiceOver labels on
  custom controls, Reveal in Finder, and a way to open the file in the
  user's editor.

### 7.4 Rendering and safety

- The web view loads one fixed page shell from the app bundle. Document
  content is generated as HTML by the app from the core's model and
  inserted into that shell.
- Scripts in the page are the app's own only. Markdown content can never
  run script: raw HTML in a document passes through an allow-list (for
  example `details`, `summary`, `kbd`, `sub`, `sup`, `br`, `img`, basic
  table and formatting tags); everything else is shown as text. A content
  security policy on the shell backs this up.
- Local images load through a handler that serves image files only,
  resolved relative to the document.
- Remote images are **not loaded by default**, because fetching them
  reveals the reader's address to whoever hosts them. A notice in the
  document offers "Load remote images", and Settings has an always-load
  option.
- Checkbox clicks, copy clicks and scroll position reach the app through
  the web view's message channel.

### 7.5 Themes

- A theme is a CSS file that sets a documented set of variables (colours,
  fonts, spacing, code colours). A fixed base stylesheet handles structure
  and is not themable.
- A theme may provide light and dark variants; if it does, it follows the
  system setting. The window's own appearance follows the active theme so
  the title bar matches.
- Four built-in themes to start (builder to design; suggested: a neutral
  system-like default, a GitHub-like one, a serif reading theme, and a
  high-contrast one).
- User themes are CSS files dropped into a Themes folder under the app's
  Application Support folder. They appear in the theme menu, and a menu
  item opens the folder. A user theme that fails to load falls back to the
  default with a notice.
- The theme is chosen from the View menu and Settings, and applies to all
  windows.

## 8. The terminal tool

### 8.1 Running it

- `mdpreview FILE` opens the file full-screen.
- `mdpreview -` or piped input displays standard input, with ticking disabled.
- If the output is not a terminal (for example piped into another command),
  it prints the rendered document as plain styled text and exits.
- `--help`, `--version`. Further options are left to the builder.
- Mac only, macOS 27 and later.

### 8.2 Layout

```
 Task 1: Parser
 ──────────────
 [x] Vendor the C sources
 [x] Add the package target
>[ ] Build the document model

 │ swift build

 plan.md  ›  Task 1: Parser                    3/12 done   18%
```

A single scrolling document with a one-line status bar: file name, current
section, tasks done, position.

### 8.3 Keys

| Key | Action |
|---|---|
| Tab / Shift-Tab | Next / previous stop. Stops are every heading and every checkbox, in document order, so Tab goes from a heading through that section's checkboxes, then to the next heading. |
| `]` / `[` | Next / previous heading, skipping checkboxes |
| Space or Enter | Tick or untick the focused checkbox |
| ↑ ↓ `j` `k`, Page Up/Down, `g` `G` | Scroll |
| ← → | Scroll a wide table sideways |
| `/`, `n`, `N` | Search, next, previous |
| `o` | Headings outline overlay; pick one to jump |
| `c` | Copy a code block (when several are visible, each is labelled with a letter to choose) |
| `m` | Turn mouse support on or off |
| `q` | Quit |

Exact bindings other than Tab, Shift-Tab and Space are the builder's to
refine; the table sets the intended coverage.

### 8.4 Behaviour

- **Focus is always visible:** the focused heading or checkbox is marked
  and scrolled into view.
- **Ticking** uses the core's checked write. On "file changed" it reloads,
  keeps position and shows a one-line notice.
- **Live reload** keeps position by source line and keeps focus on the same
  stop where it still exists.
- **Remembering position** between runs, per file.
- **Tables:** fit to the pane by wrapping cell text, taking width from the
  widest columns first. If the table still cannot fit at a sensible minimum
  column width, it keeps its shape and scrolls sideways. This avoids the
  crushed columns reported against other tools.
- **Narrow panes:** must be comfortable at 60 to 100 columns. Text wraps to
  the pane; a maximum line width applies in very wide terminals.
- **Colours:** by default only the terminal's own 16 colours plus bold, dim,
  italic and underline, so it always matches the user's scheme. Code tokens
  map to those colours. True-colour themes are a later addition.
- **Links** are emitted as terminal hyperlinks where supported. **Images**
  show their alt text and a link. **Raw HTML** is shown as text.
- **Copy** goes to the Mac clipboard directly.
- **Mouse** is off by default because capturing it breaks the terminal's
  own text selection. When on, clicking a checkbox ticks it.
- **Terminal safety:** the terminal is always restored on exit, including
  on Ctrl-C, a crash, or the window being resized or closed.
- Works in kitty, Ghostty, iTerm2 and Terminal.app, including inside tmux.
  Optional terminal features are detected at run time, never assumed.
- Text width must be computed correctly for wide characters and emoji.

## 9. Constraints

- Swift throughout; macOS 27 minimum; Swift 6.4 and Xcode 27.
- Display text in Australian English.
- Third-party code is limited to md4c and highlight.js, both vendored, and
  Sparkle 2.10.1 in the Mac app target only, for updates, at the author's
  request (2026-12-08). The Swift package (core, terminal tool and the app
  library) has no dependency. Any further dependency needs a reason.
- Network use, both HTTPS and only by the app, is of exactly two kinds:
  (1) remote images, only when the user allows them; (2) Sparkle's update
  check (the appcast on github.com, whose request names the app's version)
  and the update's download, only when the user chooses Check for Updates…
  or has said yes to automatic checks. Sparkle's system profile is off, and
  every install is the user's choice: Sparkle never downloads or installs on
  its own (`SUAllowsAutomaticUpdates` is NO). A release's notes are shown in
  Sparkle's own window, from the signed feed, with no scripts
  (`SUEnableJavaScript` is off by default). The terminal tool uses no network.
- The system's own Translate item in the page's Control-click menu may send
  the selected text to Apple when the reader chooses it; that is the
  system's feature, used at the reader's request, not the app's network use.
- Diagnostics: both tools log through the system log. The app records
  system-provided crash diagnostics locally. Nothing is sent anywhere.
- Each tool keeps its own small state (positions, settings). They do not
  share state.
- Published builds come from a release pipeline, not a laptop: signed,
  notarised, attached to a GitHub release.
- The repository includes a README covering building, running and
  releasing both tools.

## 10. Testing expectations

- **Core:** thorough unit tests. For ticking, every test asserts the file
  differs from the original in exactly one byte. Cover block quotes, nested
  and numbered lists, all three bullet characters, checkbox-like text in
  code fences and inline code, Windows line endings, byte-order mark, tabs,
  multi-byte text, symlinks, read-only files, a file changed between
  display and click, and a file deleted.
- **Corpus:** a set of real-world Markdown fixtures that must parse without
  crashing and with stable results.
- **Watching:** in-place writes, replace-by-rename saves, delete and
  re-create.
- **Terminal tool:** drawing is separated from terminal input and output so
  screens can be tested as text at fixed sizes, including narrow widths and
  wide tables.
- **App:** logic tested directly; the HTML generator tested as text,
  including the raw-HTML allow-list with hostile input.

## 11. Build order

Too large for one plan. Four plans, in this order, each leaving something
usable:

1. **Core:** parsing, model, ticking, watching, highlighting.
2. **Terminal tool:** smaller of the two and exercises the whole core.
3. **Mac app.**
4. **Release:** signing, notarisation, pipeline, Homebrew, README.

## 12. Decisions made on the author's behalf

The author chose: two separate tools, checkbox-only editing, CSS themes,
web view rendering, building the terminal tool, Mac-only, free publication
outside the App Store. Everything below was decided by the designer and is
open to correction:

1. md4c as the parser; highlight.js for code.
2. Tab walks headings and checkboxes as one sequence in document order,
   with `[` and `]` to jump by heading alone.
3. The same Tab and Space behaviour in the Mac app.
4. Remote images off by default in the app.
5. Raw HTML limited to an allow-list.
6. A copy action on code blocks in both tools.
7. Undo and Redo for ticks in the app.
8. Terminal colours follow the terminal; no terminal themes yet.
9. Mouse off by default in the terminal.
10. Sparkle for the app, at the owner's request (2026-12-08): Check for
    Updates…, automatic checks only after the reader says yes, a signed
    appcast on each GitHub release. The terminal tool updates through
    Homebrew or a new download.
11. The app does not claim to be the default Markdown handler.
12. Position is remembered between sessions, separately by each tool.
13. Terminal tool built before the app.
14. No telemetry of any kind.
15. The checkbox write is best-effort against a simultaneous write by
    another program, with the limit described in section 6.3.
16. In the app, plain Tab stops at headings and checkboxes only; Option-Tab
    reaches links and copy buttons as well.
17. Task counts against a heading include its subheadings.
18. MIT as the licence, and `mdpreview` as the lower-case command name.

## 13. Left to the builder

- Repository layout and how the app's Xcode project is produced.
- The exact shape of the document model and the core's public interface.
- How the app patches changed blocks into the page.
- The list of theme variables and the design of the built-in themes.
- The exact raw-HTML allow-list.
- Where and how positions and settings are stored.
- Key bindings beyond Tab, Shift-Tab and Space.
- Thresholds for very large files.
- Choice of release pipeline and Homebrew packaging.

## 14. Settled with the author after review

1. **Name:** mdPreview, for both tools (terminal command `mdpreview`).
2. **Licence:** open source. The author left the choice of licence to the
   designer: **MIT**, the simplest permissive licence, and compatible with
   the two vendored components (md4c is MIT, highlight.js is BSD 3-Clause).
   Their licence notices are included in the repository and in the app's
   acknowledgements.
