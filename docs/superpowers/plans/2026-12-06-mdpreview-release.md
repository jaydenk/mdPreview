# mdPreview Release Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A tag `vX.Y.Z` on `main` makes GitHub build, sign, notarise and attach the Mac app (a DMG) and the terminal tool (an archive) to a draft GitHub release, and publishing that release updates a Homebrew tap that installs both.

**Architecture:** One script, `Scripts/release.sh`, does the whole build and takes no secret; it runs the same way on a hosted runner and at a desk. The workflow's only extra job is to put the signing material into a temporary keychain before the script and remove it after. A second, separate workflow with its own narrower secret updates the tap when a release is published, so the signing secrets and the tap's write key never meet.

**Tech Stack:** Bash, `xcodebuild`, XcodeGen 2.49.0, `codesign`, `notarytool`, `stapler`, `hdiutil`, GitHub Actions on the hosted `xcode-27` runner, `gh`, Homebrew (formula and cask in a tap).

**Spec:** `docs/superpowers/specs/2026-12-04-markdown-viewer-design.md` (sections 2, 9, 11, 12 item 10, 13).

**Model to follow:** the author's other project at `~/Documents/Development/restorey` has a working pipeline of this shape (`scripts/release.sh`, `scripts/make-dmg.sh`, `scripts/test-release.sh`, `.github/workflows/release.yml`, `.github/scripts/signing-material.sh`, `.github/scripts/check-release-ref.sh`, `.github/actions/setup-tools`, `docs/releasing.md`, `docs/release-checklist.md`). Read those before writing the matching file here and keep their structure, refusals and comments' level of detail. mdPreview is simpler: one app, no helper, no provisioning profiles, no restricted entitlements, plus a second artefact (the terminal tool) and a tap.

## Global Constraints

- Apple Developer team `X72LEXP4DY`; signing identity `Developer ID Application: … (X72LEXP4DY)`, found in the keychain search list by team, never by a hash written in the repository.
- App bundle identifier `io.github.jaydenk.mdPreview`; terminal tool signing identifier `io.github.jaydenk.mdpreview`; DMG signing identifier `io.github.jaydenk.mdPreview.dmg`.
- Apple silicon only (`arm64`): macOS 27 does not run on Intel. Deployment target macOS 27.0. Xcode 27, Swift 6 language mode, no warnings.
- Hardened runtime on for the app and the terminal tool; secure timestamps on every signature; no entitlements on either.
- One version for both tools. `MARKETING_VERSION` in `App/project.yml` is the source; `Arguments.version` in `Sources/MDPreviewTerminal/Arguments.swift` and `CFBundleShortVersionString` in `App/Info.plist` must equal it, and a check fails the build when they differ. First release: `0.1.0`.
- Release artefacts, all in `build/release/`: `mdPreview-<version>.dmg`, `mdpreview-<version>-macos-arm64.tar.gz`, a `.sha256` file beside each, and `notes.md`.
- No secret is ever a command-line argument, an echoed value or a file inside the checkout. `Scripts/release.sh` takes none: it reaches the notary service through a `notarytool` keychain profile (default name `mdpreview-notary`).
- Workflows run on `runs-on: xcode-27` (GitHub-hosted). Every third-party action is pinned to a full commit SHA with the version in a comment. Tools the runner lacks are downloaded from their release page and checked against a SHA-256 written in the repository.
- Signing secrets live in the GitHub environment `release`, which admits only `main` and `v*` tags: `DEVELOPER_ID_P12_BASE64`, `DEVELOPER_ID_P12_PASSWORD`, `NOTARY_APPLE_ID`, `NOTARY_PASSWORD`, `NOTARY_TEAM_ID`. The tap's deploy key lives in a separate environment `tap`: `TAP_DEPLOY_KEY`.
- A tag produces a **draft** release. A person publishes it after the checklist. The tap changes only when a release is published.
- The tap is the public repository `jaydenk/homebrew-tap`: formula `mdpreview` (terminal tool, ready-built) and cask `mdpreview-app` (the Mac app). Both require macOS 27 (`:golden_gate` in Homebrew) and Apple silicon.
- No auto-updater, no telemetry, nothing sent anywhere by the tools themselves.
- Display text and documentation in Australian English. Shell scripts are Bash with `set -euo pipefail`, pass `shellcheck` if it is installed, and print progress to standard error.
- Commits carry no co-author lines and no session links. `TODO.md` is never added.

## Review Focus

