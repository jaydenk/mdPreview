# mdPreview

mdPreview shows Markdown files as a rendered preview and lets you tick task list items in place, changing exactly one byte of the file. This repository holds the Swift core library (`MDPreviewCore`) and the terminal tool (`mdpreview`); the Mac app (`mdPreview.app`) is described under "Mac app" below.

## Install

mdPreview needs macOS 27 or later and an Apple silicon Mac. Each release is signed with a Developer ID certificate and notarised by Apple, so it opens without a Gatekeeper warning beyond macOS's usual first-open question for a downloaded app.

0.2.0 is the first public release.

### With Homebrew

```sh
brew install jaydenk/tap/mdpreview               # the terminal tool
brew install --cask jaydenk/tap/mdpreview-app    # the Mac app
```

The formula and cask live in the tap [jaydenk/homebrew-tap](https://github.com/jaydenk/homebrew-tap), which each published release updates (`.github/workflows/tap.yml`, using `Scripts/tap-files.sh`; the tap's own README is `Packaging/homebrew/README.md`). From 0.2.0 the formula also installs the manual (`man mdpreview`) and the completions for bash, zsh and fish; each shell loads them once it is set up as Homebrew's [Shell Completion](https://docs.brew.sh/Shell-Completion) page describes (for macOS's own bash, the `bash-completion` formula). Homebrew 6.0.0 and later load a third-party tap's files only once you trust them; installing by the full name above, which names the tap, trusts just that formula or cask. To remove the app along with its settings and saved state, run `brew uninstall --cask --zap mdpreview-app`.

### Direct download

Download from the [releases page](https://github.com/jaydenk/mdPreview/releases):

- `mdPreview-<version>.dmg`: open it and drag `mdPreview.app` onto the Applications link.
- `mdpreview-<version>-macos-arm64.tar.gz`: extract it and put `mdpreview` somewhere on your `PATH`, for example `/usr/local/bin`. It also holds the licence and the third-party notices, and from 0.2.0 the manual `mdpreview.1` and the shell completions in `completions/` (see [Manual and completions](#manual-and-completions)). The terminal tool is notarised but cannot carry Apple's ticket with it, so the first run needs the Mac to be online.

Each file has a `.sha256` file beside it; to check a download, run `shasum -a 256 -c <file>.sha256` in the folder holding both.

### Updates

From 0.2.0 the Mac app keeps itself up to date with [Sparkle](https://sparkle-project.org): **mdPreview ▸ Check for Updates…** looks for a newer release, shows what is new in it, and installs it and relaunches when you choose Install Update: every install is your choice, and the app never downloads or installs an update by itself (`SUAllowsAutomaticUpdates` is `NO`, so Sparkle's windows offer no automatic install either). On the second launch the app asks whether to check automatically (once a day); nothing is checked before you say yes or choose Check for Updates…, and **Settings** changes the choice later. An update is installed only if its signature verifies with the project's update key (or, when that key is changed, it is signed by the same Apple Developer ID team). The Homebrew cask says the app updates itself (`auto_updates true`), so `brew upgrade` leaves it to Sparkle unless you pass `--greedy`.

The terminal tool is not updated by Sparkle: update it with `brew upgrade mdpreview`, or download it again from the releases page.

The rest of this page is for building from source.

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
| `l` / `L` | Next / previous link, in document order; the focused link is drawn reversed. See [Following links](#following-links) |
| Space or Enter | Tick or untick the focused checkbox, or follow the focused link; if it has been scrolled out of view, the first press brings it back into view and the next one acts |
| Backspace | Back to the document the last link was followed from, where you left it |
| ↑ ↓ or `j` `k` | Scroll a line |
| `d` / `u` | Scroll half a page down / up, as in `less` |
| Page Up / Page Down (or Ctrl-F / Ctrl-B) | Scroll a page |
| `g` `G` (or Home / End) | Top / bottom |
| ← → | Scroll a wide table sideways |
| `/`, then Enter | Search (Escape cancels); `n` / `N` go to the next / previous match. Matches are highlighted as you type, and the view moves only on Enter. Case is ignored unless the search has a capital letter. The status bar shows which matching line you are on, such as `2/12` |
| Escape | Clear the search (its highlights and its match count) and the link focus |
| `o` | Headings outline: ↑ ↓ to choose, Enter to jump, `o` or Escape to close |
| `c` | Copy the code block in view to the clipboard (over SSH, through the terminal: see [Copying over SSH and in tmux](#copying-over-ssh-and-in-tmux)); when several are in view, each is labelled with a letter to press |
| `e` | Edit the file in your editor (`VISUAL`, else `EDITOR`), at the focused heading's or checkbox's line, else the top line's: the viewer gives the terminal to the editor and comes back when it ends, showing what was saved. See [Editing and handing off](#editing-and-handing-off) |
| `A` | Open the file in the mdPreview app |
| `F` | Reveal the file in Finder |
| `m` | Turn mouse support on or off; when on, clicking a checkbox's mark ticks it, clicking elsewhere on a heading's or checkbox's line focuses it, and the wheel scrolls the document (or the keys box while it is open) |
| `?` | Show the keys in a box: ↑ ↓ or `j` `k` (or the wheel, with mouse support on) scroll it, `?`, `q` or Escape close it |
| Ctrl-L | Clear the screen and draw it again, for when something else has written over it |
| Ctrl-Z | Suspend (`fg` to come back) |
| `q` or Ctrl-C | Quit |

`mdpreview --help` lists the same keys, the environment variables and the exit statuses, and `man mdpreview` describes them in full. When the status bar shows only the file name and has room, it starts with `? help`.

### Manual and completions

`man mdpreview` shows the manual (`Packaging/man/mdpreview.1` in this repository), and Tab completes the options, `-` for standard input and file names in bash, zsh and fish, offering Markdown files first. Homebrew installs both from 0.2.0. From the release archive, or from this repository's `Packaging` folder, put them in place by hand; these commands work in fish and bash, from the folder holding `mdpreview.1` and `completions/`:

```sh
mkdir -p ~/.local/share/man/man1 && cp mdpreview.1 ~/.local/share/man/man1/      # then man mdpreview (add ~/.local/share/man to MANPATH if man can't find it)
mkdir -p ~/.config/fish/completions && cp completions/mdpreview.fish ~/.config/fish/completions/
```

For zsh, copy `completions/_mdpreview` into a folder on your `fpath` before `compinit` runs; for bash, `source` `completions/mdpreview.bash` from `~/.bash_profile` (it works with macOS's bash 3.2).

### Behaviour

- Ticking changes exactly one byte of the file, and only when the file still holds the task as shown. If the file changed in the meantime nothing is written and the status bar says `File changed — try again` after showing the new version. A read-only file, a file that is not valid UTF-8 and standard input cannot be ticked; the status bar says why, and shows `read-only` when ticking is not possible.
- The file is watched: when another program changes or replaces it, the new version is shown, keeping the place by source line and the focus on the same heading or checkbox where it still exists. If the file is deleted the document stays on screen with `File removed`, and the new file is shown if it comes back. Notices clear on the next key or after 4 seconds.
- The place in each file (top line and focus) is remembered between runs, in `~/Library/Application Support/mdPreview/terminal-positions.json`, or in `terminal-positions.json` inside `MDPREVIEW_STATE_DIR` when that is set. Nothing is remembered for standard input.
- Colour: see [Colour](#colour) below. Without colour, the viewer still uses bold, dim, italic, underline, strikethrough and reverse. Web and email links (`http`, `https` and `mailto`) are terminal hyperlinks, clickable where the terminal supports them, unless `TERM` is `dumb`; an email link's hyperlink keeps only the fields listed under [Following links](#following-links), and a badly formed web address gets none. Links to local files are not clickable, whether written as a path, a `file:` URL or a `#section` in the same document: mdpreview writes no `file://` hyperlinks at all, because the terminal would pass such an address to macOS, which runs a script, a `.command` file or an app (or a symbolic link to one) as readily as it opens a document. Links with any other scheme, or with control or bidirectional characters in them, get no hyperlink either. Every link keeps its link style.
- Text wraps to the window, or to `--width` columns if that is narrower, and never wider than 100 columns of text. A table too wide to fit keeps its shape and scrolls sideways.
- In iTerm2 and kitty the window title is the file's name while the viewer is open (control and bidirectional characters removed, at most 200 characters), and the title from before comes back when it closes, is suspended or crashes. Other terminals, tmux, GNU screen, `TERM=dumb` and standard input leave the title alone: the title is set only where the terminal can put the old one back (xterm's title stack, `CSI 22 t` and `CSI 23 t`), which Ghostty and WezTerm ignore and Terminal.app is not known to support.
- A stop from outside (`kill -TSTP`) is handled like Ctrl-Z: the viewer puts the terminal back before it stops, and takes it again when continued with `fg`.

### Editing and handing off

- `e` runs `VISUAL`, or `EDITOR` when `VISUAL` is unset or empty, as git does: the value is a command line of your choosing, read by `/bin/sh` as the start of the command `<value> "$@"`, so `code -w`, a quoted path with spaces and `~` all work. The file's absolute path follows as a separate argument, never inside that command line, so a file name with spaces, quotes, `$` or a newline in it, or one starting with `-`, reaches the editor as one file name. Editors known to take `+LINE` (`vi`, `vim`, `nvim`, `nano`, `emacs`, `emacsclient`, `micro`, `mg`, `joe`, `ne`, `kak`, matched by the command's name) are also given the line; others open at the top. With neither variable set the status bar says `Set VISUAL or EDITOR to edit`; standard input cannot be edited.
- While the editor runs, the viewer leaves the alternate screen and raw mode; Ctrl-Z in the editor stops both, and `fg` brings both back. Ctrl-C (or Ctrl-\\) typed while the editor runs goes to the editor only, as with git; the viewer ignores it until the editor has ended. A `SIGTERM` or `SIGHUP` for the viewer while the editor runs is passed on to the editor alone (never to whatever started the viewer, such as `make` or a script), and the viewer ends once the editor has, so the editor is never left behind reading the terminal. When `VISUAL` or `EDITOR` is more than one command (such as `cd notes && vim`), the signal goes to the shell running them, which passes it on as shells do. A termination signal that has arrived but not yet been acted on stops `e`, `A`, `F` and link opening from starting anything. An editor with its own window needs its wait flag (such as `code -w`), or the viewer comes back at once.
- `A` runs `open -b io.github.jaydenk.mdPreview` on the file; if the app is not installed the status bar says so. `F` runs `open -R`, which selects the file in a Finder window and opens nothing. Both act only on the file being viewed, never on a path from its content, and neither is possible for standard input.

### Following links

`l` moves to the next link and `L` to the previous one, as Tab moves between headings and checkboxes (from nothing focused, `l` starts at the first link and `L` at the last). The link is drawn reversed, and focusing it clears the heading or checkbox focus; Tab, Shift-Tab, `]`, `[` and Escape clear the link focus again. Space or Enter then follows the link:

- A link within the document (`#section`) scrolls to that heading, found by its GitHub-style anchor, as in the app.
- A link to another Markdown file (`.md`, `.markdown`, `.mdown`, `.mkd`, `.mkdn`, `.mdwn`) opens it in place, relative to the folder of the document it is in: the status bar, the window title and the watching move to it, and Backspace comes back to the previous document where you left it (up to 50 documents back). mdpreview remembers your place only in the document you opened it with; documents reached by following a link open at the top. If the earlier document cannot be read when you press Backspace, the status bar says so and it stays in the history, so Backspace works again once it can be read. A link with `#section` opens it at that heading. The file is only ever read, as text, under the same 16 MiB limit as a file named on the command line, and is read-only if it is not valid UTF-8. Only a regular file is read, or a symbolic link to one: a symbolic link named `guide.md` that points at a script shows the script's text and runs nothing.
- A link to any other local file or folder, including an app or anything inside one, is only revealed in Finder (`open -R`), which selects it and opens nothing. So is a folder or other special file with a Markdown name.
- Web and email links (`http`, `https`, `mailto`) are passed to `open`, which gives them to your browser or mail app. An email link keeps only its address and the fields `to`, `cc`, `bcc`, `subject` and `body`, in their order and as written; any other field (some mail apps would attach a file from your Mac to the message for `attach`) and anything after `#` are dropped, and a link with a field name that cannot be decoded is not opened. The same holds for its terminal hyperlink and its entry in printed output.
- A link with any other scheme (`ftp:`, `ssh:`, `javascript:`, an app's own scheme, or a `file:` URL naming another computer) is not opened: the status bar says, for example, `Not opened: ftp links`. A web address written without `//` and a host, with a backslash before its path, or with `%` in its host (`https:example.com`, `https:/x`, `https://apple.com%e3%80%82evil.example/`), is not opened either (`Not opened: badly formed https address`), and gets no hyperlink, since a browser would read a different host into it. A missing file gives `Not found:` and its name.
- From standard input there is no document folder, so local links give a notice; web, email and `#section` links still work.

### Copying over SSH and in tmux

When `mdpreview` runs over SSH (`SSH_TTY` or `SSH_CONNECTION` is set and not empty), `c` does not touch the remote Mac's clipboard, which is not yours. It sends the code block back through the connection with an OSC 52 escape sequence instead, and the terminal you are looking at puts it on your clipboard. The status bar then says, for example, `Copied 3 lines through the terminal`. A terminal cannot report whether it accepted the text, so that notice means only that it was sent.

- The text travels only as base64, so nothing in a code block can end the sequence early or act as a control.
- A block whose base64 would pass 100,000 bytes (about 75,000 bytes of text) is not sent at all, rather than cut short: the status bar says `Too long to copy through the terminal`.
- Your terminal must allow programs to set the clipboard. kitty, Ghostty and WezTerm do by default. In iTerm2, turn on Settings > General > Selection > "Applications in terminal may access clipboard". Terminal.app is not known to support OSC 52.
- In tmux, which by default stops programs inside it from setting the clipboard, add this line to `~/.tmux.conf` (it is the same in fish and bash), then reload it or restart tmux:

  ```
  set -s set-clipboard on
  ```

  tmux then passes the copy on to the terminal outside it, as long as tmux knows that terminal can take it (it assumes so for any `TERM` starting with `xterm`; `tmux info | grep Ms` shows it).
- A tmux session keeps the environment it was started with, so one started locally and later attached over SSH (or the reverse) can send the copy to the wrong clipboard while the status bar still says `Copied`.

### Colour

Whether `mdpreview` uses colour is decided in this order; the first rule that applies wins, and a variable set to an empty value counts as unset. These are mdpreview's own rules, modelled on the convention that [no-color.org](https://no-color.org) and [bixense.com/clicolors](https://bixense.com/clicolors/) describe; they are not quoted from either site.

1. `--color=always` or `--color=never` on the command line.
2. `NO_COLOR` set: no colour.
3. `CLICOLOR_FORCE` set to anything but `0`: colour, even when the output is not a terminal.
4. `CLICOLOR=0`: no colour.
5. Otherwise colour when the output is a terminal and `TERM` is not `dumb`.

Rules, table borders, the bars beside quotes and code, list markers, and code comments are drawn dim rather than in a grey, so they follow your terminal's own text colour and stay visible on schemes such as Solarized, whose "bright black" is the background colour.

### Printed output

- Text wraps to `--width` columns (80 by default); a table too wide for that is printed whole.
- Piped output has no colour, attributes or hyperlinks unless the colour rules above give it colour (`--color=always`, or `CLICOLOR_FORCE`); then code blocks are coloured too.
- Without colour, struck-through text keeps its `~~` marks, since there is no attribute to show it.
- Without colour there are no hyperlinks either, so each web, mail and local link and image is followed by a number, as in `the guide[1]`, and the destinations are listed at the end, after a blank line and `Links:`, one `  [1] destination` line per number (as `lynx -dump` does). Web and email links are listed by their address; a local file by its absolute path, resolved against the document's folder (the working directory for standard input), as plain text rather than a `file://` URL; a link within the document as `#section`. A web address is listed in full even when it is too long to be a terminal hyperlink. Links with other schemes, or whose destination holds a control or bidirectional character, get no number and are not listed. A link to the same destination keeps its number, and the numbers count towards `--width`.

### Errors and exit status

- Success is status 0.
- A mistake in the command line is reported on standard error with status 64. So is naming no file when standard input is empty, as in `mdpreview </dev/null`: `mdpreview: no file given and standard input is empty`. An explicit `-` with empty input shows an empty document.
- A file that cannot be read is reported on standard error with status 66, before the terminal is touched; nothing is printed to standard output. Closing the reader early, as in `| head -1`, ends quietly with status 0.
- With output to a terminal but no controlling terminal to read keys from, `mdpreview: no terminal available` and status 70.
- Printed output that cannot be written, `mdpreview: cannot write output` and status 74.
- `SIGTERM`, `SIGHUP` (a closed pane or window), `SIGINT` or `SIGQUIT` sent to the viewer saves the position, restores the terminal and exits with 128 plus the signal number; so does the terminal going away. (Ctrl-C typed in the viewer is a key, and quits normally.)

### Limits

- No images: an image shows as `[image: alt text]`, styled as a link; a web image's source is its hyperlink.
- Colours are the terminal's own 16, so they follow its colour scheme; there are no themes.
- Mouse support is off by default, because capturing the mouse stops the terminal's own text selection.
- Highlighting covers the languages of the bundled highlight.js; code in other languages, or longer than 100,000 bytes, is shown plain.
- A task nested deeper than the core's 256-level cap cannot be focused or ticked.
- In the viewer, links to local files are not clickable, and no link is clickable where terminal hyperlinks are unavailable (`TERM=dumb`): only the link text appears, but `l` and Enter follow any link (see [Following links](#following-links)). Printed output lists every destination (see [Printed output](#printed-output)).
- A link whose text draws nothing (such as `[](notes.md)`) cannot be focused, and an image on its own is not a link.
- How wide an emoji is drawn depends on the terminal; one that draws it at a different width from the viewer's count can misalign that line.
- Very large documents (several MB) are slow, because every tick, reload and resize lays the whole document out again.
- Pasted text is ignored outside search: the viewer turns on bracketed paste, so a paste is never read as keys. In search, the first line of the paste is added to the search text.

## Mac app

The Mac app is built from `App/project.yml` with XcodeGen, on top of the `MDPreviewApp` library in this package. It needs macOS 27, Xcode 27 and `xcodegen` (`brew install xcodegen`).

```sh
Scripts/build-app.sh debug      # or: release
```

The script generates `App/mdPreview.xcodeproj` (git-ignored), builds with `xcodebuild` into `.build/app`, and prints the path of the app: `.build/app/Build/Products/Debug/mdPreview.app` (or `Release`). It is ad hoc signed and without the hardened runtime, which is for development (an ad hoc signed app with the hardened runtime could not load the embedded Sparkle framework): releases are signed with Developer ID, with the hardened runtime, and notarised (see "Releasing").

The app opens Markdown files in document windows: a headings sidebar, a toolbar with task progress and Find, and the rendered page, where boxes can be ticked. With nothing to open it shows the Open panel. It has the usual Mac menu bar:

- **File:** Open, Open Recent (supplied by macOS, which lists the files you have opened), Close, Reveal in Finder (hold Option for Copy Path, ⌥⇧⌘R, which copies the file's full path as plain text), Open in your editor (chosen in Settings, otherwise the default app for plain text), Share (the macOS share menu for the document's file: the file itself is shared, never the rendered page; if a service cannot share it, it says why), Export as PDF, Page Setup and Print. There is no Save: the only change mdPreview makes to a file is a tick.
- **Edit:** Undo and Redo for ticks, Cut, Copy, Paste (for the Find field), Select All, Find (⌘F, ⌘G, ⇧⌘G, ⌘E, ⌘J), and Speech (Start Speaking reads the page's selection aloud, or the whole page when nothing is selected, wherever the keyboard is in the window except the Find field, where it reads the search; Stop Speaking stops it). macOS's Start Dictation, which it adds to every Edit menu, is taken out: the only place to type is the Find field. Emoji & Symbols (⌃⌘Space) stays, for typing an emoji or accented letter there.

  Find shares its search with other apps through the macOS find pasteboard, as Safari and TextEdit do: a search made in another app is offered in the Find field when you come back to an mdPreview window or press ⌘F, Find Next (⌘G) with an empty field looks for it, and a search committed here (Return, ⌘G, or Use Selection for Find, ⌘E) is offered by other apps in turn. Only the first line of what another app shared is taken, at most 1,000 characters, without control characters. Beside the Find field, a count reads `1 match`, `12 matches`, `1,000+ matches` (counting stops there) or `Not found` (WebKit's find says only whether there is a match, so there is no "3 of 12"). It is taken once typing pauses, counts matches the way the find does (ignoring case and, for letters typed without accents, accents: `resume` finds `résumé`; text in a collapsed disclosure section is counted, as Find opens it), and follows the document when it changes. While the page is still loading, or when a count cannot be made in reasonable time, nothing is shown rather than a number that might be wrong. Very large documents (more than a million characters of text) are not counted at all, to keep the page's memory in check: the count beside the field stays empty, and Find itself works as usual. Only the document is counted, not the app's own notices or the remote-images bar, which Find does not land on either. Jump to Selection (⌘J) scrolls the page back to the selected text.
- **View:** Show or Hide Toolbar (⌥⌘T) and Customise Toolbar…, the sidebar, the theme, zoom (⌘0, ⌘+, ⌘−), Load Remote Images for the front document, and full screen.

  The toolbar holds the sidebar button, the task counter (for example `3 / 12`: tasks done out of all of them, labelled Progress, and not shown for a document without tasks), the count of matches and the Find field. Customise Toolbar… (or Control-click on the toolbar) can also add Share, Open in Editor and Reveal in Finder, which do exactly what the File menu's items do for that window's document (Share shares the file itself), rearrange or remove items, and show labels under them; your toolbar is kept between launches and is the same in every window. While the Find field has the keyboard, ⌘↑ and ⌘↓ move its cursor to the start and end of the search, as in any text field, rather than scrolling the page. So that you can always see what is searched for, Find (⌘F), Find Next and Previous (⌘G, ⇧⌘G) and Use Selection for Find (⌘E) show a hidden toolbar and put the Find field back at its end if you removed it (the match count is not put back).

  There are two kinds of zoom. Zoom In and Zoom Out (⌘+, ⌘−) make the text larger or smaller and reflow the page to fit; this is one setting for the whole app, kept between launches, so it changes every open window. Pinching on a trackpad magnifies the page as Safari does, without reflowing it, up to three times its size; this magnifies only that window and is not kept, so a window opened or restored later starts at normal size. The app turns on the web view's magnification gestures, which in WebKit also cover smart zoom (a two-finger double-tap); that is expected to work but has not yet been checked on a trackpad. Actual Size (⌘0) returns the front window to normal size on both counts (and with it the text size in every window), and is greyed out when it already is. Printing and Export as PDF always print at normal magnification (a magnified page would print blank): printing or exporting from a magnified window returns it to normal size, and it stays at normal size afterwards. Pinching does nothing while a print or export is running.
- **Go:** Back and Forward (⌘[, ⌘], as in Safari and Finder), next and previous heading (⌥⌘↓, ⌥⌘↑), top and bottom (⌘↑, ⌘↓). Back returns to where you were before a jump within the document: following a `#section` link, picking a heading in the sidebar, Next or Previous Heading, Top or Bottom. Forward goes to that jump's end again (or wherever you had scrolled on to before pressing Back), and a new jump after Back clears Forward. Steps in a row count as one jump: moving the sidebar's selection with the arrow keys (or by typing a heading's name), or pressing Next or Previous Heading again and again, is undone by a single Back, which returns to where you were before the first step; scrolling by hand, clicking, or any other jump in between starts a new one. Back and Forward skip, and forget, any place that is where you already are, and are greyed out when that is all they have left, so they never leave the page where it is: Top when you are already at the top leaves nothing to go back to, and after clicking a heading and then pressing Next and Previous Heading, Back goes to where you were before the click. Two places on the same line less than a point apart count as one. Scrolling, Find and Jump to Selection are not jumps, and a link to another Markdown file opens that file in its own window, outside this window's history. Each window keeps its own history, of up to 100 places, for as long as it is open; it is not saved. A place is kept the way the app keeps your place in a document (the line at the top of the view), so after the file is edited elsewhere, Back goes to the same line of the file. Back and Forward are greyed out when there is nowhere to go; a trackpad swipe does not go back.
- **mdPreview ▸ Check for Updates…** (after About) asks Sparkle to check now; see "Updates and network use" below. **mdPreview ▸ Settings** (⌘,): theme, whether remote images always load, the editor, and whether to check for updates automatically, with Check Now. **Acknowledgements** shows `THIRD-PARTY-NOTICES.md`, which the Xcode target copies into the app.
- **Help ▸ mdPreview Help** opens the Help, a Markdown document bundled in the app (`Sources/MDPreviewApp/Resources/Help/mdPreview Help.md`), in mdPreview itself, in a window of its own (or a tab, if macOS prefers tabs): also with no window open, after every window has been closed, or while the Open panel is showing. It describes the app, lists every menu command with its keys in each menu's order and the terminal tool's keys, and doubles as a sample document; tests check its menu tables, and every shortcut and menu path in its text, against the menus the app builds, and its key table against the terminal tool's, so a menu or key change that the Help does not follow fails a test. It contains only Markdown: no images, no HTML, and links only to its own headings and to the project's GitHub page. Like the acknowledgements it is read-only in every sense: see [Ticking and Undo](#ticking-and-undo).

Links to web pages and email addresses open in their usual apps; links to other Markdown files open in mdPreview at the linked heading (if the file cannot be opened, a notice on the page says `That linked document could not be opened.`, without naming the file, since the name comes from the document); links to any other file only reveal it in Finder. Headings carry no `id` attributes in the page: the page reports each link click to the app, which finds the heading by its GitHub-style anchor, so a link such as `#section-3` scrolls to that heading, and `#` and, unless a heading is called that, `#top` go to the top (if there is no such heading, a notice says `This document has no heading for that link.`, also when the link came from another document).

The page's context menu (Control-click) offers Open Link and Copy Link on a link (without Share, which would share the page's internal address for a relative link), and Copy, Look Up, Translate, Speech, Share and Services for selected text; WebKit's other items (Reload, Inspect Element, Open Link in New Window, Download Linked File and so on) are removed. Open Link follows the same rules as a click. Copy Link copies what the link would open: a web address as the link opens it, an email address with only the fields it would open with, another file as its full `file:` address (resolved against the document's folder), and a `#section` link as the document's own address with that anchor; a link the app refuses to open is not copied either.

Resting the pointer on a link, or moving the keyboard focus to one (Option-Tab), shows what following it would do, in a small box at the bottom-left corner of the page, as in Safari (it moves to the bottom-right when the pointer is in its way). A web or email address is shown as it will be opened, but without any user name or password before the host (`https://apple.com@evil.example/` shows `https://evil.example/`, which is where it goes), with the host in lower case, and with an international domain name in its ASCII form (`xn--…`), so a look-alike letter cannot pass for the real name. Everything else starts with the app's own words, so nothing in a document can pass for a web address: another Markdown file shows `Open:` and its full path, resolved against the document's folder, with your home folder as `~`; any other file or folder shows `Reveal in Finder:` and its path; a `#section` link shows `Go to: #section`; and a link the app refuses shows why, for example `Not opened: badly formed https address`. (A link with a scheme other than `http`, `https` or `mailto`, such as `ftp:` or `file:`, is drawn as plain text, not as a link.) A destination longer than 4,096 characters (counted as JavaScript counts them) shows `Address too long to show`, and clicking it does nothing but say so. Any part of a destination that would decode to a space, a control or bidirectional character or an invisible formatting character (such as a zero-width space) is shown as written (`%20`, `%E2%80%8B`); control and bidirectional characters are removed; the text always reads left to right; and a long address loses its middle, never its host. The box goes when the pointer leaves the link (or the focus leaves it), the page scrolls (unless the link has the keyboard focus) or changes, a menu opens or the window is no longer the active one. It is drawn by the app over the page, not as part of the document: Find does not search it or count it, and it cannot be selected, is not printed or exported, does not change size with pinch zoom, and is not read out by VoiceOver as the pointer moves.

A web address must be written with `//` and a host (`https://example.com/…`), with no backslash before its path and no `%` in its host; one written otherwise (`https:example.com`, `https:/x`, `https:\\x`, `https://apple.com%e3%80%82evil.example/`, which a browser decodes to a full stop and so to evil.example) is not opened or copied, by the app or by `mdpreview`, since a browser would read a different host into it than the one shown. An email link opens, copies and shows only its address and the fields `to`, `cc`, `bcc`, `subject` and `body` (any other field, such as `attach`, which some mail apps act on, and anything after `#`, is dropped; a link with a field name that cannot be decoded is not opened), by the same rule `mdpreview` uses.

The first document window opens centred, or where you last left the first window; only that window remembers its size and place (minimised or not), and once it closes the next new window takes over. Each further window opens one step down and to the right of the front document window (the step macOS uses for cascading), at its size and on its screen, and starts again at the top-left of that screen when it would run off the right or bottom edge; with every document window minimised or hidden it opens centred, or, when none of them is the window that remembers its place, where the first window was last left. When macOS is set to prefer tabs (System Settings › Desktop & Dock), a new document opens as a tab in the front window instead. The + at the end of the tab bar shows the Open panel as a sheet, and each file you choose opens as a new tab in that window; a file that is already open elsewhere is brought forward where it is rather than moved. Windows that macOS reopens when the app starts come back where they were (except the Help and the acknowledgements, which are not reopened). Of those, the one made first takes over remembering its size and place; the documents are read at the same time, so that need not be the window that remembered them before you quit.

Dropping Markdown files from Finder onto a document's page (the rendered document; the sidebar and toolbar take no drops) opens them as dropping them on the Dock icon does: each in its own window (or a tab, if macOS prefers tabs), and a file already open comes forward. A Command-drag, which Finder offers as a move, is taken too; nothing is ever moved, the files are only opened. They open through File › Open's own path, with the same size limit, error messages and Open Recent entry. A file is taken when it is a regular file that is Markdown by the rule the Dock and File › Open use: a Markdown extension (`.md`, `.markdown`, `.mdown`, `.mkd`, `.mkdn`, `.mdwn`) or a file type that macOS counts as Markdown. A symbolic link or Finder alias is followed (an alias only if that needs no disk mounted and no question asked) and judged by what it points at. A folder, app or package with a Markdown name, any other file, text, web addresses and files promised by another app are refused, with no drop highlight. A drop of more than 20 files, or one that mixes Markdown files with anything else, is refused whole, so nothing opens. A drop never loads anything into the page and never changes what it shows.

Under the window's title, a subtitle names any lasting state of the file: `File removed`, `Read-only` or `Not valid UTF-8`, joined with ` · ` when more than one holds (for example `File removed · Not valid UTF-8`). It is empty for an ordinary file and for documents inside the app's own bundle (the Help and the acknowledgements). Read-only is checked when the file opens, whenever it is read again, and when a tick is refused, so changing the file's permissions while it is open shows up.

Printed pages carry no header or footer: macOS's standard ones (the title and date at the top, the page number at the bottom) are drawn a fixed distance from the paper's edge, where the page's own first lines can fall and which some printers cannot print on, so the app turns them off. The print job takes the document's name (the file name without its extension, with any control characters taken out) as its title, which the print panel and the print queue show. Export as PDF prints the same way to a file, and its save panel starts in the document's folder, with the document's name and `.pdf`; if that folder has gone, it starts where macOS would start it. Printing and export send nothing anywhere.

The app follows two of the Mac's accessibility settings (System Settings › Accessibility › Display). With **Reduce Motion** on, the page appears without fading in. Going to a heading (from the sidebar, the Go menu or a `#section` link) is always a jump, never a smooth scroll, whatever the setting. With **Increase Contrast** on, the System theme uses the High Contrast theme's text and border colours (light or dark, as the Mac is); the High Contrast theme itself is unchanged, and your own themes change only if they ask for it (see `docs/themes.md`).

A file you open yourself that cannot be opened gets an alert saying why and what to try (a file over 16 MB, for example, suggests a text editor); a link in a document to a file that cannot be opened gets the notice described above, which names no file and gives no reason. **mdPreview ▸ About mdPreview** names the MIT licence and links to the GitHub page; its credits come from `App/Credits.html`, which the Xcode target copies into the app.

### Updates and network use

The app uses the network in exactly two ways, both over HTTPS, and the terminal tool not at all:

- **Remote images**, only once you allow them (see "Limits" below).
- **Updates**, through Sparkle 2.10.1, the project's one third-party dependency, linked by the app target alone (`App/project.yml`, which pins it to the commit Sparkle's 2.10.1 tag points at; `Scripts/release.sh` refuses a build that resolved anything else; the Swift package has no dependency). Sparkle fetches the feed `https://github.com/jaydenk/mdPreview/releases/latest/download/appcast.xml` when you choose Check for Updates… or Check Now, or once a day if you said yes to automatic checks (`SUEnableAutomaticChecks` is left unset, so Sparkle asks on the second launch), and downloads the update's DMG from the release when you choose to install it. Like any web request it shows GitHub your IP address and preferred languages, and its user agent names the app and both versions (`mdPreview/0.2.0 Sparkle/2.10.1`, Sparkle's `SPUUserAgent+Private.m`); its system profile is off (`SUEnableSystemProfiling` is `NO`), so nothing about your documents and no profile of your Mac is sent. Nothing is installed unless you choose Install Update (`SUAllowsAutomaticUpdates` is `NO`). Updates are checked with the EdDSA public key in `App/Info.plist` before they are unpacked (`SUVerifyUpdateBeforeExtraction`), and the feed itself must be signed (`SURequireSignedFeed`); Sparkle accepts an update whose EdDSA signature verifies, or, so that the key can be changed, one whose Apple code signature is the same Developer ID team's (`SUUpdateValidator.m`). The feed has no such fallback at once: a copy refuses a feed that does not verify with its key, and only once 20 days have passed since that copy first failed to verify one does Sparkle read the feed anyway, and then never installs from it by itself (`SUAppcastDriver.m`). So a new key reaches installed copies at once only through a feed still signed with the old key; with the old key lost, readers who check see a signing error for up to 20 days, or download the app by hand (`docs/releasing.md`). A release's notes are shown in Sparkle's own window, taken from that signed feed, as Markdown drawn in a text view, with no scripts (`SUEnableJavaScript`, which governs HTML notes, is off when unset, as here). The app is not sandboxed, so Sparkle's XPC services are not used. A build whose `Info.plist` has no update key (the repository holds a placeholder until the key is made: `docs/releasing.md`) never starts Sparkle: Check for Updates… and the Settings controls are greyed out and nothing is sent.

The system's own Translate item in the page's Control-click menu may send the selected text to Apple when you choose it; that is macOS's feature, at your request, not the app's network use. The app collects no telemetry.

### Themes

There are four built-in themes (System, GitHub, Reading and High Contrast). Switching theme keeps the paragraph at the top of the window where it was, and a document reopens at the place it was left (saved as you scroll and when the app quits), laid out in the current theme. Your own are CSS files in `~/Library/Application Support/mdPreview/Themes/`; View > Theme > Open Themes Folder opens it. Edit the theme you have chosen in another app and the page shows the edit when you switch back to mdPreview. `docs/themes.md` describes the file format and every variable.

### Ticking and Undo

- Ticking goes through the core's checked write, so the file changes by one byte and only if it still holds the task as shown. If the file changed in the meantime, nothing is written and a notice says so.
- A click made on page content that has since been replaced (a file change landed first) is ignored, because the task numbers in it may now mean other tasks.
- Undo Tick and Redo Tick are kept per window and are tick-only. While only mdPreview's own ticks have changed the file, Undo finds the task by its position (its line must still read as the tick left it), so identical task lines are no problem. Once something else has changed the file, Undo looks for the one line that reads exactly as the tick left it, and refuses, with a notice, when there is none or more than one.
- Documents inside the app's own bundle (the Help and the acknowledgements) cannot be ticked (their boxes are drawn disabled and nothing is ever written there), are not added to Open Recent and are not reopened at the next launch (by then the app may have been moved or updated; choose them again to open the current copy). Reveal in Finder, which would open a Finder window inside the app, and Open in Editor are greyed out for them, in the File menu and the toolbar; Copy Path still copies the file's path, and Share still shares a copy of the file.
- If the web content process ends, or the page refuses an update, the window rebuilds its page and restores the place in the document; ticks made before that can no longer be undone. After repeated failures within a minute, the window shows a failure message with Try Again.

### Limits

- There is no editing beyond ticks. The app has no Save and never writes to a document any other way.
- Remote images are off by default. Once allowed (in Settings, or for one document with Load Remote Images), the app, not the page, fetches them, from any `https` address the document names. Doing so tells the image's host that you opened the document.
- A local image's path is tried as written, then without any query or fragment (`a.png?raw=true`, `a.png#gh-dark-mode-only`), so a file whose name holds `?` or `#` still works. Both parts of a `#gh-dark-mode-only` and `#gh-light-mode-only` pair are shown, whatever the appearance.
- Remote images are HTTPS only: an `http` image is never fetched (it is shown as its alt text), and a redirect to anything but `https` is refused.
- Raw HTML in a document is limited to an allow-list of elements and attributes; anything else is shown as text. Markdown never runs script.
- Documents over 2 MiB are shown without code highlighting. Documents over 16 MiB are not opened.
- Reloading a very large file after it changes briefly blocks the window, because a reload is read and rendered on the main thread.
- If a code block is requested while the highlighter is recovering from an overrun (a block that took too long), that block stays plain until the page is next rendered again (the file changes, or remote images are allowed).
- Tab stays inside the document, moving between headings and checkboxes (Option-Tab adds links, copy buttons and expandable sections). The sidebar and toolbar are reached with the system's keyboard navigation (Control-F7 or Full Keyboard Access); in the sidebar, typing a heading's first letters selects it (case and accents do not matter).
- The undo history for ticks is lost if the document's web content has to be rebuilt after a crash.
- The page starts below the toolbar; it does not scroll under it with the soft edge that macOS draws beneath toolbars over scrolling content. This was considered and not done. WebKit's public `obscuredContentInsets` (macOS 26 and later) would let the page run under the toolbar with its top kept clear, but Apple documents the scroll edge effect only for AppKit and SwiftUI scroll views and for title bar and split view accessories, not for a web view, which on the Mac is not a scroll view. The app does not rely on undocumented behaviour, and does not imitate the effect with a blur of its own, which would not follow Reduce Transparency or Increase Contrast as the system's does.

### Smoke test

```sh
Scripts/smoke-app.sh
```

This builds a release app, opens a copy of `Tests/MDPreviewAppTests/Fixtures/everything.md` in it from a temporary folder, and checks that the app prints one line of JSON (`{"chunks":N,"headings":N,"tasks":N,"theme":"ID"}`) once the first render has been applied, then quits with status 0. It checks the chunk, heading and task counts, that the copy is byte-identical afterwards, and that no process it started is left. Under the smoke flag the app restores no windows from an earlier run (and the script also passes `-ApplePersistenceIgnoreState YES`). It ends the app after 30 seconds if it has not quit, and never signals a copy of mdPreview you are running yourself. It prints the app's size and exits non-zero on any failure.

The app does this only when `MDPREVIEW_APP_SMOKE=1` is set; the script also passes `-ApplePersistenceIgnoreState YES` (so no windows are restored) and gives the app its own `MDPREVIEW_APP_SUPPORT_DIR`. Opening a file from the command line adds it to Open Recent in the app's real defaults, so one entry for the temporary file is left behind (File > Open Recent > Clear Menu removes it).

### Manual checks

`docs/app-manual-checks.md` is a checklist for the things no automated test covers: windows, restoration, focus and keys, VoiceOver, themes in light and dark, printing, a 6,000-line document, recovery from a killed web-content process, and memory. It is itself Markdown with tick boxes, so open a copy in mdPreview and work through it. Its first section, "Decided by these checks", lists the open questions only those checks can settle (such as whether smart zoom works) and what changes for each answer.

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

`swift test` does not launch the Mac app. `Scripts/smoke-app.sh` and the manual checks (see "Mac app") cover that.

The viewer's end-to-end tests run the built `mdpreview` under a pseudo-terminal on temporary copies of their documents. They point `MDPREVIEW_STATE_DIR` at a temporary folder, and set `MDPREVIEW_CLIPBOARD_FILE`, which makes copying write to that file instead of the clipboard (except over SSH, where copying goes through the terminal and the file is not written), and `MDPREVIEW_OPEN_LOG`, which makes `A`, `F` and following a link append the `open` command they would run to that file, one JSON array a line, instead of running it (so no test starts the app, Finder, a browser or a mail app). The editor tests set `VISUAL` to a stand-in script named `vim` in their temporary folder, never a real editor. The terminal driver's tests use a hidden `--terminal-check` diagnostic (it can crash on purpose to test the restore path), which the binary accepts only when `MDPREVIEW_TERMINAL_CHECK` is `1`. None of these is needed in normal use.

To also parse every `.md` file under a folder of your own and check the parser's invariants on each, set `MDPREVIEW_CORPUS`: `MDPREVIEW_CORPUS=~/Documents swift test --filter corpus`. The test is skipped when the variable is unset, it only reads, it skips files over 5 MiB, and it does not descend into `node_modules`, `.git` or `.build`.

Requires macOS 27 and Swift 6.2 or later.

## Checks

```sh
Scripts/ci.sh
```

This runs, in order: `Scripts/version.sh` (prints the version, and fails if the terminal tool's `Arguments.version` or the app's `Info.plist` differs from `MARKETING_VERSION` in `App/project.yml`, or if the build, `CURRENT_PROJECT_VERSION`, is not a whole number), `Scripts/test-release.sh` (the shell tests for the version, changelog and release scripts, the man page and the shell completions; it needs fish, `brew install fish`, and fails without it rather than skip the fish checks), a release build of the package in which any Swift warning is an error (the package has no dependencies, so every warning is in its own sources), `swift test --no-parallel`, `Scripts/build-app.sh release`, and `Scripts/smoke-app.sh`. Each stage prints a `==>` line first, and the script exits non-zero on the first failure. It needs Xcode 27, XcodeGen and fish.

The script runs the tests one at a time. Many of them start processes and must see a result within a few seconds, and run all at once on GitHub's small runner they ran slow enough to fail. One at a time, the tests take about 2 minutes 15 seconds there instead of 45 seconds. At a desk, plain `swift test` runs them in parallel and is fine.

GitHub runs the same script on every push and pull request (`.github/workflows/ci.yml`, on a hosted `xcode-27` runner). The composite action `.github/actions/setup-tools` selects the newest Xcode 27 on the runner and installs XcodeGen 2.49.0 and fish 4.9.3, each checked against the SHA-256 that GitHub publishes for it.

Pushing a tag `vX.Y.Z` runs the release workflow instead; see "Releasing".

## Releasing

Pushing a tag `vX.Y.Z` (on `main`, matching `MARKETING_VERSION`) runs `.github/workflows/release.yml`: it checks the tag, checks the signing credentials, runs `Scripts/ci.sh`, then runs `Scripts/release.sh` to build, sign and notarise both tools, sign the DMG for Sparkle and write a signed `appcast.xml` for it, and creates a **draft** GitHub release holding the DMG, the terminal tool's archive, a `.sha256` file for each and `appcast.xml`. A person checks the draft against `docs/release-checklist.md` and publishes it, which updates the Homebrew tap and, because the app's feed is the latest published release's `appcast.xml`, offers the version to Check for Updates…. Without Sparkle's update key (the secret `SPARKLE_ED_PRIVATE_KEY`, and the public key in `App/Info.plist`) the workflow and `Scripts/release.sh` refuse to cut a release. A manual run of the workflow from `main` is a dry run: everything except the release. `Scripts/release.sh` also runs at a desk, on this Mac, with `RELEASE_SKIP_NOTARY=1` to build without uploading anything to Apple.

`docs/releasing.md` is the guide: the one-off setup (the Developer ID certificate, the notary password, the `release` and `tap` environments and their secrets, Sparkle's update key), cutting a release, a dry run, running at a desk, renewing the certificate and what to do if a key leaks. The signing scripts are `.github/scripts/signing-material.sh` (a temporary keychain on the runner, removed afterwards) and `.github/scripts/check-release-ref.sh`; `Scripts/test-release.sh` tests them with a throwaway certificate and a stubbed `notarytool`.

## Version and changelog

Both tools share one version. `MARKETING_VERSION` in `App/project.yml` is the source and the app's `Info.plist` reads it; `Arguments.version` in `Sources/MDPreviewTerminal/Arguments.swift` must be changed by hand to match, and `Scripts/version.sh` fails if it differs. The build, `CURRENT_PROJECT_VERSION`, is a whole number raised by one for each release: it is the app's `CFBundleVersion`, which Sparkle compares, and `Scripts/version.sh` refuses anything else; `Scripts/release.sh` also refuses a build that is not higher than the previous release tag's. `CHANGELOG.md` records changes in Keep a Changelog layout; `Scripts/changelog-section.sh <version> [--require-date]` prints one version's section (the release notes), and fails if it is missing or empty, or, with `--require-date`, if its heading has no `YYYY-MM-DD` date. A release's heading takes its date when it is cut (see `docs/releasing.md`).

## Licence

MIT. See `LICENSE`. Third-party notices are in `THIRD-PARTY-NOTICES.md`.
