# Changelog

All notable changes to mdPreview are recorded here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the app and the terminal tool share one version number.

## [0.2.1] - 2026-12-23

### Fixed

- Mac app: some documents showed a blank page, such as one with images that have no alternative text, or thematic breaks or empty list items, followed by a list or quote starting with another.
- Mac app: if the page ever refuses an update, the window now rebuilds it, and shows a message with Try Again if that keeps failing, instead of staying blank or out of date.
- Mac app: in a document with more than 400 code blocks, the first ones lost their colours. Every block of a document up to 2 MiB now keeps them.
- Mac app: a local image written with a query or fragment after its path (`a.png?raw=true`, `a.png#gh-dark-mode-only`) was not shown.
- Mac app: a link to a heading the document does not have did nothing; a notice now says so. `#top` and `#` now go to the top of the document, as in a browser.
- Terminal tool: in a document with more than 200 code blocks, the first ones lost their colours.

## [0.2.0] - 2026-12-11

### Added

- Mac app: mdPreview ▸ Check for Updates… looks for a newer release, shows what is new in it, and installs it and relaunches when you choose to (using Sparkle); it never downloads or installs an update by itself. On the second launch the app asks whether to check automatically once a day; nothing is checked before you say yes or choose Check for Updates…, and Settings changes the choice later. A check asks GitHub for the release feed; like any web request it shows GitHub your IP address and language, and it names the app and its version. Sparkle's system profile is off.
- Mac app: Find shares its search with other apps through the system find pasteboard, as Safari and TextEdit do, and shows a match count beside the Find field (`12 matches`, `1,000+ matches` or `Not found`); a document of more than a million characters shows no count, and Find itself still works.
- Mac app: Edit ▸ Find ▸ Jump to Selection (⌘J) brings the selected text back into view.
- Mac app: Go ▸ Back and Forward (⌘[ and ⌘]) for jumps within a document: `#section` links, the sidebar, Next and Previous Heading, Top and Bottom. A run of steps in a row, such as arrow keys in the sidebar or Next Heading pressed again and again, is one step back, and places you are already at are skipped.
- Mac app: resting the pointer on a link, or moving the keyboard focus to it with Option-Tab, shows what following it would do in a small box at the bottom corner of the page, as in Safari.
- Mac app: File ▸ Share shares the document's file itself, and the page's context menu offers Share for selected text.
- Mac app: File ▸ Copy Path (hold Option in the File menu, or press ⌥⇧⌘R) copies the document's full path as plain text.
- Mac app: dropping Markdown files from Finder onto a document's page opens them, as dropping them on the Dock icon does.
- Mac app: the + at the end of the tab bar shows the Open panel and opens the files you choose as tabs in that window.
- Mac app: the window's subtitle names a lasting state of the file: `File removed`, `Read-only` or `Not valid UTF-8`.
- Mac app: pinching on a trackpad magnifies the page without reflowing it, in that window only and without being kept; Actual Size (⌘0) returns the window to normal size. Printing or exporting a magnified window returns it to normal size, and it stays there.
- Mac app: View ▸ Show or Hide Toolbar and Customise Toolbar…, which can add Share, Open in Editor and Reveal in Finder; your toolbar is kept between launches. A search (⌘F, ⌘G, ⌘E) shows a hidden toolbar and puts back a Find field you removed.
- Mac app: Edit ▸ Speech reads the selection, or the whole page, aloud.
- Mac app: in the sidebar, typing a heading's first letters selects it.
- Mac app: the About panel names the MIT licence and links to the project's page and the acknowledgements.
- Mac app: with Increase Contrast on, the System theme uses stronger text and border colours. With Reduce Motion on, the page appears without fading in; going to a heading is always an instant jump, whatever the setting.
- Mac app: printing gives the job the document's name as its title, which the print panel and the print queue show. Printed and exported pages carry no header or footer.
- Terminal tool: `?` shows every key in a box, and the status bar starts with `? help` when it has room.
- Terminal tool: `d` and `u` scroll half a page, and Ctrl-L clears the screen and draws it again.
- Terminal tool: search shows which matching line you are on (such as `2/12`) and highlights matches as you type.
- Terminal tool: `l` and `L` move between links, and Enter or Space follows one. A link to another Markdown file opens it in place, with Backspace to go back; a link to any other local file only reveals it in Finder; web and email links open in your browser and mail app; other kinds of link are not opened, and the status bar says why. mdpreview remembers your place only in the document you opened it with; documents reached by a link open at the top.
- Terminal tool: `e` opens the file in your editor (`VISUAL`, else `EDITOR`) at the current line and comes back when it ends, `A` opens it in the mdPreview app, and `F` reveals it in Finder.
- Terminal tool: over SSH, `c` copies the code block through the terminal you are looking at (OSC 52), where that terminal allows it, instead of to the remote Mac's clipboard.
- Terminal tool: printed output numbers each web, mail and local link and lists the destinations at the end, as `lynx -dump` does.
- Terminal tool: in iTerm2 and kitty the window title is the file's name while the viewer is open, and the earlier title comes back when it closes. Other terminals' titles are left alone, as are titles inside tmux or GNU screen.
- Terminal tool: a manual page (`man mdpreview`) and completions for bash, zsh and fish, in the release archive and installed by the Homebrew formula from this version.
- Terminal tool: `CLICOLOR_FORCE` turns colour on, even when the output is not a terminal, and `CLICOLOR=0` turns it off; `--color` and `NO_COLOR` still come first.

