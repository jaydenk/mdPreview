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

- [ ] Download the draft's five files in Safari → `mdPreview-<version>.dmg`, `mdPreview-<version>.dmg.sha256`, `mdpreview-<version>-macos-arm64.tar.gz`, `mdpreview-<version>-macos-arm64.tar.gz.sha256` and `appcast.xml` are in `~/Downloads`. (Use a browser, not `gh` or `curl`: only a browser download carries the quarantine flag, which is what makes Gatekeeper run its first-open checks.) The draft is visible to you only while signed in to GitHub.
- [ ] Make a scratch folder and copy this checklist into it. Run `mkdir -p ~/Desktop/release-check`, then copy `docs/release-checklist.md` from a checkout of the tagged commit into it → the copy is in `~/Desktop/release-check`. You open it in the app once the app is installed, below.

## The downloads match

- [ ] In `~/Downloads`, run `shasum -a 256 -c mdPreview-<version>.dmg.sha256` → it prints `mdPreview-<version>.dmg: OK`.
- [ ] In `~/Downloads`, run `shasum -a 256 -c mdpreview-<version>-macos-arm64.tar.gz.sha256` → it prints `mdpreview-<version>-macos-arm64.tar.gz: OK`.
- [ ] Compare the two checksums in the draft's notes with the contents of the two `.sha256` files (`cat` each) → they are the same digits.

## The appcast offers this DMG

`appcast.xml` is what every installed copy of the app reads once this release is published (its feed is the latest
release's `appcast.xml`, and GitHub's latest release is never a draft). It names the DMG by the address it will have
once published, `https://github.com/jaydenk/mdPreview/releases/download/v<version>/mdPreview-<version>.dmg`, which does
not answer while the release is a draft: don't expect it to. So it is checked against the DMG you downloaded instead.
Run these in `~/Downloads`, from a checkout of the tagged commit for the last one (`Scripts/` is there).