1. **A tag that is not on `main`, or does not match the version** → the workflow refuses before any secret is read; test in Task 5 (`check-release-ref.sh` with canned refs).
2. **A notary submission that is rejected or never finishes** → the script fails with Apple's log saved and a time limit, never a hang or a "success" with an unnotarised file; test in Task 4 (canned notary output through `Scripts/test-release.sh`).
3. **A release built from a dirty tree, or with the changelog section missing, empty or still "Unreleased"** → refused before anything is built; test in Task 2 and Task 3.
4. **The signing material left behind on a failed or cancelled run** → the temporary keychain and the notary profile are removed in an `if: always()` step; test in Task 5 (`signing-material.sh install` then `remove` on a desk with a throwaway self-signed certificate, asserting the search list is restored).
5. **A Homebrew file generated with the wrong checksum or version** → `brew` refuses the download; test in Task 6 (generate from canned values, then `brew style` and `brew audit --strict` on the result, and an install from a local file URL).

---

### Task 1: Continuous integration

**Files:**
- Create: `.github/workflows/ci.yml`, `.github/actions/setup-tools/action.yml`, `Scripts/ci.sh`
- Modify: `README.md` (how the checks run)

**Interfaces:**
- Produces: `Scripts/ci.sh` (no arguments; exits non-zero on any failure); the composite action `./.github/actions/setup-tools` (selects Xcode 27, puts the pinned XcodeGen on `PATH`), used again by Task 5.

- [ ] **Step 1:** Write `Scripts/ci.sh`: `swift build -c release` failing on any warning in this package's own sources, `swift test`, `Scripts/build-app.sh release`, then `Scripts/smoke-app.sh`. Each stage prints a `==>` line first.
- [ ] **Step 2:** Run `Scripts/ci.sh` on this Mac. Expected: all stages pass.
- [ ] **Step 3:** Write the `setup-tools` action: select the newest `/Applications/Xcode_27*.app` on the runner; download XcodeGen 2.49.0's `xcodegen.zip` from its GitHub release into `$RUNNER_TEMP`, check it against the SHA-256 GitHub publishes for that asset (`gh api repos/yonaskolb/XcodeGen/releases/tags/2.49.0`), and add it to `GITHUB_PATH`.
- [ ] **Step 4:** Write `ci.yml`: on `push` and `pull_request`; one job on `xcode-27`, `timeout-minutes: 30`, `permissions: contents: read`; steps: checkout (pinned), `setup-tools`, `Scripts/ci.sh`.
- [ ] **Step 5:** Push the branch and watch the run with `gh run watch`. Expected: green. If the smoke test cannot open a window on the hosted runner, find out why from its report before changing anything; if a hosted runner truly has no window server session, make `ci.sh` skip only that stage when `GITHUB_ACTIONS` is set and say so in the script and the README. The terminal tool's timing tests are known to fail under load (`TODO.md`); if one fails here, fix that test's cause, do not add a blanket retry.
- [ ] **Step 6:** README: a "Checks" paragraph (what `Scripts/ci.sh` runs, that GitHub runs it on every push). Commit: `Run the checks on every push`.

### Task 2: One version, and a changelog

**Files:**
- Create: `CHANGELOG.md`, `Scripts/version.sh`, `Scripts/changelog-section.sh`, `Scripts/test-release.sh`
- Modify: `Scripts/ci.sh`

**Interfaces:**
- Produces: `Scripts/version.sh` prints `MARKETING_VERSION` from `App/project.yml` (for example `0.1.0`) and exits 1, naming the files, if `Arguments.version` or `Info.plist`'s short version differs. `Scripts/changelog-section.sh <version> [--require-date]` prints the body of `## [<version>] - <date or Unreleased>` from `CHANGELOG.md`; exits 1 if the section is missing, empty, or has sub-headings with nothing under them; with `--require-date`, also if the heading does not end in a `YYYY-MM-DD` date. `Scripts/test-release.sh` runs every shell test in this plan and exits non-zero on the first failure.

