# mdPreview Help

mdPreview shows Markdown files as a rendered page and lets you tick task list boxes in place. It is a viewer: the only change it ever makes to a file is a tick, which changes exactly one character. There is no Save.

This Help is itself a Markdown document, opened in mdPreview like any other, so it also shows what a document looks like here: the sidebar lists its headings, and the links, the table and the code below work as they do in your own files.

The project's page is [github.com/jaydenk/mdPreview](https://github.com/jaydenk/mdPreview).

## Opening documents

- Open a file with File ▸ Open… (⌘O), by double-clicking it in Finder, or by dropping it on mdPreview in the Dock. With nothing to open, mdPreview shows the Open panel rather than an empty window.
- Drop Markdown files from Finder onto a document's page to open them (the sidebar and the toolbar take no drops). At most 20 files at a time, and only Markdown files: a drop that mixes in anything else, or has more than 20 files, is refused whole and nothing opens.
- File ▸ Open Recent, which macOS adds, lists the files you have opened.
- Each document opens in its own window. A new window opens a step down and to the right of the front one, at its size; when macOS prefers tabs (System Settings ▸ Desktop & Dock), it opens as a tab instead. The + at the end of the tab bar opens files as new tabs in that window.
- A file already open is brought forward rather than opened twice.
- Windows open when you quit come back the next time mdPreview starts, at the same place in each document (unless macOS is set to close windows when quitting an app).

## Ticking and Undo

- Click a box, or press Space on it, to tick or untick it. mdPreview changes that one character in the file, and only if the file still holds the task as you see it; if it changed in the meantime, nothing is written and a notice says so.
- Edit ▸ Undo Tick (⌘Z) and Redo Tick (⇧⌘Z) undo and redo ticks, separately in each window. They undo nothing else.
- A read-only file, or one that is not valid UTF-8, cannot be ticked; a notice says why, and the window's subtitle says `Read-only` or `Not valid UTF-8`.
- When another app changes the file, the page shows the new version and keeps your place.

The boxes below cannot be ticked: this Help lives inside the app, and mdPreview never writes to a file there. (Nor does it add the Help to Open Recent, reopen it at the next launch, reveal it in Finder or open it in your editor.)

- [x] Open mdPreview Help
- [ ] Open one of your own documents and tick a box in it
- [ ] Choose a theme in View ▸ Theme

## Getting around

