# mdPreview

mdPreview shows Markdown files as a rendered preview and lets you tick task list items in place, changing exactly one byte of the file. This repository currently holds only the Swift core library (`MDPreviewCore`); the terminal tool and the app are not built yet.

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

`mdpreview` is a Markdown viewer for the terminal. The full-screen viewer is still under construction; what works today is printing a rendered document when its output is not a terminal.

```sh
swift build
swift run mdpreview README.md | less      # a file
cat notes.md | swift run mdpreview -      # standard input, up to 16 MB
swift run mdpreview --width 60 README.md > out.txt
swift run mdpreview --color=always README.md | less -R
```

- Text wraps to `--width` columns (80 by default); a table too wide for that is printed whole.
- Piped output has no colour or hyperlinks unless you pass `--color=always`, which also colours code blocks.
- Errors go to standard error with status 66 (nothing is printed to standard output). Closing the reader early, as in `| head -1`, ends quietly with status 0.
- Run `swift run mdpreview --help` to see all the options and the keys the viewer will support.

## Build

```sh
swift build
```

## Test

```sh
swift test
```

To also parse every `.md` file under a folder of your own and check the parser's invariants on each, set `MDPREVIEW_CORPUS`: `MDPREVIEW_CORPUS=~/Documents swift test --filter corpus`. The test is skipped when the variable is unset, it only reads, it skips files over 5 MiB, and it does not descend into `node_modules`, `.git` or `.build`.

Requires macOS 27 and Swift 6.2 or later.

## Licence

MIT. See `LICENSE`. Third-party notices are in `THIRD-PARTY-NOTICES.md`.
