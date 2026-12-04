# mdPreview

mdPreview shows Markdown files as a rendered preview and lets you tick task list items in place, changing exactly one byte of the file. This repository currently holds only the Swift core library (`MDPreviewCore`); the terminal tool and the app are not built yet.

## What the core provides

- Parse: turns Markdown into an immutable `Document` of blocks and inlines using the vendored md4c (`MarkdownParser`). Files over 16 MiB are refused by the loader (`DocumentLoader`) before they are read. Every block records the source line it starts on, and the document carries a headings outline with GitHub-style anchors that are unique within the document.
- Tick: flips one task-list checkbox in the file on disk (`TaskToggler`). It writes a single byte in place and refuses, leaving the file untouched, unless the file still holds the task exactly as the caller last saw it. A file over the loader's limit is refused unread. It returns the new state and the file's identity after the write.
- Watch: reports when the file changes or disappears (`FileWatcher`), using an FSEvents stream on the parent folder so editors that save by renaming a new file over the old one keep being followed. Start it with the identity the loader returned, and after a tick mark the tick's identity as seen, so nothing that lands in between is missed.
- Highlight: turns a code string and a language tag into tokens using the vendored highlight.js 11.12.0, run in JavaScriptCore on a background thread the highlighter owns (`Highlighter`). Each call is `async` and has a deadline (two seconds by default); a call that overruns returns nil, and the highlighter returns nil at once for every call until the overrunning script finishes, so a hostile code block costs its highlighting rather than freezing the tool. The scripts are embedded in the library, so there is no resource bundle.

## Build

```sh
swift build
```

## Test

```sh
swift test
```

To also parse every `.md` file under a folder of your own and check the parser's invariants on each, set `MDPREVIEW_CORPUS`: `MDPREVIEW_CORPUS=~/Documents swift test --filter corpus` (the test is skipped when the variable is unset, and it only reads).

Requires macOS 27 and Swift 6.2 or later.

## Licence

MIT. See `LICENSE`. Third-party notices are in `THIRD-PARTY-NOTICES.md`.