- The sidebar (View ▸ Show Sidebar, ⌃⌘S) lists the document's headings; click one to go to it. In the sidebar, typing a heading's first letters selects it.
- Tab and Shift-Tab move between headings and boxes in the page; Option-Tab also stops at links, code blocks' Copy buttons and expandable sections.
- The Go menu moves to the next or previous heading, and to the top or bottom. Going to a heading is always an instant jump.
- Back (⌘[) returns to where you were before a jump within the document (a `#section` link, a heading picked in the sidebar, Next or Previous Heading, Top or Bottom), and Forward (⌘]) goes forward again, to where you were when you pressed Back. Steps in a row count as one jump: moving through the sidebar with the arrow keys (or by typing a heading's name), or pressing Next or Previous Heading several times in a row, is undone by one Back, which returns to where you were before the first step; scrolling, clicking or any other jump in between starts a new one. Back and Forward skip any place that is where you already are, and are greyed out when that is all they have left, so they never leave the page where it is (Top when already at the top leaves nothing to go back to). Each window keeps its own history while it is open.

## Finding text

- Edit ▸ Find ▸ Find… (⌘F) puts the cursor in the toolbar's Find field. Return or Find Next (⌘G) finds the next match, Find Previous (⇧⌘G) the previous one.
- Beside the field, a count shows how many matches there are (`12 matches`, or `1,000+ matches`). Very large documents, over a million characters, are not counted; Find itself still works.
- The search is shared with other apps, as in Safari and TextEdit: a search made in another app is offered when you come back.
- If you have hidden the toolbar or removed the Find field from it, a search shows the toolbar and puts the field back.
- Use Selection for Find (⌘E) searches for the selected text; Jump to Selection (⌘J) scrolls back to it.

## Zoom

- Zoom In (⌘+, or ⌘=) and Zoom Out (⌘−) make the text larger or smaller and reflow the page. This is one setting for the whole app, kept between launches.
- Pinching on a trackpad magnifies the page without reflowing it, in that window only; it is not kept, so a window opened later starts at normal size. Printing or exporting a magnified window returns it to normal size, and it stays at normal size afterwards.
- Actual Size (⌘0) returns the front window to normal magnification and the text to its normal size; as text size is one setting for the whole app, that is in every window.

## Links

Click a link, or choose Open Link from its Control-click menu:

- Web and email links open in your browser and your mail app. An email link keeps only its address and its `to`, `cc`, `bcc`, `subject` and `body` fields.
- A link to another Markdown file opens it in mdPreview, at the linked heading if there is one. If the file is missing or cannot be read, a notice on the page says the linked document could not be opened.
- A link to any other file or folder only reveals it in Finder; mdPreview never opens or runs it.
- A link to a heading in the same document goes to it, as these do: [Ticking and Undo](#ticking-and-undo), [The terminal tool](#the-terminal-tool). A link to `#top` goes to the top of the document. If the document has no such heading, a notice says so.
- Any other kind of link (`ftp:`, an app's own scheme and so on), a badly formed web address and an address that is too long are not opened; a notice says so.

Resting the pointer on a link, or moving the keyboard focus to it, shows at the bottom of the window where it goes. Copy Link copies what the link would open.

The page's Control-click menu also offers Share for selected text. File ▸ Share shares the document's file itself.

## Themes

View ▸ Theme chooses the colours and type documents are shown in: System, GitHub, Reading or High Contrast, or one of your own. Your own themes are CSS files in the Themes folder (`~/Library/Application Support/mdPreview/Themes`), which View ▸ Theme ▸ Open Themes Folder opens. Edit your theme in another app and the page shows the change when you come back. The theme file format is described on the project's page, in [docs/themes.md](https://github.com/jaydenk/mdPreview/blob/main/docs/themes.md).

## Remote images

Images from the web are not loaded unless you allow them, because fetching one tells the image's host that you opened the document. A bar on the page says how many were held back. Allow them for one document with View ▸ Load Remote Images, or for every document in Settings (⌘,). Only `https` images are ever fetched.

## Settings

mdPreview ▸ Settings… (⌘,) holds the theme, whether remote images always load, the editor that Open in Editor uses (otherwise the default app for plain text), and whether mdPreview checks for updates automatically.

## Updates

mdPreview can keep itself up to date. It looks for a newer version only when you ask, or automatically once you have said yes, and it installs one only when you choose to:

- mdPreview ▸ Check for Updates… asks now. If a newer version is out, mdPreview shows what is new in it, and installs it and relaunches only if you choose Install Update. It never downloads or installs an update by itself.
- The second time you open mdPreview, it asks whether to check automatically. If you say yes, it asks once a day and tells you when there is something new; you can change your mind in Settings (⌘,), with Check for updates automatically.
- A check asks the project's releases page on GitHub. Like any web request, it shows GitHub your Mac's internet (IP) address and preferred language, and it says that it comes from mdPreview and which version you have. It sends nothing about your documents and no profile of your Mac. Nothing is sent before you say yes or choose Check for Updates….
- What is new in a version is shown in mdPreview's update window, from the same signed release list, with no scripts run.
- Before installing anything, mdPreview checks that the update is signed by the project with its update key (or, when the project changes that key, with its Apple Developer ID), so a file changed on the way is refused. The list of updates it reads must be signed with that key too; if the project ever loses the key, Check for Updates… reports a signing error for up to 20 days, and you can download the new version from the releases page instead.
- Homebrew keeps track of this: once installed with Homebrew, the app updates itself, and `brew upgrade` leaves it to do so.

The terminal tool is not updated this way: update it with `brew upgrade mdpreview`, or download it again from the project's releases page.

If you build mdPreview yourself from its source, Check for Updates… stays greyed out unless your build carries the project's update key: such a copy never checks. The copies on the releases page and from Homebrew carry it.

## Menus

Some items change their title as you use them: Show Toolbar reads Hide Toolbar while the toolbar shows, Show Sidebar reads Hide Sidebar, Enter Full Screen reads Exit Full Screen, and Open in Editor names your editor. macOS adds a few items of its own, such as Open Recent, Emoji & Symbols, the tab items in the Window menu and the search field in Help.

### mdPreview

| Command | Keys | What it does |
|---|---|---|
| About mdPreview | | The version, the licence and a link to the project's page |
| Check for Updates… | | Asks whether a newer version is out, and offers to install it |
| Acknowledgements | | The licences of the software mdPreview includes |
| Settings… | ⌘, | Theme, remote images, editor and update checks |
| Services | | The Mac's services for the selected text |
| Hide mdPreview | ⌘H | Hides mdPreview's windows |
| Hide Others | ⌥⌘H | Hides every other app |
| Show All | | Shows every app again |
| Quit mdPreview | ⌘Q | Quits, keeping your place in each document |

### File

| Command | Keys | What it does |
|---|---|---|
| Open… | ⌘O | Opens Markdown files |
| Close | ⌘W | Closes the window |
| Reveal in Finder | ⇧⌘R | Selects the file in a Finder window |
| Copy Path | ⌥⇧⌘R | Hold Option in the File menu: copies the file's full path as text |
| Open in Editor | ⇧⌘E | Opens the file in your editor |
| Share | | Shares the document's file |
| Export as PDF… | | Saves the page as a PDF, with no page header or footer |
| Page Setup… | ⇧⌘P | Paper size and orientation |
| Print… | ⌘P | Prints the page; printed pages carry no header or footer |

### Edit

| Command | Keys | What it does |
|---|---|---|
| Undo Tick | ⌘Z | Undoes the last tick in this window |
| Redo Tick | ⇧⌘Z | Ticks it again |
| Cut | ⌘X | In the Find field |
| Copy | ⌘C | Copies the selected text |
| Paste | ⌘V | In the Find field |
| Select All | ⌘A | Selects the whole page, or the Find field's text |
| Find ▸ Find… | ⌘F | Puts the cursor in the Find field |
| Find ▸ Find Next | ⌘G | The next match |
| Find ▸ Find Previous | ⇧⌘G | The previous match |
| Find ▸ Use Selection for Find | ⌘E | Searches for the selected text |
| Find ▸ Jump to Selection | ⌘J | Scrolls back to the selected text |
| Speech ▸ Start Speaking | | Reads the selection aloud, or the whole page |
| Speech ▸ Stop Speaking | | Stops reading |

### View

| Command | Keys | What it does |
|---|---|---|
| Show Toolbar | ⌥⌘T | Shows or hides the toolbar |
| Customise Toolbar… | | Adds Share, Open in Editor and Reveal in Finder, or rearranges the toolbar |
| Show Sidebar | ⌃⌘S | Shows or hides the headings sidebar |
| Theme ▸ Open Themes Folder | | Opens the folder for your own themes |
| Actual Size | ⌘0 | Normal magnification for the front window, and normal text size in every window |
| Zoom In | ⌘+ | Larger text, in every window |
| Zoom Out | ⌘− | Smaller text, in every window |
| Load Remote Images | | Loads this document's web images |
| Enter Full Screen | ⌃⌘F | Full screen |

### Go

| Command | Keys | What it does |
|---|---|---|
| Back | ⌘[ | Back to where you were before the last jump; steps in a row count as one, and a place where you already are is skipped |
| Forward | ⌘] | Forward again, to where you were when you pressed Back |
| Next Heading | ⌥⌘↓ | The next heading |
| Previous Heading | ⌥⌘↑ | The previous heading |
| Top | ⌘↑ | The top of the document |
| Bottom | ⌘↓ | The bottom of the document |

### Window

| Command | Keys | What it does |
|---|---|---|
| Minimise | ⌘M | Minimises the window to the Dock |
| Zoom | | Fills the screen with the window, or puts it back |
| Bring All to Front | | Brings every mdPreview window forward |

### Help

| Command | Keys | What it does |
|---|---|---|
| mdPreview Help | | Opens this Help in its own window, or as a tab when macOS prefers tabs |

## The terminal tool

`mdpreview` (in lower case) shows Markdown in a terminal, and ticks boxes the same way the app does. Install it with Homebrew, or download it from the project's releases page and put it somewhere on your `PATH`. Either command works in fish and bash:

```sh
brew install jaydenk/tap/mdpreview
mdpreview notes.md
```

Run it with a file to open it full-screen; piped (`mdpreview notes.md | less`) it prints the document instead. Press `A` to open the file in this app.

- Only web and email links are clickable, and only in a terminal that supports hyperlinks. Every link can be followed from the keyboard: `l` moves to a link and Enter follows it. A link to another Markdown file opens it in the viewer, a link to a section goes to it, web and email links open in your browser and mail app, and a link to any other local file only reveals it in Finder.
- The viewer remembers your place only in the document you opened it with; documents reached through a link open at the top.
- Over SSH, `c` sends the code block to your own terminal (an OSC 52 escape sequence) rather than to the remote Mac's clipboard. It reaches your clipboard only if your terminal lets programs set the clipboard (kitty, Ghostty and WezTerm do; iTerm2 needs a setting; in tmux, `set -s set-clipboard on`). A terminal cannot say whether it took the text, so `Copied … through the terminal` means only that it was sent; where the terminal does not allow it, nothing reaches the clipboard.

Check for Updates… updates only the app, not the terminal tool (see [Updates](#updates)).

`man mdpreview` describes everything in full, and `mdpreview --help` lists the keys.

### Keys in the viewer

| Keys | What they do |
|---|---|
| `Tab / Shift-Tab` | Next / previous heading or checkbox |
| `] / [` | Next / previous heading |
| `l / L` | Next / previous link |
| `Space or Enter` | Tick the box or follow the link |
| `Backspace` | Back to the document you came from |
| `Up / Down, j / k` | Scroll a line |
| `d / u` | Scroll half a page down / up |
| `PageUp / PageDown` | Scroll a page (or Ctrl-B / Ctrl-F) |
| `g / G` | Top / bottom (also Home / End) |
| `Left / Right` | Scroll a wide table sideways |
| `/` | Search; Enter to find |
| `n / N` | Next / previous match |
| `Escape` | Clear the search and the link focus |
| `o` | Headings outline; pick one to jump |
| `c` | Copy the code block in view |
| `e` | Edit in your editor at this line |
| `A` | Open the file in the mdPreview app |
| `F` | Reveal the file in Finder |
| `m` | Turn mouse support on or off |
| `?` | Help; j / k or the wheel scrolls it |
| `Ctrl-L` | Redraw the screen |
| `Ctrl-Z` | Suspend; fg comes back |
| `q or Ctrl-C` | Quit |

## Reporting a problem

Report problems and suggestions on the project's [issues page](https://github.com/jaydenk/mdPreview/issues). Say which version you have (mdPreview ▸ About mdPreview) and, if you can, attach a small file that shows the problem.
