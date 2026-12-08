# mdPreview release checklist

This is what the owner does with a release's files before anyone else can download them, and again after publishing.
[Releasing](releasing.md) makes the files as a draft on GitHub; this checklist runs on those exact files. It is itself
a Markdown document with tick boxes, so work through it in mdPreview.

Each item is an action, then an arrow, then what you should see. Tick an item only when what you see matches. If it
does not, leave it unticked and write down what happened. If any item before "After publishing" fails, do not publish:
follow "If the draft fails" at the end.

The files are for Apple silicon Macs running macOS 27 or later.

## Before you start

Use a Mac that has never run a development build of mdPreview, or a fresh user account on this one. A development build
is ad hoc signed and leaves settings and recent-document entries behind, which would hide what a first-time user sees.
Ticking changes this file, so work on a copy.

- [ ] Download the draft's four files in Safari → `mdPreview-<version>.dmg`, `mdPreview-<version>.dmg.sha256`, `mdpreview-<version>-macos-arm64.tar.gz` and `mdpreview-<version>-macos-arm64.tar.gz.sha256` are in `~/Downloads`. (Use a browser, not `gh` or `curl`: only a browser download carries the quarantine flag, which is what makes Gatekeeper run its first-open checks.) The draft is visible to you only while signed in to GitHub.
- [ ] Make a scratch folder and copy this checklist into it. Run `mkdir -p ~/Desktop/release-check`, then copy `docs/release-checklist.md` from a checkout of the tagged commit into it → the copy is in `~/Desktop/release-check`. You open it in the app once the app is installed, below.

## The downloads match

- [ ] In `~/Downloads`, run `shasum -a 256 -c mdPreview-<version>.dmg.sha256` → it prints `mdPreview-<version>.dmg: OK`.
- [ ] In `~/Downloads`, run `shasum -a 256 -c mdpreview-<version>-macos-arm64.tar.gz.sha256` → it prints `mdpreview-<version>-macos-arm64.tar.gz: OK`.
- [ ] Compare the two checksums in the draft's notes with the contents of the two `.sha256` files (`cat` each) → they are the same digits.

## The disk image passes syspolicy_check

GitHub's runner cannot check a disk image with `syspolicy_check` (its XProtect fails on every disk image, so the
release's own check of the DMG there tests nothing; see "syspolicy_check and XProtect" in [Releasing](releasing.md)).
This Mac can, so the check is made here, on the very file the draft holds.

- [ ] Run `syspolicy_check distribution ~/Downloads/mdPreview-<version>.dmg` → it ends with `App passed all pre-distribution checks and is ready for distribution.`, exits without an error and reports no findings. (A line saying "Only one signature found … skipping dual signature check" is normal.) Any finding, a Warning included, is a failure: write it down and don't publish.

## The Mac app installs and opens

- [ ] Double-click the DMG → it opens with no warning, and its window shows `mdPreview.app` and an `Applications` link, and nothing else.
- [ ] Drag `mdPreview.app` onto the `Applications` link, eject the DMG, then open mdPreview from Launchpad or `/Applications` → macOS asks only its ordinary question for an app downloaded from the internet. It does not say the app is damaged, is from an unidentified developer, or cannot be checked for malicious software. (The wording of the question may differ by macOS version.) Choose Open.
- [ ] Run `xattr -p com.apple.quarantine /Applications/mdPreview.app` → it prints a value. That is normal for a download. If it prints "No such xattr", the file was not an ordinary browser download and the previous item tested nothing: download the DMG again in Safari and start this section again.
- [ ] Run `ps -ax -o command | grep '[m]dPreview.app'` while the app is open → the path starts `/Applications/mdPreview.app/Contents/MacOS/` and none is under `/private/var/folders/` (the app is not running from a translocated copy).
- [ ] Run `spctl -a -t exec -vvv /Applications/mdPreview.app` → it prints `accepted` and `source=Notarized Developer ID`.
- [ ] Run `xcrun stapler validate /Applications/mdPreview.app` → it prints `The validate action worked!`.
- [ ] Choose mdPreview ▸ About mdPreview → the panel shows `Version <version>` (and `(1)` as the build) for the version you are releasing.

## The app opens a file and ticks a box

- [ ] With the app open, choose File ▸ Open and pick `~/Desktop/release-check/release-checklist.md` (the copy made above) → it opens in a window, the headings show in the sidebar, and the toolbar shows task progress (`0 / N ✓`, where N is the number of boxes in this checklist). Carry on from here in that window.
- [ ] In `~/Desktop/release-check`, run `printf '# Release check\n\n- [ ] one\n- [ ] two\n' > tick.md && cp tick.md tick-before.md` → both files exist. Then open `tick.md` in the app (File ▸ Open, or `open -a mdPreview tick.md`) → a window titled `tick.md` shows the heading and two unticked boxes, and the toolbar shows `0 / 2 ✓`.
- [ ] Click the first box → it ticks at once and the toolbar shows `1 / 2 ✓`.
- [ ] Run `cat tick.md`, then `cmp -l tick-before.md tick.md | wc -l` in `~/Desktop/release-check` → the first line reads `- [x] one`, the second is still `- [ ] two`, and the count is `1` (exactly one byte of the file differs).
- [ ] Choose Edit ▸ Undo Tick → the box unticks, and `cmp tick-before.md tick.md` prints nothing.
- [ ] Quit the app with Command-Q → it quits, with no request to save anything.

