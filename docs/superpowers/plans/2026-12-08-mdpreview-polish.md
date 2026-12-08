# mdPreview Polish (0.2.0) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Version 0.2.0: the polish a discerning Mac user expects, in both tools, plus the outstanding items, plus Sparkle updates for the Mac app.

**Architecture:** Every change lands in the existing parts: the terminal tool's pure reducer (`ViewState`), layout and screen composer gain keys, overlays and link handling, tested headless by reducer and pseudo-terminal tests; the Mac app gains menu commands, window behaviour and page messages in `MDPreviewApp` (tested with `swift test`, no window ever ordered front), with what only a screen shows added to `docs/app-manual-checks.md`; the release scripts gain checks tested by `Scripts/test-release.sh`. Sparkle lives only in the Xcode app target (`App/`), behind a small protocol in `MDPreviewApp`, so the Swift package itself stays dependency-free.

**Tech Stack:** Swift 6.4 (Swift 6 language mode), SwiftPM, Swift Testing, AppKit, WebKit, Darwin termios, Bash 3.2, XcodeGen 2.49, GitHub Actions, Homebrew, Sparkle 2.10.1 (app target only).

**Spec:** `docs/superpowers/specs/2026-12-04-markdown-viewer-design.md`, with the decided scope `.superpowers/sdd/2026-12-08-polish/scope.md` (items A1-A19, B1-B15, C1-C6; A19 is Sparkle, added by the owner on 2026-12-08 and recorded only here).

**Release state:** 0.1.0 is tagged (`v0.1.0` on 0a2922c) and its draft release must not be touched by any task. All work is on branch `polish`, made from `main`. Nothing is pushed until the owner says so.

**Where this plan extends the design** (each named again in its task): Back and Forward (A12), a bundled Help document (A2), link hover overlay (A7), the terminal's hand-off keys and link following (B5, B14), OSC 52 copying (B3), and Sparkle updates (A19), which reverses the design's non-goal "An in-app auto-updater" and decision 12.10 at the owner's request.

