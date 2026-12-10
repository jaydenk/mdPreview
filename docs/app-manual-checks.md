# mdPreview app: hands-on checks

Automated tests cover the parts of the app that do not need a screen. This checklist covers what
only a person can judge: windows, focus, keyboard, VoiceOver, colour, printing and memory. It is
itself a Markdown document with tick boxes, so work through it in mdPreview.

Each item is an action, then an arrow, then what you should see. Tick an item only when what you
see matches. If it does not, leave it unticked and write down what happened.

## Decided by these checks

Some questions could not be settled by tests or documentation, only by looking. Each is decided by the check named
here; what happens next depends on the answer.

- **Printed header and footer** ("Printing, export and the editor"). Decided: macOS's standard header and footer were
  drawn, but the page's first lines ran into the header (the title met the first heading and hid the date), so the
  app turns them off, and the README and the Help say printed pages carry no header or footer.
- **Smart zoom** ("Zoom"). A two-finger double-tap zooms: the README states it as fact. It does nothing while pinching
  works: the README and the Help say pinch only.
- **Services in the page's context menu** ("Links"). Listed and acting on the selected text: nothing changes. Missing:
  log the menu's items in `willOpenMenu` to see whether `keptMenuItems` trims a Services item WebKit supplies, and keep
  it if so; otherwise the README, the Help and the changelog stop listing Services.
- **The sidebar's focus indication** ("The sidebar"). An accent-coloured row or a system focus ring shows where the
  keyboard is, with a row selected and with none: nothing changes. In either case neither shows: the sidebar draws a
  focus ring of its own.
- **VoiceOver announcing the two bars once** ("VoiceOver"). The remote-images bar and each notice are read exactly once:
  nothing changes. Read twice, or not at all: the way the app announces them is changed.
- **Increase Contrast reaching the page** ("Accessibility settings"). The System theme's colours strengthen: nothing
  changes. Nothing changes on the page: the System theme needs another way to learn the setting, and the README says so
  until it has one.
- **Start Dictation staying out of the Edit menu** ("Edit menu: Dictation, Emoji and Speech"). It stays out: nothing
  changes. It comes back: note the macOS version; the app does not use undocumented settings to keep it out, so the
  README and the Help then say macOS may put it back.
- **A notice while the page is magnified** ("Zoom"). Readable near the top of what is shown: nothing changes. Off screen
  or cut off: the notice moves into a native overlay like `LinkStatusOverlay`, which magnification does not touch; until
  then the README and the Help say Actual Size (⌘0) brings it back.
- **The update prompt, and an update end to end** ("Updates", and "Before 0.2.0 only: prove the update path" in
  `docs/release-checklist.md`). Sparkle asks on the second launch only, and a test build installs over the candidate:
  0.2.0 can be tagged. Either fails: 0.2.0 is not tagged until it is fixed.

## Before you start

Ticking changes the file, so work on a copy rather than the one in the repository, and keep the
scratch folder for the checks below.

- [ ] Build and open a copy of this checklist. Run `Scripts/build-app.sh release`, then `mkdir -p ~/Desktop/mdp-checks && cp docs/app-manual-checks.md ~/Desktop/mdp-checks/` and open the copy with the app. The sidebar lists these headings, and the toolbar shows task progress (`0 / N`, where N is the number of boxes in this checklist).
- [ ] Make the scratch files. In `~/Desktop/mdp-checks`, run the commands under "Scratch files" below. Every file the later sections name exists afterwards.
- [ ] Confirm the screen is unlocked and the display is on. A locked screen cannot be captured, so the screenshot-based checks (the title bar and theme comparisons) give blank results.
- [ ] Use a test account or note your settings first. These checks change the theme, zoom and editor in Settings, and they add entries to Open Recent.

### Scratch files

Run these in `~/Desktop/mdp-checks`:

```sh
# A second Markdown file with a heading to link to
printf '# Other file\n\n## Target heading\n\nYou arrived.\n' > other.md

# A file that is not Markdown, and a .command script that must never run
printf '#!/bin/sh\ntouch ~/Desktop/mdp-checks/RAN-THE-SCRIPT\n' > run-me.command
chmod +x run-me.command

# A plain-text file, and a folder with a Markdown name, for dropping
printf 'Plain text, not Markdown.\n' > notes.txt
mkdir -p folder.md

# A file with a remote image
printf '# Images\n\n![remote](https://example.com/image.png)\n' > images.md

# A 6,000-line document: 600 sections, each with a heading, a paragraph, a task and a code block
awk 'BEGIN { for (i = 1; i <= 600; i++) printf "## Section %d\n\nParagraph %d with some words in it.\n\n- [ ] Task %d\n\n```swift\nlet x = %d\n```\n\n", i, i, i, i }' > long.md

# A read-only file
printf '# Read only\n\n- [ ] cannot be ticked\n' > read-only.md
chmod a-w read-only.md

# A file that is not valid UTF-8 (byte FF)
printf '# Not UTF-8\n\n\377\n' > not-utf8.md

# A file to edit from another editor
printf '# Edited elsewhere\n\n- [ ] one\n- [ ] two\n- [ ] three\n' > live.md
```

## Opening files

- [ ] Double-click `other.md` in Finder (after choosing mdPreview with Get Info, Open with) → it opens in a window titled `other.md`, showing the heading and one line of text.
- [ ] Drag `images.md` onto the mdPreview icon in the Dock → it opens in its own window. Drag it onto the Dock icon again with that window open → the window comes forward; no second one opens.
- [ ] In Terminal, run `open -a mdPreview ~/Desktop/mdp-checks/live.md` → it opens in a window, and the app comes to the front.
- [ ] With no windows open, click the Dock icon → the Open panel appears (there is no empty window).
- [ ] Open the same file twice (File > Open, pick `live.md` again) → the existing window comes forward; no second window appears.
- [ ] Look at the title bar of an open document → the proxy icon (the small file icon beside the name) is shown, and dragging it into Terminal pastes the file's path.
- [ ] Open `read-only.md` → it opens; there is no Save, Save As, Rename or Duplicate in the File menu.

