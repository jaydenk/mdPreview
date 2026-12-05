# mdPreview

mdPreview shows Markdown files as a rendered preview and lets you tick task list items in place, changing exactly one byte of the file. This repository holds the Swift core library (`MDPreviewCore`) and the terminal tool (`mdpreview`); the Mac app is under construction (see "Mac app" below).

## What the core provides

- Parse: turns Markdown into an immutable `Document` of blocks and inlines using the vendored md4c (`MarkdownParser`). Every block records the source line it starts on, and the document carries a headings outline with GitHub-style anchors that are unique within the document, plus every task-list item.
- Load: reads and parses a file (`DocumentLoader`), returning the document together with the identity (device, inode, size and times) of the file it came from.
- Tick: flips one task-list checkbox in the file on disk (`TaskToggler`). It writes a single byte in place and refuses, leaving the file untouched, unless the file still holds the task exactly as the caller last saw it. It returns the new state and the file's identity after the write.
- Watch: reports when the file changes or disappears (`FileWatcher`), using an FSEvents stream on the parent folder so editors that save by renaming a new file over the old one keep being followed. Start it with the identity the loader returned, and after a tick mark the tick's identity as seen and then reload, so nothing that lands in between is missed.
- Highlight: turns a code string and a language tag into tokens using the vendored highlight.js 11.12.0, run in JavaScriptCore on a background thread the highlighter owns (`Highlighter`). Each call is `async` and has a deadline (two seconds by default); a call that overruns returns nil, and the highlighter returns nil at once for every call until the overrunning script finishes, so a hostile code block costs its highlighting rather than freezing the tool. The scripts are embedded in the library, so there is no resource bundle.

## Size limits

- Documents: 16 MiB. Larger files are refused by the loader before they are read, and by the toggler.
- Code blocks: 100,000 bytes. Longer code is not highlighted.
- Nesting: 256 levels of lists, list items and block quotes, and separately 256 levels of emphasis, strong, strikethrough and link spans. Wrappers nested deeper are dropped and their contents kept.

## Known limits

- A symbolic link that is re-pointed to a file in another folder while open is noticed, but later changes to the new target are not followed.
- A path that becomes a symbolic link after watching starts is not followed to its target.
- Metadata-only changes, such as permissions or extended attributes, are reported as `.changed`.
- On volumes with coarse timestamps, a change that keeps the file's size and lands within the same timestamp granule can be missed by the watcher. (A tick still re-reads the bytes it is about to change, so it is never written over.)
- A task nested deeper than 256 levels appears in `tasks` and `stops`, but no block refers to it.
- Past the inline nesting cap, a link's destination is dropped along with its wrapper; its text is kept.

## Terminal tool

`mdpreview` is a Markdown viewer for the terminal. In a terminal it opens the document full-screen; when its output is not a terminal it prints the rendered document instead.

```sh
swift build
swift run mdpreview plan.md                 # full-screen viewer
cat notes.md | swift run mdpreview          # standard input (up to 16 MiB), read-only; `-` also means it
swift run mdpreview --width 60 plan.md      # wrap text to at most 60 columns
swift run mdpreview README.md | less        # printed, not full-screen
swift run mdpreview --color=always README.md | less -R
```

### Keys

| Key | Action |
|---|---|
| Tab / Shift-Tab | Next / previous stop: every heading and every checkbox, in document order |
| `]` / `[` | Next / previous heading, skipping checkboxes |
| Space or Enter | Tick or untick the focused checkbox; if it has been scrolled out of view, the first press brings it back into view and the next one ticks |
| ↑ ↓ or `j` `k` | Scroll a line |
| Page Up / Page Down (or Ctrl-F / Ctrl-B) | Scroll a page |
| `g` `G` (or Home / End) | Top / bottom |
| ← → | Scroll a wide table sideways |
| `/`, then Enter | Search (Escape cancels); `n` / `N` go to the next / previous match |
| `o` | Headings outline: ↑ ↓ to choose, Enter to jump, `o` or Escape to close |
| `c` | Copy the code block in view to the clipboard; when several are in view, each is labelled with a letter to press |
| `m` | Turn mouse support on or off; when on, clicking a checkbox's mark ticks it, and clicking elsewhere on a heading's or checkbox's line focuses it |
| Ctrl-Z | Suspend (`fg` to come back) |
| `q` or Ctrl-C | Quit |

### Behaviour

- Ticking changes exactly one byte of the file, and only when the file still holds the task as shown. If the file changed in the meantime nothing is written and the status bar says `File changed — try again` after showing the new version. A read-only file, a file that is not valid UTF-8 and standard input cannot be ticked; the status bar says why, and shows `read-only` when ticking is not possible.
- The file is watched: when another program changes or replaces it, the new version is shown, keeping the place by source line and the focus on the same heading or checkbox where it still exists. If the file is deleted the document stays on screen with `File removed`, and the new file is shown if it comes back. Notices clear on the next key or after 4 seconds.
- The place in each file (top line and focus) is remembered between runs, in `~/Library/Application Support/mdPreview/terminal-positions.json`, or in `terminal-positions.json` inside `MDPREVIEW_STATE_DIR` when that is set. Nothing is remembered for standard input.
- Colour: `--color=auto` (the default) uses colour unless `NO_COLOR` is set to a non-empty value or `TERM` is `dumb`; `--color=always` and `--color=never` override that. Without colour, bold, dim, italic, underline and reverse are still used. Links are terminal hyperlinks unless `TERM` is `dumb`.
- Text wraps to the window, or to `--width` columns if that is narrower, and never wider than 100 columns of text. A table too wide to fit keeps its shape and scrolls sideways.