### Changed

- Mac app: Help ▸ mdPreview Help used to open the project's README in a browser; it now opens a Help document bundled with the app, in mdPreview itself, describing every menu command with its keys and the terminal tool's keys.
- Mac app: the page's context menu offers Open Link and Copy Link on a link, and Copy, Look Up, Translate, Speech, Share and Services for selected text.
- Mac app: a new document window opens a step down and to the right of the front window, and only the first window remembers its size and place; when macOS prefers tabs, a new document opens as a tab.
- Mac app: an alert for a file that cannot be opened suggests what to try, such as a text editor for a file over 16 MB.
- Mac app: macOS's Start Dictation is taken out of the Edit menu, since the only place to type is the Find field; Emoji & Symbols stays.
- Mac app: the toolbar's task counter is a toolbar item labelled Progress, showing only its numbers (for example `3 / 12`).
- The Homebrew cask says the app updates itself, so `brew upgrade` leaves it to Check for Updates… unless you pass `--greedy`, and `brew uninstall --cask --zap` also removes the app's cache folder, where Sparkle keeps downloads. The terminal tool is updated by Homebrew or by downloading it again.
- Mac app: the words of the page's notice and of the remote images bar are now drawn as generated content (`content: attr(data-text)` on `#mdp-notice::before`, `#mdp-remote-images span::before` and `#mdp-remote-images button::before`), so Find does not land on them. A theme of your own from 0.1.0 that sets `content` on any of those would now replace their words: take that rule out.
- Terminal tool: only web and email links are terminal hyperlinks; links to local files are followed with Enter inside the viewer, and printed output lists them by their full path.
- Terminal tool: search ignores case unless the search has a capital letter, and Escape clears the search's highlights and count and the link focus.
- Terminal tool: `--help` fits 79 columns and lists every key, the environment variables and the exit statuses.
- Terminal tool: naming no file when standard input is empty (`mdpreview </dev/null`) is a usage error, with status 64.

### Fixed