- [ ] **Step 1:** Write the tests first in `Scripts/test-release.sh`, each against files in a temporary folder: versions equal → prints it; terminal version differs → exit 1 and both file names in the message; section present → body only, no heading; missing, empty, heading-only-subsections → exit 1; `Unreleased` with `--require-date` → exit 1; `2026-12-06` with `--require-date` → exit 0. The scripts take the repository root from an environment variable (`MDP_ROOT`, default the script's parent) so the tests can point them at the temporary folder.
- [ ] **Step 2:** Run it. Expected: fails (scripts missing).
- [ ] **Step 3:** Write the two scripts. `MARKETING_VERSION: "0.1.0"` and `CURRENT_PROJECT_VERSION: "1"` go into `App/project.yml`'s settings if absent, and `Info.plist` reads `$(MARKETING_VERSION)` and `$(CURRENT_PROJECT_VERSION)` so only the terminal tool's constant can drift.
- [ ] **Step 4:** Write `CHANGELOG.md` (Keep a Changelog layout, Australian English): `## [0.1.0] - Unreleased` describing the first release of the app and the terminal tool in a few lines each, from `README.md`.
- [ ] **Step 5:** Add `Scripts/test-release.sh` and `Scripts/version.sh` to `Scripts/ci.sh`. Run `Scripts/ci.sh`. Expected: pass. Commit: `Keep one version for both tools, and a changelog`.

### Task 3: Build and sign both tools

**Files:**
- Create: `Scripts/release.sh`
- Modify: `Scripts/test-release.sh`, `App/project.yml`, `.gitignore` (`build/`)

**Interfaces:**
- Consumes: `Scripts/version.sh`, `Scripts/changelog-section.sh`.
- Produces: `Scripts/release.sh`, a file of functions with `main "$@"` as its last line, so `test-release.sh` can source it. After this task `main` stops once both tools are signed and verified. Environment: `TAG_VERSION` (when set, refused unless equal to the version, and the changelog must carry a date), `RELEASE_SKIP_NOTARY=1` (desk only; refused when `CI` or `GITHUB_ACTIONS` is set), `NOTARY_PROFILE` (default `mdpreview-notary`), `NOTARY_KEYCHAIN`. Functions later tasks call: `step`, `die`, `developer_id_identity` (prints the identity's full name for team `X72LEXP4DY`, dies if there is not exactly one), `report <title> <command…>` (runs a check, appending its output to `build/release/signing-report.txt`). Outputs of this task: `build/release/export/mdPreview.app` and `build/release/tool/mdpreview`.

- [ ] **Step 1:** Tests first (in `test-release.sh`, sourcing `release.sh` with `main` not run): `refuse_unless_clean` dies in a temporary git repository with an untracked file and passes in a clean one; `refuse_unless_tag_matches` dies for `TAG_VERSION=0.2.0` against version `0.1.0`; `refuse_skip_notary_in_ci` dies with `RELEASE_SKIP_NOTARY=1 GITHUB_ACTIONS=true`.
- [ ] **Step 2:** Run. Expected: fail.
- [ ] **Step 3:** Write the refusals, then the app build: `xcodegen generate`, `xcodebuild archive` for scheme `mdPreview`, `ARCHS=arm64`, manual signing with the Developer ID identity, `DEVELOPMENT_TEAM=X72LEXP4DY`, `OTHER_CODE_SIGN_FLAGS=--timestamp`, hardened runtime; then `xcodebuild -exportArchive` with method `developer-id` to `build/release/export`. Give the archive a 20-minute limit and a message that names a waiting keychain prompt as the likely cause. Refuse to continue if generating the project changed a tracked file.
- [ ] **Step 4:** Write the terminal tool build: `swift build -c release --arch arm64 --product mdpreview`, copy the binary to `build/release/tool/mdpreview`, then `codesign --force --options runtime --timestamp --identifier io.github.jaydenk.mdpreview --sign "<identity>"`.
- [ ] **Step 5:** Write the checks, each through `report`: `codesign --verify --deep --strict --verbose=2` on both; the authority chain names `Developer ID Application` and team `X72LEXP4DY` on both; both have the runtime flag and a secure timestamp; neither has entitlements; `lipo -archs` is exactly `arm64` on both main executables; the app's `CFBundleShortVersionString` and `mdpreview --version` both equal the version; `Contents/Resources` holds `THIRD-PARTY-NOTICES.md`.
- [ ] **Step 6:** Run `RELEASE_SKIP_NOTARY=1 Scripts/release.sh` at this desk (the Developer ID certificate is in the login keychain; answer "Always Allow" if asked). Expected: both artefacts, every check reported as passing, nothing uploaded. Run `Scripts/test-release.sh`. Expected: pass. Commit: `Build and sign the app and the terminal tool for release`.

### Task 4: Package, notarise and verify

**Files:**
- Create: `Scripts/make-dmg.sh`
- Modify: `Scripts/release.sh`, `Scripts/test-release.sh`

**Interfaces:**
- Consumes: Task 3's outputs and functions.
- Produces: `Scripts/make-dmg.sh <app> <dmg>` (compressed read-only DMG, volume name `mdPreview`, the app and a link to `/Applications`, `hdiutil` only). `release.sh` functions: `notarise <file> <log-json>` (submits with `notarytool submit --wait` under a 25-minute limit, saves the notary log whenever the submission has an id, dies unless the status is `Accepted`), `notary_verdict <submit-output-json>` (pure: prints `accepted`, `rejected: <summary>` or `unknown`). Final outputs as in Global Constraints; `main` prints the DMG's and the archive's absolute paths on standard output, one per line, and nothing else there.

- [ ] **Step 1:** Tests first: `notary_verdict` on canned JSON for Accepted, Invalid (with an issues array) and a truncated file; a `notarise` whose `notarytool` is a stub that sleeps past a 2-second limit dies with the time-limit message and leaves no child process; `make-dmg.sh` on a dummy `.app` folder yields an image that mounts read-only and holds the app and the `Applications` link.
- [ ] **Step 2:** Run. Expected: fail.
- [ ] **Step 3:** Write the order of work in `main`: (a) refuse unless the notary profile works (`notarytool history` with the profile), unless skipping; (b) zip the app with `ditto -c -k --keepParent` as a carrier, notarise, staple the app, validate the ticket, delete the zip; (c) `make-dmg.sh`, sign the DMG with its identifier and a timestamp, notarise, staple, validate; (d) zip the terminal tool as a carrier, notarise (a bare executable cannot be stapled; say so in a comment), then make `mdpreview-<version>-macos-arm64.tar.gz` holding `mdpreview`, `LICENSE` and `THIRD-PARTY-NOTICES.md` with fixed owner, order and timestamps so the same commit gives the same archive; (e) write both `.sha256` files and `notes.md` (the changelog section, then the two checksums and the two Homebrew commands). With `RELEASE_SKIP_NOTARY=1`, skip (a), every submission and staple, and name the files `…-unnotarised…`.
- [ ] **Step 4:** Write the final checks through `report`: `spctl -a -t open --context context:primary-signature -vvv` on the DMG and `spctl -a -t exec -vvv` on the app inside the mounted DMG both say `source=Notarized Developer ID`; `syspolicy_check distribution` passes on the DMG; `stapler validate` passes on app and DMG; the terminal tool from the extracted archive passes `spctl -a -t install -vvv` or, if that assessment type does not apply to a bare executable on macOS 27, `codesign --verify --strict -R="notarized"`: try both, keep the one that distinguishes a notarised from an un-notarised binary, and record which in a comment.
- [ ] **Step 5:** Run `Scripts/test-release.sh` (pass) and `RELEASE_SKIP_NOTARY=1 Scripts/release.sh` (both `-unnotarised` files; the DMG opens in Finder and shows the app and the link). A real notarised desk run needs the author's notary profile and is part of Task 8. Commit: `Package both tools, notarise them and check the result`.

### Task 5: The release workflow

**Files:**
- Create: `.github/workflows/release.yml`, `.github/scripts/signing-material.sh`, `.github/scripts/check-release-ref.sh`
- Modify: `Scripts/test-release.sh`

**Interfaces:**
- Consumes: `setup-tools`, `Scripts/ci.sh`, `Scripts/release.sh`.
- Produces: `signing-material.sh check|install|remove` (reads the five `release` secrets from the environment only; `install` creates a temporary keychain under `$RUNNER_TEMP` with a random password, imports the `.p12` allowing only `codesign`, adds it to the search list, and stores the notary profile `mdpreview-notary` in it; `remove` deletes the keychain and restores the search list exactly; `check` is install, prove a signature and `notarytool history` work, remove). `check-release-ref.sh <ref> <sha>` exits 0 for a `refs/tags/vX.Y.Z` whose commit is an ancestor of `origin/main`, printing `TAG_VERSION=X.Y.Z`; exits 0 printing nothing for `refs/heads/main`; exits 1 for anything else.

- [ ] **Step 1:** Tests first: `check-release-ref.sh` in a temporary repository for a tag on main, a tag on a side branch, a malformed tag (`v1`, `v1.2.3-rc1`, `vfoo`) and `refs/heads/other`. `signing-material.sh install` then `remove` with a throwaway self-signed code-signing certificate made in the test and a stubbed `notarytool`: after `remove`, `security list-keychains -d user` equals what it was and the keychain file is gone; `install` with a wrong `.p12` password fails and leaves nothing behind.
- [ ] **Step 2:** Run. Expected: fail. Write both scripts. Run. Expected: pass.
- [ ] **Step 3:** Write `release.yml`. Triggers: `push` of tags `v*`, and `workflow_dispatch` (a dry run, allowed from `main` only). One job on `xcode-27`, `environment: release`, `timeout-minutes: 90`, `permissions: contents: write`, `concurrency` by ref without cancelling. Steps in order: checkout with full history (pinned); `check-release-ref.sh` (exports `TAG_VERSION` on a tag); `setup-tools`; `signing-material.sh check`; `Scripts/ci.sh`; `signing-material.sh install`; `Scripts/release.sh` with `NOTARY_KEYCHAIN` set; `signing-material.sh remove`; on a tag, `gh release create "v$TAG_VERSION" --draft --title "mdPreview $TAG_VERSION" --notes-file build/release/notes.md` with the DMG, the archive and both `.sha256` files; on a dry run, upload only `signing-report.txt` and the notary logs as an artefact kept 7 days; last, an `if: always()` step that runs `signing-material.sh remove` again.
- [ ] **Step 4:** Check the workflow with `actionlint` if installed, and by reading every `${{ }}` for an expression that could put untrusted text into a shell line (ref names go through `env:`, never straight into `run:`). Commit: `Release from a tag: sign, notarise and draft a GitHub release`. The first real run is Task 8.

### Task 6: The Homebrew tap

**Files:**
- Create: `Scripts/tap-files.sh`, `.github/workflows/tap.yml`, `Packaging/homebrew/README.md` (the tap's README, kept here as its source)
- Modify: `Scripts/test-release.sh`

**Interfaces:**
- Produces: `Scripts/tap-files.sh <version> <dmg-sha256> <tool-sha256> <out-dir>` writes `<out-dir>/Formula/mdpreview.rb`, `<out-dir>/Casks/mdpreview-app.rb` and `<out-dir>/README.md`. Download addresses are `https://github.com/jaydenk/mdPreview/releases/download/v<version>/<file>`.
  - Formula `mdpreview`: description "View Markdown and tick its checklists in the terminal", homepage the repository, licence MIT, `depends_on arch: :arm64`, `depends_on macos: :golden_gate`, installs `mdpreview` into `bin`, test block runs `mdpreview --version` and expects the version.
  - Cask `mdpreview-app`: name "mdPreview", `depends_on arch: :arm64`, `depends_on macos: ">= :golden_gate"`, `app "mdPreview.app"`, `zap` trashes `~/Library/Application Support/mdPreview`, `~/Library/Preferences/io.github.jaydenk.mdPreview.plist` and `~/Library/Saved Application State/io.github.jaydenk.mdPreview.savedState`, and a `livecheck` on the repository's latest GitHub release.

- [ ] **Step 1:** Read Homebrew's current documentation for formulae that install a ready-built binary and for casks (`docs.brew.sh/Formula-Cookbook`, `docs.brew.sh/Cask-Cookbook`) and confirm each stanza above against it and against this Mac's Homebrew (7.0.19, where macOS 27 is `:golden_gate`). Where the documentation differs from this plan, the documentation wins; record the difference.
- [ ] **Step 2:** Test first: generate into a temporary tap created with `brew tap-new --no-git`, using Task 4's `-unnotarised` files served from `file://` addresses (the script takes an optional base address through `MDP_DOWNLOAD_BASE` for this); `brew style` and `brew audit --strict` on both files report nothing; `brew install` of the formula from that tap succeeds and `mdpreview --version` prints the version; a wrong checksum makes `brew fetch` fail. Remove the temporary tap and the installed formula afterwards, and say so in the test's output.
- [ ] **Step 3:** Run. Expected: fail. Write `tap-files.sh`. Run. Expected: pass.
- [ ] **Step 4:** Write `tap.yml`: on `release: types: [published]`, skipping pre-releases and drafts; `environment: tap`; `permissions: contents: read`. Steps: checkout at the release's tag; download the release's two `.sha256` assets with `gh release download`; `tap-files.sh`; clone `git@github.com:jaydenk/homebrew-tap.git` with `TAP_DEPLOY_KEY` loaded into an `ssh-agent` (never written into the checkout); copy the three files in; commit as `mdpreview <version>` and push to `main`; do nothing if there is no change.
- [ ] **Step 5:** Commit: `Generate the Homebrew formula and cask, and update the tap on publish`. Creating the tap repository and its key is Task 8, because it changes things outside this repository.

### Task 7: Documentation

**Files:**
- Create: `docs/releasing.md`, `docs/release-checklist.md`
- Modify: `README.md`

- [ ] **Step 1:** `docs/releasing.md`, following the Restorey guide's sections with mdPreview's values: the fixed values table; one-off setup (a: exporting the existing Developer ID certificate as a `.p12` with a random password; b: the app-specific password and `xcrun notarytool store-credentials mdpreview-notary`; c: the `release` environment restricted to `main` and `v*`, and its five secrets; d: the tap repository, its deploy key and the `tap` environment; e: clean up); cutting a release; a dry run and what it cannot prove; running it at a desk; renewing the certificate; what to do if a key leaks, part by part.
- [ ] **Step 2:** `docs/release-checklist.md`, a Markdown checklist to open in mdPreview, for the draft's artefacts on a Mac that has never run a development build (or a fresh user account): the DMG opens without a Gatekeeper warning beyond the first-open question; the app launches from `/Applications`, opens a file and ticks a box; About shows the version; the archive's `mdpreview --version` runs without a Gatekeeper block; both `.sha256` files match; after publishing, both `brew install` commands work and `brew uninstall --zap` removes the app's state.
- [ ] **Step 3:** `README.md`: an "Install" section at the top (the two Homebrew commands, then the direct downloads and the macOS 27 and Apple silicon requirement), and a "Releasing" paragraph pointing to `docs/releasing.md`. Remove the sentence saying Developer ID signing comes later.
- [ ] **Step 4:** Read all three as a stranger would, fix what is unclear, and commit: `Document installing and releasing`.

### Task 8: Set up the outside world and prove the pipeline

This task changes things outside the repository and needs the author's hands for the secrets. The controller does the steps marked **controller** after the author has approved this plan; the steps marked **author** cannot be done by anyone else.

- [ ] **Step 1 (controller):** Create the public repository `jaydenk/homebrew-tap` with `gh repo create`, holding the README from `Scripts/tap-files.sh` and empty `Formula/` and `Casks/` folders.
- [ ] **Step 2 (controller):** Make an Ed25519 key pair in a temporary folder outside the checkout; add the public half to `homebrew-tap` as a deploy key with write access; create the environment `tap` on `jaydenk/mdPreview` and set `TAP_DEPLOY_KEY` from the private half with `gh secret set --env tap < file`; delete both halves from disk.
- [ ] **Step 3 (controller):** Create the environment `release` on `jaydenk/mdPreview` with deployment branches and tags limited to `main` and `v*`.
- [ ] **Step 4 (author):** Follow `docs/releasing.md` sections a to c: export the `.p12`, make the app-specific password, store the notary profile on this Mac, and add the five secrets to `release`.
- [ ] **Step 5 (controller):** Run `Scripts/release.sh` at this desk without the skip. Expected: a notarised, stapled DMG and a notarised archive; every final check passes. This is the first time Apple's verdict on these binaries is known, so fix what it rejects before going on.
- [ ] **Step 6 (controller):** Merge the branch to `main` once the author agrees, then start a dry run: `gh workflow run release.yml --ref main`, and watch it. Expected: green, with the signing report as an artefact and no release created.
- [ ] **Step 7 (author):** Decide the release date. The controller then sets the changelog date, and the author (or the controller, on the author's word) tags `v0.1.0` and pushes the tag. Expected: a draft release with four files.
- [ ] **Step 8 (author):** Work through `docs/release-checklist.md` on the draft, then publish it. Expected: `tap.yml` runs and the tap gains the formula and the cask; both `brew install` commands work.

## Decisions made in this plan

1. Modelled on the Restorey pipeline, including its secret names, so one way of releasing is learnt once.
2. Notarisation signs in with an Apple ID and an app-specific password (as Restorey does), not an App Store Connect API key.
3. The terminal tool ships ready-built, signed and notarised; it is not compiled on the user's Mac.
4. Apple silicon only.
5. The tap is updated by a separate workflow with its own key, only when a release is published, never by the job that holds the signing secrets.
6. A tag gives a draft; a person publishes. The first release is `0.1.0` and is published as a normal release, not a pre-release, unless the author says otherwise.
7. Continuous integration is part of this plan (Task 1), because the release workflow runs the same checks first.
8. The layered macOS 27 icon (Icon Composer) is left out; the current icon ships.