## Dropping files on a page

- [ ] With a document open, drag `other.md` from Finder onto its page → the page shows the copy (green +) cursor while you hover, and on release `other.md` opens in its own window (a tab if macOS prefers tabs), exactly as dropping it on the Dock icon does. Drag it onto the page again → the existing `other.md` window comes forward; no second one opens.
- [ ] Select `other.md` and `images.md` in Finder and drag both onto a page → both open, each in its own window (or tab).
- [ ] Drag the `mdp-checks` folder, then `folder.md`, then `notes.txt`, then `run-me.command`, onto a page → each time there is no drop highlight (the cursor shows no +), nothing opens, the page does not change, nothing is revealed in Finder and `RAN-THE-SCRIPT` does not appear.
- [ ] Drag `other.md` and `notes.txt` together onto a page → refused whole: nothing opens.
- [ ] Hold Command while dragging `other.md` from Finder onto a page (Finder offers a move) → it is taken with the system's usual badge and opens; `other.md` stays where it was in Finder.
- [ ] In Finder, make an alias of `other.md` (File > Make Alias) and drag the alias onto a page → `other.md` itself opens (its title is `other.md`, its text shows). Make an alias of `notes.txt`, rename it `fake.md`, and drag it → refused, nothing opens.
- [ ] Drag `other.md` onto the sidebar or the toolbar instead of the page → no drop highlight there and nothing opens (only the page takes drops).
- [ ] Select some text in TextEdit and drag it onto a page, then drag a link from Safari's address bar onto a page → both are refused with no highlight; the page does not navigate and no text is inserted.
- [ ] Drag a heading's text from the page out to TextEdit → the text arrives there, as before (dragging from the page is unchanged).

## Windows, tabs and restoration

- [ ] With two documents in one window as tabs, click the + at the end of the tab bar → the Open panel slides down as a sheet on that window and offers only Markdown files; choose `other.md` → it opens as a new tab in that window. Click + again and press Cancel → nothing opens. Click + and choose two files at once → both open as tabs in that window. With `live.md` open in a separate window, click + in another window and choose `live.md` → the `live.md` window comes forward where it is; it is not moved into this window's tabs.
- [ ] With one document open, choose Window > Merge All Windows after opening a second → both show as tabs in one window, and each tab shows its own document.
- [ ] Scroll `long.md` partway down, tick one task, then quit with Command-Q and open the app again → the windows come back (same tabs, same sizes and places), the document is at the same place, and the tick is still there.
- [ ] Close a window by its red button after scrolling a document, then open the file again → it opens at the place you left.
- [ ] Scroll a document to the very top (Command-Up), close it, and open it again → it reopens at the very top, not a few lines down.
- [ ] Make a window small, then open another document → the new window takes the small window's size (as Safari does) and is not placed off the screen.
- [ ] Close every window, then open `other.md` → it opens centred (or where you last left the first window), and its title bar shows no subtitle.
- [ ] With `other.md` open and in front, open `images.md` → the second window opens a little down and to the right of the first, at the same size, not on top of it; both title bars are in sight.
- [ ] Open `live.md` as well → the third window is a step further down and to the right of the second (the front window), again with every title bar in sight.
- [ ] Move the front window near the bottom-right corner of the screen, then open `long.md` → the new window starts again at the top-left of that screen instead of running off it.
- [ ] With two displays, put the front document window on the second display, then open another document → the new window opens on the second display, next to it.
- [ ] Move and resize the second and third windows, quit with Command-Q and open the app again → every window comes back where you left it, not cascaded and not on top of one another. Then close them all and open a document → it opens exactly where one of the restored windows was left, not cascaded. (Which one is not fixed: the restored window made first takes over remembering its place, and documents are read at the same time, so it need not be the first window from before.)
- [ ] In System Settings › Desktop & Dock, set "Prefer tabs when opening documents" to Always, then with a document window in front open another document → it opens as a new tab in the front window, at that window's size and place; no separate cascaded window appears. Set the preference back afterwards.
- [ ] With a document window open, open Settings (Command-Comma) so it is in front, then open another document with File › Open → the new window cascades from the front document window (a step down and to the right of it), not from the Settings window.
- [ ] Minimise every document window to the Dock (Command-M), then open another document → it opens centred, not on top of where a minimised window was. Bring the minimised windows back, move the new window away, close all, then open a document → it opens where the first window was.

### Window subtitle

- [ ] Look under the title of `read-only.md` → the subtitle reads `Read-only`. Run `chmod u+w read-only.md` in Terminal → the subtitle goes. Run `chmod a-w read-only.md` → it comes back.
- [ ] Open `not-utf8.md` → the subtitle reads `Not valid UTF-8`, and its notice says ticking is turned off.
- [ ] With `not-utf8.md` open, delete it in Finder → the subtitle reads `File removed · Not valid UTF-8`. Put it back afterwards. (A deleted ordinary file is checked under "The file changing underneath".)
- [ ] Look under the title of the acknowledgements window (mdPreview > Acknowledgements) and of an ordinary writable document → neither has a subtitle.

## Ticking, Undo and Redo

- [ ] Click an unticked box in `live.md` → it ticks at once, the toolbar progress goes up by one, and the file changes (check with `cat live.md`: `- [x]`).
- [ ] Click the same box again → it unticks, and progress goes back.
- [ ] Choose Edit > Undo Tick (Command-Z) after ticking → the box unticks. Edit > Redo Tick (Shift-Command-Z) ticks it again.
- [ ] Tick a box, change that line in another editor so it no longer matches, then choose Undo Tick → a notice says the undo could not be done because the file changed, and nothing is written.
- [ ] Make a file with two identical task lines (`- [ ] same` twice), tick the first, then Undo Tick → the app either undoes it, or refuses with a notice; it never ticks or unticks the second one.
- [ ] Tab to a checkbox and hold Space down for two seconds → the box ticks once and stays; it does not flicker between ticked and unticked.
- [ ] Open the app's own acknowledgements (mdPreview > Acknowledgements) → the notices open in a window, no checkboxes can be ticked in it (it is inside the app), and it is not listed in File > Open Recent.
- [ ] Open `read-only.md` and click its box → a notice says the file is read-only, and the box does not change.
- [ ] Look at the File menu and the window's title with a document open → the window never shows a dot or "Edited", and closing a ticked document never asks to save.