- Mac app: a second document window opened exactly on top of the first.
- Mac app: a theme of your own, edited in another app while chosen, was not reloaded until you chose another theme and back.
- Mac app: a theme stylesheet that never finished loading pulled the page back on every reload, and a scroll made while a theme loaded was undone.
- Mac app: the remote images bar read "1 remote image(s)"; it now reads properly for one image and for several.
- Mac app: Export as PDF started in whichever folder a save panel last used; it now starts in the document's folder, with the document's name.
- Mac app: ⌘↑ and ⌘↓ scrolled the page while the Find field had the keyboard, instead of moving its cursor to the start and end.
- Mac app: the About panel's copyright line now names the MIT licence.
- Mac app: Next and Previous Heading, Top, Bottom, Find Next and Previous, Print, Export as PDF and Load Remote Images were enabled before the page had appeared and on the "could not be displayed" screen, where they did nothing; they are now dimmed there.
- Terminal tool: reopening a file whose saved place had been corrupted (extreme numbers in the positions file) could crash the viewer.
- Terminal tool: Escape then `O` swallowed a following control key, and rxvt's Home and End keys did nothing.
- Terminal tool: with nothing focused, lines added above the view by another program moved the text you were reading; the view now keeps the top line's text in place.
- Terminal tool: a stop sent from outside (`kill -TSTP`) left the viewer's screen up; it now puts the terminal back first, as Ctrl-Z does.
- Terminal tool: rules, table borders, the bars beside quotes and code, list markers and code comments were drawn in "bright black", which is the background colour in schemes such as Solarized; they are now drawn dim, in the terminal's own text colour.
- Terminal tool: struck-through text lost its marking in output without colour; it now keeps its `~~` marks.

### Security

- Both tools refuse a web link without `//` and a host, with a backslash before its path, or with `%` in its host (`https:example.com`, `https:/x`, `https://apple.com%e3%80%82evil.example/`): it is not opened, copied or made a hyperlink, since a browser would read a different host into it than the one shown.
- Both tools keep only the address and the fields `to`, `cc`, `bcc`, `subject` and `body` of an email link; any other field (some mail apps attach a file from your Mac for `attach`) and anything after `#` are dropped. The app used to open email links with every field.
- The terminal tool writes no `file://` hyperlinks, so no link in a document can hand a script, a `.command` file or an app to macOS to run.
- Text from a document has its control and bidirectional characters removed wherever the tools show it outside the page itself, such as the terminal's window title and the app's link status box and print title. The link status shows a web address without any user name before its host, and an international domain name in its ASCII form, so a look-alike cannot pass for the real address.
- Mac app: a link to a Markdown file that cannot be opened no longer shows macOS's alert, whose text named the file as the document spelt it (bidirectional characters included); a notice of fixed words says the linked document could not be opened.
- Mac app: the window title, its tab and the Window menu show the file's name with its control and bidirectional characters taken out, as the sidebar and print title already did; a theme named by its file name has them taken out too.
- An update is installed only if its signature verifies with the project's update key (or, when the key is changed, it is signed by the same Apple Developer ID team), from a feed that is itself signed. A feed signed with a different key is refused; Sparkle reads it anyway only 20 days after a copy first failed to verify one.

## [0.1.0] - 2026-12-08

This version was never published: its changes first shipped in 0.2.0.

### Added

- The Mac app: opens Markdown files in document windows with a headings sidebar, find, four themes (and your own as CSS files), zoom, export as PDF and printing. Task list boxes can be ticked in place, with Undo and Redo for ticks.
- The terminal tool `mdpreview`: a full-screen Markdown viewer with search, a headings outline, code copying and optional mouse support, which prints the rendered document when its output is not a terminal.
- Ticking a task changes exactly one byte of the file, and only when the file still holds the task as shown. Both tools watch the file and show changes made by other programs.
- Remote images are off by default, and are fetched over HTTPS only once you allow them. Neither tool sends anything anywhere otherwise.
- Releases are signed with Developer ID and notarised by Apple, as a disk image for the app and an archive for the terminal tool, and can be installed with Homebrew (`brew install jaydenk/tap/mdpreview`, `brew install --cask jaydenk/tap/mdpreview-app`). They need macOS 27 or later and an Apple silicon Mac.