- [ ] Run `xmllint --noout appcast.xml` → it prints nothing (the XML is well formed). Then `grep -c '<item>' appcast.xml` → `1`.
- [ ] Run `xmllint --xpath 'string(//enclosure/@url)' appcast.xml` → exactly `https://github.com/jaydenk/mdPreview/releases/download/v<version>/mdPreview-<version>.dmg`, for this version.
- [ ] Run `xmllint --xpath 'string(//enclosure/@length)' appcast.xml` and `stat -f %z mdPreview-<version>.dmg` → the same number.
- [ ] Run `xmllint --xpath 'string(//*[local-name()="shortVersionString"])' appcast.xml` and `xmllint --xpath 'string(//*[local-name()="version"])' appcast.xml` → the version you are releasing, and the build (`CURRENT_PROJECT_VERSION` in `App/project.yml` at the tag), which is higher than the previous release's.
- [ ] Run `tail -4 appcast.xml` → the last four lines are Sparkle's signature block, which `sign_update` added (the app refuses an unsigned feed): `<!-- sparkle-signatures:`, `edSignature: …`, `length: …` and `-->`.
- [ ] Mount the DMG (double-click it) and run `/usr/libexec/PlistBuddy -c "Print :SUPublicEDKey" /Volumes/mdPreview/mdPreview.app/Contents/Info.plist` → a key of 44 characters ending in `=`, the same as `SUPublicEDKey` in `App/Info.plist` at the tag. Eject the DMG.
- [ ] In the checkout, run `xcrun swift Scripts/ed25519-verify.swift PUBLIC_KEY SIGNATURE ~/Downloads/mdPreview-<version>.dmg`, with that key in place of `PUBLIC_KEY` and the appcast's signature (`xmllint --xpath 'string(//enclosure/@*[local-name()="edSignature"])' ~/Downloads/appcast.xml`) in place of `SIGNATURE` → it prints `verifies`: the DMG is the one the appcast signed, with the key the app carries.
- [ ] The feed's own signature covers its first `length` bytes (the number in the block). Run `head -c LENGTH ~/Downloads/appcast.xml > /tmp/appcast-signed-part.xml` with that number in place of `LENGTH`, then `xcrun swift Scripts/ed25519-verify.swift PUBLIC_KEY SIGNATURE /tmp/appcast-signed-part.xml` with the block's `edSignature` in place of `SIGNATURE` → it prints `verifies`. Then `rm /tmp/appcast-signed-part.xml`.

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
- [ ] Choose mdPreview ▸ About mdPreview → the panel shows `Version <version>` and, in brackets, the build from `CURRENT_PROJECT_VERSION` at the tag, for the version you are releasing.
- [ ] Open the mdPreview menu → Check for Updates… is the item after About mdPreview, and it is enabled.
- [ ] Choose mdPreview ▸ Settings… → the Updates part shows "Check for updates automatically", unticked, and a Check Now button. Close Settings, then quit mdPreview and open it again (the second launch) → Sparkle asks whether mdPreview should check for updates automatically. Choose Don't Check, then open Settings again → the box is still unticked. (Nothing was sent before you answered: Sparkle never checks before the reader says yes or chooses Check for Updates….)

## The app opens a file and ticks a box

- [ ] With the app open, choose File ▸ Open and pick `~/Desktop/release-check/release-checklist.md` (the copy made above) → it opens in a window, the headings show in the sidebar, and the toolbar shows task progress (`0 / N`, where N is the number of boxes in this checklist). Carry on from here in that window.
- [ ] In `~/Desktop/release-check`, run `printf '# Release check\n\n- [ ] one\n- [ ] two\n' > tick.md && cp tick.md tick-before.md` → both files exist. Then open `tick.md` in the app (File ▸ Open, or `open -a mdPreview tick.md`) → a window titled `tick.md` shows the heading and two unticked boxes, and the toolbar shows `0 / 2`.
- [ ] Click the first box → it ticks at once and the toolbar shows `1 / 2`.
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

## Before 0.2.0 only: prove the update path

0.2.0 is the first release with Sparkle, so no published release can update to it, and the update path is proved here
before it ships: a 0.2.0 candidate installs a higher-numbered test build from a feed served on this Mac. Do this in
your own user account (it uses mdPreview's update key in your login keychain, account `mdpreview`), once `SUPublicEDKey` is in `App/Info.plist`,
on the commit you are about to tag. The feed is overridden with a user default, as Sparkle's source allows for testing
(`SPUUpdater.m` reads `SUFeedURL` from the app's defaults before `Info.plist`, and says a feed set "via a defaults write
command for testing purposes" is expected); plain http to `127.0.0.1` is local networking, which App Transport Security
lets through and Sparkle only warns about. Both builds are desk builds signed with the Developer ID and not notarised,
which Sparkle accepts (it checks the update key and the Developer ID team; its Gatekeeper scan after installing is not
fatal).

- [ ] In the checkout, run `env RELEASE_SKIP_NOTARY=1 Scripts/release.sh` → it ends with "Released 0.2.0", and `build/release/export/mdPreview.app` is the candidate.
- [ ] Make a scratch copy of the commit for the test build: `git clone --quiet . /tmp/mdpreview-update-test` → the folder exists. In it, set `MARKETING_VERSION` to `0.2.1` and `CURRENT_PROJECT_VERSION` to `3` in `App/project.yml`, `Arguments.version` to `0.2.1` in `Sources/MDPreviewTerminal/Arguments.swift`, and add a section `## [0.2.1] - Unreleased` with one line, `- An update test.`, above 0.2.0's in `CHANGELOG.md`; then run `git -C /tmp/mdpreview-update-test commit --quiet -am "Update test build"` → `/tmp/mdpreview-update-test/Scripts/version.sh` prints `0.2.1`.
- [ ] Run `/tmp/mdpreview-update-test/Scripts/release.sh` with `RELEASE_SKIP_NOTARY=1` (`env RELEASE_SKIP_NOTARY=1 /tmp/mdpreview-update-test/Scripts/release.sh`) → it ends with "Released 0.2.1", and `/tmp/mdpreview-update-test/build/release/mdPreview-0.2.1-unnotarised.dmg` exists.
- [ ] Make the feed folder and put the test DMG in it: `mkdir /tmp/mdpreview-feed`, then `cp /tmp/mdpreview-update-test/build/release/mdPreview-0.2.1-unnotarised.dmg /tmp/mdpreview-feed/` → the DMG is there.
- [ ] Sign it for Sparkle: `/tmp/mdpreview-update-test/build/release/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update --account mdpreview -p /tmp/mdpreview-feed/mdPreview-0.2.1-unnotarised.dmg` → it prints a signature (88 characters ending in `==`; macOS may ask whether `sign_update` may use the key: Always Allow). Run `stat -f %z /tmp/mdpreview-feed/mdPreview-0.2.1-unnotarised.dmg` → its length.
- [ ] Write the notes, `printf '## 0.2.1\n\nAn update test.\n' > /tmp/mdpreview-feed/notes.md`, then the feed: `Scripts/appcast.sh --local-test 0.2.1 3 http://127.0.0.1:8000/mdPreview-0.2.1-unnotarised.dmg LENGTH SIGNATURE 27.0 /tmp/mdpreview-feed/notes.md > /tmp/mdpreview-feed/appcast.xml`, with the length and signature in place of `LENGTH` and `SIGNATURE` → `xmllint --noout /tmp/mdpreview-feed/appcast.xml` prints nothing.
- [ ] Sign the feed (the app refuses an unsigned one): `/tmp/mdpreview-update-test/build/release/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update --account mdpreview /tmp/mdpreview-feed/appcast.xml` → it says it updated the signature inside `appcast.xml`.
- [ ] In a second terminal window, serve the folder: `python3 -m http.server 8000 --bind 127.0.0.1 --directory /tmp/mdpreview-feed` → it says it is serving on 127.0.0.1 port 8000. Leave it running.
- [ ] Quit any mdPreview that is open, move any `/Applications/mdPreview.app` aside, and install the candidate: `ditto build/release/export/mdPreview.app /Applications/mdPreview.app`. Point it at the local feed: `defaults write io.github.jaydenk.mdPreview SUFeedURL http://127.0.0.1:8000/appcast.xml` → `defaults read io.github.jaydenk.mdPreview SUFeedURL` prints that address.
- [ ] Open `/Applications/mdPreview.app` and choose mdPreview ▸ About mdPreview → `Version 0.2.0 (2)`.
- [ ] Choose mdPreview ▸ Check for Updates… → the server window logs a GET of `/appcast.xml`, and Sparkle offers mdPreview 0.2.1, showing "An update test." as its notes.
- [ ] Choose Install Update → the server logs a GET of the DMG, Sparkle shows its progress and then offers Install and Relaunch; choose it → mdPreview quits and opens again, and mdPreview ▸ About mdPreview shows `Version 0.2.1 (3)`.
- [ ] Tampering is refused. Quit mdPreview, install the candidate again (`rm -rf /Applications/mdPreview.app`, then the `ditto` command above), and replace the served DMG with a different file of the same name: `cp /tmp/mdpreview-update-test/build/release/mdpreview-0.2.1-macos-arm64-unnotarised.tar.gz /tmp/mdpreview-feed/mdPreview-0.2.1-unnotarised.dmg`. Open the candidate and choose Check for Updates…, then Install Update → Sparkle reports that the update is improperly signed (or could not be validated) and installs nothing; About still shows `Version 0.2.0 (2)`.
- [ ] Clean up: stop the server (Control-C in its window), run `defaults delete io.github.jaydenk.mdPreview SUFeedURL`, quit mdPreview, `rm -rf /Applications/mdPreview.app /tmp/mdpreview-feed /tmp/mdpreview-update-test` (and put back any copy you moved aside) → `defaults read io.github.jaydenk.mdPreview SUFeedURL` reports that the pair does not exist, and none of the three is left.

## Publish

- [ ] Every item above is ticked, and the draft's page was checked in a private browser window → neither the draft nor its assets could be seen while signed out.
- [ ] Run `gh api repos/jaydenk/mdPreview/immutable-releases` → it prints `"enabled":true`, so the release's tag and files can't be changed once it is published (setup (c), step 4, in [Releasing](releasing.md)). If it doesn't, turn it on before publishing: it applies only to releases published after it is on.
- [ ] Publish the draft on GitHub as a normal release, not a pre-release (leave "Set as a pre-release" unticked) → it shows as the latest release, and the Actions tab shows the Update the Homebrew tap workflow running.
- [ ] Run `gh release view --repo jaydenk/mdPreview --json tagName` (no tag: GitHub's latest release) → it prints this version's tag. Then run `curl -fsSL https://github.com/jaydenk/mdPreview/releases/latest/download/appcast.xml | grep shortVersionString` → it prints `<sparkle:shortVersionString>` with this version. Every installed copy reads its updates from that address (`SUFeedURL` in `App/Info.plist`), so if either shows another version, or the second fails, make this release the latest at once (Edit on its release page, tick "Set as the latest release").

## After publishing

On the same Mac. The tap is only updated by publishing, so this section cannot be done on the draft. Wait for the Update
the Homebrew tap run to finish (a green run, and a commit titled `mdpreview <version>` in `jaydenk/homebrew-tap`, authored by `mdPreview release` with the email address `41898282+github-actions[bot]@users.noreply.github.com`).

- [ ] Move the app you installed from the DMG to the Trash, and delete the extracted terminal tool's folder → neither is left, so Homebrew has nothing to collide with.
- [ ] Run `brew install jaydenk/tap/mdpreview` → it downloads the archive from the release, installs it, and finishes without an error. Since Homebrew 6.0.0 a third-party tap must be trusted, and Homebrew's documentation says installing a fully qualified name trusts just that item, so note whether it asks anything more than that (it shouldn't).
- [ ] Run `mdpreview --version` → it prints `mdpreview <version>`, with no Gatekeeper block.
- [ ] Run `man mdpreview` → the manual shows. In a new zsh window type `mdpreview --` and press Tab, then do the same in a new fish window → each lists `--color`, `--width`, `--help` and `--version`. (From 0.2.0; the formula for an earlier release installs neither.)
- [ ] Run `brew install --cask jaydenk/tap/mdpreview-app` → it installs `mdPreview.app` into `/Applications` without an error.
- [ ] Run `brew cat --cask jaydenk/tap/mdpreview-app | grep auto_updates` → `auto_updates true`, so `brew upgrade` leaves the app to Check for Updates… (from 0.2.0; the cask for an earlier release has no such line).
- [ ] Open mdPreview from `/Applications` and open `~/Desktop/release-check/tick.md` → it opens with no warning beyond the ordinary first-open question, and shows the file.
- [ ] Run `brew uninstall mdpreview` → it finishes, and `command -v mdpreview` prints nothing.
- [ ] Quit mdPreview, then run `brew uninstall --cask --zap mdpreview-app` → it finishes, and `/Applications/mdPreview.app` is gone.
- [ ] Run `ls ~/Library/Application\ Support/mdPreview ~/Library/Preferences/io.github.jaydenk.mdPreview.plist` → both report `No such file or directory`: the app's state is removed along with it.
- [ ] Run `ls ~/Library/Saved\ Application\ State/io.github.jaydenk.mdPreview.savedState` → it reports `No such file or directory` too (the cask's third zap path).
- [ ] Run `ls ~/Library/Caches/io.github.jaydenk.mdPreview` → it reports `No such file or directory`: the zap also removed the app's cache folder, where Sparkle keeps downloads (from 0.2.0).

### Check for Updates (from 0.3.0: the previous release has Sparkle)

The feed is the latest published release's `appcast.xml`, so this is done after publishing. 0.1.0 has no Sparkle, so for
0.2.0 the section above, "Before 0.2.0 only", stands in for this.

- [ ] Run `curl -sL https://github.com/jaydenk/mdPreview/releases/latest/download/appcast.xml | xmllint --xpath 'string(//*[local-name()="shortVersionString"])' -` → the version you just published. Then `curl -sIL https://github.com/jaydenk/mdPreview/releases/download/v<version>/mdPreview-<version>.dmg | grep -i '^content-length'` → the DMG's length in bytes, as in the appcast.
- [ ] Download the previous release's DMG from its release page in Safari, install it into `/Applications` as above and open it → mdPreview ▸ About mdPreview shows the previous version.
- [ ] Choose mdPreview ▸ Check for Updates… → Sparkle offers the new version, with this version's changelog section as its notes.
- [ ] Choose Install Update, then Install and Relaunch → mdPreview opens again, and About mdPreview shows the new version and build.
- [ ] Quit mdPreview and move it to the Trash → nothing is left in `/Applications`.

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