### Printed output

- Text wraps to `--width` columns (80 by default); a table too wide for that is printed whole.
- Piped output has no colour or hyperlinks unless you pass `--color=always`, which also colours code blocks.

### Errors and exit status

- A file that cannot be read is reported on standard error with status 66, before the terminal is touched; nothing is printed to standard output. Closing the reader early, as in `| head -1`, ends quietly with status 0.
- With output to a terminal but no controlling terminal to read keys from, `mdpreview: no terminal available` and status 70.
- `SIGTERM`, `SIGHUP` (a closed pane or window), `SIGINT` or `SIGQUIT` sent to the viewer saves the position, restores the terminal and exits with 128 plus the signal number; so does the terminal going away. (Ctrl-C typed in the viewer is a key, and quits normally.)

### Limits

- No images: an image shows as `[image: alt text]`, linked to its source.
- Colours are the terminal's own 16, so they follow its colour scheme; there are no themes.
- Mouse support is off by default, because capturing the mouse stops the terminal's own text selection.
- Highlighting covers the languages of the bundled highlight.js; code in other languages, or longer than 100,000 bytes, is shown plain.
- A task nested deeper than the core's 256-level cap cannot be focused or ticked.
- Link destinations are not shown where terminal hyperlinks are unavailable, for example when the printed output goes through `less`: only the link text appears.
- How wide an emoji is drawn depends on the terminal; one that draws it at a different width from the viewer's count can misalign that line.
- Very large documents (several MB) are slow, because every tick, reload and resize lays the whole document out again.
- Pasted text is ignored outside search: the viewer turns on bracketed paste, so a paste is never read as keys. In search, the first line of the paste is added to the search text.

## Mac app

The Mac app is built from `App/project.yml` with XcodeGen, on top of the `MDPreviewApp` library in this package. It needs macOS 27, Xcode 27 and `xcodegen` (`brew install xcodegen`).

```sh
Scripts/build-app.sh debug      # or: release
```

The script generates `App/mdPreview.xcodeproj` (git-ignored), builds with `xcodebuild` into `.build/app`, and prints the path of the app: `.build/app/Build/Products/Debug/mdPreview.app` (or `Release`). It is ad hoc signed; Developer ID signing and notarisation come later.

The app opens Markdown files in document windows: a headings sidebar, a toolbar with task progress and Find, and the rendered page, where boxes can be ticked. With nothing to open it shows the Open panel. It has the usual Mac menu bar:

- **File:** Open, Open Recent, Close, Reveal in Finder, Open in your editor (chosen in Settings, otherwise the default app for plain text), Export as PDF, Page Setup and Print. There is no Save: the only change mdPreview makes to a file is a tick.
- **Edit:** Undo and Redo for ticks, Cut, Copy, Paste (for the Find field), Select All, and Find (⌘F, ⌘G, ⇧⌘G, ⌘E).
- **View:** the sidebar, the theme, zoom (⌘0, ⌘+, ⌘−), Load Remote Images for the front document, and full screen.
- **Go:** next and previous heading (⌥⌘↓, ⌥⌘↑), top and bottom (⌘↑, ⌘↓).
- **mdPreview ▸ Settings** (⌘,): theme, whether remote images always load, and the editor. **Acknowledgements** shows `THIRD-PARTY-NOTICES.md`, which the Xcode target copies into the app.

Links to web pages and email addresses open in their usual apps; links to other Markdown files open in mdPreview at the linked heading; links to any other file only reveal it in Finder.

To keep the app out of your real settings while developing, set `MDPREVIEW_APP_SUPPORT_DIR` to a temporary folder and run the binary inside the bundle with a file to open:

```sh
MDPREVIEW_APP_SUPPORT_DIR="$(mktemp -d)" .build/app/Build/Products/Debug/mdPreview.app/Contents/MacOS/mdPreview path/to/file.md
```

The `MDPDocumentBase` target is a few lines of Objective-C. It exists only to tell Swift that `NSDocument`'s `-init` runs off the main thread when documents are read concurrently, which the SDK does not declare.

## Build

```sh
swift build                 # debug build: .build/debug/mdpreview
swift build -c release      # release build: .build/release/mdpreview
```

The `mdpreview` executable is the whole tool: copy it anywhere on your `PATH`. SwiftPM also leaves an `MDPreviewCore_MDPreviewCore.bundle` beside it; that bundle is not needed, because the highlighting scripts are embedded in the executable.

## Test

```sh
swift test
```

The viewer's end-to-end tests run the built `mdpreview` under a pseudo-terminal on temporary copies of their documents. They point `MDPREVIEW_STATE_DIR` at a temporary folder, and set `MDPREVIEW_CLIPBOARD_FILE`, which makes copying write to that file instead of the clipboard. The terminal driver's tests use a hidden `--terminal-check` diagnostic (it can crash on purpose to test the restore path), which the binary accepts only when `MDPREVIEW_TERMINAL_CHECK` is `1`. None of these is needed in normal use.

To also parse every `.md` file under a folder of your own and check the parser's invariants on each, set `MDPREVIEW_CORPUS`: `MDPREVIEW_CORPUS=~/Documents swift test --filter corpus`. The test is skipped when the variable is unset, it only reads, it skips files over 5 MiB, and it does not descend into `node_modules`, `.git` or `.build`.

Requires macOS 27 and Swift 6.2 or later.

## Licence

MIT. See `LICENSE`. Third-party notices are in `THIRD-PARTY-NOTICES.md`.