## The terminal tool

- [ ] Double-click the `.tar.gz` in `~/Downloads` in Finder → a folder appears holding exactly `mdpreview`, `LICENSE`, `THIRD-PARTY-NOTICES.md`, `mdpreview.1` and a `completions` folder holding `_mdpreview`, `mdpreview.bash` and `mdpreview.fish`. (Extracting with Finder keeps the quarantine flag on the tool, as a user's would be.)
- [ ] In that folder, run `xattr -p com.apple.quarantine ./mdpreview` → it prints a value. If it prints "No such xattr", extraction dropped the flag and the next item tests nothing: delete the folder and extract again with Finder.
- [ ] In that folder, run `./mdpreview --version` → it prints `mdpreview <version>`, and macOS shows no dialog and does not kill it. Apple's notary records are looked up online for a bare tool, so this Mac must be online.
- [ ] Run `./mdpreview ~/Desktop/release-check/tick.md` in a terminal window → the document opens full-screen; press Tab until the first box is focused (the heading is the first stop), then Space → the first box ticks; press `q` → it quits and the terminal is as it was.
- [ ] Run `cmp -l ~/Desktop/release-check/tick-before.md ~/Desktop/release-check/tick.md | wc -l` → `1`. Then run `./mdpreview ~/Desktop/release-check/tick.md | cat` with `CLICOLOR_FORCE` unset (`env -u CLICOLOR_FORCE ./mdpreview ~/Desktop/release-check/tick.md | cat` makes sure) → the rendered text is printed, with no colour codes, and the tool exits.
- [ ] In the extracted folder, run `man ./mdpreview.1` → the manual opens, with the KEYS list matching `./mdpreview --help`; `q` closes it.
- [ ] In Terminal.app (not another terminal), run `printf '\e[9mstruck\e[0m\n'` → the word `struck` is drawn with a line through it. If it is not, write it down: the viewer then needs to keep the `~~` marks in Terminal.app too (`TERM_PROGRAM` is `Apple_Terminal`), and the README must say so.

## Publish

- [ ] Every item above is ticked, and the draft's page was checked in a private browser window → neither the draft nor its assets could be seen while signed out.
- [ ] Run `gh api repos/jaydenk/mdPreview/immutable-releases` → it prints `"enabled":true`, so the release's tag and files can't be changed once it is published (setup (c), step 4, in [Releasing](releasing.md)). If it doesn't, turn it on before publishing: it applies only to releases published after it is on.
- [ ] Publish the draft on GitHub as a normal release, not a pre-release (leave "Set as a pre-release" unticked) → it shows as the latest release, and the Actions tab shows the Update the Homebrew tap workflow running.

## After publishing

On the same Mac. The tap is only updated by publishing, so this section cannot be done on the draft. Wait for the Update
the Homebrew tap run to finish (a green run, and a commit titled `mdpreview <version>` in `jaydenk/homebrew-tap`, authored by `mdPreview release` with the email address `41898282+github-actions[bot]@users.noreply.github.com`).

- [ ] Move the app you installed from the DMG to the Trash, and delete the extracted terminal tool's folder → neither is left, so Homebrew has nothing to collide with.
- [ ] Run `brew install jaydenk/tap/mdpreview` → it downloads the archive from the release, installs it, and finishes without an error. Since Homebrew 6.0.0 a third-party tap must be trusted, and Homebrew's documentation says installing a fully qualified name trusts just that item, so note whether it asks anything more than that (it shouldn't).
- [ ] Run `mdpreview --version` → it prints `mdpreview <version>`, with no Gatekeeper block.
- [ ] Run `man mdpreview` → the manual shows. In a new zsh window type `mdpreview --` and press Tab, then do the same in a new fish window → each lists `--color`, `--width`, `--help` and `--version`. (From 0.2.0; the formula for an earlier release installs neither.)
- [ ] Run `brew install --cask jaydenk/tap/mdpreview-app` → it installs `mdPreview.app` into `/Applications` without an error.
- [ ] Open mdPreview from `/Applications` and open `~/Desktop/release-check/tick.md` → it opens with no warning beyond the ordinary first-open question, and shows the file.
- [ ] Run `brew uninstall mdpreview` → it finishes, and `command -v mdpreview` prints nothing.
- [ ] Quit mdPreview, then run `brew uninstall --cask --zap mdpreview-app` → it finishes, and `/Applications/mdPreview.app` is gone.
- [ ] Run `ls ~/Library/Application\ Support/mdPreview ~/Library/Preferences/io.github.jaydenk.mdPreview.plist` → both report `No such file or directory`: the app's state is removed along with it.
- [ ] Run `ls ~/Library/Saved\ Application\ State/io.github.jaydenk.mdPreview.savedState` → it reports `No such file or directory` too (the cask's third zap path).

## If the draft fails

Don't publish. Delete the draft and its tag, fix the problem on a branch, merge it and tag again:

```sh
gh release delete vX.Y.Z --yes --repo jaydenk/mdPreview
git push origin :refs/tags/vX.Y.Z
git tag -d vX.Y.Z
```

Write down which item failed and what happened, then follow "Cutting a release" in [Releasing](releasing.md) from the
start and run this checklist again on the new draft. If a step after publishing fails, the tap already holds the
version: fix forward with a new patch version, and revert the tap's last commit if its files are wrong.