## The file changing underneath

- [ ] Open `long.md` and scroll to the middle. In another editor, change a line near the top and save → the change appears without the page jumping, flashing or going blank, and the place you were reading stays put.
- [ ] Save the file from an editor that saves by writing a new file and renaming it over the old one (many editors do; or run `printf '# New\n' > new.md && mv new.md live.md`) → the window shows the new content, without a notice that the file was removed.
- [ ] Delete `live.md` in Finder (move it to the Bin) → the window keeps the last version and shows a notice that the file was removed; boxes can no longer be ticked, and the subtitle reads `File removed`.
- [ ] Choose Put Back in the Bin → the window shows the file's content again and ticking works, and the subtitle goes.
- [ ] Rename `live.md` to `live2.md` in Finder while it is open → the window's title changes to the new name and ticking still works.
- [ ] Tick a box, then run `printf '\n' >> live.md` in Terminal → the page updates to the new content, and the tick is still there.

## Keyboard

- [ ] Open a document, then immediately press Tab, then Space, without clicking anywhere → Tab moves to the first heading or checkbox; Space on a checkbox ticks it. Nothing needs a click first.
- [ ] Press Tab in a document → focus moves to the next heading or checkbox, with a visible ring, and the page scrolls to it. Shift-Tab goes back.
- [ ] Press Option-Tab in a document with links → focus also stops on links, copy buttons and expandable sections, as well as headings and checkboxes.
- [ ] Press Tab many times → focus stays inside the document; it does not leave for the sidebar or the toolbar. (Control-F7 or Full Keyboard Access reaches those.)
- [ ] Focus a checkbox and press Space → it ticks. Press Enter on another → it ticks.
- [ ] Choose Go > Next Heading (Option-Command-Down) and Previous Heading (Option-Command-Up) → each moves to the next or previous heading. Command-Up and Command-Down go to the very top and bottom.

### The sidebar

- [ ] Click a sidebar row → the page scrolls to that heading, and the keyboard focus returns to the page; no focus ring is drawn around the sidebar.
- [ ] Turn on keyboard navigation (System Settings > Keyboard > Keyboard navigation) and, separately, Full Keyboard Access (System Settings > Accessibility > Keyboard). With each on, press Control-F7 or Tab until the sidebar has the keyboard → you can see that it has it: either the selected row turns the accent colour (it is grey while the page has the keyboard) or the system draws a focus ring around the sidebar. Note which you see. Do this twice: once with a row selected, and once with no row selected (open a document and move the keyboard to the sidebar before clicking any row). If in either case neither an accent-coloured row nor a ring shows where the keyboard is, report it: the sidebar must then draw a focus ring of its own.
- [ ] Click a sidebar row with the mouse, with each setting on and off → no focus ring appears around the sidebar, not even briefly.
- [ ] With the sidebar holding the keyboard, type `ta` quickly → the first heading after the selected one that starts with "Ta" is selected and the page scrolls to it. Upper or lower case and accents do not matter: in a document with headings "Résumé", "resume" and "RESUME", typing `resume` selects the first of them after the selected row, and typing `r` again a moment later moves on to the next. Typing letters no heading starts with leaves the selection where it is.

## Back and Forward