**Left out, for the owner to overrule:**
- App: AppleScript dictionary, Shortcuts / App Intents, Handoff, a URL scheme (`open -a` already scripts a viewer); Quick Look and Spotlight extensions (design non-goals); the layered macOS 27 icon (needs Icon Composer, which only the owner can drive); localisation (no audience yet); "Install Command Line Tool" in the app (the tool is a separate Homebrew formula).
- Terminal: truecolour and colour themes (the 16-colour palette already follows the user's scheme); inline images; count prefixes, marks, key remapping; regular-expression search; several files at once; sharing positions with the app; updating the terminal tool through Sparkle (Homebrew or a manual download only).

## Global Constraints

- macOS 27 deployment target; Swift 6.4, Swift 6 language mode; Xcode 27; Apple silicon only.
- Dependencies: md4c and highlight.js (vendored) as before, plus **Sparkle 2.10.1 for the Mac app target only**, at the owner's request (A19). The Swift package (`Package.swift`: core, terminal tool, `MDPreviewApp`) gains no dependency.
- Network: exactly two kinds, both HTTPS. (1) Remote images, only after the reader allows them. (2) Sparkle's update check (the appcast on github.com) and update download, only when the reader chooses Check for Updates… or says yes to automatic checks. The terminal tool uses no network. No telemetry: Sparkle's system profiling stays off.
- Viewer only: the only change either tool makes to a document is ticking a task through `TaskToggler.toggle`.
- Australian English in all display text and documentation ("Customise", "colour", "licence"); plain-English comments.
- Warnings are errors in the release build (`swift build -c release -Xswiftc -warnings-as-errors`).
- Scripts are `#!/bin/bash`, `set -euo pipefail`, and must run under macOS's bash 3.2 (no associative arrays, no `${x,,}`, no `mapfile`). Shell completions for bash must load under bash 3.2 too.
- The same task that changes behaviour updates its documentation: README, the Help document (once Task 22 has made it), `--help`, the man page (once Task 10 has made it). Every user-visible app command goes into `docs/app-manual-checks.md`; every terminal key into the README keys table, `--help` (generated from `KeyHelp.entries`) and the man page.
- Text from a document never reaches the terminal raw (`Sanitiser` / `ANSIEncoder.neutralisingControls`), nor a window title, overlay or log unneutralised.
- Tests never touch the real clipboard, the real find pasteboard, real defaults or the real Application Support folder; they pass named pasteboards, `UserDefaults(suiteName:)` and temporary folders.
- Local test runs (the owner's standing rule): implementers run only the focused tests for what they changed (`swift test --filter <Suite>` or one `Scripts/test-release.sh` run). The full suite, the app build and the smoke test run on GitHub's CI, one test at a time; not on the owner's Mac, unless a change can only be checked locally, and the task then says so. Nothing an implementer runs may open a window or take keyboard focus unless the task says so and why; app tests never order a window front.
- Before using any API, flag, defaults key or escape sequence, check it against the SDK headers (`xcrun --show-sdk-path`), Apple's documentation, or the tool's own documentation; this plan cites what it checked and makes a verification step where it could not.
- Commits: plain English, no Co-Authored-By, no session links, no "Generated with" footers. `TODO.md` is never added.

## Review Focus

1. **A link destination or file name holding control or bidirectional characters** reaches OSC 8, the plain-output link list, the terminal's window title or the app's hover overlay: nothing from it may act as a control sequence or reorder the text. Tests in Task 4 (title), Task 5 (OSC 8 and link list) and Task 20 (overlay).
2. **Copying through the terminal (OSC 52)** with a code block that holds ESC, BEL or ST, or one larger than the limit: the payload is base64 only, never raw text, and an oversized copy is refused with a notice instead of a truncated or broken sequence. Test in Task 7.
3. **mdPreview Help chosen while the app has no window open** (just launched, all windows closed, or the Open panel showing): the Help document opens in its own window. Test in Task 22.
4. **The find pasteboard holding text another app put there** (several lines, 1 MB, or no string at all): the search field takes only its first line, at most 1,000 characters, and nothing when there is no string. Test in Task 14.
5. **The Homebrew formula generated for a release whose archive predates the man page and completions** (0.1.0 regenerated, or a tap rebuilt from older tags): the formula installs them only from versions that ship them, so `brew install` never fails on a missing file. Test in Task 10.

Also pinned in their tasks: type-select with headings that differ only in case or diacritics (Task 15); a folder named `x.md` dropped on a window (Task 18); a positions file with extreme numbers (Task 1).

---

## Part B: the terminal tool

All of Part B is pure Swift and headless. Reducer tests use the `Viewer` helper in `Tests/MDPreviewTerminalTests/ViewStateTests.swift`; end-to-end tests use `Workspace` and `PseudoTerminal` (`Tests/MDPreviewTerminalTests/Support/PseudoTerminal.swift`), which run the built binary in a pseudo-terminal with its own home and no window.

### Task 1: Crash and decoder fixes (B11, B15) — S, independent

**Files:**
- Modify: `Sources/MDPreviewTerminal/State/PositionStore.swift`, `Sources/MDPreviewTerminal/Input/KeyDecoder.swift:119-125,214-227`, `Sources/MDPreviewTerminal/View/ViewState.swift` (`ViewAnchor`, `anchor(in:)`, `adopt`)
- Test: `PositionStoreTests.swift`, `KeyDecoderTests.swift`, `ViewStateTests.swift`, `ViewerTests.swift`
- Modify: `TODO.md` (tick the three deferred items; never staged)

**Interfaces:**
- Produces: `SavedPosition.clamped() -> SavedPosition` (sourceLine to `1...Int(Int32.max)`, focusIndex to `0...Int(Int32.max)`); `PositionStore.position(for:)` returns only clamped values. `ViewAnchor.topText: String?` (plain text of the top rendered line).

- [ ] **Step 1: Failing tests**

```swift
@Test func extremeNumbersInThePositionsFileAreClamped() throws {   // PositionStoreTests
    // write {"version":1,... "sourceLine": 9223372036854775807, "focusIndex": -9223372036854775808 ...} by hand
    let saved = try #require(store.position(for: file))
    #expect(saved.sourceLine == Int(Int32.max) && saved.focusIndex == 0)
}
@Test func ss3FollowedByAControlByteKeepsTheControl() {             // KeyDecoderTests
    #expect(decoder.feed([0x1B, 0x4F, 0x03]) == [.escape, .character("O"), .control("c")])
}
@Test func rxvtHomeAndEndAreDecoded() {
    #expect(decoder.feed(Array("\u{1B}[7~\u{1B}[8~".utf8)) == [.home, .end])
}
@Test func linesInsertedAboveWithNothingFocusedKeepTheTopLineText() // ViewStateTests: top on "Filler 20.",
    // insert three paragraphs before line 1, adopt: layout.lines[state.top].content.plainText == "Filler 20."
```
Plus a pseudo-terminal test in `ViewerTests`: "A positions file with extreme numbers reopens without crashing" (write the file into the workspace home, open, expect the status bar, quit with status 0).

- [ ] **Step 2:** Run `swift test --filter "PositionStoreTests|KeyDecoderTests|ViewStateTests"`. Expected: FAIL (the extreme-number test crashes the process: that is the bug).
- [ ] **Step 3:** Implement: clamp at the boundary in `PositionStore.position(for:)` (the file is input, so the root cause is trusting it; `refind`'s `abs` then cannot overflow). In `.ss3`, a byte outside `0x40...0x7E` emits `.escape` and `.character("O")` and is reprocessed in ground (return false, as the UTF-8 state does). Add `("7", 0x7E): .home`, `("8", 0x7E): .end`. In `adopt`, when no focus is re-found and the line at `anchor.sourceLine` no longer has `anchor.topText`, use the nearest line with that text within one viewport of the old index, else the current rule.
- [ ] **Step 4:** Run the same filter plus `swift test --filter ViewerTests/extreme`. Expected: PASS.
- [ ] **Step 5:** Commit: `Clamp saved positions, keep control bytes after ESC O, map rxvt Home and End, anchor by the top line's text`.

### Task 2: Keys, the help overlay and --help (B1, B4, B12) — M, independent

**Files:**
- Create: `Sources/MDPreviewTerminal/View/KeyHelp.swift`
- Modify: `View/ViewState.swift` (`Effect`, `Mode`, `handleReading`), `View/ScreenFrame.swift` (help box, status hint), `App/Controller.swift` (`perform`), `Terminal/Terminal.swift` (`repaint()`), `Arguments.swift` (`helpText`), `README.md` (keys table, exit status)
- Test: `ViewStateTests.swift`, `ScreenFrameTests.swift`, `ArgumentsTests.swift`

**Interfaces:**
- Produces: `struct KeyHelp.Entry { let keys: String; let action: String }`, `static let entries: [KeyHelp.Entry]` (the one list of keys; later tasks append to it); `Mode.help(firstRow: Int)`; `Effect.repaint`; `Terminal.repaint()` (writes `CSI 2J` then the next frame in full).

Decisions: `?` opens the help box (the outline's box style), `?`, `q` or Escape closes it, Up/Down/j/k scroll it; the status bar shows `? help` at its left end when there is no notice, section or search and the width allows (reason: the one discoverable key, as `less` shows none and readers asked). `d`/`u` move half a viewport (as in `less`). Ctrl-L asks for a full repaint. Escape in reading mode clears search highlights (`searchText = nil`); later tasks add link focus to what it clears.

- [ ] **Step 1: Failing tests**

```swift
@Test func questionMarkOpensHelpAndEscapeClosesIt() { viewer.press(.character("?")); #expect(viewer.state.mode == .help(firstRow: 0)); viewer.press(.escape); #expect(viewer.state.mode == .reading) }
@Test func dAndUMoveHalfAViewport() { viewer.press(.character("d")); #expect(viewer.state.top == 9) } // 60 × 20: viewport 19, half 9
@Test func controlLAsksForARepaint() { #expect(viewer.press(.control("l")) == [.repaint]) }
@Test func escapeClearsTheSearchHighlight() { /* search "Needle", Enter, Escape */ #expect(viewer.state.searchText == nil) }
@Test func helpBoxListsEveryEntryAndFitsAt60x20()   // ScreenFrameTests: every KeyHelp.entries keys text on some row when scrolled through; no row wider than 60
@Test func statusBarShowsTheHelpHintWhenThereIsRoom() // "? help" in the status bar at 80 columns, absent at 20
@Test func helpTextFits79ColumnsAndHasEnvironmentAndExitStatus() { // ArgumentsTests
    #expect(Arguments.helpText.split(separator: "\n").allSatisfy { String($0).displayWidth <= 79 })
    #expect(Arguments.helpText.contains("ENVIRONMENT") && Arguments.helpText.contains("EXIT STATUS"))
    for entry in KeyHelp.entries { #expect(Arguments.helpText.contains(entry.keys)) }
}
```
- [ ] **Step 2:** Run `swift test --filter "ViewStateTests|ScreenFrameTests|ArgumentsTests"`. Expected: FAIL.
- [ ] **Step 3:** Implement the keys in `handleReading`, the box in `ScreenFrame.drawHelp`, `Terminal.repaint()`. Build `helpText` from `KeyHelp.entries`. ENVIRONMENT lists `NO_COLOR`, `TERM`, `MDPREVIEW_STATE_DIR` (`PositionStore.stateFileURL`) and, after Task 3, `CLICOLOR`/`CLICOLOR_FORCE`; EXIT STATUS lists 0, 64 (usage), 66 (cannot read input), 70 (no terminal), 74 (cannot write output), 128+n (signal), from `Run.swift`.
- [ ] **Step 4:** Run the filter. Expected: PASS. Update README's keys table and exit-status section.
- [ ] **Step 5:** Commit: `Add a help overlay, half-page and repaint keys, and a --help that fits 79 columns`.

### Task 3: Colour rules and rough edges in the look (B9, B13 borders and strikethrough) — S, independent

**Files:**
- Create: `Sources/MDPreviewTerminal/Terminal/ColourPolicy.swift`
- Modify: `Terminal/Terminal.swift:210-213`, `App/Controller.swift:54-58`, `PlainOutput.swift` (`renderPlain`), `Layout/Palette.swift`, `Layout/InlineLayout.swift` (strikethrough marks), `Layout/DocumentLayout.swift` (`LayoutOptions`), README
- Test: `TerminalTests.swift`, `StyleTests.swift`, `PlainOutputTests.swift`, `LayoutTests.swift`

**Interfaces:**
- Produces: `enum ColourPolicy { static func usesColour(_ choice: ColourChoice, environment: [String: String], outputIsTerminal: Bool) -> Bool }`; `LayoutOptions.marksStrikethrough: Bool` (default false).

Checked (bixense.com/clicolors and no-color.org, 8 Dec 2026): an empty value counts as unset; `NO_COLOR` beats `CLICOLOR_FORCE`, which beats `CLICOLOR`; command-line arguments override `NO_COLOR`. Decided order: `--color=always|never` → `NO_COLOR` set → never → `CLICOLOR_FORCE` set and not `0` → always → `CLICOLOR=0` → never → otherwise the terminal decides (`TERM=dumb` or not a terminal → no colour). `NO_COLOR` keeps bold, dim and the other attributes, as today.

Decision: every `.brightBlack` in `Palette` (rules, borders, quote and code bars, list markers, comment and meta tokens) becomes `Style(isDim: true)` with no colour (reason: dim follows the user's foreground on every scheme; bright black is the background on Solarized-style ones). Struck-through text keeps its `~~` marks whenever attributes are not written: plain output without colour. Verify first whether Terminal.app draws SGR 9 (owner's manual check, one line of `printf '\e[9mx\e[0m'`); if it does not, set `marksStrikethrough` in the viewer when `TERM_PROGRAM == "Apple_Terminal"` too, and say so in the README.

- [ ] **Step 1: Failing tests:** `colourFollowsTheFlagThenNoColorThenClicolor(arguments:)` with rows such as `(.auto, ["CLICOLOR_FORCE": "1"], false) → true`, `(.auto, ["NO_COLOR": "1", "CLICOLOR_FORCE": "1"], true) → false`, `(.always, ["NO_COLOR": "1"], false) → true`, `(.auto, ["CLICOLOR": "0"], true) → false`, `(.auto, ["CLICOLOR_FORCE": ""], false) → false`, `(.auto, ["TERM": "dumb"], true) → false`; `paletteUsesNoBrightBlack` (every `Palette` style and token colour is not `.brightBlack`); `plainOutputKeepsStrikethroughMarks` (`~~gone~~` prints as `~~gone~~` with `--color=never`, as `gone` in SGR 9 with `always`).
- [ ] **Step 2:** Run `swift test --filter "TerminalTests|StyleTests|PlainOutputTests|LayoutTests"`. Expected: FAIL.
- [ ] **Step 3:** Implement; `Terminal.supportsColour` and `renderPlain` both call `ColourPolicy.usesColour`.
- [ ] **Step 4:** Run the filter. Expected: PASS. README: a "Colour" paragraph with the order above; Task 2's ENVIRONMENT section gains the two variables.
- [ ] **Step 5:** Commit: `Follow CLICOLOR and CLICOLOR_FORCE, draw rules dim, keep strikethrough marks in plain text`.

### Task 4: Empty input, outside stops and the window title (B13 rest, B10) — S-M, independent

**Files:**
- Modify: `Arguments.swift` (`Input`), `Run.swift`, `PlainOutput.swift` (`openInput`), `Terminal/Terminal.swift` (`init`, `enter`, SIGTSTP), `Terminal/Signals.swift`, `App/Controller.swift`, README
- Create: `Sources/MDPreviewTerminal/Terminal/TerminalTitle.swift`
- Test: `ArgumentsTests.swift`, `TerminalTests.swift`, `ViewerTests.swift`

**Interfaces:**
- Produces: `Input.impliedStandardInput` (no file named, standard input not a terminal); `enum TerminalTitle { static func sequences(forFileName: String, environment: [String: String]) -> (enter: String, leave: String)? }`; `Terminal.init?(titleSequences: (enter: String, leave: String)?)`.

Found while reading: `mdpreview </dev/null` in a terminal opens an empty read-only viewer; with standard output not a terminal it prints nothing and exits 0. Decision: implied standard input that is empty is a usage error, `mdpreview: no file given and standard input is empty`, status 64, both ways; an explicit `-` with empty input still shows an empty document (it is what was asked).

Window title: xterm's ctlseqs gives `CSI 22 ; 0 t` (push icon and window title), `OSC 2 ; text ST` (set), `CSI 23 ; 0 t` (pop). Terminals without push/pop would keep the file name after quitting, so the title is set only where push/pop is supported. Step 1 verifies the list against each terminal's documentation (iTerm2 escape-code docs, Ghostty's, kitty's, WezTerm's); fallback: a terminal not confirmed is left out. Starting list: `TERM_PROGRAM` in `iTerm.app`, `ghostty`, `WezTerm`, or `TERM` = `xterm-kitty`; never inside tmux (`TMUX` set) or for `TERM=dumb`. The title is the file name with controls and bidirectional controls removed, at most 200 characters; standard input sets no title. The pop goes in the crash handler's leave bytes, prepared in `init`.

SIGTSTP from outside (`kill -TSTP`): today it stops the process with the alternate screen up. Fix: catch SIGTSTP through `SignalSources` and run `suspend()`, which sets SIGTSTP to its default action around its own `kill(0, SIGTSTP)` and restores the catch after.

- [ ] **Step 1: Failing tests:** `impliedEmptyStandardInputIsAUsageError` (pseudo-terminal: `/bin/sh -c 'mdpreview </dev/null'` exits 64 and prints the message; `runWithoutTerminal` the same); `titleSequencesOnlyForTerminalsThatPushAndPop` (`["TERM_PROGRAM": "iTerm.app"]` gives `"\u{1B}[22;0t\u{1B}]2;plan.md\u{1B}\\"` and `"\u{1B}[23;0t"`; `Apple_Terminal` → nil; `TMUX` set → nil); `titleDropsControlAndBidiCharacters` (`"a\u{1B}]2;x\u{07}\u{202E}b.md"` → title text `a]2;xb.md`); ViewerTests "An outside SIGTSTP leaves the alternate screen before stopping, and SIGCONT takes it again" (send `SIGTSTP` with `pty.signal`, wait for `alternateScreenOff` in output, `waitForStop`, send `SIGCONT`, wait for `alternateScreenOn` again, quit 0).
- [ ] **Step 2:** Run `swift test --filter "ArgumentsTests|TerminalTests|ViewerTests"`. Expected: FAIL.
- [ ] **Step 3:** Implement as decided.
- [ ] **Step 4:** Run the filter. Expected: PASS. README: errors and exit status, the title, SIGTSTP.
- [ ] **Step 5:** Commit: `Refuse empty implied input, leave the screen on an outside stop, set the window title where it can be put back`.

### Task 5: Absolute links, and links in plain output (B2, B6) — S-M, independent

**Files:**
- Move: `Sources/MDPreviewApp/Page/LinkTarget.swift` → `Sources/MDPreviewCore/Links/LinkTarget.swift` (made `public`; the app imports it; `Tests/MDPreviewAppTests/LinkTargetTests.swift` stays, importing `MDPreviewCore`)
- Create: `Sources/MDPreviewTerminal/Layout/LinkResolver.swift`
- Modify: `Layout/InlineLayout.swift:59,63`, `Layout/DocumentLayout.swift` (`LayoutOptions.documentURL: URL?`), `PlainOutput.swift`, `App/Controller.swift` (passes the file), README
- Test: `LayoutTests.swift`, `PlainOutputTests.swift`

**Interfaces:**
- Produces: `public enum LinkTarget` (unchanged cases, now in the core); `enum LinkResolver { static func destination(_ raw: String, documentURL: URL?, workingDirectory: URL) -> String? }` returning an absolute address or nil (refused schemes, empty, or anything `Sanitiser.cleanLinkDestination` rejects); `PlainOutput.numberLinks(_ lines: [StyledLine]) -> (lines: [StyledLine], destinations: [String])`.

Rules: `#x` → `file:///…/doc.md#x`; relative paths and images → `file://` URLs against the document's folder (standard input: against the working directory; an anchor then has nowhere to point and gets no link); `http`, `https`, `mailto` as written; other schemes get no hyperlink. Plain output without hyperlinks marks each link `text[1]`, the same destination keeping its number, and ends with a blank line, `Links:` and one `  [n] destination` per number (reason: `lynx -dump` style keeps addresses that would otherwise be lost).

- [ ] **Step 1: Failing tests:** `relativeLinkBecomesAFileURL` (in `/tmp/docs/plan.md`, `[x](notes.md)` → span link `file:///tmp/docs/notes.md`); `anchorBecomesTheDocumentsURLWithAFragment`; `javascriptLinkGetsNoHyperlink`; `linkWithControlOrBidiCharactersGetsNoHyperlink` (`"https://a.example/\u{1B}]8;;x"` and `"https://a.example/\u{202E}"` → nil, and the encoded line holds no ESC beyond the encoder's own); `plainOutputNumbersLinksAndListsThemOnce` (two links to one address → one `[1]`; output ends `"\nLinks:\n  [1] https://example.com/\n"`); `plainLinkListNeutralisesControls`.
- [ ] **Step 2:** Run `swift test --filter "LayoutTests|PlainOutputTests|LinkTargetTests"`. Expected: FAIL.
- [ ] **Step 3:** Move `LinkTarget`; `LinkResolver` classifies with it, then cleans with `Sanitiser.cleanLinkDestination`.
- [ ] **Step 4:** Run the filter. Expected: PASS. README: links in the viewer and in printed output.
- [ ] **Step 5:** Commit: `Point terminal hyperlinks at absolute addresses and list link destinations in plain output`.

### Task 6: Search counts, highlighting as you type, smartcase (B8) — M, independent

**Files:**
- Modify: `View/ViewState.swift` (`TextSearch`, `currentMatch`, search handling), `View/ScreenFrame.swift` (status bar, highlighting), `KeyHelp.swift`, README
- Test: `ViewStateTests.swift`, `ScreenFrameTests.swift`

**Interfaces:**
- Produces: `TextSearch.isCaseSensitive(_ text: String) -> Bool` (true when the text holds an uppercase letter); `ViewState.currentMatch: Int?` (index into the matching lines, set by Enter, `n`, `N`); `ViewState.matchStatus(in: LaidOutDocument) -> String?` (`"3/12"`, nil without a search); `ViewState.activeSearchText: String?` (the typed text while searching, else `searchText`).

Decisions: matches count matching lines, as `n` steps by lines; the count shows at the status bar's right, before the percentage, and is dropped first as the width shrinks; while typing, matches are highlighted and the view does not move until Enter (reason: moving under the reader while they type is what `less` avoids).

- [ ] **Step 1: Failing tests:** `searchIsCaseInsensitiveUntilAnUppercaseLetter` ("needle" matches "Needle 5."; "Needle" does not match "needle"); `enterShowsTheMatchPosition` (needlesMarkdown, Enter → `matchStatus == "1/3"`, `n` → `"2/3"`, `N` from the first → `"3/3"`); `typingHighlightsWithoutMoving` (top unchanged, frame row 10 holds reversed "Needle"); existing `searchIsDiacriticSensitive` still passes.
- [ ] **Step 2:** Run `swift test --filter "ViewStateTests|ScreenFrameTests"`. Expected: FAIL.
- [ ] **Step 3:** Implement; `TextSearch.contains` and `ranges` take the compare options from `isCaseSensitive`.
- [ ] **Step 4:** Run the filter. Expected: PASS. README and `KeyHelp.entries` (`/` entry text).
- [ ] **Step 5:** Commit: `Count search matches, highlight as you type, and match case only when the search has capitals`.

### Task 7: Copying over SSH and tmux (B3) — S-M, independent

**Files:**
- Modify: `App/Clipboard.swift`, `App/Controller.swift` (`copy`, `copiedNotice`), `Terminal/Terminal.swift` (`writeControl(_:)`), README
- Test: `TerminalTests.swift` (pure), `ViewerTests.swift`

**Interfaces:**
- Produces: `enum CopyRoute { case pasteboard, terminal }`; `Clipboard.route(environment: [String: String]) -> CopyRoute` (`.terminal` when `SSH_TTY` or `SSH_CONNECTION` is non-empty); `Clipboard.osc52Sequence(for text: String) -> String?` = `ESC ] 52 ; c ; <base64> ESC \`, nil when the base64 exceeds `Clipboard.osc52Limit = 100_000` bytes; `Terminal.writeControl(_ sequence: String)` (written only while the terminal is taken).

Checked (tmux wiki "Clipboard", 8 Dec 2026): tmux's `set-clipboard` defaults to `external`, which forbids applications inside tmux from setting the clipboard; with `on` tmux passes OSC 52 to an outer terminal that has the `Ms` capability. Decision: send plain OSC 52 (no tmux passthrough wrapper, which needs `allow-passthrough`), and document `set -s set-clipboard on`. Step 1 records each target terminal's documented OSC 52 behaviour and size limit (iTerm2 asks permission first; kitty, Ghostty, WezTerm; Terminal.app) in a comment; the 100,000-byte limit stands unless a target documents a smaller one, then that one wins. Over SSH the remote Mac's pasteboard is not touched (it is not the reader's). Notices: `Copied 3 lines through the terminal`; over the limit `Too long to copy through the terminal`. A terminal cannot report success, so the README says so.

- [ ] **Step 1: Failing tests:** `osc52CarriesOnlyBase64` (text `"a\u{1B}]52;c;x\u{07}b"` → sequence equals `"\u{1B}]52;c;" + Data(text.utf8).base64EncodedString() + "\u{1B}\\"`, and between the prefix and the terminator only `[A-Za-z0-9+/=]`); `osc52RefusesPastTheLimit` (75,001 bytes of text → base64 > 100,000 → nil; 75,000 → non-nil); `routeIsTerminalOverSSH`; ViewerTests "Over SSH, c sends the block through the terminal and leaves the pasteboard file alone" (env `SSH_TTY=/dev/ttys999`, output contains the expected OSC 52, `MDPREVIEW_CLIPBOARD_FILE` not created).
- [ ] **Step 2:** Run `swift test --filter "TerminalTests|ViewerTests/copy"`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the filter. Expected: PASS. README: "Copying over SSH and in tmux".
- [ ] **Step 5:** Commit: `Copy through the terminal with OSC 52 over SSH`.

### Task 8: Hand-off keys: editor, the app, Finder (B5) — M, independent (extends the design: section 8.3)

**Files:**
- Create: `Sources/MDPreviewTerminal/App/HandOff.swift`
- Modify: `View/ViewState.swift` (`Effect`), `App/Controller.swift`, `Terminal/Terminal.swift` (leave and re-enter around a child), `KeyHelp.swift`, README
- Test: `ViewStateTests.swift`, `ViewerTests.swift`, new pure tests in `TerminalTests.swift`

**Interfaces:**
- Produces: `Effect.edit(sourceLine: Int)`, `.openInApp`, `.revealInFinder`; `enum HandOff { static func editorCommand(environment: [String: String], file: URL, line: Int) -> [String]?; static let appBundleID = "io.github.jaydenk.mdPreview" }`; `Controller.runChild: @MainActor ([String]) -> Int32` (injectable; live one uses `Process` and waits).

Keys (checked against `handleReading` and `KeyHelp.entries`; none are taken): `e` edits (scope's choice; `less` uses `v`, the owner may prefer it), `A` opens the document in the mdPreview app, `F` reveals it in Finder. Capitals for the two that move focus out of the terminal, so a stray press does not, and so lower-case `f` stays free for `less`'s page-forward habit.
Editor: `$VISUAL`, else `$EDITOR`, run as `/bin/sh -c 'exec $0 "$@"'`-style through `sh -c` so a value with arguments (`code -w`) works as it does for git; `+LINE` is passed only to editors known to take it (`vi`, `vim`, `nvim`, `nano`, `emacs`, `emacsclient`, `micro`, `mg`, `joe`, `ne`, `kak`), by the command's base name. The line is the focused stop's source line, else the top line's. The viewer leaves the alternate screen and raw mode, waits, then takes the terminal again and redraws; the watcher reloads any change. No editor set: notice `Set VISUAL or EDITOR to edit`. Standard input: `Cannot edit standard input`. App: `/usr/bin/open -b io.github.jaydenk.mdPreview <file>`; a non-zero status → `The mdPreview app is not installed`. Finder: `/usr/bin/open -R <file>`.

- [ ] **Step 1: Failing tests:** `editorCommandPassesTheLineToEditorsThatTakeIt` (`["EDITOR": "vim"]` → `["/bin/sh", "-c", …, "vim", "+12", path]`; `["VISUAL": "code -w"]` → no `+12`); `noEditorGivesNil`; reducer `eAEditsTheFocusedStopsLine`, `capitalAOpensInApp`, `capitalFReveals`; ViewerTests "e runs the editor at the line and comes back" (VISUAL = a workspace script that writes `"$@"` to a file; after `e`, the file holds `+N` and the path, and output shows alternate screen off then on again).
- [ ] **Step 2:** Run `swift test --filter "ViewStateTests|TerminalTests|ViewerTests/editor"`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the filter. Expected: PASS. README keys table; `KeyHelp.entries`.
- [ ] **Step 5:** Commit: `Hand the document to the editor, the mdPreview app or Finder`.

### Task 9: Following links (B14) — M-L, needs Tasks 5 and 8 (extends the design: Tab order is unchanged)

**Files:**
- Modify: `View/ViewState.swift` (`linkFocus`, keys), `View/ScreenFrame.swift` (draw the focused link reversed), `App/Controller.swift` (open in place, history), `KeyHelp.swift`, README
- Test: `ViewStateTests.swift`, `ViewerTests.swift`

**Interfaces:**
- Consumes: `LinkResolver.destination`, `LinkTarget.classify` (Task 5); `Controller.runChild` (Task 8).
- Produces: `struct LinkFocus: Equatable { var line: Int; var ordinal: Int; var destination: String }`; `ViewState.linkFocus: LinkFocus?`; `Effect.followLink(String)`, `.goBack`.

Decisions (keys checked free): `l` / `L` move a link focus to the next / previous link in document order, scrolling it into view as Tab does; Tab, `[`, `]` and Escape clear it (Tab still walks only headings and tasks, as the design's 8.3 says). Enter or Space on a focused link follows it: `http`, `https`, `mailto` through `/usr/bin/open`; a Markdown file opens in place (position of the old file saved, title and watcher moved to the new one); another local file is revealed in Finder (as the app does); anything else gets `Not opened: <scheme> links`. Backspace returns to the previous document at its position (history kept for the session, at most 50). Reason: one more focus kind beside the design's Tab order keeps Tab predictable.

- [ ] **Step 1: Failing tests:** `lFocusesTheNextLinkAndScrollsItIn`; `enterOnAFocusedLinkFollowsIt` (`== [.followLink("file:///…/notes.md")]`); `tabClearsLinkFocus`; ViewerTests "A relative Markdown link opens in place and Backspace comes back" (two files; `l`, Enter → status bar shows `notes.md`; Backspace → `plan.md` with the same top line); "A web link is passed to open" (runChild recorder sees `["/usr/bin/open", "https://example.com/"]`).
- [ ] **Step 2:** Run `swift test --filter "ViewStateTests|ViewerTests/link"`. Expected: FAIL.
- [ ] **Step 3:** Implement; the controller's `file`, `title` and identity become one replaceable value.
- [ ] **Step 4:** Run the filter. Expected: PASS. README, `KeyHelp.entries`.
- [ ] **Step 5:** Commit: `Follow links from the keyboard, opening Markdown in place with a way back`.

### Task 10: Man page and completions in the release (B7) — M, needs Tasks 2-9 (the keys are final)

**Files:**
- Create: `Packaging/man/mdpreview.1`, `Packaging/completions/_mdpreview`, `Packaging/completions/mdpreview.fish`, `Packaging/completions/mdpreview.bash`
- Modify: `Scripts/release.sh` (`make_tool_archive`, its caller), `Scripts/tap-files.sh:50-66`, `Scripts/test-release.sh`, `docs/release-checklist.md` (terminal section), `README.md`
- Test: `Scripts/test-release.sh`; `Tests/MDPreviewTerminalTests/ArgumentsTests.swift` (man page lists every key)

**Interfaces:**
- Produces: `make_tool_archive <tool> <licence> <notices> <packaging-dir> <archive.tar.gz> <epoch>`; archive members in order `mdpreview LICENSE THIRD-PARTY-NOTICES.md mdpreview.1 completions/_mdpreview completions/mdpreview.bash completions/mdpreview.fish`.

Checked (docs.brew.sh Formula Cookbook, 8 Dec 2026): `man1.install "mdpreview.1"`; the directory variables `bash_completion`, `zsh_completion` (`share/zsh/site-functions`), `fish_completion` (`share/fish/vendor_completions.d`) exist; the Cookbook does not show `.install` on them, so Step 1 confirms against the Formula API documentation and `brew style`. Formula lines: `bash_completion.install "completions/mdpreview.bash" => "mdpreview"`, `zsh_completion.install "completions/_mdpreview"`, `fish_completion.install "completions/mdpreview.fish"`. These lines and the man line are written only when `Scripts/version-compare.sh <version> 0.2.0` says `same` or `newer` (Review Focus 5).

- [ ] **Step 1: Failing tests** (in `test-release.sh`): `make_tool_archive` holds the seven members in order, modes 644 for documents, byte-identical twice; `tap-files.sh 0.2.0 …` formula contains `man1.install "mdpreview.1"` and the three completion lines; `tap-files.sh 0.1.0 …` contains none of them; `mandoc -T lint Packaging/man/mdpreview.1` reports nothing; `bash -n` (under `/bin/bash`, 3.2) and `zsh -n` and `fish -n` pass on the completions. Swift: `manPageListsEveryKey` (each `KeyHelp.entries` keys text appears in `mdpreview.1`, read via `#filePath`).
- [ ] **Step 2:** Run `Scripts/test-release.sh` and `swift test --filter ArgumentsTests`. Expected: FAIL.
- [ ] **Step 3:** Write the man page (mdoc: NAME, SYNOPSIS, DESCRIPTION, OPTIONS, KEYS, ENVIRONMENT, FILES, EXIT STATUS, SEE ALSO), the completions (options and file names; Markdown extensions first), the archive change and the version-gated formula lines.
- [ ] **Step 4:** Run both. Expected: PASS. The opt-in Homebrew install test in `test-release.sh` (run only on request; it changes this Mac's Homebrew) is for the owner. Checklist: "`man mdpreview` shows the manual; `mdpreview --<Tab>` completes in zsh and fish".
- [ ] **Step 5:** Commit: `Ship a man page and shell completions, installed by the formula from 0.2.0`.

---

## Part A: the Mac app

App tests use `WindowFixture` (`DocumentWindowControllerTests.swift`), `WebHarness` and `MainMenuTests`' `build()`; none orders a window front. Each task adds its lines to `docs/app-manual-checks.md` in the section named.

### Task 11: Context menu, About credits, error suggestions (A1, A6, A18, A13 Settings title) — S, independent

**Files:**
- Modify: `Sources/MDPreviewApp/Page/DocumentPage.swift:72-76,240-252,261-278`, `App/Info.plist:43`, `App/project.yml` (resource), `Sources/MDPreviewApp/UI/MarkdownDocument.swift:74-88`
- Create: `App/Credits.html`
- Test: `DocumentPageTests.swift`, `MarkdownDocumentTests.swift`

**Interfaces:**
- Produces: `DocumentPage.keptMenuItems` gains `WKMenuItemIdentifierCopyLink`, `WKMenuItemIdentifierOpenLink`, `WKMenuItemIdentifierTranslate`, `WKMenuItemIdentifierSpeechMenu` (exported by WebKit; checked in `WebKit.tbd`, macOS 27 SDK); `MarkdownDocument.recoverySuggestion(for: LoadError) -> String`.

Notes: Services has no WebKit identifier. Step 1 reads WebKit's `WebContextMenuProxyMac.mm` (WebKit on GitHub) to learn whether AppKit adds Services after `willOpenMenu` (then nothing to do) or WebKit puts it in before (then keep the item whose submenu is `NSApp.servicesMenu`). Open Link from the context menu may arrive as a navigation of type `.other`, which the policy cancels silently: Step 1 checks the same source; if so, a cancelled main-frame navigation with an `http`, `https`, `mailto` or `file` URL is passed to `onLink` (still classified and refused by `LinkTarget`). Credits.html (read by the About panel from the main bundle, per `NSApplication.h`, `NSAboutPanelOptionCredits`): the MIT licence, the GitHub page, and that Acknowledgements lists the third-party notices. Copyright: `Copyright © 2026 Jayden Kerr. Released under the MIT licence.` Recovery suggestions: too large → `Open it in a text editor instead, or split it into smaller files.`; missing → `It may have been moved or renamed. Choose File ▸ Open… to find it.`; unreadable → `Check that you can read it: select it in Finder and choose File ▸ Get Info.`; not a file → `Choose a Markdown file rather than a folder.` The Settings window's title is already `mdPreview Settings`, which is what the HIG's Settings page asks of a window without panes: no change.

- [ ] **Step 1: Failing tests:** `contextMenuKeepsLinkTranslateAndSpeechItemsInOrder` (synthetic menu with the eight identifiers plus Reload and Inspect Element → kept items in original order, no doubled separators); `openErrorsCarryARecoverySuggestion` (every `LoadError` → `NSLocalizedRecoverySuggestionErrorKey` equals the text above); `infoPlistNamesTheMITLicence` (reads `App/Info.plist` via `#filePath`).
- [ ] **Step 2:** Run `swift test --filter "DocumentPageTests|MarkdownDocumentTests"`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the filter. Expected: PASS. Manual checks, "Links": "Control-click a link → Open Link, Copy Link, Translate, Speech and Services are offered; Open Link opens it as a click would". "Menus": "mdPreview ▸ About mdPreview → credits name the MIT licence and the GitHub page".
- [ ] **Step 5:** Commit: `Restore the link, Translate, Speech and Services context items; credit the licence; suggest a way out of open errors`.

### Task 12: Remote-image wording, live user themes, theme-load timing (A17) — S, independent

**Files:**
- Modify: `Sources/MDPreviewApp/Resources/Web/page.js:161-198,454-492`, `Shared/PageSink.swift`, `Page/DocumentPage.swift` (`setTheme`), `Session/DocumentSession.swift:534-540`, `Themes/ThemeCatalog.swift`, `Page/ResourceServer.swift:281`
- Test: `ThemeCatalogTests.swift`, `DocumentSessionTests.swift`, `PageMessageTests.swift` (WebHarness)

**Interfaces:**
- Produces: `ThemeCatalog.revision(of: Theme) -> String` (`""` for built-ins; modification time and size of a user file); `PageSink.setTheme(id: String, revision: String)`; page `mdp.setTheme(id, revision)` with href `theme.css?id=<id>&rev=<revision>`.

- [ ] **Step 1: Failing tests:** `remoteImageNoticeWordsOneAndMany` (WebHarness: count 1 → text contains `1 remote image.`; 3 → `3 remote images.`; never `image(s)`); `editingTheChosenUserThemeChangesItsRevision`; `refreshThemeResendsWhenOnlyTheRevisionChanged` (fake sink records two `setTheme` calls with the same id); `aThemeLoadThatNeverSettlesStopsHoldingThePlaceAfterTwoSeconds` (WebHarness serves a stylesheet that never answers; after 2.1 s a reload's anchor no longer pulls back); `aScrollWhileTheThemeLoadsIsKept`.
- [ ] **Step 2:** Run `swift test --filter "ThemeCatalogTests|DocumentSessionTests|PageMessageTests"`. Expected: FAIL.
- [ ] **Step 3:** Implement; the session compares `(id, revision)`; `windowDidBecomeKey` already calls `refreshTheme`, so an edit made in another app shows on return. The server ignores `rev`.
- [ ] **Step 4:** Run the filter. Expected: PASS. Manual check, "Themes": "Edit the chosen user theme in another app, come back → the page shows the edit".
- [ ] **Step 5:** Commit: `Word the remote-image bar properly, reload an edited user theme, and stop a stalled theme load holding the page`.

### Task 13: Window placement and the window subtitle (A4, A5) — S, independent

**Files:**
- Modify: `Sources/MDPreviewApp/UI/DocumentWindowController.swift:117-121`, `Session/DocumentSession.swift` (`isReadOnly`), `UI/AppDelegate.swift` (passes other windows)
- Create: `Sources/MDPreviewApp/UI/WindowSubtitle.swift`
- Test: `DocumentWindowControllerTests.swift`, `DocumentSessionTests.swift`

**Interfaces:**
- Produces: `DocumentWindowController.init(…, otherWindows: @MainActor () -> [NSWindow] = …)`; `enum WindowSubtitle { static func text(isMissing: Bool, isReadOnly: Bool, isValidUTF8: Bool, isInsideAppBundle: Bool) -> String }`; `DocumentSession.isReadOnly: Bool` (refreshed on load, reload and after a refused tick).

Verified by reading the code: every window calls `center()` and then takes the one saved frame `MarkdownDocument`, so a second window lands exactly on the first. Fix: with another document window present, cascade from the key (or frontmost) window with `cascadeTopLeft(from:)` and set no autosave name; only the first window saves and restores the frame. Subtitle wording (decision): `File removed`, `Read-only`, `Not valid UTF-8`, joined with ` · `; files inside the app bundle (Help, notices) show none. Reason: short state words, matching the existing notices' vocabulary.

- [ ] **Step 1: Failing tests:** `aSecondWindowCascadesFromTheFirst` (two fixtures' windows, autosaves false, second made with `otherWindows: { [first] }` → frames differ, second's top-left offset down-right); `onlyTheFirstWindowSavesItsFrame`; `subtitleNamesEveryLastingState` (rows for each state, combined `File removed · Not valid UTF-8`, bundle → `""`); `readOnlyFileShowsReadOnly` (chmod 444 temp file → `window.subtitle == "Read-only"`).
- [ ] **Step 2:** Run `swift test --filter "DocumentWindow|DocumentSessionTests"`. Expected: FAIL.
- [ ] **Step 3:** Implement; the session's `onChange` updates `window.subtitle`.
- [ ] **Step 4:** Run the filter. Expected: PASS. Manual check, "Windows": "Open two documents → the second window is offset from the first, not on top of it".
- [ ] **Step 5:** Commit: `Cascade new windows and show lasting file states in the window subtitle`.

### Task 14: Find: the shared find pasteboard, a match count, Jump to Selection (A3) — S-M, independent

**Files:**
- Create: `Sources/MDPreviewApp/UI/FindPasteboard.swift`
- Modify: `UI/DocumentWindowController.swift:350-385,480-497` (search item, `useSelectionForFind`, find), `Page/DocumentPage.swift` (`countMatches`, `revealSelection`), `UI/MainMenu.swift` (Edit ▸ Find), `README.md`
- Test: `DocumentWindowControllerTests.swift`, `MainMenuTests.swift`, `DocumentPageTests.swift`

**Interfaces:**
- Produces: `enum FindPasteboard { static func searchString(from: NSPasteboard) -> String?; static func write(_ text: String, to: NSPasteboard) }` (first line only, at most 1,000 characters, nil without a string); `DocumentWindowController.findPasteboard: NSPasteboard` (live: `NSPasteboard(name: .find)`, checked in `NSPasteboard.h`); `DocumentPage.countMatches(_ text: String) async -> Int`; `enum FindStatus { static func text(count: Int, query: String) -> String }`; `DocumentWindowController.centerSelectionInVisibleArea(_:)` (the standard Jump to Selection action, `NSResponder.h`).

Decisions: the count shows in a small secondary label toolbar item beside the search field: `Not found`, `1 match`, `12 matches`, empty with no query (reason: `WKFindResult` gives only found / not found, so no "3 of 12"). Counting follows WebKit's own matching: Step 1 checks in a WebHarness test whether `WKFindConfiguration` with `caseSensitive = false` matches `résumé` for `resume`, and the counter does the same. Use Selection for Find writes the find pasteboard; the field takes the pasteboard's string when the window becomes key and on Find…; Find Next with an empty field uses it. Jump to Selection: ⌘J, Edit ▸ Find.

- [ ] **Step 1: Failing tests** (named pasteboards `NSPasteboard(name: .init("mdPreview.test.\(UUID())"))`, released after): `findPasteboardTakesTheFirstLineOnly` (`"alpha\nbeta"` → `"alpha"`); `findPasteboardCapsAtOneThousandCharacters` (1 MB → 1,000 characters); `findPasteboardWithNoStringGivesNothing` (only `.png` data → nil); `useSelectionForFindWritesTheFindPasteboard`; `findStatusWording`; `countMatchesFollowsWebKitsMatching` (WebHarness); `jumpToSelectionIsCommandJ` (MainMenuTests: `⌘j` → `centerSelectionInVisibleArea:`).
- [ ] **Step 2:** Run `swift test --filter "DocumentWindow|MainMenuTests|DocumentPageTests"`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the filter. Expected: PASS. Manual checks, "Find and zoom": "Select a word in Safari, ⌘E; switch to mdPreview, ⌘G → finds that word"; "Type a word in Find → the count shows beside the field"; "Select text, scroll away, ⌘J → the selection comes back into view".
- [ ] **Step 5:** Commit: `Share the system find pasteboard, count matches, and add Jump to Selection`.

### Task 15: Sidebar type-select and focus ring (A9) — S, independent

**Files:**
- Modify: `Sources/MDPreviewApp/UI/SidebarViewController.swift:30-55,84`
- Test: `SidebarModelTests.swift`

**Interfaces:**
- Produces: `SidebarModel.typeSelectString(for: SidebarRow) -> String` (the heading text alone, no indent or count); `SidebarModel.nextTypeSelectMatch(_ search: String, in: [SidebarRow], from: Int, to: Int) -> Int?` (prefix, `.caseInsensitive` and `.diacriticInsensitive`, wrapping as AppKit's `tableView(_:nextTypeSelectMatchFromRow:toRow:for:)` asks; checked in `NSTableView.h`).

Focus ring: the line setting `.none` goes, so Full Keyboard Access draws the system's ring; the manual check confirms a mouse click on a row draws none (source lists do not), else the ring is kept only while `NSApp.isFullKeyboardAccessEnabled`.

- [ ] **Step 1: Failing tests:** `typeSelectStringIsTheHeadingText`; `typeSelectIgnoresCaseAndDiacritics` (rows `Résumé`, `resume notes`, `Results`; `"resu"` from 0 → 0; from 1 → 1; `"RÉS"` → 0); `typeSelectWraps`.
- [ ] **Step 2:** Run `swift test --filter SidebarModelTests`. Expected: FAIL.
- [ ] **Step 3:** Implement the two delegate methods with the model functions.
- [ ] **Step 4:** Run the filter. Expected: PASS. Manual check, "Keyboard": "With Full Keyboard Access on, Tab into the sidebar → a focus ring shows; type `ta` → the first heading starting Ta is selected".
- [ ] **Step 5:** Commit: `Let the sidebar take type-select and show the system focus ring`.

### Task 16: Printing, Export, Reduce Motion, Increase Contrast (A16, A11) — S-M, independent

**Files:**
- Modify: `UI/DocumentWindowController.swift:205-221,555-590`, `Resources/Web/page.js` (`scrollToHeading`), `Resources/Themes/system.css`
- Test: `DocumentWindowControllerTests.swift`, `ThemeCatalogTests.swift`

**Interfaces:**
- Produces: `DocumentWindowController.makeExportPanel() -> NSSavePanel`; `static func revealDuration(reduceMotion: Bool) -> TimeInterval` (0 or 0.12).

Header and footer: set `NSPrintHeaderAndFooter` (`NSPrintInfo.h`) on the print info; the job title is the document title. Whether WebKit's print view draws `pageHeader`/`pageFooter` is not documented: the manual check decides; if it draws nothing, the setting is removed and the README records the limit (no custom header drawing is invented). Export starts in the document's folder. Reduce Motion (`NSWorkspace.accessibilityDisplayShouldReduceMotion`, `NSAccessibility.h`): no fade; anchor and heading jumps use `behavior: 'smooth'` only when `matchMedia('(prefers-reduced-motion: reduce)')` does not match; restores stay instant. Increase Contrast: `system.css` gains `@media (prefers-contrast: more)` overriding its text, rule and border variables with the High Contrast theme's values; the manual theme stays.

- [ ] **Step 1: Failing tests:** `exportStartsInTheDocumentsFolder` (`makeExportPanel().directoryURL == fixture folder`); `printInfoAsksForHeaderAndFooter`; `revealDurationRespectsReduceMotion`; `systemThemeAnswersIncreaseContrast` (system.css contains `prefers-contrast: more` and sets every variable the High Contrast theme sets for text and borders).
- [ ] **Step 2:** Run `swift test --filter "DocumentWindow|ThemeCatalogTests"`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the filter. Expected: PASS. Manual checks, "Printing": "Print… preview → each page has the title at the top and a page number at the bottom"; "Accessibility": "Reduce Motion on, open a file, click a sidebar heading → no fade, no smooth scroll"; "Increase Contrast on, System theme → stronger text and borders".
- [ ] **Step 5:** Commit: `Title and number printed pages, export beside the document, respect Reduce Motion and Increase Contrast`.

### Task 17: Pinch and smart zoom (A10) — S, independent

**Files:**
- Modify: `Page/DocumentPage.swift` (init), `UI/DocumentWindowController.swift` (`actualSize`), `UI/AppDelegate.swift:149-151,160-166`, README
- Test: `MainMenuTests.swift`

Checked (`WKWebView.h`): `allowsMagnification` (default NO), `magnification`, `pageZoom`. Decision: pinch and smart zoom magnify this window only and are not saved; ⌘+ / ⌘− stay the global, saved text zoom that reflows the page; Actual Size (⌘0) resets both for the key window (reason: pinch in Safari is visual magnification, and a pinch should not reflow every open window). Step 1 confirms on the owner's trackpad that smart zoom (two-finger double-tap) comes with `allowsMagnification`; if not, the README says pinch only.

- [ ] **Step 1: Failing tests:** `pagesAllowMagnification`; `actualSizeResetsMagnificationAndZoom` (controller page magnification 2, zoom 1.5 → after `actualSize(nil)` both 1); `actualSizeIsEnabledWhenOnlyMagnified`.
- [ ] **Step 2:** Run `swift test --filter MainMenuTests`. Expected: FAIL.
- [ ] **Step 3:** Implement; the window controller answers `actualSize:` before the app delegate in the responder chain.
- [ ] **Step 4:** Run the filter. Expected: PASS. Manual check, "Find and zoom": "Pinch the page → it magnifies; ⌘0 → back to normal".
- [ ] **Step 5:** Commit: `Allow pinch and smart zoom per window; Actual Size resets both zooms`.

### Task 18: Share, Copy Path, the tab bar's +, dropping files (A8, A14) — M, independent

**Files:**
- Modify: `UI/MainMenu.swift` (`fileMenu`, `build` takes `shareItem: NSMenuItem?`), `UI/AppDelegate.swift` (`makeMainMenu`), `UI/DocumentWindowController.swift` (`copyPath`, `newWindowForTab`), `Page/DocumentPage.swift` (`PageWebView` drag methods)
- Create: `Sources/MDPreviewApp/UI/DropPolicy.swift`
- Test: `MainMenuTests.swift`, `DocumentWindowControllerTests.swift`, new `DropPolicyTests.swift`

**Interfaces:**
- Produces: File ▸ Share from `NSDocumentController.shared.standardShareMenuItem()` (`NSDocumentController.h`, macOS 10.13); `copyPath(_:)` as Reveal in Finder's alternate (`isAlternate`, ⌥⇧⌘R) writing the path through `environment.writeClipboard`; `newWindowForTab(_:)` (`NSResponder.h`) running an Open panel as a sheet (`allowedContentTypes = [.markdown]`, `UTTypeMarkdown` in the macOS 27 SDK) and adding each opened window as a tab of this one; `enum DropPolicy { static func openableFiles(_ urls: [URL]) -> [URL] }` (regular files whose content type conforms to `.markdown`, or with one of `LinkTarget.markdownExtensions`).

Decision: a dropped Markdown file opens as dropping it on the Dock icon does (its own window, tabbed if the reader prefers tabs); a file already open comes forward; text and non-Markdown drops are refused with no drop highlight (a viewer takes no text).

- [ ] **Step 1: Failing tests:** `fileMenuHasShareAndCopyPathAlternate`; `copyPathWritesThePath`; `newWindowForTabIsAnsweredByTheWindowController`; `dropPolicyKeepsMarkdownFilesOnly` (`a.md`, `b.txt`, a folder named `c.md`, a symbolic link to `a.md` → `[a.md, link]`); `dropPolicyRefusesEverythingElse`.
- [ ] **Step 2:** Run `swift test --filter "MainMenuTests|DocumentWindow|DropPolicyTests"`. Expected: FAIL.
- [ ] **Step 3:** Implement; `PageWebView` registers `.fileURL` and answers `draggingEntered`/`performDragOperation` itself.
- [ ] **Step 4:** Run the filter. Expected: PASS. Manual checks, "Windows": "Click + in the tab bar → Open panel; choose a file → it opens as a new tab"; "Drag a .md from Finder onto a page → it opens; drag a .txt → refused"; "File ▸ Share → the share menu for the file"; "Hold Option on File → Copy Path; paste → the full path".
- [ ] **Step 5:** Commit: `Add Share and Copy Path, make the tab bar's + open a file, and open Markdown dropped on a window`.

### Task 19: Menus and the toolbar (A13) — M, needs Task 18 (File menu items exist)

**Files:**
- Modify: `UI/MainMenu.swift` (View, Edit, Go), `UI/AppDelegate.swift` (after launch), `UI/DocumentWindowController.swift:378-420` (toolbar), `UI/SidebarViewController.swift:50-53`
- Create: `Sources/MDPreviewApp/UI/FindField.swift`
- Test: `MainMenuTests.swift`, `DocumentWindowControllerTests.swift`, `SidebarModelTests.swift`

**Interfaces:**
- Produces: View ▸ Show Toolbar (`toggleToolbarShown:`, ⌥⌘T) and Customise Toolbar… (`runToolbarCustomizationPalette:`, both in `NSWindow.h`); toolbar `allowsUserCustomization = true`, `autosavesConfiguration = true`, optional items `shareItem` (`NSSharingServicePickerToolbarItem`), `editorItem`, `revealItem`; `SidebarModel.toolbarProgress` returns `"3 / 12"` with item label `Progress` and palette label `Task Progress`; Edit ▸ Speech (Start Speaking, Stop Speaking); `MainMenu.removeTextInputItems(from: NSMenu)`; `final class FindField: NSSearchField` set as `NSSearchToolbarItem.searchField` (settable, `NSSearchToolbarItem.h`).

Decisions and verifications:
- The ✓ glyph goes; the item is a plain counter with a label (reason: a glyph in a text label is not a toolbar item; the label shows in Icon and Text mode and in the palette).
- Speech: Step 1's test checks `WKWebView` responds to `startSpeaking:`/`stopSpeaking:` (declared only on the legacy `WebView` in the SDK); if not, the window controller answers them by speaking the selection with `AVSpeechSynthesizer`.
- Dictation and Emoji: the defaults keys (`NSDisabledDictationMenuItem`, `NSDisabledCharacterPaletteMenuItem`) are undocumented (Apple Developer Forums threads 768960 and 805041; no Apple documentation found, 8 Dec 2026), so they are not used. Instead, after launch, items whose action is `orderFrontCharacterPalette:` (`NSApplication.h`) or `startDictation:` are removed from Edit. Step 1 confirms by the owner's manual check that both are gone on macOS 27; if the system re-adds them, record it and leave them.
- ⌘↑ / ⌘↓ (Go ▸ Top / Bottom) steal caret moves in the find field because key equivalents reach the menu. `FindField.performKeyEquivalent` sends `moveToBeginningOfDocument:` / `moveToEndOfDocument:` to its field editor while editing and returns true (the window's views see key equivalents before the main menu: Apple's "Handling Key Events", which Step 1 reads to confirm; fallback: Top and Bottom validate as disabled while a text field is first responder, if a disabled item passes the key on).
- Menu item images: none of our own. The HIG's Menus page (updated 8 June 2026) asks for icons sparingly and uniformly within a group, and `NSMenuItem.h` says AppKit on macOS 27 typically hides item images; AppKit's own standard items (Share) bring theirs.
- Settings title: unchanged (Task 11).

- [ ] **Step 1: Failing tests:** `viewMenuHasShowToolbarAndCustomise` (⌥⌘T); `toolbarIsCustomisableAndOffersShareEditorAndReveal` (allowed ⊇ defaults + three); `toolbarProgressHasNoGlyph` (`"3 / 12"`); `editMenuHasSpeech`; `pagesAnswerSpeech` (the responds-to check above); `textInputItemsAreRemoved` (synthetic Edit menu with the two actions → gone, others kept); `commandUpInTheFindFieldMovesTheCaret` (a `FindField` in a borderless offscreen window, field editor active, ⌘↑ event → `performKeyEquivalent` true and the selection at 0).
- [ ] **Step 2:** Run `swift test --filter "MainMenuTests|DocumentWindow|SidebarModelTests"`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the filter. Expected: PASS. Manual checks, "Menus": "View ▸ Customise Toolbar… → add Share; relaunch → it is still there"; "Edit menu → no Start Dictation or Emoji & Symbols"; "In the find field, ⌘↑ → caret to the start; the page does not scroll".
- [ ] **Step 5:** Commit: `Customisable toolbar, Speech, no text-input items, and ⌘↑ ⌘↓ left to the find field`.

### Task 20: Link destination on hover (A7) — S-M, independent (extends the design)

**Files:**
- Create: `Sources/MDPreviewApp/UI/LinkStatusOverlay.swift`, `Sources/MDPreviewApp/Page/LinkStatus.swift`
- Modify: `Resources/Web/page.js` (hover and focus messages), `Shared/PageSink.swift` (`PageMessage.hover(String?)`), `Page/DocumentPage.swift` (`PageMessage(body:)`), `UI/DocumentWindowController.swift` (`PageContainerViewController`)
- Test: `PageMessageTests.swift`, new `LinkStatusTests.swift`

**Interfaces:**
- Produces: `PageMessage.hover(String?)` (raw href, at most 4,096 UTF-16 units, else nil); `enum LinkStatus { static func text(for href: String, document: URL) -> String? }`.

Wording: web and mail links show the address; Markdown and other files show the path with the home folder as `~` (and `#anchor`); anchors show `#anchor`; refused schemes show nothing. Every C0, C1 and bidirectional control (U+202A-202E, U+2066-2069, U+200E-200F) is removed and the text is cut at 2,000 characters. Look (decision): Safari's status overlay: a small rounded box at the page's bottom-leading corner (6 pt radius, `NSVisualEffectView` with the `.toolTip` material, small system font, middle truncation, at most two thirds of the page's width), shown on hover and on keyboard focus of a link, hidden on leave; it moves to the trailing corner when the pointer is in its area.

- [ ] **Step 1: Failing tests:** `hoverMessageDecodes` (`{type:"hover", href:"x"}` → `.hover("x")`; `href: null` → `.hover(nil)`; 5,000 characters → nil); `linkStatusShowsAddressesAndPaths` (`https://a.example/x` → same; `notes.md` in `~/Docs/plan.md` → `~/Docs/notes.md`; `javascript:x` → nil); `linkStatusRemovesControlAndBidiCharacters` (`"https://a.example/\u{202E}gpj.exe"` → no U+202E; `"\u{1B}[31m"` → no ESC).
- [ ] **Step 2:** Run `swift test --filter "PageMessageTests|LinkStatusTests"`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the filter. Expected: PASS. Manual check, "Links": "Hover a link → its address shows at the bottom-left; move away → it goes".
- [ ] **Step 5:** Commit: `Show a link's destination while hovering it`.

### Task 21: Back and Forward (A12) — M, independent (extends the design)

**Files:**
- Create: `Sources/MDPreviewApp/Session/JumpHistory.swift`
- Modify: `Session/DocumentSession.swift` (`handleLink`, `scrollToHeading`, `scrolled`), `UI/DocumentWindowController.swift` (actions, validation), `UI/MainMenu.swift` (Go)
- Test: new `JumpHistoryTests.swift`, `DocumentSessionTests.swift`, `MainMenuTests.swift`

**Interfaces:**
- Produces: `struct JumpHistory { static let limit = 100; mutating func record(from: SavedPosition); mutating func back(from current: SavedPosition) -> SavedPosition?; mutating func forward(from current: SavedPosition) -> SavedPosition?; var canGoBack: Bool; var canGoForward: Bool }`; `DocumentSession.goBack()`, `goForward()`, `canGoBack`, `canGoForward`; Go ▸ Back (⌘[), Forward (⌘]) (`goBack:`/`goForward:` actions of the window controller).

Recorded jumps: anchor links, sidebar picks, Go ▸ Next/Previous Heading, Top, Bottom. Plain scrolling records nothing; a new jump clears Forward. History is per window and not saved. The terminal's `[`/`]` mean headings; the app's ⌘[ ⌘] follow Safari and Finder.

- [ ] **Step 1: Failing tests:** `backReturnsToWhereTheJumpStarted`; `forwardRedoesTheJump`; `aNewJumpClearsForward`; `historyKeepsAtMostOneHundred`; `sidebarPickRecordsAJump` (session with fake page: after pick then `goBack()`, the fake page's last scroll is the earlier position); `backAndForwardAreCommandBrackets`.
- [ ] **Step 2:** Run `swift test --filter "JumpHistoryTests|DocumentSessionTests|MainMenuTests"`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the filter. Expected: PASS. Manual check, "Keyboard": "Click a link to a heading, ⌘[ → back where you were; ⌘] → at the heading again".
- [ ] **Step 5:** Commit: `Add Back and Forward for jumps within a document`.

### Task 22: The Help document (A2) — S-M, needs Tasks 14, 17, 18, 19, 21 (menus final; Task 23 adds its line)

**Files:**
- Create: `Sources/MDPreviewApp/Resources/Help/mdPreview Help.md`
- Modify: `Package.swift` (`.copy("Resources/Help")` on `MDPreviewApp`), `UI/AppDelegate.swift:28,151-153` (`openHelp`, `helpDocumentURL`, `openDocument`), README
- Test: `MainMenuTests.swift`

**Interfaces:**
- Produces: `AppDelegate.helpDocumentURL: URL?` (`Bundle.module`, subdirectory `Help`); `AppDelegate.openDocument: @MainActor (URL) -> Void` (live: `NSDocumentController.shared.openDocument(withContentsOf:display:)`, presenting errors; Acknowledgements uses it too); `helpURL` removed.

Content (extends the design: Help is a document opened in mdPreview itself, and serves as the sample document): what mdPreview is; every menu command with its keys in a table; ticking and Undo; themes and the Themes folder; remote images and why they are off; updates (A19, Task 24); the terminal tool and how to install it; where to report problems. Tasks are shown in a task list that cannot be ticked (bundle files are read-only), and the Help says so.

- [ ] **Step 1: Failing tests:** `helpListsEveryMenuCommandWithAKey` (walk `build()`; each visible item with a key equivalent → its title appears in the Help text); `helpOpensWithNoWindowOpen` (AppDelegate with `documentWindows: { [] }` and a recording `openDocument` → `openHelp(nil)` records `helpDocumentURL`, which exists); `helpIsAustralianEnglish` (no `Customize`, `color ` outside code, `License`).
- [ ] **Step 2:** Run `swift test --filter MainMenuTests`. Expected: FAIL.
- [ ] **Step 3:** Write the document; wire the action.
- [ ] **Step 4:** Run the filter. Expected: PASS. Manual check, "Menus": "Close every window, Help ▸ mdPreview Help → the Help opens in mdPreview".
- [ ] **Step 5:** Commit: `Write a Help document and open it in mdPreview`.

### Task 23: The page under the toolbar (A15) — M, independent; on-screen verification

**Files:**
- Modify: `UI/DocumentWindowController.swift:620-640` (`PageContainerViewController.show`)
- Test: `DocumentWindowControllerTests.swift`

Checked (`WKWebView.h`, macOS 27 SDK): `obscuredContentInsets` (`NSEdgeInsets`, macOS 26) shrinks the layout viewport while the web view draws under client chrome, and WebKit adjusts fixed and sticky elements. `NSScrollEdgeEffectStyle` (macOS 26.1) applies to AppKit scroll views and accessory view controllers; a `WKWebView` is not an `NSScrollView`, so whether the toolbar's scroll edge effect appears over it is not documented. Plan: pin the web view to the container's top and keep `obscuredContentInsets.top` equal to the container's safe-area top on every layout. This needs a screen: the owner (or the implementer, with the owner's go-ahead, since it opens a window) runs the app and checks the four manual lines below. If the edge effect does not appear, or any of the four fail, the change is reverted and the README's limits record what was found; nothing else changes.

- [ ] **Step 1: Failing test:** `pageRunsUnderTheToolbarWithMatchingInsets` (after `window.layoutIfNeeded()`: web view top equals container top; `obscuredContentInsets.top == container.safeAreaInsets.top`; both still equal after the toolbar is hidden).
- [ ] **Step 2:** Run `swift test --filter DocumentWindowControllerTests`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the filter. Expected: PASS. Manual checks, "Themes and appearance": "Scroll → text passes under the toolbar with the system's soft edge"; "Click a sidebar heading → it lands below the toolbar, not under it"; "Reopen a document → same paragraph at the top"; "Find a word near the top → the match is not hidden under the toolbar".
- [ ] **Step 5:** Commit: `Let the page scroll under the toolbar` (or, if reverted, commit only the README note: `Record why the page stays below the toolbar`).

### Task 24: Sparkle updates (A19) — L, needs Tasks 11-23 (app menus and Help final); before Task 27

The owner asked for this directly on 8 December 2026, so it overrides two earlier rules, stated in Global Constraints: Sparkle becomes the project's only third-party dependency (app target only), and update checks become a second kind of network use. It reverses the design's non-goal "An in-app auto-updater" and decision 12.10; the design document is amended in this task.

**Files:**
- Modify: `App/project.yml` (packages, dependency), `App/Info.plist`, `App/Sources/main.swift`, `Sources/MDPreviewApp/UI/AppDelegate.swift`, `UI/MainMenu.swift`, `UI/SettingsView.swift`, `Scripts/release.sh`, `Scripts/version.sh`, `Scripts/tap-files.sh` (cask), `.github/actions/setup-tools/action.yml`, `.github/scripts/signing-material.sh`, `.github/workflows/release.yml`, `Scripts/test-release.sh`, `docs/releasing.md`, `docs/release-checklist.md`, `docs/app-manual-checks.md`, `docs/superpowers/specs/2026-12-04-markdown-viewer-design.md` (sections 2, 9, 12), `THIRD-PARTY-NOTICES.md`, `README.md`, Help document
- Create: `Sources/MDPreviewApp/UI/Updates.swift`, `App/Sources/SparkleUpdates.swift`, `Scripts/appcast.sh`
- Test: `MainMenuTests.swift`, new `UpdatesTests.swift`, `Scripts/test-release.sh`

**Interfaces:**
- Produces: in `MDPreviewApp` (no Sparkle import): `@MainActor protocol UpdateChecking: AnyObject { var canCheckForUpdates: Bool { get }; var automaticallyChecksForUpdates: Bool { get set }; func checkForUpdates() }`; `MDPreviewApplication.run(updates: (any UpdateChecking)?)`; `AppDelegate.checkForUpdates(_:)`. In the app target: `SparkleUpdates: UpdateChecking` wrapping `SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)`. `Scripts/appcast.sh <version> <build> <dmg-url> <length> <ed-signature> <minimum-os> <notes.html>` prints one-item appcast XML on standard output.

Checked (sparkle-project.org documentation and the GitHub repository, 8 Dec 2026): latest stable Sparkle **2.10.1**, requiring macOS 12 or later; added with Swift Package Manager from `https://github.com/sparkle-project/Sparkle`; `SPUStandardUpdaterController` with a Check for Updates… item sending `checkForUpdates:` is all the setup needed; Sparkle asks permission for automatic checks on the **second** launch when `SUEnableAutomaticChecks` is unset (setting it skips the prompt); `SUScheduledCheckInterval` defaults to 86,400 s; `SUEnableSystemProfiling` defaults to NO; `SUVerifyUpdateBeforeExtraction` (2.7.3) and `SURequireSignedFeed` (2.9) exist; `generate_keys` keeps the private key in the login keychain and exports it with `-x`; `sign_update --ed-key-file -` reads the key from standard input, and `--account` picks a keychain entry; for a non-sandboxed app the XPC services are not needed, the standard archive-and-export re-signs Sparkle's nested parts (XPC services, `Autoupdate`, `Updater.app`, the framework) with the hardened runtime, and `--deep` must not be used. This app has no sandbox and no entitlements file (`App/` holds none). Homebrew's Cask Cookbook: `auto_updates true` when the app has its own Check for Updates….

Decisions (each the owner's to overrule):
- (a) **Consent.** `SUEnableAutomaticChecks` is left unset, so automatic checks start only after the reader says yes to Sparkle's standard prompt; `SUEnableSystemProfiling` is NO; no profile is ever sent. Settings gains "Check for updates automatically" bound to `automaticallyChecksForUpdates`, and a Check Now button. Reason: the standard prompt is the system-shaped way to ask, and nothing runs before a yes.
- (b) **Where the appcast lives:** an `appcast.xml` asset on each release, with `SUFeedURL` = `https://github.com/jaydenk/mdPreview/releases/latest/download/appcast.xml`. Reason: "latest" never points at a draft or a pre-release, so a version is advertised only once the owner publishes it, and immutable releases are no obstacle because each release carries its own appcast made with it. Compared: a repository file (raw.githubusercontent.com or Pages) updated by a `release: released` job like `tap.yml` would also wait for publication, but needs a key that can push to `main` and a second moving part. Sparkle offers only newer versions, so a release published out of order cannot downgrade anyone.
- (c) **What Sparkle downloads:** the existing notarised, stapled DMG (Sparkle accepts `.dmg`). Reason: one artefact, already checked by Gatekeeper and `syspolicy_check`.
- (d) **The signing key:** a new secret `SPARKLE_ED_PRIVATE_KEY` in the `release` environment. Step 1 tries the route that keeps `release.sh` free of secrets: `signing-material.sh install` adds the key as a generic-password item (service and account as `generate_keys` writes them; read Sparkle's `generate_keys` source for both) to the temporary keychain on the search list, fed from the environment without the key ever being a command-line argument (check `security add-generic-password` for a stdin form; if it has none, this route fails), and `sign_update --account` finds it. Fallback: `release.sh` pipes the environment variable to `sign_update --ed-key-file -`. Either way: never an argument, never a file in the checkout. Owner's one-time steps for `docs/releasing.md`, each a single fish-compatible command: download and checksum Sparkle 2.10.1's distribution into a temporary folder; `./bin/generate_keys` (prints the public key for `SUPublicEDKey`); `./bin/generate_keys -x /tmp/sparkle-key`; `gh secret set SPARKLE_ED_PRIVATE_KEY --env release < /tmp/sparkle-key`; `rm -P /tmp/sparkle-key`; keep the login-keychain copy as the backup.
- (e) **The terminal tool is not updated by Sparkle**; README and Help say Homebrew or a manual download.

Other rules: Sparkle compares `CFBundleVersion`, which was `1` for 0.1.0; `Scripts/version.sh` now also checks `CURRENT_PROJECT_VERSION` is a whole number, and Task 27 raises it to `2`. `SUVerifyUpdateBeforeExtraction` and `SURequireSignedFeed` are YES (the appcast is signed with `sign_update` after `appcast.sh` writes it). Sparkle 2.10.1 is pinned exactly in `project.yml`; `setup-tools` downloads the same version's distribution (for `sign_update`) checked against a SHA-256 written in the action. The cask gains `auto_updates true` from 0.2.0 (gated as in Task 10).

- [ ] **Step 1: Verify** the key route in (d) with a throwaway key in a temporary keychain (test in `test-release.sh`, keychain removed after), and record which route holds in a comment in `signing-material.sh`.
- [ ] **Step 2: Failing tests:** Swift: `checkForUpdatesFollowsTheUpdater` (fake `UpdateChecking` with `canCheckForUpdates = false` → item disabled; true → enabled; choosing it calls `checkForUpdates`); `checkForUpdatesSitsAfterAbout` (app menu order); `noUpdaterMeansNoItem` (`updates: nil`, as under `swift test`: item hidden); `infoPlistHasTheSparkleKeys` (reads `App/Info.plist`: `SUFeedURL` is the URL above and `https`; `SUPublicEDKey` is 44 base64 characters decoding to 32 bytes; `SUEnableSystemProfiling` false; `SUVerifyUpdateBeforeExtraction` and `SURequireSignedFeed` true; no `SUEnableAutomaticChecks`). Shell: `appcast.sh` on fixture values gives XML that `xmllint --noout` accepts, with `sparkle:version` = build, `sparkle:shortVersionString` = version, `sparkle:minimumSystemVersion` = `27.0`, the enclosure URL `https://github.com/jaydenk/mdPreview/releases/download/v0.2.0/mdPreview-0.2.0.dmg`, its length and signature, and the notes escaped (a `]]>` or `<script>` in the notes cannot break the XML); `version.sh` refuses a non-numeric build; `tap-files.sh 0.2.0` cask has `auto_updates true`, `0.1.0` does not; release checks (canned `codesign` output): every Mach-O under `Sparkle.framework` is signed by team `X72LEXP4DY` with the runtime flag and a timestamp.
- [ ] **Step 3:** Run `swift test --filter "MainMenuTests|UpdatesTests"` and `Scripts/test-release.sh`. Expected: FAIL.
- [ ] **Step 4:** Implement: package and embed (XcodeGen `packages:` with `url` and `exactVersion: 2.10.1`, `dependencies: - package: Sparkle`; Step 4 reads XcodeGen's `ProjectSpec.md` for `embed`/`codeSign` on package products and confirms the archive embeds `Sparkle.framework` signed on copy); the protocol and adapter; the menu item and Settings controls; in `release.sh`, after export: report each nested Sparkle component (`codesign --verify --strict`, team, runtime, timestamp; Sparkle's Downloader service may carry its own entitlements: `has_no_entitlements` applies to the app and tool, and the Sparkle parts' entitlements are recorded in the report, not refused); after the DMG is stapled: `sign_update` on the DMG, `appcast.sh`, `sign_update` on `appcast.xml`; the workflow attaches `appcast.xml` to the draft; the existing final Gatekeeper and `syspolicy_check` checks run unchanged on the app now carrying Sparkle.
- [ ] **Step 5:** Run both. Expected: PASS. Amend the design (section 2 drops "An in-app auto-updater" from non-goals; section 9 names Sparkle and the two kinds of network use; decision 12.10 becomes "Sparkle for the app, at the owner's request (2026-12-08)"), `THIRD-PARTY-NOTICES.md` (Sparkle's `LICENSE` from the 2.10.1 distribution, whole), README (Install, Updates, Privacy), Help (Updates), `docs/releasing.md` (the key steps, renewing, a leaked key: generate a new pair, ship a build with the new public key signed by the old key first), `docs/release-checklist.md` ("Install the previous version from its DMG; choose Check for Updates… → the new version is offered with its notes; Install and Relaunch → About shows the new version"; "Second launch → Sparkle asks about automatic checks; No → Settings shows the box unticked").
- [ ] **Step 6: Prove the update path before 0.2.0 ships** (the owner's desk, as it opens windows): Step 1 of this step reads Sparkle's testing guidance on GitHub for overriding the feed (a `SUFeedURL` user default, or the updater delegate's `feedURLString(for:)`); then build the 0.2.0 candidate and a test build numbered `0.2.1`, build `3`, both signed with the Developer ID (`RELEASE_SKIP_NOTARY=1 Scripts/release.sh` twice, the second with the test version set only in a scratch checkout), write a local appcast with `appcast.sh` for the test build's DMG, serve it from `localhost`, point the candidate at it with the override, and check that the candidate offers, installs and relaunches as 0.2.1. Remove the override and the test build after. Manual check, "Menus": "mdPreview ▸ Check for Updates… → Sparkle reports you are up to date (or offers the newer version)".
- [ ] **Step 7:** Commit: `Add Sparkle updates to the Mac app, with a signed appcast on each release`.

---

## Part C: release pipeline and tests

### Task 25: Pipeline limits and reports (C1, C2, C3, C4) — S, independent (touches `release.sh` like Tasks 10 and 24: rebase in order)

**Files:**
- Modify: `.github/workflows/release.yml:28`, `Scripts/release.sh:56-57,856`, `Scripts/disk-image.sh:8-22`, `Scripts/test-release.sh`, TODO.md (tick; never staged)

- [ ] **Step 1: Failing tests:** `release job's timeout covers its step limits` (the test reads `ARCHIVE_LIMIT_SECONDS`, `EXPORT_LIMIT_SECONDS`, `NOTARY_LIMIT_SECONDS` × 3, `TICKET_LIMIT_SECONDS` from `release.sh` and `timeout-minutes` from `release.yml`, and expects the job's minutes ≥ their sum in minutes + 30 (ci.yml's limit for the checks) + 15); `the notary comment names three submissions`; `a failed make-dmg.sh is in the signing report` (stub `make-dmg.sh` exiting 1 → report contains `DMG: created` and its output); `whole_disk picks the GUID partition scheme entity whatever its position` (canned plists with the `GUID_partition_scheme` entity first, last and in the middle).
- [ ] **Step 2:** Run `Scripts/test-release.sh`. Expected: FAIL.
- [ ] **Step 3:** Implement: `timeout-minutes: 165` (20 + 10 + 75 + 15 + 30 + 15); comment "Three submissions (app, DMG, tool)…"; call `make-dmg.sh` through `report "DMG: created" …`; `whole_disk` selects the `system-entities` entry whose `content-hint` is `GUID_partition_scheme` and returns its `dev-entry`.
- [ ] **Step 4:** Run. Expected: PASS.
- [ ] **Step 5:** Commit: `Make the release job's limit cover its steps, report a failed disk image, choose the device by its partition scheme`.

### Task 26: Sturdy real-time tests (C5) — M, independent

**Files:**
- Modify: `Tests/MDPreviewTerminalTests/ViewerTests.swift:438-459,677-694`, `PseudoTerminalTests.swift:77-88`, `HighlightTests.swift:234-251`, and whatever helper each one's cause lives in

For each test, Step 1 finds what it really waits for from the failed parallel runs' logs on GitHub (`gh run list --workflow ci.yml`, `gh run view <id> --log-failed`) and the code, then fixes that cause without weakening the claim:
- "A task appended by another process shows within 2 s": the 2 s is wall-clock from the write, so it includes process scheduling under load. Keep the claim that the reload needs no key press and keeps the top line; time the settle delay where it is set (WatcherTests already does) and give this test the suite's standard timeout.
- "A notice clears by itself after 4 seconds": the wait for the notice to go must allow `Controller.noticeDuration` plus the standard timeout, and still assert at least 4 s passed.
- "Settings differences are reported field by field": find whether `READY` can be seen before raw mode is applied; if so, `--terminal-check` prints `READY` only after `tcsetattr` returns.
- `aNewRequestStopsReportingForThePreviousDocument`: find whether the first document's second block can finish before the replacement request under load; make the test control ordering (a highlighter stub that holds the second block) rather than relying on timing.

- [ ] **Step 1:** Diagnose each, writing the cause in the test's comment.
- [ ] **Step 2:** Make each test fail deterministically on the cause where possible (for example a stub that delays), then fix.
- [ ] **Step 3:** Run each alone: `swift test --filter "<test name>"`. Expected: PASS. Run the four together in parallel on CI only, through a temporary workflow-dispatch job or a branch push; CI stays one test at a time (`--no-parallel`) unless twenty parallel runs of the whole suite pass, and `Scripts/ci.sh`'s comment records the result either way.
- [ ] **Step 4:** Commit: `Make four real-time tests wait for what they prove`.

### Task 27: Version 0.2.0 (and C6 when its time comes) — S, needs every other task

**Files:**
- Modify: `App/project.yml` (`MARKETING_VERSION: "0.2.0"`, `CURRENT_PROJECT_VERSION: "2"`), `Sources/MDPreviewTerminal/Arguments.swift` (`version = "0.2.0"`), `CHANGELOG.md`, `README.md`, `docs/app-manual-checks.md`, Help document, man page date and version

- [ ] **Step 1:** Run `Scripts/version.sh`. Expected: prints `0.2.0`.
- [ ] **Step 2:** `CHANGELOG.md`: `## [0.2.0] - Unreleased` with `### Added`, `### Changed`, `### Fixed`, listing every user-visible change of Tasks 1-26 in one line each, in Australian English; `Scripts/changelog-section.sh 0.2.0` prints it. The date is the owner's to set at release.
- [ ] **Step 3:** Read `docs/app-manual-checks.md` top to bottom: every command added in Tasks 11-24 has a line; the README keys table matches `KeyHelp.entries`; the Help document matches the menus.
- [ ] **Step 4 (C6, only once 0.1.0 is published):** check `gh release view v0.1.0 --json isDraft` gives `false`; only then remove README's "0.1.0 is not out yet" line and `docs/releasing.md`'s "holds no secrets yet". On 8 December 2026 it was still a draft; if it still is, leave both lines and say so in the report.
- [ ] **Step 5:** Run `Scripts/test-release.sh` and `swift test --filter ArgumentsTests`. Expected: PASS. Push only when the owner says; CI then runs the full suite, the app build and the smoke test.
- [ ] **Step 6:** Commit: `Version 0.2.0`.

---

## Decisions made in this plan

1. Terminal keys: `?` help, `d`/`u` half page, Ctrl-L repaint, Escape clears highlights and link focus, `e` edit, `A` open in the app, `F` reveal in Finder, `l`/`L` links, Enter/Space follow, Backspace back. All checked free against `handleReading`.
2. Pinch zoom is per window and unsaved; ⌘+/⌘− stay global and saved; ⌘0 resets both.
3. Subtitle words: `File removed`, `Read-only`, `Not valid UTF-8`, joined by ` · `.
4. Hover overlay modelled on Safari's status overlay; refused links show nothing.
5. Find count as a label beside the field; find pasteboard text cut to the first line and 1,000 characters.
6. No menu item images of our own; Dictation and Emoji removed by action after launch, not by undocumented defaults keys.
7. OSC 52 only over SSH, plain (no tmux wrapper), 100,000-byte limit.
8. Window title only on terminals confirmed to push and pop it.
9. Empty implied standard input is a usage error (64).
10. `LinkTarget` moves to the core so both tools classify links the same way.
11. Sparkle (A19): consent by Sparkle's standard prompt, system profiling off, appcast as a release asset read through `releases/latest/download`, the DMG as the update, the EdDSA key in the `release` environment and never an argument, the terminal tool not covered.

## Scope to task

| Scope | Task | Scope | Task | Scope | Task |
|---|---|---|---|---|---|
| A1 | 11 | A14 | 18 | B9 | 3 |
| A2 | 22 | A15 | 23 | B10 | 4 |
| A3 | 14 | A16 | 16 | B11 | 1 |
| A4 | 13 | A17 | 12 | B12 | 2 |
| A5 | 13 | A18 | 11 | B13 | 3, 4 |
| A6 | 11 | A19 | 24 | B14 | 9 |
| A7 | 20 | B1 | 2 | B15 | 1 |
| A8 | 18 | B2 | 5 | C1 | 25 |
| A9 | 15 | B3 | 7 | C2 | 25 |
| A10 | 17 | B4 | 2 | C3 | 25 |
| A11 | 16 | B5 | 8 | C4 | 25 |
| A12 | 21 | B6 | 5 | C5 | 26 |
| A13 | 19 (Settings title: 11) | B7 | 10 | C6 | 27 |
|  |  | B8 | 6 |  |  |
