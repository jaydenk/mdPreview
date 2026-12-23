# Releasing mdPreview

A tag named `vX.Y.Z` makes GitHub build the Mac app and the terminal tool, sign both with a Developer ID certificate,
notarise them with Apple and attach them to a draft GitHub release. A person checks the draft and publishes it, and
publishing updates the Homebrew tap and offers the new version to the app's Check for Updates… (Sparkle). This page
covers the one-off setup that lets GitHub do that, how to cut a release, how to try the pipeline without releasing, how
to run the same script on this Mac, and what to do when the certificate expires or a key leaks.

The commands on this page are written for Bash, which this Mac's login shell (fish) doesn't read the same way. One
block needs Bash: the one that makes the tap's repository in (d), which runs several lines together and says to start
`bash` first (type `bash`, run the block, then `exit`). Every other command is a single plain command that runs the same
in either shell.

On 8 December 2026 a desk run (`Scripts/release.sh` on this Mac) and a dry run of the workflow (run 47991526053) both
passed end to end. What only a tag reaches is still unproven until the first one: creating the draft release, the tap
workflow's push, and `brew install` of the published formula and cask. "What a dry run cannot prove" lists these.

Fixed values used throughout:

| Item | Value |
| --- | --- |
| Apple Developer team ID | `X72LEXP4DY` |
| App bundle ID | `io.github.jaydenk.mdPreview` |
| Terminal tool signing identifier | `io.github.jaydenk.mdpreview` |
| DMG signing identifier | `io.github.jaydenk.mdPreview.dmg` |
| Signing identity | `Developer ID Application: … (X72LEXP4DY)`, found in the keychain by team, never by a hash |
| GitHub repository | `jaydenk/mdPreview` |
| GitHub environments | `release` (signing) and `tap` (the tap's deploy key) |
| Secrets in `release` | `DEVELOPER_ID_P12_BASE64`, `DEVELOPER_ID_P12_PASSWORD`, `NOTARY_APPLE_ID`, `NOTARY_PASSWORD`, `NOTARY_TEAM_ID`, and `SPARKLE_ED_PRIVATE_KEY` (Sparkle's update key, setup (f)) |
| Sparkle | 2.10.1, linked by the app target only (`App/project.yml`); its public key is `SUPublicEDKey` in `App/Info.plist`, the one place it is written |
| Update feed | `https://github.com/jaydenk/mdPreview/releases/latest/download/appcast.xml` (`SUFeedURL`): the `appcast.xml` asset of the latest published release |
| Secret in `tap` | `TAP_DEPLOY_KEY` |
| Notary keychain profile | `mdpreview-notary` |
| Homebrew tap | `jaydenk/homebrew-tap`: formula `mdpreview` (terminal tool), cask `mdpreview-app` (Mac app) |
| Runner | `xcode-27` (GitHub-hosted) |
| Version | `MARKETING_VERSION` in `App/project.yml`; `Arguments.version` in `Sources/MDPreviewTerminal/Arguments.swift` must equal it (`Scripts/version.sh` checks) |
| Build | `CURRENT_PROJECT_VERSION` in `App/project.yml`, a whole number raised by one for each release: it is `CFBundleVersion`, which Sparkle compares to decide what is newer (`Scripts/version.sh` refuses anything else) |
| Release files | in `build/release/`: `mdPreview-<version>.dmg`, `mdpreview-<version>-macos-arm64.tar.gz`, a `.sha256` file beside each, `notes.md` and `appcast.xml` |

Only the Account Holder of the Apple Developer team can create or revoke a Developer ID certificate.

## How secrets are handled

No secret is ever typed on a terminal command line, pasted into a chat or written into a document or the repository's
checkout. They go from a password manager, or from the clipboard (`pbcopy`), into a secure prompt or GitHub's secret
form.

There is one written exception, on the GitHub runner only. `xcrun notarytool store-credentials` takes the notary
app-specific password either at an interactive prompt or as `--password`, and `.github/scripts/signing-material.sh`
cannot drive a prompt, so it passes `NOTARY_PASSWORD` to `--password`. The exposure is that one command, on a runner
used once and thrown away, in a process list nobody else reads, with GitHub masking the value in the log, for a password
that does nothing but notarise and that you can revoke on its own (see "If a key leaks"). The `.p12` password and the
temporary keychain's own password never appear on a command line: they reach `security` on standard input. On this Mac
the guide always uses the secure prompt.

Sparkle's update key follows the same rule. `Scripts/release.sh` reads `SPARKLE_ED_PRIVATE_KEY` once, takes it out of its
environment so nothing it runs inherits it, and gives it to Sparkle's `sign_update` only on standard input
(`--ed-key-file -`, the form Sparkle's documentation gives for CI). It is not put in the runner's temporary keychain:
`sign_update` looks for a keychain item with a protocol attribute that the `security` tool cannot set (the comment at
the top of `.github/scripts/signing-material.sh` gives the detail).

## One-off setup

Do this once, in order. It produces a `.p12` file, a notary password and a deploy key, and puts them into two GitHub
environments that only the right runs can read.

### a. The Developer ID Application certificate

The certificate and its private key already exist in this Mac's login keychain. This step exports them as a `.p12` file
so GitHub can sign. (To issue a new certificate instead, see "Renewing".)

1. Run `security find-identity -v -p codesigning`. A line like `Developer ID Application: … (X72LEXP4DY)` must be listed,
   once. `Scripts/release.sh` refuses to run if the keychain search list holds none, or two.
2. Make a folder for the secrets that iCloud doesn't sync and Time Machine doesn't back up. Desktop and Documents may be
   synced to iCloud, which would upload the signing key and keep it after you delete the file, and the repository's
   folder must never hold it. Run:

   ```sh
   mkdir -m 700 /tmp/mdpreview-secrets
   tmutil isexcluded /tmp/mdpreview-secrets
   ```

   The second command must print `[Excluded]` before the folder's path: Time Machine won't back it up. (It did on macOS
   27.2 when this was written.) If it prints `[Included]`, run `tmutil addexclusion /tmp/mdpreview-secrets` and check
   again before putting anything in the folder. `/tmp` is cleared at a restart. If the folder exists already, a step was
   left half done: do (e) first.
3. In Keychain Access, select the login keychain and the My Certificates category. Expand the Developer ID Application
   certificate so its private key shows underneath, select the certificate (not the key), and choose File ▸ Export
   Items. In the save panel, press Shift-Command-G (Go to Folder), type `/tmp/mdpreview-secrets` and press Return, name
   the file `DeveloperID.p12`, and choose the Personal Information Exchange (.p12) format.
4. When asked for a password, use a new random one: run the command below, which puts it on the clipboard without
   printing it (and without a trailing line break, which the pipeline refuses), then paste it into Keychain Access's
   export dialog and into your password manager straight away. The pipeline needs it later as
   `DEVELOPER_ID_P12_PASSWORD`.

   ```sh
   openssl rand -base64 24 | tr -d '\n' | pbcopy
   ```
5. macOS may then ask for the login keychain's password to allow the export. That is your Mac's login password, not
   the new one.

### b. The notary password

`notarytool` signs in to Apple's notary service with your Apple ID and an app-specific password: a separate password
that can do nothing but this and can be revoked on its own.

1. Sign in at https://account.apple.com and go to Sign-In and Security ▸ App-Specific Passwords.
2. Choose + and name the password `mdpreview-notary`. Apple shows it once, in the form `xxxx-xxxx-xxxx-xxxx`.
3. Copy it into your password manager straight away. Don't paste it into a terminal command line, a chat or a
   document. Apple can't show it again, but you can make a new one at any time.
4. Store it for this Mac, so the script can notarise here. Run this, with the Apple ID's email address in place of
   `APPLE_ID_EMAIL`:

   ```sh
   xcrun notarytool store-credentials mdpreview-notary --apple-id APPLE_ID_EMAIL --team-id X72LEXP4DY
   ```

   Leave out `--password`. With the Apple ID and team given, `notarytool` asks for the app-specific password at a secure
   prompt, where nothing you type or paste is shown. It checks the password with Apple and, only if Apple accepts it,
   stores it in your login keychain under the profile name `mdpreview-notary`. If Apple refuses it, check the Apple ID
   and the password and run the command again. Running it again for an existing name replaces that profile.

### c. The `release` environment and its five secrets

The environment is what stops a workflow on any other branch, or in a pull request, from reading the signing material.
It doesn't stop a `v*` tag on any commit: that tag satisfies the environment's rule and runs that commit's copy of
`release.yml`, which the workflow's own "the tag is on `main`" check can't guard against if the file was changed. So
anyone who can push tags can use the signing material; today that is the owner alone. The workflow's check catches a tag
put on the wrong commit by mistake.

The environment already exists on `jaydenk/mdPreview`, limited to the branch `main` and tags `v*`, and has held its five
secrets since 8 December 2026. Check it rather than create it:

```sh
gh api repos/jaydenk/mdPreview/environments/release/deployment-branch-policies --jq '.branch_policies[] | {name,type}'
```

This must print exactly two lines: `main` with type `branch` and `v*` with type `tag`. (On GitHub, the same is under
Settings ▸ Environments ▸ `release` ▸ Deployment branches and tags.) `main` is allowed because a manually started run (a
dry run) runs from a branch.

1. The five are already set; this step says how they were added, should one ever need replacing. Under the
   environment's secrets (Settings ▸ Environments ▸ `release` ▸ Add environment secret), add these five, one at a time. For the `.p12`, put its base64 on the clipboard with `base64 -i /tmp/mdpreview-secrets/DeveloperID.p12 | pbcopy`,
   then paste it into the secret's value (a trailing line break there is harmless: the pipeline's decoder ignores it). For the passwords, copy them from your password manager. Don't paste any
   secret into a terminal command line, a chat or a document.

   | Secret | Value |
   | --- | --- |
   | `DEVELOPER_ID_P12_BASE64` | `base64 -i` of `DeveloperID.p12`, from (a) |
   | `DEVELOPER_ID_P12_PASSWORD` | The password chosen in (a), step 4, with no line break in it (the pipeline refuses one) |
   | `NOTARY_APPLE_ID` | The Apple ID's email address, from (b) |
   | `NOTARY_PASSWORD` | The app-specific password from (b) |
   | `NOTARY_TEAM_ID` | `X72LEXP4DY` |

2. Check the list shows all five names (it never shows a value):

   ```sh
   gh secret list --env release --repo jaydenk/mdPreview
   ```

3. Optional hardening, your choice:
   - Add yourself as a required reviewer on the `release` environment (Settings ▸ Environments ▸ `release` ▸
     Required reviewers). Every release and every dry run then waits for your approval before it can read the
     secrets.
   - Add a tag ruleset (Settings ▸ Rules ▸ Rulesets ▸ New ruleset ▸ New tag ruleset) targeting tags matching
     `v*`, with Restrict creations, Restrict updates and Restrict deletions turned on and the Repository admin
     role in its bypass list, so no one else with write access can push or move a release tag.

4. Turn on immutable releases, so a published release's files can't be swapped. Without it, anyone with write access
   can replace a published release's DMG or archive together with its `.sha256` file; Homebrew users are protected by
   the tap's own checksum, people who download from the release page are not. On GitHub, open `jaydenk/mdPreview` ▸
   Settings, scroll to Releases and select Enable release immutability. It is already on for `jaydenk/mdPreview`;
   the check below confirms it. What GitHub's documentation ("Immutable
   releases" and "Preventing changes to your releases") says it does:
   - It applies only to releases published after it is turned on.
   - Once a release is published, its tag can't be moved and its assets can't be changed or deleted. Its title, notes
     and pre-release or latest status can still be edited.
   - If an immutable release is deleted, its tag can be deleted, but the same tag name can't be used again.
   - It recommends attaching the assets to a draft and then publishing, which is what the Release workflow does. It
     says nothing more about drafts, so it doesn't say whether deleting a draft (as "Cutting a release" does when a
     draft fails) keeps its tag name from being used again. If GitHub refuses a tag name after a deleted draft, release
     the next patch version instead.

   Check it (this reads the setting and changes nothing):

   ```sh
   gh api repos/jaydenk/mdPreview/immutable-releases
   ```

   It must print `"enabled":true`. (GitHub's REST documentation says a 404 here also means it is off.)

### d. The tap, its deploy key and the `tap` environment

Homebrew installs from a tap: the public repository `jaydenk/homebrew-tap`. The Update the Homebrew tap workflow
(`.github/workflows/tap.yml`) pushes the formula and cask to its `main` branch whenever a normal release is published (the
workflow's trigger is the release event type `released`: never a draft or a pre-release, and once for a pre-release that
is later promoted). If the tap already holds a newer version, it leaves the tap as it is. It signs
in with a deploy key: an SSH key that can reach that one repository and nothing else, kept in its own environment so the
signing secrets are never in the same job.

All of this exists: it was set up on 2026-12-06. Check it with the commands in step 5; steps 1 to 4 say how each part
was made, should it ever need making again.

1. **The repository.** The public repository `jaydenk/homebrew-tap` has a `main` branch holding a README (a copy of
   `Packaging/homebrew/README.md` from this repository) and the two folders `Formula/` and `Casks/`, each with a
   placeholder file because Git doesn't keep empty folders. The workflow clones `main`, so it must exist before a
   release is published. To make it again: start `bash`, run this block in one go (it works in a new scratch folder
   outside the checkout), then `exit`:

   ```sh
   cd "$(mktemp -d)"
   gh repo create jaydenk/homebrew-tap --public --description "Homebrew formula and cask for mdPreview"
   git init -b main homebrew-tap && cd homebrew-tap
   cp /path/to/md-preview/Packaging/homebrew/README.md README.md
   mkdir Formula Casks && touch Formula/.gitkeep Casks/.gitkeep
   git add . && git commit -m "Start the tap"
   git remote add origin git@github.com:jaydenk/homebrew-tap.git
   git push -u origin main
   ```

   Replace `/path/to/md-preview` with this repository's folder.

2. **The deploy key.** The tap has one deploy key, titled `mdPreview release workflow`, with write access. It is an
   ed25519 key with no passphrase (a passphrase would only be one more secret the workflow cannot type). A deploy key
   is accepted by one repository only, so it can't be reused elsewhere. To make a new one, in the same unsynced folder
   as in (a) (these are plain commands, so any shell runs them; the first fails harmlessly if the folder exists):

   ```sh
   mkdir -m 700 /tmp/mdpreview-secrets
   ssh-keygen -t ed25519 -N '' -C "mdPreview release workflow" -f /tmp/mdpreview-secrets/tap-deploy-key
   gh repo deploy-key add /tmp/mdpreview-secrets/tap-deploy-key.pub --repo jaydenk/homebrew-tap --allow-write --title "mdPreview release workflow"
   ```

3. **The environment.** `jaydenk/mdPreview` has an environment `tap` whose deployment branches and tags are limited to
   the tag rule `v*`: a run triggered by a published release runs from the release's tag (`refs/tags/vX.Y.Z`), so the
   rule admits it and nothing else. (Settings ▸ Environments ▸ New environment makes one; choose selected branches and
   tags under Deployment branches and tags and add the tag rule.) The rule hasn't been seen to admit a real run yet; if
   the first publish's tap run is refused by the environment, it is the first thing to check.

4. **The secret.** The environment `tap` holds the deploy key's private half as `TAP_DEPLOY_KEY`, and the key files were
   deleted afterwards: the secret is the only copy, and a lost key is replaced as below, not recovered. To set it from a
   new key, either of these works. The first reads the file straight into the secret, so the key passes through no
   clipboard:

   ```sh
   gh secret set TAP_DEPLOY_KEY --env tap --repo jaydenk/mdPreview < /tmp/mdpreview-secrets/tap-deploy-key
   ```

   Or put it on the clipboard with `pbcopy < /tmp/mdpreview-secrets/tap-deploy-key` and paste it into the secret
   (Settings ▸ Environments ▸ `tap` ▸ the secret, or Add environment secret). Either way the key's own trailing line
   break is kept, which is harmless: the workflow adds one anyway. Then do (e) to delete the key files.

5. **Check.**

   ```sh
   gh repo view jaydenk/homebrew-tap --json visibility,defaultBranchRef --jq '.visibility, .defaultBranchRef.name'
   gh api repos/jaydenk/homebrew-tap/keys --jq '.[] | {title, read_only}'
   gh api repos/jaydenk/mdPreview/environments/tap/deployment-branch-policies --jq '.branch_policies[] | {name,type}'
   gh secret list --env tap --repo jaydenk/mdPreview
   ```

   These must show `PUBLIC` and `main`; one line, `{"read_only":false,"title":"mdPreview release workflow"}`; one
   line, `{"name":"v*","type":"tag"}`; and `TAP_DEPLOY_KEY`. Nothing here proves the key can push: only a published
   release does that (see "What a dry run cannot prove").

To replace the key (it leaked, or you want a new one), delete the old one from the tap's Settings ▸ Deploy keys, then do
steps 2, 4 and 5 with a new key (`gh secret set` replaces the secret's value; on GitHub, edit the existing secret rather
than adding a new one), and do (e).

### e. Clean up

1. Delete the secrets folder, which holds `DeveloperID.p12` and the tap's deploy key:

   ```sh
   rm -rf /tmp/mdpreview-secrets
   ls /tmp/mdpreview-secrets
   ```

   The second command must say `No such file or directory`. (`rm` deletes outright; nothing goes to the Trash.) If you
   saved either file anywhere else, delete it there too, and empty the Trash if you deleted it in Finder. Then clear the
   clipboard (copy any harmless text). The certificate and its private key stay in your login keychain, which is what
   desk runs use.
2. Keep the `.p12` password and the app-specific password in your password manager, so a lost secret can be replaced
   without issuing a new certificate. Apple can't show an app-specific password again, but a new one can be made at
   any time.
3. Run `security find-identity -v -p codesigning` and confirm the Developer ID identity is still listed, once, and
   `xcrun notarytool history --keychain-profile mdpreview-notary` lists your past submissions (or none) without an
   error.

### f. Sparkle's update key (once)

Check for Updates… installs an update only if it is signed with Sparkle's EdDSA update key and the app carries the
matching public key. The key pair is made once, on this Mac, with Sparkle's own `generate_keys`. A checkout whose
`App/Info.plist` holds a placeholder instead of a key (as the repository did until the key was added) builds an app
that greys out Check for Updates… and sends nothing, and both `Scripts/release.sh` and the Release workflow refuse to
cut a release from it, naming this step.

**mdPreview has its own key, under its own keychain account.** Sparkle's tools keep one key per account in the login
keychain and use the account `ed25519` unless told otherwise; on this Mac that default key belongs to another app. So
mdPreview's key is made and read with `--account mdpreview` (both `generate_keys` and `sign_update` take it), and
neither app's key can sign the other's updates. Every command below names the account; `Scripts/release.sh` names it
too when it signs at a desk (`UPDATE_KEY_ACCOUNT`). Leave `--account mdpreview` out and the tools silently use the
other app's key. This was done on 10 December 2026; the steps are kept for setting up afresh.

**The key is for good.** Every installed copy of the app checks updates against the public key it was built with, so
keep the private key safe from the start. Sparkle accepts a change of key in the update itself through its rotation
fallback: an update signed with the same Apple Developer ID team (which the release's notarised DMG is) that carries a
new public key (Sparkle 2.10.1's `Sparkle/SUUpdateValidator.m`; Sparkle's documentation, "EdDSA (ed25519) signatures").
The feed has no such fallback. The app requires a signed feed (`SURequireSignedFeed`), and a copy refuses a feed that
does not verify with the key it holds; only once 20 days (1,728,000 seconds) have passed since that copy first failed
to verify one does Sparkle read it anyway, and then it never installs from it by itself
(`Sparkle/SUAppcastDriver.m`, `DEFAULT_APPCAST_FAILURE_EXPIRATION_INTERVAL`, at the commit `App/project.yml` pins). So:

- with the old private key still in hand, a change of key reaches every copy at once, provided the release that
  carries the new key has its feed signed with the old key (see "If a secret leaks", Sparkle's update key);
- with the old key lost, every reader who checks sees "The update feed is improperly signed" for up to 20 days from
  their copy's first failed check, after which Sparkle offers the update; until then they can download the app by hand.

Lose the update key and the Developer ID team together and no installed copy can ever be updated again: everyone would
have to download the app by hand. So keep two copies: the login keychain's, where `generate_keys` puts it, and one in
your password manager.

1. Download Sparkle 2.10.1's distribution into a scratch folder outside the checkout, and check it against the SHA-256
   GitHub publishes for it (`gh api repos/sparkle-project/Sparkle/releases/tags/2.10.1`). (The app and the pipeline
   don't use this download: `App/project.yml` pins Sparkle to the commit the 2.10.1 tag points at, and
   `Scripts/release.sh` signs with the `sign_update` that comes with that package. This copy is only for
   `generate_keys`.)

   ```sh
   mkdir -m 700 /tmp/mdpreview-sparkle
   curl -fsSL -o /tmp/mdpreview-sparkle/Sparkle-2.10.1.tar.xz https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-2.10.1.tar.xz
   shasum -a 256 /tmp/mdpreview-sparkle/Sparkle-2.10.1.tar.xz
   ```

   The last command must print `1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27`. If it prints
   anything else, stop and delete the folder. Then unpack it:

   ```sh
   tar -xf /tmp/mdpreview-sparkle/Sparkle-2.10.1.tar.xz -C /tmp/mdpreview-sparkle
   ```

2. Make the key pair. `generate_keys` saves the private key in your login keychain (as "Private key for signing Sparkle
   updates", account `mdpreview`) and prints the public key, a line of 44 characters ending in `=`. Run it once: run
   again, it reports the key it already has rather than making another, and `generate_keys --account mdpreview -p`
   prints the public key at any time.

   ```sh
   /tmp/mdpreview-sparkle/bin/generate_keys --account mdpreview
   ```

3. Put the public key into `App/Info.plist` in place of the placeholder (the public key is not a secret). Run this with
   the printed key in place of `PUBLIC_KEY`; it changes that one line (`plutil` would re-sort the whole file):

   ```sh
   sed -i '' 's|NO KEY YET:[^<]*|PUBLIC_KEY|' App/Info.plist
   ```

   Then `git diff App/Info.plist` must show exactly one line changed, and `swift test --filter infoPlistHasTheSparkleKeys`
   must pass (it fails on a key that is not 32 bytes of base64, such as one pasted a character short). Commit it on a
   branch and merge it to `main` through a pull request, as for any change.

4. Export the private key into the unsynced secrets folder of (a), set the secret straight from the file (so the key
   passes through no command line), and copy it into your password manager as the backup:

   ```sh
   mkdir -m 700 /tmp/mdpreview-secrets
   /tmp/mdpreview-sparkle/bin/generate_keys --account mdpreview -x /tmp/mdpreview-secrets/sparkle-key
   gh secret set SPARKLE_ED_PRIVATE_KEY --env release --repo jaydenk/mdPreview < /tmp/mdpreview-secrets/sparkle-key
   pbcopy < /tmp/mdpreview-secrets/sparkle-key
   ```

   (The first command fails harmlessly if the folder exists; if it is new, check `tmutil isexcluded` as in (a).) Paste
   the clipboard into a new secure note in your password manager titled "mdPreview Sparkle update key", then copy any
   harmless text to clear the clipboard. `gh secret list --env release --repo jaydenk/mdPreview` must now list six
   names.

5. Delete the exported file and the scratch folder:

   ```sh
   rm -rf /tmp/mdpreview-secrets /tmp/mdpreview-sparkle
   ```

   The key stays in your login keychain, which desk runs of `Scripts/release.sh` use: with no `SPARKLE_ED_PRIVATE_KEY`
   set, `sign_update --account mdpreview` reads it from there, and macOS may ask once whether `sign_update` may use it (choose Always Allow).

6. Run a dry run ("A dry run"): it is the first run that signs an update with the secret, and its signing report must
   show "DMG: Sparkle signature verifies with the app's SUPublicEDKey". A dry run runs only from `main`, and it is
   refused, like a release, until `main` has the public key in `App/Info.plist`. So the order is: steps 1 to 5 here
   (the public key merged to `main` in step 3), then the dry run, then "Before 0.2.0 only: prove the update path" in
   [docs/release-checklist.md](release-checklist.md) on the commit to be tagged, and only then the tag.

To put the key on another Mac, or back after the login keychain is lost: do step 1, put the password manager's copy in a
file in the unsynced folder (`mkdir -m 700 /tmp/mdpreview-secrets`, copy the note, then
`pbpaste > /tmp/mdpreview-secrets/sparkle-key`), run
`/tmp/mdpreview-sparkle/bin/generate_keys --account mdpreview -f /tmp/mdpreview-secrets/sparkle-key`, and delete both
folders as in step 5. `/tmp/mdpreview-sparkle/bin/generate_keys --account mdpreview -p` must then print the public key
that is in `App/Info.plist`.

## Cutting a release

1. Set `MARKETING_VERSION` in `App/project.yml` to the new version, `Arguments.version` in
   `Sources/MDPreviewTerminal/Arguments.swift` and the expectation in `ArgumentsTests.versionString` to the same, and
   raise `CURRENT_PROJECT_VERSION` by one (0.1.0's was `1`, 0.2.0's `2`, 0.2.1's is `3`): Sparkle offers an update only when its
   build is higher than the installed copy's. `Scripts/version.sh` prints the version and fails, naming the file, if
   they differ or the build is not a whole number, and `Scripts/release.sh` refuses, before building, a build that is
   not higher than the previous release tag's (the newest `v*` tag before the commit, its `App/project.yml` read with
   `git show`; with no earlier tag it says so and goes on). The man page carries no version (its `.Os` line is left blank, as
   `mandoc -T lint` asks); change its `.Dd` date only when its text changes.
2. Add a section for that version to `CHANGELOG.md`. The release notes are taken from it, and the release script
   refuses a tag with no section, an empty one, or one with sub-headings and nothing under them.
3. In the commit that will be tagged, replace `Unreleased` in that version's heading with the release date, from
   `date +%F` (for example `## [0.1.0] - 2026-12-06`). On a tag the release script refuses a heading that still says
   `Unreleased` or whose date isn't in `YYYY-MM-DD` form. The same section becomes the update's notes in Check for
   Updates…. In the same commit, update the README's availability line (under "Install", above "With Homebrew") so it
   says this version is out: while no release has been published it says the commands and downloads work only from
   then.
4. Merge these changes to `main` through a pull request.
5. From an up-to-date `main`, tag and push:

   ```sh
   git tag vX.Y.Z
   git push origin vX.Y.Z
   ```

   The tag must be `vX.Y.Z` (three numbers), match `MARKETING_VERSION` and be on `main`. The workflow refuses it
   otherwise, before it uses any secret.
6. Watch the Release workflow in the repository's Actions tab. In order, it checks the tag, installs XcodeGen, checks
   that the signing secrets work (a wrong password or a refused notary password fails the run early, and the check
   removes everything it installed), runs `Scripts/ci.sh`, installs the signing material afresh, checks the update key
   against `App/Info.plist`'s public key as soon as Sparkle's package is resolved, builds, signs and notarises the app
   and the DMG, signs the DMG for Sparkle and writes and signs `appcast.xml`, notarises the terminal tool, removes the
   signing material,
   and creates a **draft** release holding the DMG, the terminal tool's archive, a `.sha256` file for each and
   `appcast.xml`, with the changelog section as its notes. The appcast is made before the draft and uploaded with it,
   because a published release's assets can't change. Its enclosure is the DMG's address once published
   (`…/releases/download/vX.Y.Z/mdPreview-X.Y.Z.dmg`), which doesn't answer while the release is a draft. The app's feed
   is `releases/latest/download/appcast.xml`, and GitHub's latest release is "the most recent non-prerelease, non-draft
   release" (GitHub's REST documentation, "Get the latest release"), so no installed copy is offered a version before
   you publish it. Signing the update and writing the appcast are local and quick, so they have no limit of their own.
   Apple is asked three times
   (the app, the DMG, the terminal tool), and each wait is limited to 25 minutes; resolving the Swift packages (Sparkle,
   from GitHub, at the pinned commit) is limited to 10 minutes, the archive to 20, the export to 10, the wait for the
   terminal tool's ticket to 15 and the checks to 30. The whole job is limited to 175 minutes, the sum of those limits
   plus 15 for the rest, so it never stops a run before one of them can say
   what stalled. If a limit is reached the job fails with a message saying which, and re-running the job
   starts again from the beginning, submitting again.

   If the job fails in its last step, "Create the draft release", after the draft was made (an asset's upload failed,
   say), a re-run would submit three more times to Apple and then fail with "already exists". Delete the draft first,
   keeping the tag, then re-run the job:

   ```sh
   gh release delete vX.Y.Z --yes --repo jaydenk/mdPreview
   ```

   (Without `--cleanup-tag`, `gh release delete` leaves the tag alone.)
7. Before starting the checklist, open the draft's page in a private browser window (signed out of GitHub) and check
   that neither the draft nor its assets can be seen.
8. Work through [docs/release-checklist.md](release-checklist.md) on the draft's files. If every step before
   "Publish" passes, publish the draft as a **normal release**, not a pre-release: leave "Set as a pre-release"
   unticked and "Set as the latest release" ticked. Never mark an older version as the latest release once a newer one
   is published: every installed copy from 0.2.0 on reads its updates from
   `releases/latest/download/appcast.xml` (`SUFeedURL` in `App/Info.plist`), and a release without an `appcast.xml`
   (0.1.0 has none) made latest would answer that address with 404 for every copy, while an older one with an appcast
   would offer no update. The checklist's last "Publish" step checks this. The Update the
   Homebrew tap workflow skips drafts and pre-releases, so a pre-release never reaches the tap.

   **0.1.0 and 0.2.0.** 0.1.0's draft was made but never published. On 10 December 2026 the second path below was
   taken: the draft was deleted, the `v0.1.0` tag kept, and 0.2.0 is the first public release (`CHANGELOG.md` says so
   under `## [0.1.0]`). Either path kept the feed right:

   - Publish 0.1.0 first (its checklist, then Publish, as above), so it is the latest release until 0.2.0 is
     published, which then becomes the latest. Do not publish 0.1.0 after 0.2.0 is out.
   - Or delete 0.1.0's draft (`gh release delete v0.1.0 --yes --repo jaydenk/mdPreview`; the tag stays) and make 0.2.0
     the first public release. Then, in 0.2.0's dated release commit, add a line under `## [0.1.0]` in
     `CHANGELOG.md` saying that version was never published and its changes first shipped in 0.2.0. With immutable releases
   on (setup (c), step 4), publishing is final for the files: the tag can't be moved and the DMG, the archive and their
   `.sha256` files can't be changed or deleted, and deleting the release doesn't free the tag name. A mistake found
   after publishing is fixed with a new version.
9. Finish the checklist's last part, the two `brew install` commands, once the tap workflow has run (Actions ▸ Update the
   Homebrew tap; the tap then holds a commit titled `mdpreview X.Y.Z`, authored by `mdPreview release` with the
   github-actions[bot] email address `41898282+github-actions[bot]@users.noreply.github.com`).

If the draft fails the checklist, delete the draft and its tag, fix the problem, merge and tag again:

```sh
gh release delete vX.Y.Z --yes --repo jaydenk/mdPreview
git push origin :refs/tags/vX.Y.Z
git tag -d vX.Y.Z
```

If a step after publishing fails, the tap already holds the version. Fix forward with a new patch version, and if the tap's
files are wrong, revert the tap's last commit in `jaydenk/homebrew-tap`.

## A dry run

A dry run does everything a release does except create the GitHub release. It does send the app, the DMG and the terminal
tool to Apple's notary service for real, three submissions. Use it to try the pipeline before the first tag, or after
changing the workflow or a script.

1. The workflow file must be on `main` first, because GitHub lists "Run workflow" only for workflows on the default
   branch. On GitHub, go to Actions ▸ Release ▸ Run workflow, choose the `main` branch and run it.
2. When it finishes, open the run. It keeps the signing report and Apple's notary replies and logs for 7 days, in the
   `dry-run-logs` artefact (`signing-report.txt`, `notary-*.json`, and `syspolicy_check`'s full output as
   `syspolicy-*.json` and `syspolicy-*.err`). A good dry run is green, creates no release
   (`gh release list --repo jaydenk/mdPreview` shows none new), and its `signing-report.txt` holds a passing line for
   every check `Scripts/release.sh` makes: both tools' signatures, identifiers, hardened runtime and secure timestamps, no
   entitlements, arm64 only, versions, the app's notices, both stapled tickets, `source=Notarized Developer ID` for the
   DMG, the app inside it and the extracted terminal tool, `syspolicy_check` on the stapled app and on the DMG, and the
   archive's contents. On GitHub's runner the DMG's `syspolicy_check` passes by way of a control image ("syspolicy_check
   and XProtect" below), so the report says the DMG's check was not a test of the release; that is expected there.
3. It never keeps the DMG or the archive. The repository is public, and any signed-in GitHub user can download a
   workflow artefact, which would put a notarised build out before it passed its checklist.

A dry run can only run from `main`, because the `release` environment admits only `main` and `v*` tags.

### If a dry run fails

The step that failed and its message say where to look. `release.sh` stops at the first check that fails and says which.
Failures this pipeline is built to name:

- **"Check the signing credentials" fails.** The message says which part: a secret empty or missing; a `.p12` that isn't
  valid base64; an import that failed (check `DEVELOPER_ID_P12_BASE64` and `DEVELOPER_ID_P12_PASSWORD`); Apple refusing
  the notary credentials (check `NOTARY_APPLE_ID`, `NOTARY_PASSWORD` and `NOTARY_TEAM_ID`); or "the Developer ID
  certificate isn't valid on this runner". The last can mean the runner lacks Apple's Developer ID G2 intermediate
  certificate, so the certificate doesn't chain to a trusted root; the fix is in `.github/scripts/signing-material.sh`.
  This has not been met yet and the fix has not been tried.
- **"App/Info.plist has no Sparkle public key", or "the secret SPARKLE_ED_PRIVATE_KEY is missing", or "… isn't a
  Sparkle private key".** The credentials check stops on these before anything is built. Do setup (f).
- **"the update key isn't the private half of the public key in App/Info.plist (SUPublicEDKey)", or "the update key
  that signed the DMG isn't the one App/Info.plist's SUPublicEDKey names".** The first comes straight after the Swift
  packages are resolved, before the archive and before anything goes to Apple, in a dry run as in a release: the script
  signs a small file of its own with the update key (Sparkle's `sign_update` from that package) and checks the
  signature against `App/Info.plist`'s public key. It catches, for example, the public key pasted into the secret,
  which has the private key's form. Neither message shows any part of either key. The secret and the
  public key in the plist are from different pairs: `generate_keys --account mdpreview -p` on this Mac prints the public
  key of mdPreview's key in your login keychain. Set whichever half is wrong as setup (f) says; never ship until they match, or no installed copy
  could take the next update.
- **"Sparkle resolved to …, not the revision App/project.yml pins", or resolving the packages "didn't finish in 10
  minutes".** The pin in `App/project.yml` is a commit, and the run stops before anything is signed if SwiftPM resolved
  anything else (or couldn't reach GitHub). Don't change the pin to make the run pass: find out why the package moved.
  Moving to a new Sparkle is a change of its own, with the new tag's commit checked as the comment in
  `App/project.yml` says.
- **"CURRENT_PROJECT_VERSION is N, not higher than vX.Y.Z's N".** Raise the build by one ("Cutting a release",
  step 1).
- **The archive "didn't finish in 20 minutes".** On a runner nobody can answer a prompt, so the signing key's access list
  may be blocking `codesign`. Fix it in `signing-material.sh`'s `security import`.
- **Notarising a file "didn't finish within the time limit".** Apple may still be processing it. `xcrun notarytool
  history --keychain-profile mdpreview-notary` on this Mac lists it. Run again.
- **A submission is "not notarised".** The message lists Apple's issues, and the full log is in `notary-log-app.json`,
  `notary-log-dmg.json` or `notary-log-tool.json` in the `dry-run-logs` artefact.
- **"Gatekeeper doesn't accept … as notarised Developer ID".** First read the report's section "Gatekeeper on this
  machine", which records `spctl --status` before the final checks. If it says `assessments disabled`, Gatekeeper is
  off on the runner and none of the three Gatekeeper checks (the DMG, the app in the DMG, the extracted terminal tool)
  can pass there, whatever Apple said: the run stops at the first, the DMG, and the other two are never reached. See
  "What a dry run cannot prove" below for what to do. If assessments are enabled, see that section for the terminal
  tool; for the DMG or the app, the report's `spctl` output says what Gatekeeper said.
- **"syspolicy_check distribution found a problem with the stapled app" or "… with the DMG".** The report shows each
  finding, and the tool's own JSON and messages in full; they are also kept as `syspolicy-app.json` and
  `syspolicy-app.err`, or `syspolicy-dmg.json` and `syspolicy-dmg.err` (and `syspolicy-control.*` if a control image was
  checked), in the `dry-run-logs` artefact. The app's check fails on any finding above Warning. For the DMG, see
  "syspolicy_check and XProtect" below for the one finding that is checked against a control image, and what fails.
- **The DMG can't be made or attached.** `Scripts/make-dmg.sh` stops with "still attached" or "still holds the lock" if
  the new image isn't free when it is made (its messages, and `diskutil image create`'s own, are in the signing report
  under "DMG: created"), and the final checks stop with "couldn't attach … read-only:" followed by
  `diskutil image attach`'s own message, which is also in the signing report. Either way the script has already
  detached its own image (only that one), so nothing is left attached. If even that fails, it says so ("couldn't
  detach … left in place, still attached"): `make-dmg.sh` then keeps the image file, so the attachment can be found
  by its path, and `diskutil eject` on the device `hdiutil info` lists for that path releases it. Don't just run the
  job again: on a tag that means three more
  notary submissions. Read the message, and try the soak test on this Mac ("The disk image soak test") to see
  whether it happens here too.

Change the pipeline through a pull request, as for any change, then run the dry run again.

### syspolicy_check and XProtect

`syspolicy_check distribution` runs on a file the checks macOS makes before it lets the file run: Gatekeeper, XProtect
(Apple's malware scan) and more. `Scripts/release.sh` runs it twice, and reads its JSON, never its exit status.

- **On the stapled app**, straight after stapling and before the DMG is made, so a problem stops the run before the
  DMG's notary submission. Any finding above Warning fails it, `Internal Xprotect Error` included. The DMG holds a copy
  of this same app, and the app in the DMG is checked again in the final checks by `codesign`, `spctl` and `stapler`.
- **On the DMG**, in the final checks. Any finding above Warning fails it, with one exception, explained below.

What was seen on 8 December 2026. The dry run 47984039235 failed only at the DMG's `syspolicy_check`, on the finding
`Fatal: Internal Xprotect Error`; every other check passed. On GitHub's hosted runner (image `xcode-27-arm64`
20261123, macOS 27.0.1, a virtual Mac with system integrity protection off, XProtect 5287) the tool gives that finding
for every disk image: other vendors' Developer ID signed, notarised and stapled DMGs that Gatekeeper accepts (Chrome's,
Raycast's) get it as their only finding, and so does an ad hoc DMG made on the runner. The runner's log shows XProtect
failing on the disk-image type before it reads any content ("Expected assessment class 0 but got 2", "Failed to create
a gatekeeper assessment"). On the same runner, notarised, stapled apps (Firefox, Chrome) get no findings and XProtect
really scans them. On this Mac (macOS 27.2.1, XProtect 5377, system integrity protection on) the same check on the
release's DMG gives no findings. The tool's own advice for `Internal Xprotect Error` is to take a sysdiagnose and file
a Feedback: it means the tool failed, not that it found malware (that finding is `Known Malware`).

How the script now behaves. When the DMG's only findings above Warning are `Fatal: Internal Xprotect Error` (matched on
`SyspolicyCheckShortError` in the JSON), it makes a small throwaway disk image on the spot, with `Scripts/make-dmg.sh`
from a scratch folder holding one text file, signs it ad hoc and runs the same check on it. The image is released and
the scratch folder removed whatever happens. Then:

- If the control gets `Internal Xprotect Error` too, the tool cannot assess disk images on that machine. The report, and
  the run's standard error, say: "XProtect cannot assess disk images on this machine: a throwaway disk image made on the
  spot gets the same "Internal Xprotect Error", so the DMG's syspolicy_check was not a test of the release.
  syspolicy_check on the stapled app (above) and the desk check in docs/release-checklist.md cover it." The run carries
  on. Above that line the report shows the DMG's findings and the control's, and both JSON files.
- In every other case the check fails as before: any other finding above Warning on the DMG, alone or beside the
  internal error (no control is made then); a control that gets no findings, or other findings without the internal
  error; a control that can't be made; output from either that isn't JSON.

Because the runner cannot check the DMG itself, the [release checklist](release-checklist.md) has a step before
publishing: download the draft's DMG and run `syspolicy_check distribution` on it on this Mac, expecting no findings.

Every run of the tool keeps its JSON and its standard error in `build/release`: `syspolicy-app.json` and
`syspolicy-app.err`, `syspolicy-dmg.json` and `syspolicy-dmg.err`, and, when a control was needed,
`syspolicy-control.json` and `syspolicy-control.err`. The report holds their contents too.

### What a dry run cannot prove

A dry run runs from `main`, never from a tag, and the tap workflow runs only when a release is published, so these run
for real for the first time at the first tag or publish:

- the workflow's check that the tag is `vX.Y.Z` and on `main`'s history (`.github/scripts/check-release-ref.sh`, which
  `Scripts/test-release.sh` tries against a throwaway repository);
- `TAG_VERSION` matching `MARKETING_VERSION`, and the changelog heading's date (both tried on canned input by
  `Scripts/test-release.sh`);
- `gh release create --draft --verify-tag`;
- that the draft's assets can't be seen by someone signed out: check in a private browser window before starting the
  checklist (Cutting a release, step 7);
- the tap workflow: the files it writes are checked by `Scripts/test-release.sh` and, on request, by Homebrew itself (see
  "Running it at a desk"), but the `tap` environment, the deploy key's write access and the push are first used when the
  first release is published;
- `brew install` of the published formula and cask: the last part of the checklist;
- the feed: `releases/latest/download/appcast.xml` and the DMG address inside it answer only once a release is
  published, and an installed copy updating from them is the checklist's "Check for Updates" part (before publishing,
  the checklist checks the draft's appcast against the draft's DMG instead).

The terminal tool's last check waits. A bare executable has nowhere to carry a stapled ticket, so macOS answers from
Apple's records, and those records lag behind the notary service: on the first notarised run (8 December 2026) the tool
was `Accepted`, yet `spctl` and `codesign` both called it un-notarised for about four minutes, then both passed with
nothing changed. So `tool_is_notarised` in `Scripts/release.sh` asks `codesign --check-notarization` every 15 seconds
for up to 15 minutes, and only then asks Gatekeeper (`spctl -a -t install`), whose answer is the verdict. If the wait
runs out, the report says so and shows codesign's message; `notary-log-tool.json` shows whether Apple accepted the
submission. A run that fails here has used its three submissions, so check Apple's
[system status](https://developer.apple.com/system-status/) before running again.

Gatekeeper's assessments were enabled on the hosted runner for the dry run 47991526053 (8 December 2026): all three
Gatekeeper checks passed there. A later runner image could turn them off. `Scripts/release.sh` records `spctl --status`
in the signing report (the section "Gatekeeper on this machine") before the final checks, so every run shows it. If it
says `assessments disabled`, the dry run fails at "Gatekeeper doesn't accept the DMG as notarised
Developer ID", and the app and tool checks would fail the same way for the same reason. The notarisation itself is not
in doubt if the notary logs say `Accepted` and the stapled tickets validated (both come earlier in the report). Don't
remove or weaken the checks to get a run through: a release is only cut when all of them pass. A desk run of the same
commit ("Running it at a desk") shows whether the files pass on a Mac with Gatekeeper on; then change how the workflow
makes these checks through a pull request with its own test.

## Running it at a desk

`Scripts/release.sh` is the script the workflow runs, and it works on this Mac too. It finds the Developer ID identity in
your keychain and signs in to the notary service through the `mdpreview-notary` keychain profile that setup (b), step 4,
stored in your login keychain, and signs the update for Sparkle with the key setup (f) left there. It needs no exported
secret and takes no argument. It refuses to start while `App/Info.plist` holds no Sparkle public key. It needs Xcode 27 and XcodeGen
(`brew install xcodegen`).

1. In the repository, with a clean working tree (no changes and no untracked files, which it lists if it refuses),
   run:

   ```sh
   Scripts/release.sh
   ```

2. Optional settings, as environment variables:

   | Variable | Effect |
   | --- | --- |
   | `TAG_VERSION` | For example `env TAG_VERSION=0.1.0 Scripts/release.sh` (the `env` keeps fish happy). The script refuses to run unless it equals `MARKETING_VERSION` and `CHANGELOG.md`'s heading for it carries the release date. The workflow sets it from the tag. |
   | `NOTARY_PROFILE` | The keychain profile's name (default `mdpreview-notary`). |
   | `NOTARY_KEYCHAIN` | The path of a keychain file holding that profile (unset means your default keychains). The workflow uses it for its temporary keychain. A desk run needs neither. |
   | `RELEASE_SKIP_NOTARY` | `1` skips notarisation (below), for example `env RELEASE_SKIP_NOTARY=1 Scripts/release.sh`. |
   | `SPARKLE_ED_PRIVATE_KEY` | Sparkle's update key; the workflow sets it from the secret. Leave it unset at a desk, where `sign_update --account mdpreview` uses the login keychain's key. |

3. It writes, in `build/release/`, `mdPreview-<version>.dmg` and `mdpreview-<version>-macos-arm64.tar.gz`, each with its
   `.sha256` file, `notes.md` (the version's changelog section, both checksums and the two Homebrew commands) and
   `appcast.xml` (Sparkle's signed feed offering the DMG). It
   prints the two artefacts' absolute paths, one per line, and nothing else on standard output. Everything else goes to
   standard error. Beside them stay `signing-report.txt` (the output of every check), `notary-*.json` (Apple's reply and
   log for each submission, kept whatever the verdict), `syspolicy-*.json` and `syspolicy-*.err` (`syspolicy_check`'s
   full output for each file it checked) and the archive, export and build logs.
4. The files with release names are built and checked in `build/release/work` and moved up only when every check has
   passed, so a run that stops leaves none of them. The script empties `build/release` at the start. It stops with a
   message at the first check that fails.
5. Every release is a clean build with its own derived data under `build/release`, so it takes longer than an incremental
   one. If the archive hasn't finished after 20 minutes, the script stops: a keychain prompt may be waiting for you to
   let `codesign` use the Developer ID key. Choose Always Allow, then run the script again from the start (a signature
   answered that late fails anyway). Each of the three notary waits is limited to 25 minutes.
6. To try the build without uploading anything to Apple, set `RELEASE_SKIP_NOTARY=1`. The script then skips the notary
   profile check, sends nothing to Apple, staples nothing, and skips the checks that need a notarised file (Gatekeeper's
   source, the tickets, `syspolicy_check`). The two artefacts and the notes carry `-unnotarised` in their names
   (`mdPreview-<version>-unnotarised.dmg`, `mdpreview-<version>-macos-arm64-unnotarised.tar.gz`,
   `notes-unnotarised.md`, `appcast-unnotarised.xml`), and `notes-unnotarised.md` begins by saying it isn't a release.
   The script refuses
   `RELEASE_SKIP_NOTARY=1` when `CI` or `GITHUB_ACTIONS` is set: it is for a desk only.

### Trying the tap's files with Homebrew

`Scripts/test-release.sh` is fast and runs the shell tests on canned input. One more test is opt in, because it uses this
Mac's Homebrew: it installs the formula from a temporary tap, with the unnotarised artefacts above served from a
temporary folder under their real names, and checks the cask with `brew style`, `brew audit` and `brew fetch` only (it
installs no cask). For 0.2.0 and later it also checks that the formula put the man page and the three shell
completions in Homebrew's prefix.

```sh
env RELEASE_SKIP_NOTARY=1 Scripts/release.sh
env MDP_TEST_BREW=1 Scripts/test-release.sh
```

The second command changes Homebrew only by the tap `mdpreview-test/tmp`, the trust Homebrew asks for in it, the
formula installed from it, their cache entries and developer mode, and puts all of those back when it ends. It stops
without changing anything if that tap, an installed `mdpreview` formula or `$(brew --prefix)/bin/mdpreview` already
exists. `brew style` installs Homebrew's own style gems the first time, which it doesn't undo.

### The disk image soak test

The DMG is made with `diskutil image create from` and attached for its checks with `diskutil image attach` (`hdiutil`'s
`create`, `attach` and `detach` are deprecated on macOS 27). Both are found and detached by device, and
`Scripts/make-dmg.sh` returns only once the new image is no longer attached and nothing holds its lock: `hdiutil create`
was seen to leave the image attached now and then, which made the next attach fail. One opt-in test repeats the whole
cycle (make the image, attach it, check it, detach it) and fails if any cycle fails or leaves an image attached:

```sh
env MDP_TEST_DMG_SOAK=200 Scripts/test-release.sh
```

It takes some minutes, and counts and detaches only its own images, never the Mac's own (a Simulator runtime, a cryptex)
or anyone else's. Its summary line gives the number of failures, the images a cycle left attached, and the images found
attached again once all the cycles were done; any of the three fails it.

## Renewing

The Developer ID Application certificate lasts five years. A new one signs apps with the same team, so users see no
difference, but there are things only you can do, in this order:

1. Before the certificate expires, issue a new one. On this Mac, open Keychain Access and choose Keychain Access ▸
   Certificate Assistant ▸ Request a Certificate from a Certificate Authority. Enter your email address and a common
   name, leave the CA email blank, choose "Saved to disk" and save the request file. This also creates the private key in
   your login keychain, so do the rest of this on the same Mac.
2. Sign in at developer.apple.com and go to Certificates, Identifiers & Profiles ▸ Certificates ▸ +. Choose the Developer
   ID Application type, using the G2 Sub-CA option, upload the request file, and download the `.cer` file. Open it
   (double-click) so it is added to your login keychain.
3. Run `security find-identity -v -p codesigning`. It now lists two Developer ID Application identities for the team, and
   `Scripts/release.sh` refuses to run on this Mac while it does (with two, which one signs would be a guess). Export the
   new one as in (a), choosing the new certificate. Once the new certificate has passed a dry run, delete the old
   certificate and its key from the login keychain in Keychain Access, so one is left.
4. Replace the secrets `DEVELOPER_ID_P12_BASE64` and `DEVELOPER_ID_P12_PASSWORD` in the `release` environment, then do
   (e) again.
5. Run a dry run to prove the new certificate works before the next tag.

An expired certificate drops out of `security find-identity -v` by itself, so a second one is only a problem while both
are valid.

Sparkle's update key does not expire and is not renewed. A new Developer ID certificate for the same team changes
nothing for Sparkle, which checks the update key and that the update's code signature is the same team's.

## If a key leaks

Act on the part that leaked, then replace its secrets. Don't wait to find out whether it was used.

- **The certificate or its `.p12` (or the `.p12` password together with the file):** at developer.apple.com, go to
  Certificates ▸ the Developer ID Application certificate ▸ Revoke. Then issue a new certificate as in "Renewing", do (a)
  and (c) again, then (e), and run a dry run.
- **Only the `.p12` password:** a password alone opens nothing without the file, but treat it as spent. Export the same
  certificate again with a new password as in (a), replace both `DEVELOPER_ID_P12_BASE64` and `DEVELOPER_ID_P12_PASSWORD`
  (the file's contents change with the password), do (e), and run a dry run. The certificate itself needn't be revoked
  unless the file leaked too.
- **The Apple ID itself (its password, or the account is compromised):** change the Apple ID's password at
  https://account.apple.com, which revokes every app-specific password, and check the account's sign-in activity and
  trusted devices. Then replace `NOTARY_PASSWORD` as in the next item. Check Certificates at developer.apple.com for any
  you didn't make (revoke them), tell Apple Developer support if the team's membership may have been touched, and treat
  the Developer ID certificate as leaked if you can't rule that out.
- **The notary app-specific password (or it has stopped working):** at https://account.apple.com, go to Sign-In and
  Security ▸ App-Specific Passwords and revoke `mdpreview-notary`. Then create a new one as in (b), replace
  `NOTARY_PASSWORD` in the `release` environment, run the `store-credentials` command from (b), step 4, again on this
  Mac, and run a dry run. Changing the Apple ID's main password revokes every app-specific password, so the same steps
  apply after that. This is also what to do if `NOTARY_PASSWORD` ever shows in a log (the runner masks it, but a copy
  elsewhere isn't masked) or if you doubt the single command line the runner uses (see "How secrets are handled"): the
  password can do nothing but notarise, so revoking it ends the exposure.
- **The tap's deploy key (`TAP_DEPLOY_KEY`):** the key can push to the tap, and what is in the tap is what users install.
  Delete the key from `jaydenk/homebrew-tap` (Settings ▸ Deploy keys), look through the tap's commits for any you don't
  recognise, revert any you find, then make and add a new key and replace the secret as in the end of (d). Every genuine
  commit is titled `mdpreview X.Y.Z` and authored by `mdPreview release` with the github-actions[bot] email address
  (`41898282+github-actions[bot]@users.noreply.github.com`); check the author as well as the title. Both are set by
  the workflow, and anyone holding the key could copy them, so a commit you can't match to a published release is
  suspect even when they look right.
- **Sparkle's update key (`SPARKLE_ED_PRIVATE_KEY`, or a copy of it):** whoever has it can sign an update that every
  installed copy accepts. Sparkle 2.10.1 (`Sparkle/SUUpdateValidator.m`) installs an update whose EdDSA signature
  verifies *or* whose Apple code signature is the same Developer ID team's (the either-or that allows changing the
  key), so the key alone is enough, without the certificate, for anyone who can also put a feed in front of installed
  copies. What stands in their way is the feed: copies read the latest published release's `appcast.xml`, and
  published releases are immutable, so a published feed can't be swapped; someone who can publish a release on
  `jaydenk/mdPreview`, or who controls a reader's network so that a forged feed is served for github.com, could. So act
  at once, and keep the old key until the new one has shipped: its feed must be signed with the old key.
  1. Keep the password manager's copy of the old key (do not delete it yet). In Keychain Access, delete the old key from
     the login keychain (the item "Private key for signing Sparkle updates" whose account is `mdpreview`, not another
     app's; `generate_keys` keeps one key per account and would otherwise report the old one), then do (f) again from step 1: a new public key in `App/Info.plist`, the new private
     key in `SPARKLE_ED_PRIVATE_KEY` and in your password manager, beside the old copy.
  2. Cut a release. The workflow signs its DMG and its `appcast.xml` with the new key. Installed copies still hold the
     old public key: they accept the DMG through Sparkle's rotation fallback (it is signed with the same Developer ID
     team, and Sparkle allows either the update key or the code signing to change in one update, never both), but
     they would refuse a feed signed with the new key for 20 days ("The key is for good" in (f)).
  3. So before publishing, sign the draft's feed again with the old key. Put the old key in a file in the unsynced
     secrets folder (`mkdir -m 700 /tmp/mdpreview-secrets`, copy the old key's note, then
     `pbpaste > /tmp/mdpreview-secrets/old-sparkle-key`). Step 5 of (f) deleted Sparkle's tools, so download and check them
     again exactly as in (f) step 1. Then, in a scratch folder, run:

     ```sh
     gh release download vX.Y.Z --pattern appcast.xml --repo jaydenk/mdPreview
     /tmp/mdpreview-sparkle/bin/sign_update --ed-key-file /tmp/mdpreview-secrets/old-sparkle-key appcast.xml
     /tmp/mdpreview-sparkle/bin/sign_update --verify --ed-key-file /tmp/mdpreview-secrets/old-sparkle-key appcast.xml
     gh release upload vX.Y.Z appcast.xml --clobber --repo jaydenk/mdPreview
     ```

     (`sign_update` replaces the feed's signature: Sparkle's `sign_update/main.swift` signs the content without the old
     one. A draft's assets can still be replaced; a published release's can't.) The second command must
     succeed before you upload: it checks the new signature with the old key. Then delete the key file, the secrets
     folder and `/tmp/mdpreview-sparkle`, and clear the clipboard.
  4. Publish. Every installed copy reads the feed (old key), installs the update (Developer ID), and from then on holds
     the new public key; later releases are signed with the new key alone. Only then delete the old key from your
     password manager.

  With the old key lost rather than leaked, step 3 can't be done: publish anyway, and say in the release notes and on
  the project's page that Check for Updates… reports a signing error for up to 20 days, and that the new version can be
  downloaded from the releases page meanwhile.
- **The temporary keychain's password:** it is made on the runner for each run and never leaves it, so there is nothing
  to replace.

After a revocation, check the repository's Actions history for runs you don't recognise.