- [ ] Add `[to a heading](#section-3)` near the top of `long.md`, click it, then press Command-[ → back where you were, at the link; press Command-] → at "Section 3" again. Go > Back and Go > Forward do the same, and are greyed out when there is nowhere to go (Back in a newly opened window, Forward until you have gone back).
- [ ] In `long.md`, click "Section 10" in the sidebar, press Option-Command-Down twice, then Command-Down → press Command-[ three times → you return to Section 12 (where Bottom started), then Section 10 (the two Next Heading presses count as one jump), then where you started; Command-] three times retraces them. Press Command-[ once, then click another heading in the sidebar → Go > Forward is greyed out.
- [ ] Click a heading in the sidebar, then press the Down arrow five times (the page follows each row), then Command-[ → back at the heading you clicked, in one press. Do the same with Option-Command-Down five times → the same. Press Option-Command-Down, scroll a little with the trackpad, press Option-Command-Down again, then Command-[ twice → first where you had scrolled to, then where you started.
- [ ] Open a document and, at its very top, press Command-Up, then open the Go menu → Back is greyed out (Back never goes to where you already are). Click a heading in the sidebar, press Option-Command-Down, then Option-Command-Up, then Command-[ → you go back to where you were before the click, in one press (not to the clicked heading, where you already are). Somewhere in the middle, press Command-Down and then Command-[ straight away → back where you were; Command-] → at the bottom.
- [ ] Scroll with the trackpad, search with the Find field (Command-F, Return) and press Command-J → none of these can be gone back over: Command-[ goes to where the last jump started. Swipe left and right with two fingers on the trackpad → the page does not go back or forward.
- [ ] Click a link to `other.md` → it opens in its own window, whose Go > Back is greyed out; in the first window, Command-[ is unaffected by the link.
- [ ] Hover a link so its box shows, then press Command-[ (after a jump) → the box goes, as it does when the page scrolls.
- [ ] Click into the Find field and press Command-[ (after a jump) → the page goes back; the text in the field is unchanged. Do the same with the sidebar holding the keyboard → the same.
- [ ] With VoiceOver on, jump to a heading and press Command-[ → the page goes back and VoiceOver announces nothing extra.
- [ ] Jump to a heading, then edit `long.md` in another editor to add ten lines at the top and save; press Command-[ → the page goes to the same line number of the file as before the jump, which now holds the text ten lines above where you were; nothing else breaks, and Command-] still works.

## Find

- [ ] Press Command-F, type a word that appears several times, and press Return → the first match is highlighted and scrolled into view; the page does not reload.
- [ ] Press Command-G and Shift-Command-G → the next and previous matches are selected; at the last match Next wraps to the first.
- [ ] Select a word in the page and press Command-E, then Command-G → the Find field shows the word, and Command-G finds the next one.
- [ ] Select a word in Safari (or TextEdit) and press Command-E there; switch to mdPreview, press Command-G → the Find field shows that word and it is found in the page. Switching back to the mdPreview window (or pressing Command-F) offers it too.
- [ ] The reverse: in mdPreview, type a word in the Find field and press Return (or select a word and press Command-E); switch to TextEdit or Safari and press Command-G → that app finds the same word.
- [ ] In TextEdit, type two lines, select both and press Command-E; switch to mdPreview and press Command-F → the Find field shows only the first line.
- [ ] Type a word that appears several times in the Find field → the count beside the field reads, for example, `3 matches` as you type; a word that is not there reads `Not found`; `1 match` for a single one; clearing the field clears the count. Search for `resume` in a document containing `résumé` → it is found and counted.
- [ ] Search for a word in Safari (Command-F, type it, Return), then open a document containing it twice in mdPreview → the Find field shows the word and, once the page has drawn, `2 matches` (never `Not found` while it loads). Edit the file in another editor to add the word again and save → the count becomes `3 matches`.
- [ ] Type a word into the Find field quickly → the count appears once you stop typing, not on every key. A document with more than a thousand matches of a word shows `1,000+ matches`.
- [ ] Open a document with a word inside a collapsed `<details>` section, inside a table cell and inside a code block → the count includes all three, and Command-G highlights each of them in turn (opening the details section).
- [ ] Make a very large document (run `for i in $(seq 1 30000); do echo "Paragraph $i with some words to search for in it."; done > large.md` in bash, or `for i in (seq 1 30000); echo "Paragraph $i with some words to search for in it."; end > large.md` in fish), open it and search for `words` → no count appears beside the Find field (the document is over a million characters), and Return and Command-G still find and highlight the matches. A small document still shows its count.
- [ ] Open a document with remote images (the bar offering to load them appears) and search for `remote` → the count and Command-G cover only the document, never the bar's own words; the same for a notice's words while it shows (for example after ticking a box in a read-only file).
- [ ] Click into the Find field and press Command-J → the field's own text is scrolled to its insertion point and the page does not move. Click in the page so there is only a caret (no selection) and press Command-J → the app beeps and nothing moves.
- [ ] Select some text, scroll far away, and press Command-J (Edit > Find > Jump to Selection) → the selection comes back into view, in the middle of the window.
- [ ] Copy a word in another app, click in the Find field, and choose Edit > Paste → the word is pasted into the field. Edit > Cut also works in the field.
- [ ] Type a few words in the Find field, then press ⌘↑ → the cursor goes to the start of the field and the page does not scroll; ⌘↓ → the cursor goes to the end and the page does not scroll. Click into the page and press ⌘↑ and ⌘↓ → the page goes to its top and bottom. Repeat both in full screen (⌃⌘F) → the same.

## Zoom

- [ ] Press Command-Plus, Command-Plus, then Command-Minus → the text grows, then shrinks, in every open window. Command-0 returns to the normal size, and is greyed out when it already is.
- [ ] With two documents open side by side, pinch outwards on the trackpad over one page → that page magnifies smoothly (the text is not reflowed: lines stay as long as before, and run off the window's edges), and the other window does not change. Pinch inwards → it returns to normal size and stops there; it does not shrink below normal size. Pinching outwards stops at about three times the size.
- [ ] Double-tap with two fingers (smart zoom) on a paragraph → the page magnifies so the paragraph fills the window's width; double-tap again → back to normal size. Do the same on a code block → the code block fills the width instead. (If smart zoom does nothing while pinching works, report it, so the README says pinch only.)
- [ ] Pinch a page to magnify it, then open the View menu → Actual Size is enabled, even though the text size has not been changed. Press Command-0 → the page returns to normal size, and Actual Size is greyed out again.
- [ ] Press Command-Plus twice, then pinch a page to magnify it, and press Command-0 → that window returns to normal size on both counts, and the text in every other window returns to normal size too; another window you had magnified by pinching stays magnified.
- [ ] Magnify a page by pinching, then press Command-Plus and Command-Minus → the text grows and shrinks inside the magnified page, and the magnification stays.
- [ ] Magnify a page by pinching and scroll partway down → the sidebar's selected heading follows the scroll as usual. Click a heading in the sidebar, and press Option-Command-Down → the page jumps to each heading, at the top of what is shown, still magnified.
- [ ] Magnify a page by pinching, then choose another theme, and edit the file in another editor and save → the page stays magnified and the paragraph at the top stays at the top; nothing jumps.
- [ ] Open `read-only.md`, pinch to magnify the page and scroll it partway, then tick a box → the notice (saying the file cannot be changed) appears near the top of what you see, readable and centred over the page. Report if it is off screen, partly cut off, or appears somewhere other than the top of what is shown (for example, only when you scroll back to the top-left of the magnified page): under magnification the notice may be placed against the unmagnified page rather than what is shown.
- [ ] Magnify a page by pinching and search for a word lower down (Command-F, type it, Return) → the match is scrolled into the magnified view and highlighted. Select some text, scroll away, and press Command-J → the selection comes back into the middle of the magnified view.
- [ ] Magnify a document by pinching, then quit with Command-Q and open the app again → the window comes back at normal size (magnification is not kept). Close a magnified window and open the file again → it opens at normal size.

## Menus and their enabled state

- [ ] With a document in front, open File > Share → the macOS share menu lists services for the file (AirDrop, Mail, Messages and so on); choose Mail → the new message has the Markdown file attached, not a web page or an `mdpreview-app:` address. With only the Settings window in front, File > Share is greyed out or empty.
- [ ] With a document in front, choose File > Share > Mail with Mail not set up (or any service that fails) → an alert says why the share failed; nothing fails silently. Cancelling a share shows no alert.
- [ ] Open the File menu and hold Option → Reveal in Finder turns into Copy Path (⌥⇧⌘R); choose it, then paste into TextEdit → the full path of the document (for example `/Users/…/mdp-checks/other.md`), as plain text. Press ⌥⇧⌘R with the File menu closed → the same path is copied. Release Option → the item is Reveal in Finder again.
- [ ] With a document in front and nothing yet ticked, open every menu → Reveal in Finder, Open in the editor, Export as PDF and Print are enabled; Undo Tick is greyed out until you tick something, then enabled; Find Next and Find Previous are greyed out while the Find field is empty and no app has shared a search (the find pasteboard is shared by every app, so after searching in Safari or TextEdit they are enabled); Load Remote Images is greyed out unless the document has blocked images; Next Heading is greyed out on the last heading and Previous Heading on the first; Back and Forward are greyed out until you have jumped (and Forward until you have gone back); Save, Save As, Revert and Duplicate are absent or greyed out.
- [ ] Click a row in the sidebar so it has focus, then open the menus → the same items are enabled as in the previous check, and the View menu item reads "Hide Sidebar".
- [ ] Choose View > Hide Sidebar → the sidebar closes and the menu item now reads "Show Sidebar". Choose it again → the sidebar returns and the title is "Hide Sidebar" again.
- [ ] Click into the Find field, then open the menus → Cut, Copy, Paste and Select All are enabled and act on the text in the field; Find Next is enabled once the field has text.
- [ ] Open Settings (Command-Comma) and keep it in front, then open the menus → every item is either greyed out or does what its name says to the document behind; none is enabled but does nothing. Settings, Quit and the Window menu stay enabled.
- [ ] Close every document window and look at the menus → document items are disabled, and File > Open and Open Recent are enabled.
- [ ] Quit, relaunch, and open File > Open Recent → the files you opened earlier are listed, newest first, and choosing one opens it.
- [ ] Choose mdPreview > About mdPreview → under the version, the credits say mdPreview is released under the MIT licence, link to the GitHub page (github.com/jaydenk/mdPreview, which opens in your browser when clicked) and point to Acknowledgements; the copyright line reads "Released under the MIT licence". In Dark mode the credits text is light, not black.

## Toolbar

- [ ] With a document in front, open the View menu → Show Toolbar reads "Hide Toolbar" (⌥⌘T) while the toolbar shows; choose it → the toolbar hides and the item reads "Show Toolbar"; press ⌥⌘T → it shows again. With the toolbar hidden, press ⌘F → the toolbar comes back with the cursor in the Find field.
- [ ] In Customise Toolbar…, drag the Find field and the match count out of the toolbar and click Done. Press ⌘F → the Find field comes back at the right-hand end with the cursor in it; the match count does not come back. Remove the field again, select a word in the page and press ⌘E → the field comes back holding that word. Remove it again and press ⌘G → it comes back holding the search. Hide the toolbar as well, then press ⌘F → the toolbar shows with the field in it.
- [ ] In Customise Toolbar…, choose Text Only → the sidebar button reads its name, the counter shows only its numbers (`3 / 12`), the match count shows its words while searching, and the Find field stays a field; any added Share, Editor and Reveal show their labels. Choose Icon Only again afterwards.
- [ ] In Customise Toolbar…, choose Icon and Text → the counter is labelled "Progress" and shows only numbers, for example `3 / 12`, with no tick mark.
- [ ] Choose View > Customise Toolbar… → the sheet offers Share, Open in Editor, Reveal in Finder and Task Progress, among the rest. Drag Share into the toolbar and click Done; quit and relaunch → Share is still in the toolbar, in every document window. Drag the toolbar's items back to the default set to reset it.
- [ ] Add Share, Open in Editor and Reveal in Finder to the toolbar. Click Share and choose Mail → the new message has the Markdown file attached, not a web page or an `mdpreview-app:` address. Click Open in Editor → the file opens in the editor File's item names (hover over it: the tool tip names that editor). Click Reveal in Finder → Finder selects the file. Move the file to the Trash while it is open → Open in Editor and Reveal in Finder grey out, as File's items do.

## Edit menu: Dictation, Emoji and Speech

- [ ] Open the Edit menu → there is no Start Dictation (macOS adds it to every app; mdPreview takes it out once it has started), and Emoji & Symbols is there. Click into the Find field and press ⌃⌘Space → the emoji picker opens and its choice goes into the field. If Start Dictation is there, note your macOS version: the system has put it back, and it is left alone.
- [ ] With mdPreview running, turn Dictation on (or off and on) in System Settings > Keyboard, then open mdPreview's Edit menu → Start Dictation has not come back. If it has, note it.
- [ ] Select a paragraph in the page and choose Edit > Speech > Start Speaking → it is read aloud; Edit > Speech > Stop Speaking stops it (and is greyed out when nothing is being read). With nothing selected, Start Speaking reads the whole page. Click a sidebar row, then use the arrow keys so the sidebar keeps the keyboard, and choose Start Speaking → it is enabled and reads the page.

## Help

- [ ] Close every window, then choose Help > mdPreview Help → the Help opens in mdPreview, in a window of its own titled `mdPreview Help` (or `mdPreview Help.md`, as Finder shows file names), with its headings in the sidebar and no subtitle. No browser opens. Choose Help > mdPreview Help again → the same window comes forward; no second one opens.
- [ ] Quit, then start mdPreview from the Dock with nothing to open, so the Open panel appears. Without closing the panel, choose Help > mdPreview Help → the Help opens in its own window beside the panel, and the panel still works (Cancel closes it).
- [ ] With a document open, choose Help > mdPreview Help → the Help opens in a new window (or a tab, if macOS prefers tabs), not in place of the document.
- [ ] Read the Help's Menus section beside the menus themselves → each menu's commands are listed in the menu's order, with the keys the menu shows (a test checks the titles and keys; this checks how it reads). Click its `#` links ("Ticking and Undo", "The terminal tool") → the page jumps to those headings. Click the GitHub link → it opens in your browser.
- [ ] In the Help, click each box in its task list → nothing changes (the boxes are greyed out). Open the File menu → Reveal in Finder and Open in Editor are greyed out; hold Option → Copy Path is enabled, and pasting gives a path inside `mdPreview.app`. File > Open Recent does not list the Help.
- [ ] With the Help and an ordinary document open, quit with Command-Q and start mdPreview again → the document's window comes back; the Help's does not.

## Updates

An update from one version to the next can only be checked with two signed builds; for 0.2.0 that is "Before 0.2.0
only: prove the update path" in `docs/release-checklist.md`, and from 0.3.0 its "Check for Updates" section.

- [ ] In a build made by `Scripts/build-app.sh` while `App/Info.plist` still holds the placeholder `SUPublicEDKey` ("NO KEY YET…"), open the mdPreview menu → Check for Updates… is there, after About mdPreview, and greyed out; in Settings the Updates part's box and Check Now are greyed out too. Nothing is ever sent from such a build.
- [ ] In a build with the real key (a release, or a desk run of `Scripts/release.sh`), choose mdPreview > Check for Updates… → Sparkle's window says mdPreview is up to date (or offers the newer version, with its notes). While Sparkle's window is open, Check for Updates… is greyed out.
- [ ] Choose mdPreview > Settings… → below the editor there is "Check for updates automatically", with the caption saying it asks GitHub once a day, installs nothing unless you choose, and, like any web request, shows GitHub your IP address and language and which version you have, and a Check Now button. Tick the box, close Settings, quit and reopen mdPreview, and open Settings → the box is still ticked; untick it → Sparkle checks no more on its own. Click Check Now → the same as Check for Updates….
- [ ] On a fresh install, open mdPreview twice (quit in between) → on the second launch only, Sparkle asks whether to check for updates automatically, and its window has no box for downloading and installing updates automatically; whichever you answer is what Settings then shows.
- [ ] When Sparkle offers a newer version (from the menu, Check Now or an automatic check) → its window offers Install Update, Remind Me Later and Skip This Version, and no "Automatically download and install updates" box; nothing is downloaded until you choose Install Update. The notes in the window are the release's changelog section, shown as text.

## VoiceOver

- [ ] Turn on VoiceOver (Command-F5), move to a heading in the page → VoiceOver says its text and that it is a heading.
- [ ] Move to a checkbox → VoiceOver says its label, that it is a checkbox, and whether it is ticked; pressing Control-Option-Space ticks it, and VoiceOver announces the new state.
- [ ] Move to a sidebar row → VoiceOver says the heading's text (and, when tasks sit under it, "2 of 5 done"), within the list named Headings.
- [ ] Open a document whose heading holds a right-to-left override, for example `# abc&#x202E;def` → the sidebar row reads "abcdef" in order, not reversed, and VoiceOver reads the same.
- [ ] Move to the toolbar's progress text → VoiceOver reads it as, for example, "3 of 12 tasks done", not as the symbols. When a document has no tasks, there is no empty item to land on.
- [ ] Add Share, Open in Editor and Reveal in Finder to the toolbar (View > Customise Toolbar…), then move VoiceOver to each → it reads "Share", "Editor" and "Reveal" (or the full names) as buttons, and the Find field as "Find in document".
- [ ] Turn on VoiceOver (Command-F5) and move to the title bar of `read-only.md` → VoiceOver reads the window's title together with its subtitle, "Read-only".
- [ ] With VoiceOver on (Command-F5), type a word into the Find field → VoiceOver reads what you type and does not announce the count on each keystroke; move the VoiceOver cursor to the count → it reads the count (for example "3 matches"). Turn VoiceOver off.
- [ ] With VoiceOver on and remote images off, open `images.md` → VoiceOver reads the bar's sentence ("This document has 1 remote image…") **exactly once** as it appears, and the rotor lists a region named "Remote images" holding the Load Remote Images button (read as "Load Remote Images").
- [ ] With the bar showing, add a second remote image to `images.md` in another editor and save → VoiceOver reads the new sentence ("This document has 2 remote images…") exactly once. Save the file again without changing the images → nothing is read.
- [ ] Tick a box in a read-only file, so a notice shows, and tick again while it is still showing → VoiceOver reads each notice exactly once (the second one replacing the first), never twice.
- [ ] With VoiceOver on, move the pointer over several links → VoiceOver does not read the link status box as the pointer moves, and moving the VoiceOver cursor never lands on it.

## Accessibility settings

- [ ] Turn on Reduce Motion (System Settings › Accessibility › Display) and open a file → the page appears without a fade. Turn it off and open another → the page fades in briefly.
- [ ] With Reduce Motion either way, click a sidebar heading, press ⌥⌘↓ several times quickly, and click a `#section` link → each goes straight to its heading with no smooth scroll; quick ⌥⌘↓ presses move one heading per press, and the sidebar selection moves straight to each heading without passing through the ones between.
- [ ] Turn on Increase Contrast, with the System theme chosen → stronger text and borders (black text and dark grey rules in Light, white text and light grey rules in Dark), without reopening the document. (WebKit is expected to report Increase Contrast as `prefers-contrast: more`; if nothing changes, report it.)
- [ ] With Increase Contrast still on, choose the High Contrast theme and then GitHub → High Contrast looks as it always does, and GitHub is unchanged.

## Themes and appearance

- [ ] Switch the Mac to Light, then choose each theme in View > Theme (System, GitHub, Reading, High Contrast) → the page colours change at once, and the title bar and toolbar match the page; nothing stays in the previous theme's colours.
- [ ] Switch the Mac to Dark and repeat → the same, with dark colours; a theme that follows the system changes when the Mac does, without reopening the document.
- [ ] Choose View > Theme > Open Themes Folder, then save a `.css` file there that starts with a `/* @name My Theme */` comment and sets `--mdp-color-background` and `--mdp-color-text` (see `docs/themes.md`), and open the Theme menu → the new theme is listed after the built-in ones, and choosing it applies it.
- [ ] Put a broken theme in the folder (a `.css` file with no `--mdp-` variable) → it does not appear in the Theme menu or in Settings.
- [ ] Choose your good user theme, then switch to Finder, delete its file there, and switch back to mdPreview → the page uses the System theme, and a notice says the theme could not be loaded. (The app looks for the theme again when its window becomes active or the setting changes, so the switch back is what shows it.)
- [ ] Choose your good user theme, then change one of its colours in another app (TextEdit will do), save, and switch back to mdPreview → the page shows the edit, keeping the paragraph at the top where it was.
- [ ] Open Settings > Theme → the same list is shown, and choosing one changes every open window.
- [ ] Look at the title bar for a dark-only theme while the Mac is in Light → the title bar is dark to match.

## Remote images

- [ ] Open `images.md` with remote images off (the default) → the image is not loaded, a bar says "This document has 1 remote image. Loading it tells its host you opened the document.", and no request is made.
- [ ] Press Load Remote Images in the bar → the image loads (or a broken-image mark or its alternative text if the host has no such image or cannot be reached), and the bar disappears. Closing and reopening the document puts the bar back.
- [ ] Turn on Settings > Always load remote images → `images.md` loads its image on opening, and there is no bar.
- [ ] Choose View > Load Remote Images with the setting off → it loads them for the front document only.

## Links

- [ ] Add `[to other](other.md)` and `[to target](other.md#target-heading)` to a copy of a document in the scratch folder, and click the first → `other.md` opens in a window, at the top.
- [ ] Click the second → `other.md` opens, scrolled to "Target heading".
- [ ] Add `[gone](%E2%80%AEtxt.exe%20missing.md)` (no such file) and click it → no alert appears; a notice on the page reads `That linked document could not be opened.` and names no file.
- [ ] Add `[to a heading](#section-3)` to `long.md` and click it → the page scrolls to "Section 3" in the same window.
- [ ] Click a link to `https://example.com` → it opens in your default browser, and mdPreview stays as it is.
- [ ] Add `[a script](run-me.command)` and click it → Finder opens with the file selected; the script does not run (no `RAN-THE-SCRIPT` file appears).
- [ ] Add `[odd](ftp://example.com/x)` and click it → the text is shown plain, not as a link, and clicking it does nothing (only web, mail and local links are made into links).
- [ ] Press Option-Tab until a link has focus, then press Return → the link opens as if it had been clicked.
- [ ] Control-click a link → Open Link and Copy Link are offered; there is no Share, Open Link in New Window, Download Linked File, Reload or Inspect Element. Select some text first and Control-click it → Copy, Look Up, Translate, Speech, Share and Services are offered, and the Services items act on the selected text.
- [ ] Control-click `[to target](other.md#target-heading)` and choose Open Link → `other.md` opens scrolled to "Target heading", as a click would. Do the same on `[a script](run-me.command)` → Finder opens with the file selected and the script does not run. Do the same on a link to `https://example.com` → it opens in your default browser.
- [ ] Control-click `[to other](other.md)`, choose Copy Link, and paste into TextEdit → the pasted text is the file's full `file:///…/mdp-checks/other.md` address (not one starting `mdpreview-app:`), and a "Copied." notice shows. Copy Link on a `#section-3` link pastes the document's own `file:` address ending `#section-3`.

### The link status box

- [ ] Hover a link → its address shows at the bottom-left; move away → it goes.
- [ ] Hover `[to target](other.md#target-heading)`, `[a script](run-me.command)` and `[to a heading](#section-3)` in turn → the box shows `Open: ~/Desktop/mdp-checks/other.md#target-heading`, then `Reveal in Finder: ~/Desktop/mdp-checks/run-me.command`, then `Go to: #section-3`; never an address starting `mdpreview-app:`.
- [ ] Press Option-Tab until a link has the focus → its box shows (even though the page scrolled to bring the link into view); press Option-Tab again past the last link, or click in plain text → the box goes.
- [ ] Add `[bad](https:apple.com@example.com/)`, `[bad2](https:/x)` and `[bad3](https://apple.com%e3%80%82example.com/)`, hover each → `Not opened: badly formed https address`; click each → nothing opens, and a notice says the web address is badly formed. Control-click and choose Copy Link → nothing is copied, and a notice says so.
- [ ] Add `[mail](mailto:someone@example.com?subject=Hi&attach=/etc/hosts)`, hover it → `mailto:someone@example.com?subject=Hi` (no `attach`); click it → your mail app opens a message with that subject and nothing attached; Copy Link pastes the same address.
- [ ] Add a link whose destination is more than 4,096 characters long and hover it → `Address too long to show`; click it → nothing opens, and a notice says the link is too long.
- [ ] Add `[zw](notes&#x200B;.md)` and `[space](my%20notes.md)` and hover each → `Open: …/notes%E2%80%8B.md` and `Open: …/my%20notes.md`. Make a folder whose name is Hebrew or Arabic letters followed by `/2/x.md` and link to it → the path reads left to right, with its slashes and digits in place.
- [ ] Hover a link so its box shows, then click in another app's window without moving back over the link, then move the pointer over the mdPreview window's links while it stays in the background → no box shows. Click back into mdPreview and point at the same link → its box shows again.
- [ ] Hover a link, Control-click to open the context menu, press Escape, then move off the link and back onto it → the box shows again.
- [ ] Add `[spoof](https://apple.com@example.com/)`, `[idn](https://аpple.com/)` (the first letter is Cyrillic) and `[rlo](https://example.com/&#x202E;fdp.exe)` and hover each → `https://example.com/`, then `https://xn--pple-43d.com/`, then `https://example.com/%E2%80%AEfdp.exe`, each in order, left to right, with nothing reversed.
- [ ] Add a link to `https://example.com/` followed by a 500-character path and hover it, with the window narrow → the box is at most two thirds of the page's width, begins `https://example.com/` and ends with the end of the path, with `…` between; the text never wraps.
- [ ] Hover a link near the bottom-left corner of the page so the pointer is where the box would be → the box shows at the bottom-right instead; move the pointer onto the box → it moves to the other corner. Clicking where the box is clicks the page beneath it.
- [ ] Hover a link, then scroll with the trackpad, press Command-Tab to another app, or Control-click to open the context menu → the box goes each time, and comes back only when the pointer next moves onto a link. With the pointer resting on a link, nothing else changes on screen (no flicker).
- [ ] Hover a link with the System theme in Light, then in Dark, then with the High Contrast theme, and with Increase Contrast on → the box matches the window's appearance each time, its text is easy to read, and with Increase Contrast it has a visible border.
- [ ] Pinch to magnify the page and hover a link → the box is the same size as before, in the same corner. Search for text that is in a link's address (but not in its words) with the Find field → no match is found and the count beside the field does not count the box.
- [ ] Hover a link, then print or export as PDF → the box is not in the printed or exported page.

## Printing, export and the editor

- [ ] Choose File > Print → the print panel shows the document with a light palette, whatever the theme, with the headings and text intact.
- [ ] Choose File > Export as PDF, save it, and open it in Preview → every page of the document is there, in a light palette, with no cut-off text.
- [ ] Magnify a page by pinching, then choose File > Print → the window returns to normal size, and the preview shows the whole page at its normal size (not magnified, and not blank). Cancel → the window stays at normal size, at the place it shows. Do the same with File > Export as PDF → the PDF in Preview has every page with its text, and the window stays at normal size afterwards.
- [ ] Magnify a page by pinching and choose File > Print; with the panel still up, edit the file in another editor and save (or choose another theme), then Cancel → the window is at normal size and does not jump; the sidebar's selected heading matches the top of the page. Close the document and open it again → it opens at that same place.
- [ ] Choose File > Export as PDF for a long document and, while it is being written (straight after clicking Save), pinch the page → it does not magnify until the export has finished.
- [ ] Choose File > Print for a document of two pages or more and look through the preview → no page carries a header or footer: nothing above the page's first line (no document name or date) and nothing below its last (no page number), and the first heading is whole.
- [ ] Rename a copy of a document `tab<Tab>name.md` (with a real tab, for example `cp long.md "$(printf 'tab\tname.md')"`), open it and choose File > Print, then Save as PDF from the panel's PDF menu → the name offered is "tab name", on one line. Cancel.
- [ ] Choose File > Export as PDF for a document in `~/Desktop/mdp-checks` just after saving something elsewhere from another app → the save panel starts in `mdp-checks`, with the name `<document>.pdf`.
- [ ] Run `mkdir -p locked-folder && cp other.md locked-folder/ && chmod 555 locked-folder`, open `locked-folder/other.md` and choose File > Export as PDF → the panel still starts in `locked-folder`; saving there fails with a message from macOS that you may not save there, and nothing is written. Run `chmod 755 locked-folder` afterwards.
- [ ] Choose File > Reveal in Finder → Finder opens with the file selected.
- [ ] Choose File > Open in the editor (the item names the app) → the file opens in that app; in Settings, choose a different editor and repeat → the new app opens it.
- [ ] In Settings, choose an editor you have copied somewhere, then delete that app and look at the File menu → the item names the default text editor instead, and choosing it opens the file there; Settings shows the editor as the default.

## A very long document

- [ ] Open `long.md` (6,000 lines) → it appears within a second or two and is readable at once; scrolling is smooth to the bottom.
- [ ] Press Command-Down, then Command-Up → each jumps straight to the end and the start.
- [ ] Tick a task near the bottom → it ticks at once; the page does not jump.
- [ ] Append a line to `long.md` from Terminal (`printf '\nmore\n' >> long.md`) → the page updates, and where you are reading does not change.
- [ ] Look at the sidebar → it lists all 600 headings and scrolls without lag.

## Failures and recovery

- [ ] Open a document, then open Activity Monitor, choose View > All Processes, Hierarchically, expand mdPreview, and select its Web Content process (the one under mdPreview, not Safari's). Click the stop button and choose Force Quit → the document window rebuilds itself within a moment and shows the same content at the same place, with no error shown.
- [ ] Force Quit the Web Content process four times within a minute → the window shows "This document could not be displayed." with Try Again; open the Go, Edit ▸ Find and File menus → Next and Previous Heading, Top, Bottom, Find Next, Find Previous, Print… and Export as PDF… are dimmed. Click Try Again → the document comes back and they work again.
- [ ] After that recovery, press Undo Tick for a tick made before it → nothing is undone (earlier ticks can no longer be undone), and no tick is made elsewhere.
- [ ] Open a document with a Swift code block (`long.md` has 600) → the code shows in colours. (A block requested while the highlighter is recovering from an overrun stays plain until the page is next rendered again, when the file changes; that is a known limit, not a failure.)
- [ ] Try to open a file larger than 16 MB (`mkfile 17m big.md`) → a message says the document could not be opened because the file is larger than 16 MB, suggests opening it in a text editor instead or splitting it into smaller files, and no window opens.
- [ ] Run `printf '# Locked\n' > locked.md && chmod 000 locked.md`, then open `locked.md` with File > Open → a message says the file could not be read and suggests checking that you can read it (select it in Finder and choose File ▸ Get Info), and no window opens. Run `chmod 644 locked.md` afterwards.
- [ ] Open `other.md`, close it, move it to the Bin, then choose it from File > Open Recent → a message says the file could not be opened and suggests "It may have been moved or renamed. Choose File ▸ Open… to find it.", and no window opens. Put `other.md` back afterwards. (If macOS's own message appears instead, note its words.)

## Memory

The design measured about 70 MB for a 300-line document and about 95 MB for 6,000 lines, counting the app and its helper processes together.

- [ ] Quit mdPreview, open only a 300-line document (`head -300 long.md > mid.md`), wait ten seconds, then in Activity Monitor add up the Memory column for mdPreview and every helper process under it (with View > All Processes, Hierarchically, they are listed beneath it) → the total is in the region of 70 MB (note the figure you see).
- [ ] Quit, open only `long.md`, wait ten seconds, and add up the same processes again → the total is in the region of 95 MB (note the figure).
- [ ] Scroll `long.md` end to end twice and add them up again → the total has not grown by more than a few tens of MB.
