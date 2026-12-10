#!/bin/bash
# release.sh: builds the Mac app and the terminal tool for release, signed with Developer ID, from a clean commit. This
# file is functions until its last line, so Scripts/test-release.sh can source it. Everything it prints goes to standard
# error. The workflow runs it on a tag, and it runs the same way at a desk.
#
# The Developer ID identity is found in the keychain search list, and the notary service is reached through a notarytool
# keychain profile, never raw credentials. The one secret it may take is Sparkle's update key, from the environment:
#   SPARKLE_ED_PRIVATE_KEY  Sparkle's EdDSA private key (what `generate_keys -x` exports), which signs the DMG and the
#                        appcast for Check for Updates…. Read once and taken out of the environment, so nothing this
#                        runs inherits it, and given to sign_update only on its standard input (--ed-key-file -), never
#                        as an argument or a file. Required on CI; at a desk, without it, sign_update uses the key in the
#                        login keychain under the account "mdpreview" (where generate_keys --account mdpreview
#                        keeps it). The run is refused before anything is built
#                        unless App/Info.plist holds a well-formed SUPublicEDKey (docs/releasing.md says how).
#   TAG_VERSION          when set (0.1.0 form), the run is refused unless it equals the version in App/project.yml,
#                        and CHANGELOG.md's heading for it must carry the release date (## [0.1.0] - 2026-12-06)
#   RELEASE_SKIP_NOTARY  1 skips notarisation, for trying the build without uploading anything. Refused when CI or
#                        GITHUB_ACTIONS is set.
#   NOTARY_PROFILE       the notarytool keychain profile's name (default mdpreview-notary)
#   NOTARY_KEYCHAIN      a keychain file holding that profile, passed to notarytool as --keychain
#
# It produces, in build/release:
#   mdPreview-<version>.dmg                      the notarised, stapled disk image holding the app
#   mdpreview-<version>-macos-arm64.tar.gz       the notarised terminal tool, its licence, notices, man page and completions
#   a .sha256 file beside each, and notes.md     the release notes: the changelog section, checksums, Homebrew commands
#   appcast.xml                                  Sparkle's feed for this release, signed: the DMG's versioned download
#                                                address, length and EdDSA signature, and the changelog section
# and, from the work on the way:
#   export/mdPreview.app, tool/mdpreview         both tools, signed with Developer ID (the app stapled)
#   signing-report.txt                           the output of every check, which must all pass
#   notary-*.json                                each submission's reply and the notary service's log
#   syspolicy-*.json, syspolicy-*.err            syspolicy_check's JSON and its other output, for the stapled app, the
#                                                DMG and, when one was needed, the control image (dmg_syspolicy_passes)
# plus the archive, export and Swift build logs. With RELEASE_SKIP_NOTARY=1 nothing is submitted or stapled, the two
# artefacts and notes carry "-unnotarised" in their names, and the checks that need a notarised file are skipped.
# The files with release names are built and checked in build/release/work and moved up as the last act, so a run that
# fails leaves none of them.
# Standard output holds the two artefacts' absolute paths, one per line, and nothing else.
set -euo pipefail

TEAM="X72LEXP4DY"
APP_IDENTIFIER="io.github.jaydenk.mdPreview"
TOOL_IDENTIFIER="io.github.jaydenk.mdpreview"
DMG_IDENTIFIER="io.github.jaydenk.mdPreview.dmg"
SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./disk-image.sh
source "$SCRIPTS_DIR/disk-image.sh"
OUT="build/release"
ARCHIVE="$OUT/mdPreview.xcarchive"
EXPORT="$OUT/export"
APP="$EXPORT/mdPreview.app"
TOOL="$OUT/tool/mdpreview"
REPORT="$OUT/signing-report.txt"
# Resolving the Swift packages fetches Sparkle from GitHub at the revision App/project.yml pins; it takes seconds, but a
# network that stalls must not hold the release, so it is stopped at 10 minutes.
RESOLVE_LIMIT_SECONDS=600
RESOLVE_STALLED="resolving the Swift packages (Sparkle, from GitHub) didn't finish in 10 minutes; check the network and run again"
# An archive, a clean build, takes minutes. One that stalls on a keychain prompt and is answered late fails with
# "timestamps differ" anyway, so it is stopped instead.
ARCHIVE_LIMIT_SECONDS=1200
ARCHIVE_STALLED="the archive didn't finish in 20 minutes; a keychain prompt may be waiting (codesign wants to use the Developer ID key: choose Always Allow), then run again from the start"
# On a runner nobody can answer a prompt: the key's access list is what blocks codesign there.
ARCHIVE_STALLED_CI="the archive didn't finish in 20 minutes; the signing key's access list may be blocking codesign"
# The export signs the app again with the Developer ID key, so it can stall on the same prompt. It takes seconds.
EXPORT_LIMIT_SECONDS=600
EXPORT_STALLED="the export didn't finish in 10 minutes; a keychain prompt may be waiting (codesign wants to use the Developer ID key: choose Always Allow), then run again from the start"
EXPORT_STALLED_CI="the export didn't finish in 10 minutes; the signing key's access list may be blocking codesign"

# Three submissions (app, DMG, tool) must fit the workflow's job beside the checks, the package resolution, the archive,
# the export and the wait for the tool's ticket, so each gets 25 minutes. The job's timeout-minutes in release.yml is the sum of these limits
# plus the checks' own and 15 minutes for the rest; Scripts/test-release.sh checks that it still covers them.
NOTARY_LIMIT_SECONDS=1500
NOTARISED_SOURCE="source=Notarized Developer ID"
# The terminal tool's ticket takes minutes to become visible to the online lookup after the notary service accepts it
# (about four on the first run), so the final check waits for it, asking every 15 seconds for up to 15 minutes.
TICKET_LIMIT_SECONDS=900
TICKET_POLL_SECONDS=15
# Set by main: the notarytool arguments that name the credentials (a keychain profile, never raw secrets), and whether
# notarisation is skipped (1) for a desk run that uploads nothing.
notary_auth=()
SKIP_NOTARY=0

# Where a published release's files are (the Homebrew cask uses the same folder). The appcast's enclosure names the DMG
# there, under its version's tag; the address answers only once the owner publishes the draft, which is also when the
# appcast first becomes "latest" (the feed's address, SUFeedURL in App/Info.plist).
DOWNLOAD_BASE="https://github.com/jaydenk/mdPreview/releases/download"
# The Swift packages are resolved into $OUT/SourcePackages (xcodebuild -clonedSourcePackagesDirPath), for the archive and for
# Sparkle's tools: sign_update comes with the Sparkle package resolved there, at the revision App/project.yml pins and
# refuse_unless_sparkle_pinned checks (SwiftPM checks the binary download against the checksum in Sparkle's
# Package.swift at that revision), so it is the same build of Sparkle as the framework in the app. SPARKLE_TOOLS is
# where its tools are under $OUT (the documents name the same path, which Scripts/test-release.sh checks); SPARKLE_BIN
# is set to "$OUT/$SPARKLE_TOOLS" once the packages are resolved.
SPARKLE_TOOLS="SourcePackages/artifacts/sparkle/Sparkle/bin"
SPARKLE_BIN=""
# The update key, captured from SPARKLE_ED_PRIVATE_KEY by capture_update_key; empty at a desk using the login keychain.
UPDATE_KEY=""

step() { printf '\n==> %s\n' "$1"; }
# Messages go to standard error, also from inside a command substitution, which would otherwise swallow them.
die() { echo "error: $*" >&2; exit 1; }

# json_value <file> <key path>: the value at the path in a JSON file, or nothing when the file isn't JSON or lacks it.
json_value() { plutil -extract "$2" raw -o - - <"$1" 2>/dev/null || true; }
# json_has <file> <key path>: the path exists.
json_has() { plutil -extract "$2" json -o /dev/null - <"$1" 2>/dev/null; }

# ---- Refusals: each runs before anything is built ----

refuse_unless_clean() {
  local changes
  changes=$(git status --porcelain --untracked-files=normal)
  if [[ -n "$changes" ]]; then
    echo "error: the working tree has changes; a release is built from a commit" >&2
    # shellcheck disable=SC2001 # a per-line prefix is not a plain substitution
    sed 's/^/  /' <<<"$changes" >&2
    exit 1
  fi
}

# refuse_if_generation_changed_tree: generating the Xcode project must leave the tree as committed (the .xcodeproj is
# ignored). Runs after xcodegen, and lists untracked files too.
refuse_if_generation_changed_tree() {
  local changes
  changes=$(git status --porcelain --untracked-files=normal)
  if [[ -n "$changes" ]]; then
    echo "error: generating the project changed the working tree: $(cut -c4- <<<"$changes" | paste -sd ' ' -)" >&2
    exit 1
  fi
}

refuse_skip_notary_in_ci() {
  if [[ -n "${CI:-}" || -n "${GITHUB_ACTIONS:-}" ]]; then die "RELEASE_SKIP_NOTARY is for a desk only"; fi
}

# refuse_unless_tag_matches <version>: with TAG_VERSION set, it must equal the version both tools carry.
refuse_unless_tag_matches() {
  local version="$1"
  if [[ -n "${TAG_VERSION:-}" && "$TAG_VERSION" != "$version" ]]; then
    die "the tag says $TAG_VERSION but the version in App/project.yml is $version"
  fi
}

# capture_update_key: keeps SPARKLE_ED_PRIVATE_KEY in a shell variable of this script's own (not exported) and takes it
# out of the environment, so no command run after this (xcodebuild, codesign, notarytool) inherits it.
capture_update_key() {
  UPDATE_KEY="${SPARKLE_ED_PRIVATE_KEY:-}"; unset SPARKLE_ED_PRIVATE_KEY
}

# UPDATE_KEY_STEP: where docs/releasing.md tells the owner how to make the key pair and set both halves.
UPDATE_KEY_STEP="docs/releasing.md, \"Sparkle's update key (once)\""
# The login keychain's account for mdPreview's update key. Sparkle's tools keep one key per account and default to
# "ed25519", which on the owner's Mac is another app's key; mdPreview has its own so that neither app's key can sign
# the other's updates (generate_keys and sign_update both take --account).
UPDATE_KEY_ACCOUNT="mdpreview"

# is_public_key <text>: 32 bytes in base64, 44 characters (what generate_keys prints for SUPublicEDKey), not all zero
# (thirty-two zero bytes are a placeholder, not anyone's key).
is_public_key() {
  [[ "$1" =~ ^[A-Za-z0-9+/]{43}=$ ]] || return 1
  (( $(printf '%s' "$1" | base64 --decode 2>/dev/null | wc -c) == 32 )) || return 1
  (( $(printf '%s' "$1" | base64 --decode 2>/dev/null | LC_ALL=C tr -d '\000' | wc -c) > 0 ))
}

# is_private_key <text>: exactly one of the two forms sign_update decodes (common_cli/Secret.swift,
# decodePrivateAndPublicKeys, after a strict Data(base64Encoded:) in sign_update/main.swift findKeys): a 32-byte seed,
# 44 characters ending in "=" (what generate_keys -x writes for a key it made), or the older 96-byte key, 128
# characters. The whole string is matched, so a space, a carriage return or a line break anywhere is refused here,
# before sign_update could fail on it and print the text it was given. Prints nothing.
is_private_key() {
  [[ "$1" =~ ^[A-Za-z0-9+/]{43}=$ || "$1" =~ ^[A-Za-z0-9+/]{128}$ ]]
}

# refuse_unless_update_key: a release must be able to sign its update for Sparkle, and the app must carry the public
# key that checks it, or no copy of it could ever be updated safely. Refuses (naming the step in docs/releasing.md)
# unless App/Info.plist's SUPublicEDKey is a well-formed key (the placeholder the repository holds until the owner adds
# the key is not), and unless the private key is there: UPDATE_KEY, in exactly one of the forms sign_update takes
# (is_private_key), or, at a desk only, the login keychain. Never prints any part of the secret.
refuse_unless_update_key() {
  local public
  public=$(/usr/libexec/PlistBuddy -c "Print :SUPublicEDKey" App/Info.plist 2>/dev/null || true)
  is_public_key "$public" \
    || die "App/Info.plist has no Sparkle public key (SUPublicEDKey is missing, the placeholder or all zeros); add it as $UPDATE_KEY_STEP says"
  if [[ -n "$UPDATE_KEY" ]]; then
    is_private_key "$UPDATE_KEY" \
      || die "SPARKLE_ED_PRIVATE_KEY isn't a Sparkle private key: it must be exactly what generate_keys -x writes (44 characters of base64 ending in =, with no space or line break before, inside or after it); set it again as $UPDATE_KEY_STEP says"
  elif [[ -n "${CI:-}" || -n "${GITHUB_ACTIONS:-}" ]]; then
    die "the secret SPARKLE_ED_PRIVATE_KEY is missing in the release environment; set it as $UPDATE_KEY_STEP says"
  else
    echo "SPARKLE_ED_PRIVATE_KEY is not set: sign_update will use the update key in the login keychain (account $UPDATE_KEY_ACCOUNT)"
  fi
}

# project_build <project.yml>: its CURRENT_PROJECT_VERSION (quotes optional), as Scripts/version.sh reads it; nothing
# when there is none.
project_build() {
  sed -nE 's/^[[:space:]]*CURRENT_PROJECT_VERSION:[[:space:]]*"?([^"[:space:]]*)"?[[:space:]]*$/\1/p' "$1" | head -n 1
}

# refuse_unless_build_raised <build>: Sparkle offers an update only when its build (CFBundleVersion, which is
# CURRENT_PROJECT_VERSION) is higher than the installed copy's, and a published release can't be changed, so a release
# whose build was not raised would be offered to no one, found only after publishing. The previous release is the
# newest v* tag reachable from the commit before this one (so a run on the release's own tag compares with the tag
# before it). Its App/project.yml is read with git show. With no earlier v* tag there is nothing to compare, and it
# says so; a tag from before the app existed (no App/project.yml) counts as build 0; a tag whose project.yml has no
# whole-number build can't be compared, and is refused.
refuse_unless_build_raised() {
  local build="$1" previous project previous_build
  if ! previous=$(git describe --tags --abbrev=0 --match 'v[0-9]*' HEAD^ 2>/dev/null); then
    echo "no earlier release tag (v*) before this commit: build $build is the first"
    return 0
  fi
  if ! project=$(git show "$previous:App/project.yml" 2>/dev/null); then
    echo "$previous has no App/project.yml (it is from before the app): counted as build 0; build $build is higher"
    return 0
  fi
  previous_build=$(project_build /dev/stdin <<<"$project")
  [[ "$previous_build" =~ ^[0-9]+$ ]] \
    || die "$previous's App/project.yml has no whole-number CURRENT_PROJECT_VERSION, so this release's build can't be compared with it"
  (( 10#$build > 10#$previous_build )) \
    || die "App/project.yml's CURRENT_PROJECT_VERSION is $build, not higher than $previous's $previous_build: raise it by one (Sparkle offers only a higher build; docs/releasing.md, \"Cutting a release\")"
  echo "build $build is higher than $previous's ($previous_build)"
}

# pinned_sparkle_revision <project.yml>: the commit App/project.yml pins Sparkle to (its revision: line).
pinned_sparkle_revision() {
  sed -nE 's/^[[:space:]]*revision:[[:space:]]*"?([0-9a-f]+)"?[[:space:]]*$/\1/p' "$1" | head -n 1
}

# resolved_sparkle_revision <workspace-state.json>: the revision SwiftPM resolved Sparkle to, from the package state it
# writes after resolving (object.dependencies[], identity "sparkle", state.checkoutState.revision); nothing when absent.
resolved_sparkle_revision() {
  local state="$1" i=0
  [[ -f "$state" ]] || return 0
  while json_has "$state" "object.dependencies.$i"; do
    if [[ "$(json_value "$state" "object.dependencies.$i.packageRef.identity")" == sparkle ]]; then
      json_value "$state" "object.dependencies.$i.state.checkoutState.revision"
      return 0
    fi
    i=$((i + 1))
  done
}

# refuse_unless_sparkle_pinned <workspace-state.json> <revision>: Sparkle resolved to exactly the commit App/project.yml
# pins. A tag can be moved upstream; a commit can't, so this is what keeps the framework in the app and the sign_update
# that signs the update the reviewed 2.10.1. Runs after resolving and before the archive signs anything.
refuse_unless_sparkle_pinned() {
  local state="$1" pinned="$2" resolved
  [[ "$pinned" =~ ^[0-9a-f]{40}$ ]] || die "Sparkle's pin in App/project.yml ('$pinned') is not a commit (40 hex digits)"
  resolved=$(resolved_sparkle_revision "$state")
  [[ -n "$resolved" ]] || die "no resolved Sparkle in $state: resolving the packages didn't record it"
  [[ "$resolved" == "$pinned" ]] \
    || die "Sparkle resolved to $resolved, not the revision App/project.yml pins ($pinned)"
  echo "Sparkle resolved to $resolved, the revision App/project.yml pins"
}

# refuse_unless_notary_profile: `notarytool history` signs in with the profile and lists past submissions, so it fails
# without usable credentials. Checked before anything is built: the credentials are what a desk run most often lacks.
refuse_unless_notary_profile() {
  local said
  if ! said=$(xcrun notarytool history "${notary_auth[@]}" 2>&1 >/dev/null); then
    echo "error: the notarytool keychain profile $NOTARY_PROFILE doesn't work; set it up with: xcrun notarytool store-credentials $NOTARY_PROFILE --apple-id APPLE_ID_EMAIL --team-id $TEAM" >&2
    # shellcheck disable=SC2001 # a per-line prefix is not a plain substitution
    [[ -z "$said" ]] || sed 's/^/  notarytool: /' <<<"$said" >&2
    exit 1
  fi
}

# developer_id_identity: the full name of the one Developer ID Application identity for the team in the keychain search
# list ("Developer ID Application: Name (TEAM)"), found by team, never by a hash written in the repository. Dies unless
# there is exactly one: with two, which one signs would be a guess.
developer_id_identity() {
  local identities names count
  identities=$(security find-identity -v -p codesigning 2>/dev/null || true)
  names=$(sed -nE "s/^[[:space:]]*[0-9]+\\) [0-9A-F]+ \"(Developer ID Application: .+ \\($TEAM\\))\"\$/\\1/p" <<<"$identities" | sort -u)
  count=$(grep -c . <<<"$names" || true)
  (( count > 0 )) || die "no Developer ID Application identity for $TEAM in the keychain search list"
  (( count == 1 )) || die "$count Developer ID Application identities for $TEAM in the keychain search list; there must be exactly one"
  printf '%s\n' "$names"
}

# ---- Running a command with a time limit (bash only: macOS has no timeout(1)) ----

# tree_of <pid>: the process and all its descendants, one per line.
tree_of() {
  local child
  echo "$1"
  for child in $(pgrep -P "$1" 2>/dev/null || true); do tree_of "$child"; done
}

# kill_tree <pid>: stops a process and everything it started (xcodebuild runs codesign and others as children), so none
# is left behind holding a keychain prompt. Each round lists the tree again under every process known so far that is
# still alive and signals all of them at once: TERM for up to 5 s, then KILL until none is left.
kill_tree() {
  local known="$1" alive pid round
  for round in 1 2 3 4 5 6 7 8 9 10; do
    alive=""
    for pid in $known; do
      if kill -0 "$pid" 2>/dev/null; then alive="$alive $(tree_of "$pid" | paste -sd ' ' -)"; fi
    done
    alive=$(tr ' ' '\n' <<<"$alive" | grep -v '^$' | sort -un | paste -sd ' ' - || true)
    [[ -n "$alive" ]] || return 0
    known=$(tr ' ' '\n' <<<"$known $alive" | grep -v '^$' | sort -un | paste -sd ' ' -)
    # shellcheck disable=SC2086 # the pids are meant to split
    if (( round <= 5 )); then kill -TERM $alive 2>/dev/null || true; else kill -KILL $alive 2>/dev/null || true; fi
    sleep 1
  done
}

# watchdog <pid> <seconds> <marker>: stops the process at the limit and leaves the marker file to say so.
watchdog() {
  local pid="$1" limit="$2" marker="$3" start=$SECONDS
  while kill -0 "$pid" 2>/dev/null; do
    if (( SECONDS - start >= limit )); then
      : >"$marker"
      kill_tree "$pid"
      return 0
    fi
    sleep 1
  done
}

RUNNING_PID=""
# run_with_limit <seconds> <log> <command…>: runs the command with its output in the log. Its exit status, or 124
# when the limit stopped it.
run_with_limit() {
  local limit="$1" log="$2"; shift 2
  local marker watcher status=0
  marker=$(mktemp "${TMPDIR:-/tmp}/mdpreview-limit.XXXXXX")
  rm -f "$marker"
  # fd 3 (main's standard output, held for the final paths) is closed for the child: a stuck child must not hold a
  # caller's $(Scripts/release.sh) open.
  "$@" >"$log" 2>&1 3>&- &
  RUNNING_PID=$!
  watchdog "$RUNNING_PID" "$limit" "$marker" 3>&- &
  watcher=$!
  wait "$RUNNING_PID" 2>/dev/null || status=$?
  RUNNING_PID=""
  # When the watchdog fired, it is still stopping what's left of the tree: let it finish rather than cut it short.
  if [[ ! -e "$marker" ]]; then kill "$watcher" 2>/dev/null || true; fi
  wait "$watcher" 2>/dev/null || true
  if [[ -e "$marker" ]]; then
    rm -f "$marker"
    return 124
  fi
  return "$status"
}

# ---- Notarisation: the verdict is the JSON's status, never notarytool's exit status ----

# notary_issues <json>: one line per issue in a notary log (severity, path, message).
notary_issues() {
  local log="$1" i=0
  json_has "$log" issues.0 || return 0
  while json_has "$log" "issues.$i"; do
    echo "  $(json_value "$log" "issues.$i.severity"): $(json_value "$log" "issues.$i.path"): $(json_value "$log" "issues.$i.message")"
    i=$((i + 1))
  done
}

# notary_verdict <submit output or notary log, JSON>: pure. Prints "accepted"; or "rejected: <summary>" followed by one
# line per issue; or "unknown" for anything else (a wait that ran out, a truncated or missing file).
notary_verdict() {
  local file="$1" status summary
  status=$(json_value "$file" status)
  case "$status" in
    Accepted) echo "accepted" ;;
    Invalid | Rejected)
      summary=$(json_value "$file" statusSummary)
      [[ -n "$summary" ]] || summary=$(json_value "$file" message)
      echo "rejected: ${summary:-status $status}"
      notary_issues "$file" ;;
    *) echo "unknown" ;;
  esac
}

# notary_submit <file> <reply>: notarytool's JSON reply goes to the reply file; its messages stay on standard error.
notary_submit() {
  xcrun notarytool submit "$1" "${notary_auth[@]}" --wait -f json >"$2"
}

# notarise <file> <log-json>: submits the file and waits for the verdict, under a time limit (a hung upload or a service
# that never answers must not hold a release for ever). The notary service's log is saved at <log-json> whenever the
# submission has an id, whatever the verdict; the submit reply is saved beside it (…-submit.json). Dies unless the
# status is Accepted.
notarise() {
  local file="$1" log="$2" status=0 id verdict limit_text
  local reply="${log%.json}-submit.json" said="${log%.json}-submit.log" fetch_said="${log%.json}-fetch.log"
  if (( NOTARY_LIMIT_SECONDS % 60 == 0 )); then limit_text="$((NOTARY_LIMIT_SECONDS / 60)) minutes"; else limit_text="$NOTARY_LIMIT_SECONDS seconds"; fi
  step "Notarise $(basename "$file"): uploads it to Apple's notary service and waits up to $limit_text"
  run_with_limit "$NOTARY_LIMIT_SECONDS" "$said" notary_submit "$file" "$reply" || status=$?
  [[ ! -s "$said" ]] || sed 's/^/  notarytool: /' "$said"
  if (( status == 124 )); then
    die "notarising $(basename "$file") didn't finish within the time limit ($limit_text); Apple may still be processing it (xcrun notarytool history), and a run from the start submits it again"
  fi
  id=$(json_value "$reply" id)
  if [[ -n "$id" ]]; then
    # A log can't be fetched while a submission is still in progress.
    if ! xcrun notarytool log "$id" "${notary_auth[@]}" "$log" >"$fetch_said" 2>&1; then
      sed 's/^/  notarytool log: /' "$fetch_said"
      rm -f "$log"
    fi
  fi
  verdict=$(notary_verdict "$reply")
  if [[ "$verdict" == accepted ]]; then
    echo "notarised: $(basename "$file"), submission $id, accepted (notarytool exit $status)"
    return 0
  fi
  echo "error: $(basename "$file") was not notarised (notarytool exit $status)"
  # The log names the summary and the issues; the reply, which has neither, is what there is without it.
  if [[ -s "$log" ]]; then notary_verdict "$log" | sed 's/^/  /'; else
    # shellcheck disable=SC2001 # a per-line prefix is not a plain substitution
    sed 's/^/  /' <<<"$verdict"
    [[ ! -s "$reply" ]] || sed 's/^/  reply: /' "$reply"
  fi
  exit 1
}

# validate_ticket <path> <what>: stapler validate, into the report; on failure it runs again with -v for the detail,
# then stops.
validate_ticket() {
  if ! report "$2: stapled ticket validates" xcrun stapler validate "$1"; then
    xcrun stapler validate -v "$1" || true
    die "$2 has no valid stapled ticket ($1)"
  fi
}

# ---- Checks ----

# report <title> <command…>: runs a check, its output both shown and added to the signing report under the title; its
# status is the check's.
report() {
  local title="$1"; shift
  { echo; echo "== $title"; echo "\$ $*"; } >>"$REPORT"
  "$@" 2>&1 | tee -a "$REPORT"
}

# signature <path>: codesign's description of the path (it writes it to standard error).
signature() { codesign -dvv "$1" 2>&1; }

# signature_verifies <path>: the strict, deep verification, which prints what it checked.
signature_verifies() { codesign --verify --deep --strict --verbose=2 "$1"; }

# signed_by_team <path>: the authority chain names a Developer ID Application identity and the team, which also rules
# out an ad hoc signature.
signed_by_team() {
  local sig
  sig=$(signature "$1")
  grep -E '^(Identifier|Authority|TeamIdentifier)=' <<<"$sig"
  grep -qE "^Authority=Developer ID Application: .+ \\($TEAM\\)\$" <<<"$sig" \
    && grep -qxF "TeamIdentifier=$TEAM" <<<"$sig"
}

# has_runtime_and_timestamp <path>: the hardened runtime flag, and a secure timestamp (an ad hoc or untimestamped
# signature has only "Signed Time", never "Timestamp=").
has_runtime_and_timestamp() {
  local sig
  sig=$(signature "$1")
  grep -E '^(CodeDirectory|Timestamp)' <<<"$sig"
  grep -E '^CodeDirectory .*flags=0x[0-9a-f]+\(.*runtime.*\)' <<<"$sig" >/dev/null \
    && grep -qE '^Timestamp=' <<<"$sig"
}

# has_identifier <path> <identifier>: the code signing identifier is the one the project fixes.
has_identifier() {
  local sig
  sig=$(signature "$1")
  grep -E '^Identifier=' <<<"$sig"
  grep -qxF "Identifier=$2" <<<"$sig"
}

# has_no_entitlements <path>: the signature carries no entitlement keys (a release has no use for any; get-task-allow
# would also let a debugger attach). Xcode embeds an empty entitlements dictionary on the hardened-runtime app, which is
# none: it is the keys that count. A codesign that can't read the signature fails the check: "couldn't read" is not "none".
has_no_entitlements() {
  local entitlements keys
  if ! entitlements=$(codesign -d --entitlements - --xml "$1" 2>/dev/null); then
    echo "codesign couldn't read the entitlements of $1:"
    codesign -d --entitlements - --xml "$1" 2>&1 >/dev/null | sed 's/^/  /'
    return 1
  fi
  keys=$(plutil -convert json -o - - <<<"${entitlements:-<plist><dict/></plist>}" 2>/dev/null || echo "unreadable")
  if [[ "$keys" != "{}" ]]; then
    echo "entitlements found: $keys"
    return 1
  fi
  echo "no entitlement keys"
}

# is_arm64_only <executable>: lipo lists exactly arm64.
is_arm64_only() {
  local archs
  archs=$(lipo -archs "$1")
  echo "architectures: $archs"
  [[ "$archs" == "arm64" ]]
}

# app_version_is <version>: the exported app's CFBundleShortVersionString.
app_version_is() {
  local short
  short=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist" 2>/dev/null || true)
  echo "CFBundleShortVersionString=$short"
  [[ "$short" == "$1" ]]
}

# tool_version_is <version> [path]: what the terminal tool (the built one, or the one at the path) says for --version
# ("mdpreview <version>").
tool_version_is() {
  local said
  said=$("${2:-$TOOL}" --version 2>&1 || true)
  echo "$said"
  [[ "$said" == "mdpreview $1" ]]
}

# The Help document (Help > mdPreview Help), inside the app library's resource bundle, which SwiftPM names after the
# package and the target (Package.swift: .copy("Resources/Help") on MDPreviewApp).
HELP_RESOURCE="MDPreviewCore_MDPreviewApp.bundle/Contents/Resources/Help/mdPreview Help.md"

# app_holds_resource <path>: that file, relative to the app's Resources, is there and is not empty (the third-party
# notices, which Acknowledgements opens, Credits.html, which the About panel shows, and the Help).
app_holds_resource() {
  local file="$APP/Contents/Resources/$1"
  [[ -s "$file" ]] || { echo "$file is missing or empty"; return 1; }
  echo "$file is present ($(wc -c <"$file" | tr -d ' ') bytes)"
}

# sparkle_code <Sparkle.framework>: every Mach-O file inside the framework, one per line, each once (find does not follow
# the framework's symbolic links): its library, Autoupdate, Updater.app's executable and the two XPC services'.
sparkle_code() {
  local file
  find "$1" -type f | LC_ALL=C sort | while IFS= read -r file; do
    if [[ "$(file -b "$file")" == Mach-O* ]]; then echo "$file"; fi
  done
}

# sparkle_part_verifies <path>: codesign's strict verification of one nested part (not --deep: each part is checked on
# its own, as Sparkle's documentation signs them one by one).
sparkle_part_verifies() { codesign --verify --strict --verbose=2 "$1"; }

# sparkle_entitlements <path>: the part's entitlements as codesign shows them, for the report. Sparkle's Downloader
# service may carry entitlements of its own (Sparkle's sandboxing guide), so these are recorded, never refused.
sparkle_entitlements() { codesign -d --entitlements - --xml "$1" 2>&1 || true; }

# check_sparkle <Sparkle.framework>: Sparkle's nested parts as the export left them. Sparkle's documentation (Sandboxing,
# "Code Signing") has archive and export re-sign them: Installer.xpc, Downloader.xpc, Autoupdate, Updater.app, then the
# framework, each with the Developer ID and the hardened runtime, never with --deep. Each part, and every Mach-O file in
# the framework, must verify and be signed by the team with the runtime and a secure timestamp, or notarisation and
# Gatekeeper would refuse the app; the XPC services' entitlements go into the report.
check_sparkle() {
  local framework="$1" part name code
  [[ -d "$framework" ]] || die "the app holds no Sparkle.framework ($framework)"
  for part in Versions/B/XPCServices/Installer.xpc Versions/B/XPCServices/Downloader.xpc Versions/B/Autoupdate \
    Versions/B/Updater.app .; do
    name="Sparkle.framework${part#.}"; name="${name/\/Versions\/B\///}"
    [[ -e "$framework/$part" ]] || die "$name is missing from the app"
    report "$name: signature verifies (strict)" sparkle_part_verifies "$framework/$part" || die "$name's signature doesn't verify"
  done
  for part in Installer.xpc Downloader.xpc; do
    report "Sparkle.framework/XPCServices/$part: entitlements (recorded, not a check)" sparkle_entitlements "$framework/Versions/B/XPCServices/$part" || true
  done
  while IFS= read -r code; do
    name="Sparkle.framework${code#"$framework"}"
    report "$name: signed by Developer ID Application, team $TEAM" signed_by_team "$code" || die "$name isn't signed by a Developer ID Application identity for $TEAM"
    report "$name: hardened runtime and secure timestamp" has_runtime_and_timestamp "$code" || die "$name lacks the hardened runtime or a secure timestamp"
  done < <(sparkle_code "$framework")
}

# check_signed_tools <version>: every check on both tools, each through report; stops at the first failure, but only
# after printing it, so the report shows which.
check_signed_tools() {
  local version="$1" path name
  step "Check the signatures"
  for path in "$APP" "$TOOL"; do
    name=$(basename "$path")
    report "$name: signature verifies (deep, strict)" signature_verifies "$path" || die "$name's signature doesn't verify"
    report "$name: signed by Developer ID Application, team $TEAM" signed_by_team "$path" || die "$name isn't signed by a Developer ID Application identity for $TEAM"
    report "$name: hardened runtime and secure timestamp" has_runtime_and_timestamp "$path" || die "$name lacks the hardened runtime or a secure timestamp"
    report "$name: no entitlements" has_no_entitlements "$path" || die "$name carries entitlements"
  done
  check_sparkle "$APP/Contents/Frameworks/Sparkle.framework"
  report "mdPreview.app: identifier $APP_IDENTIFIER" has_identifier "$APP" "$APP_IDENTIFIER" || die "the app's signing identifier isn't $APP_IDENTIFIER"
  report "mdpreview: identifier $TOOL_IDENTIFIER" has_identifier "$TOOL" "$TOOL_IDENTIFIER" || die "the tool's signing identifier isn't $TOOL_IDENTIFIER"
  report "mdPreview.app: arm64 only" is_arm64_only "$APP/Contents/MacOS/mdPreview" || die "the app's executable isn't arm64 only"
  report "mdpreview: arm64 only" is_arm64_only "$TOOL" || die "the tool isn't arm64 only"
  report "mdPreview.app: version $version" app_version_is "$version" || die "the app's version isn't $version"
  report "mdpreview: version $version" tool_version_is "$version" || die "the tool's version isn't $version"
  report "mdPreview.app: THIRD-PARTY-NOTICES.md in Resources" app_holds_resource THIRD-PARTY-NOTICES.md || die "the app doesn't hold THIRD-PARTY-NOTICES.md in Resources"
  report "mdPreview.app: Credits.html in Resources" app_holds_resource Credits.html || die "the app doesn't hold Credits.html in Resources"
  report "mdPreview.app: the Help in Resources" app_holds_resource "$HELP_RESOURCE" || die "the app doesn't hold the Help document ($HELP_RESOURCE) in Resources"
}

# ---- The builds ----

cleanup() {
  if [[ -n "$RUNNING_PID" ]]; then kill_tree "$RUNNING_PID"; fi
  detach_dmg || echo "warning: the DMG may still be attached; see above"
  rm -f "$OUT"/notary-carrier-*.zip
  if [[ -n "$EXTRACTED" ]]; then rm -rf "$EXTRACTED"; fi
}

# write_export_options <identity>: the export options, written into build/release so the identity's name is not in the
# repository. developer-id export, manual signing, no provisioning profiles (the app has none).
write_export_options() {
  cat >"$OUT/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>developer-id</string>
	<key>signingStyle</key>
	<string>manual</string>
	<key>teamID</key>
	<string>$TEAM</string>
	<key>signingCertificate</key>
	<string>$1</string>
	<key>destination</key>
	<string>export</string>
</dict>
</plist>
EOF
}

# build_app <identity>: archives the app, then exports it with Developer ID to build/release/export. The everyday
# settings in App/project.yml sign ad hoc; the release settings are passed here, on the command line.
build_app() {
  local identity="$1" status=0
  step "Generate the Xcode project"
  xcodegen generate --spec App/project.yml --quiet
  refuse_if_generation_changed_tree

  resolve_packages
  report "Sparkle: resolved to the pinned revision" \
    refuse_unless_sparkle_pinned "$OUT/SourcePackages/workspace-state.json" "$(pinned_sparkle_revision App/project.yml)" \
    || die "Sparkle didn't resolve to the revision App/project.yml pins"
  SPARKLE_BIN="$OUT/$SPARKLE_TOOLS"
  update_key_signs "$(/usr/libexec/PlistBuddy -c "Print :SUPublicEDKey" App/Info.plist)" "$(update_key_scratch)"

  # Its own derived data under build/release, emptied at the start, so every release is a clean build. The packages
  # are the ones just resolved and checked: -disableAutomaticPackageResolution keeps the archive from resolving again.
  step "Archive the app (Release, Developer ID, arm64; several minutes)"
  run_with_limit "$ARCHIVE_LIMIT_SECONDS" "$OUT/archive.log" \
    xcodebuild -project App/mdPreview.xcodeproj -scheme mdPreview -configuration Release \
      -destination 'generic/platform=macOS' -archivePath "$ARCHIVE" -derivedDataPath "$OUT/DerivedData" \
      -clonedSourcePackagesDirPath "$OUT/SourcePackages" -disableAutomaticPackageResolution \
      ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
      CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$identity" DEVELOPMENT_TEAM="$TEAM" \
      OTHER_CODE_SIGN_FLAGS=--timestamp ENABLE_HARDENED_RUNTIME=YES archive || status=$?
  if (( status == 124 )); then
    if [[ -n "${GITHUB_ACTIONS:-}" ]]; then die "$ARCHIVE_STALLED_CI"; fi
    die "$ARCHIVE_STALLED"
  elif (( status != 0 )); then
    tail -40 "$OUT/archive.log" >&2
    die "the archive failed, full log in $OUT/archive.log"
  fi
  grep -E "ARCHIVE SUCCEEDED" "$OUT/archive.log" || die "xcodebuild exited 0 without ARCHIVE SUCCEEDED ($OUT/archive.log)"

  step "Export the app (Developer ID)"
  write_export_options "$identity"
  status=0
  run_with_limit "$EXPORT_LIMIT_SECONDS" "$OUT/export.log" \
    xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$OUT/ExportOptions.plist" \
      -exportPath "$EXPORT" || status=$?
  if (( status == 124 )); then
    if [[ -n "${GITHUB_ACTIONS:-}" ]]; then die "$EXPORT_STALLED_CI"; fi
    die "$EXPORT_STALLED"
  elif (( status != 0 )); then
    tail -40 "$OUT/export.log" >&2
    die "the export failed, full log in $OUT/export.log"
  fi
  grep -E "EXPORT SUCCEEDED" "$OUT/export.log" || die "xcodebuild exited 0 without EXPORT SUCCEEDED ($OUT/export.log)"
  [[ -d "$APP" ]] || die "the export holds no $APP"
}

# resolve_packages: resolves the app's Swift packages (Sparkle, at the commit App/project.yml pins) into
# $OUT/SourcePackages, under its own time limit, before anything is signed.
resolve_packages() {
  local status=0
  step "Resolve the Swift packages (Sparkle, from GitHub)"
  run_with_limit "$RESOLVE_LIMIT_SECONDS" "$OUT/resolve.log" \
    xcodebuild -resolvePackageDependencies -project App/mdPreview.xcodeproj -scheme mdPreview \
      -clonedSourcePackagesDirPath "$OUT/SourcePackages" || status=$?
  if (( status == 124 )); then die "$RESOLVE_STALLED"; fi
  if (( status != 0 )); then
    tail -40 "$OUT/resolve.log" >&2
    die "resolving the Swift packages failed, full log in $OUT/resolve.log"
  fi
}

# build_tool <identity>: builds the terminal tool for arm64 in release, copies it to build/release/tool and signs it
# with the hardened runtime and a secure timestamp. A bare executable carries its identifier in the signature only.
build_tool() {
  local identity="$1" bin
  step "Build the terminal tool (release, arm64)"
  if ! swift build -c release --arch arm64 --product mdpreview --scratch-path "$OUT/swift-build" >"$OUT/swift-build.log" 2>&1 3>&-; then
    tail -40 "$OUT/swift-build.log" >&2
    die "swift build failed, full log in $OUT/swift-build.log"
  fi
  bin=$(swift build -c release --arch arm64 --product mdpreview --scratch-path "$OUT/swift-build" --show-bin-path)
  [[ -x "$bin/mdpreview" ]] || die "swift build produced no $bin/mdpreview"
  mkdir -p "$(dirname "$TOOL")"
  cp "$bin/mdpreview" "$TOOL"

  step "Sign the terminal tool"
  codesign --force --options runtime --timestamp --identifier "$TOOL_IDENTIFIER" --sign "$identity" "$TOOL"
}

# ---- Packaging ----

# carrier_zip <path> <zip>: the file or bundle in a zip, which is what the notary service takes. For the app it is the
# way the ticket gets made (the ticket is then stapled to the app itself); for the bare terminal tool it is all there is.
carrier_zip() {
  /usr/bin/ditto -c -k --keepParent "$1" "$2"
}

# The terminal tool's archive, member by member in this order: the tool, the licence, the notices, the man page and the
# three shell completions. The Homebrew formula installs the last four from 0.2.0 on (Scripts/tap-files.sh).
TOOL_ARCHIVE_MEMBERS="mdpreview LICENSE THIRD-PARTY-NOTICES.md mdpreview.1 completions/_mdpreview completions/mdpreview.bash completions/mdpreview.fish"

# make_tool_archive <tool> <licence> <notices> <packaging-dir> <archive.tar.gz> <epoch>: the terminal tool's archive, the
# same bytes whenever the same files and epoch go in. (Two full release runs differ all the same: each signs with a
# fresh secure timestamp, so the tool's bytes differ.) <packaging-dir> is the repository's Packaging folder, holding
# man/mdpreview.1 and completions/; a missing file there stops it before anything is written. It is made from copies
# in a temporary folder, with the owner (root:wheel), the modes (755 for the tool, 644 for the rest), the order and the
# times fixed, no extended attributes or AppleDouble files, the ustar format (whose headers hold only the one time) and
# no timestamp in the gzip header, which bsdtar otherwise writes. Only the members are archived, not their folder.
make_tool_archive() {
  local tool="$1" licence="$2" notices="$3" packaging="$4" out="$5" epoch="$6" stage stamp out_abs source
  for source in man/mdpreview.1 completions/_mdpreview completions/mdpreview.bash completions/mdpreview.fish; do
    [[ -f "$packaging/$source" ]] || { echo "error: $packaging/$source not found" >&2; return 1; }
  done
  stage=$(mktemp -d "${TMPDIR:-/tmp}/mdpreview-archive.XXXXXX")
  mkdir "$stage/completions"
  cp "$tool" "$stage/mdpreview"
  cp "$licence" "$stage/LICENSE"
  cp "$notices" "$stage/THIRD-PARTY-NOTICES.md"
  cp "$packaging/man/mdpreview.1" "$stage/mdpreview.1"
  cp "$packaging/completions/_mdpreview" "$packaging/completions/mdpreview.bash" "$packaging/completions/mdpreview.fish" \
    "$stage/completions/"
  chmod 755 "$stage/mdpreview"
  (cd "$stage" && chmod 644 LICENSE THIRD-PARTY-NOTICES.md mdpreview.1 completions/*)
  stamp=$(TZ=UTC date -j -r "$epoch" '+%Y%m%d%H%M.%S')
  # shellcheck disable=SC2086 # the member list is split into its words on purpose
  (cd "$stage" && TZ=UTC touch -t "$stamp" $TOOL_ARCHIVE_MEMBERS)
  out_abs="$(cd "$(dirname "$out")" && pwd)/$(basename "$out")"
  rm -f "$out_abs"
  (
    cd "$stage"
    # shellcheck disable=SC2086 # as above
    COPYFILE_DISABLE=1 tar --format ustar --uid 0 --gid 0 --uname root --gname wheel --no-xattrs --no-mac-metadata \
      --options 'gzip:!timestamp' -czf "$out_abs" $TOOL_ARCHIVE_MEMBERS
  )
  rm -rf "$stage"
}

# archive_members_are_expected <archive.tar.gz>: whether the archive holds exactly TOOL_ARCHIVE_MEMBERS, in that order,
# and nothing else; says what it holds when it does not.
archive_members_are_expected() {
  local held
  held=$(tar -tzf "$1" | paste -sd ' ' -) || return 1
  [[ "$held" == "$TOOL_ARCHIVE_MEMBERS" ]] || { echo "the archive holds: $held" >&2; return 1; }
}

# sign_dmg <dmg> <identity>: the disk image's own signature, with its identifier and a secure timestamp (no hardened
# runtime: that is for executables).
sign_dmg() {
  codesign --force --timestamp --identifier "$DMG_IDENTIFIER" --sign "$2" "$1"
}

# write_checksum <file>: <file>.sha256 holding the SHA-256 and the file's name, in the form shasum -c reads.
write_checksum() {
  (cd "$(dirname "$1")" && shasum -a 256 "$(basename "$1")") >"$1.sha256"
}

# write_notes <version> <dmg> <archive> <notes.md>: the release notes: the changelog's section for the version, the two
# checksums (read from their .sha256 files) and the two Homebrew commands.
write_notes() {
  local version="$1" dmg="$2" archive="$3" notes="$4"
  {
    if (( SKIP_NOTARY == 1 )); then
      echo "**UNNOTARISED desk build (RELEASE_SKIP_NOTARY=1): not a release; Gatekeeper rejects these files.**"
      echo
    fi
    "$SCRIPTS_DIR/changelog-section.sh" "$version"
    echo
    echo "## Checksums (SHA-256)"
    echo
    echo '```'
    cat "$dmg.sha256" "$archive.sha256"
    echo '```'
    echo
    echo "## Install with Homebrew"
    echo
    echo '```'
    echo "brew install jaydenk/tap/mdpreview"
    echo "brew install --cask jaydenk/tap/mdpreview-app"
    echo '```'
  } >"$notes"
}

# The attached DMG: its mount point, its whole-disk device and its file, for detach_dmg (and the cleanup trap).
MOUNT=""
DMG_DEVICE=""
DMG_IMAGE=""
EXTRACTED=""
# mount_dmg <dmg>: attaches the image read-only, hidden from Finder, at a mount point of its own, with diskutil image
# attach, and keeps its device. When the attach fails, diskutil's own message is shown and added to the report, any
# attachment of the image is released, and the run stops: nothing is left attached.
mount_dmg() {
  local plist said errors
  DMG_IMAGE="$1"
  MOUNT=$(mktemp -d "${TMPDIR:-/tmp}/mdpreview-dmg.XXXXXX")
  errors=$(mktemp "${TMPDIR:-/tmp}/mdpreview-attach.XXXXXX")
  if ! plist=$(diskutil image attach --plist --readOnly --nobrowse --mountPoint "$MOUNT" "$1" 2>"$errors"); then
    said=$(cat "$errors")
    rm -f "$errors"
    echo "diskutil image attach failed for $1:" >&2
    # shellcheck disable=SC2001 # a per-line prefix is not a plain substitution
    sed 's/^/  /' <<<"${said:-(no message)}" >&2
    if [[ -n "${REPORT:-}" && -d "$(dirname "$REPORT")" ]]; then
      { echo; echo "== DMG: attach read-only (failed)"; echo "\$ diskutil image attach --plist --readOnly --nobrowse --mountPoint $MOUNT $1"; echo "${said:-(no message)}"; } >>"$REPORT"
    fi
    detach_dmg || true
    die "couldn't attach $1 read-only: ${said:-diskutil gave no message}"
  fi
  rm -f "$errors"
  if ! DMG_DEVICE=$(whole_disk <<<"$plist"); then
    detach_dmg || true
    die "diskutil image attach named no device for $1"
  fi
}
# detach_dmg: detaches the DMG by its device, then releases any other attachment of the same file, and removes the mount
# point. Fails, after saying why on standard error, if the image is still attached.
detach_dmg() {
  local status=0
  if [[ -n "$DMG_DEVICE" ]]; then diskutil eject "$DMG_DEVICE" >&2 || true; fi
  if [[ -n "$DMG_IMAGE" ]]; then eject_image "$DMG_IMAGE" || status=1; fi
  # A failed attach can leave diskutil's marker file in the mount point; with the image detached it is an empty folder.
  if [[ -n "$MOUNT" ]] && (( status == 0 )); then rm -f "$MOUNT/.autodiskmounted"; rmdir "$MOUNT" 2>/dev/null || true; fi
  MOUNT="" DMG_DEVICE="" DMG_IMAGE=""
  return "$status"
}

# dmg_holds_app_and_link: the mounted DMG holds mdPreview.app and an Applications link to /Applications, nothing else.
dmg_holds_app_and_link() {
  local listing
  listing=$(find "$MOUNT" -mindepth 1 -maxdepth 1 ! -name .fseventsd ! -name .Trashes ! -name .DS_Store -exec basename {} \; \
    | LC_ALL=C sort | paste -sd ' ' -)
  [[ "$listing" == "Applications mdPreview.app" ]] || { echo "the DMG holds: $listing"; return 1; }
  [[ -L "$MOUNT/Applications" && "$(readlink "$MOUNT/Applications")" == "/Applications" ]] \
    || { echo "Applications isn't a link to /Applications"; return 1; }
  [[ -d "$MOUNT/mdPreview.app" ]] || { echo "mdPreview.app isn't an app bundle"; return 1; }
  echo "the DMG holds mdPreview.app and an Applications link to /Applications"
}

# has_timestamp <path>: a secure timestamp ("Timestamp="; an ad hoc or untimestamped signature has only "Signed Time").
has_timestamp() {
  local sig
  sig=$(signature "$1")
  grep -E '^Timestamp=' <<<"$sig"
}

# gatekeeper_accepts <spctl arguments…>: spctl must say accepted, with source=Notarized Developer ID.
gatekeeper_accepts() {
  local said
  said=$(spctl "$@" 2>&1 || true)
  echo "$said"
  grep -qE ': accepted$' <<<"$said" && grep -qxF "$NOTARISED_SOURCE" <<<"$said"
}
# gatekeeper_status: whether Gatekeeper's assessments are enabled on this machine (spctl --status), recorded in the report
# and never a verdict. With assessments disabled, none of the three spctl checks can report "source=Notarized Developer
# ID", so the report says why before the first of them fails.
gatekeeper_status() { spctl --status 2>&1 || true; }
spctl_open() { gatekeeper_accepts -a -t open --context context:primary-signature -vvv "$1"; }
spctl_exec() { gatekeeper_accepts -a -t exec -vvv "$1"; }

# ticket_is_visible <path>: Apple's records hold a notarisation ticket for this code. --check-notarization makes codesign
# ask online; a bare executable has nowhere to carry a stapled ticket, so there is no other source.
ticket_is_visible() { codesign --verify --strict -R="notarized" --check-notarization "$1"; }

# tool_is_notarised <path>: Gatekeeper's verdict on the bare terminal tool. The first notarised run (2026-12-08) showed
# that the ticket is not visible to the online lookup at the moment the notary service answers Accepted: codesign and
# spctl both said "Unnotarized Developer ID" for about four minutes, then both passed with nothing changed. So this
# waits, within a limit, for the ticket to be visible, and then asks Gatekeeper, which is the verdict.
tool_is_notarised() {
  local waited=0
  until ticket_is_visible "$1" 2>/dev/null; do
    if (( waited >= TICKET_LIMIT_SECONDS )); then
      echo "no notarisation ticket for $1 is visible online after $waited seconds; codesign says:"
      ticket_is_visible "$1" || true
      return 1
    fi
    sleep "$TICKET_POLL_SECONDS"
    waited=$((waited + TICKET_POLL_SECONDS))
  done
  echo "the notarisation ticket was visible online after about $waited seconds"
  gatekeeper_accepts -a -t install -vvv "$1"
}

# syspolicy_run <path> <name>: syspolicy_check distribution, the checks macOS runs on a file at launch (Gatekeeper,
# XProtect and more). Its JSON goes to build/release/syspolicy-<name>.json and everything else it says (with --json,
# its human-readable text) to syspolicy-<name>.err; both are kept, and the workflow uploads them with the report. Its
# exit status is not the verdict (it exits 70 when it has findings, Warnings included): the JSON is.
syspolicy_run() {
  syspolicy_check distribution "$1" --json --verbose >"$OUT/syspolicy-$2.json" 2>"$OUT/syspolicy-$2.err" || true
}

# syspolicy_show <name>: the two files syspolicy_run kept, in full, for the report.
syspolicy_show() {
  local file
  for file in "$OUT/syspolicy-$1.json" "$OUT/syspolicy-$1.err"; do
    echo "kept as $file:"
    if [[ -s "$file" ]]; then sed 's/^/  /' "$file"; else echo "  (empty)"; fi
  done
}

# syspolicy_passes <path> <name>: syspolicy_check on the path, strictly: anything above Warning fails, "Internal Xprotect
# Error" included. Its output is kept under the name (syspolicy_run) and shown.
syspolicy_passes() {
  syspolicy_run "$1" "$2"
  syspolicy_show "$2"
  syspolicy_findings_pass "$OUT/syspolicy-$2.json"
}

# The short error syspolicy_check gives when XProtect itself fails, not when it finds malware ("Known Malware"): its own
# advice for it is "Please take a sysdiagnose and file a Feedback using Feedback Assistant.app".
XPROTECT_INTERNAL_ERROR="Internal Xprotect Error"
# What the report says when the control shows that XProtect cannot assess a disk image here (dmg_syspolicy_passes).
XPROTECT_CANNOT_ASSESS="XProtect cannot assess disk images on this machine: a throwaway disk image made on the spot gets the same \"$XPROTECT_INTERNAL_ERROR\", so the DMG's syspolicy_check was not a test of the release. syspolicy_check on the stapled app (above) and the desk check in docs/release-checklist.md cover it."

# dmg_syspolicy_passes <dmg>: syspolicy_check on the DMG (kept as syspolicy-dmg). It passes as syspolicy_passes does,
# with one exception. On 8 December 2026 GitHub's hosted runner (image xcode-27-arm64 20261123, macOS 27.0.1, a virtual
# Mac with system integrity protection off, XProtect 5287) gave "Internal Xprotect Error" for every disk image: other
# vendors' notarised, stapled DMGs that Gatekeeper accepts got it as their only finding, so did an ad hoc DMG made there,
# and the runner's log showed XProtect failing on the disk-image type before reading any content. Apps on that runner,
# and this DMG on a Mac with XProtect 5377, gave no findings. So when the DMG's only findings above Warning are that
# error, a throwaway disk image is checked the same way (syspolicy_control_has_internal_error): if it gets the error too,
# the tool can't assess disk images here, and the report says so and the check passes. Any other finding, a control that
# doesn't get the error or can't be made, or output that isn't JSON, fails.
dmg_syspolicy_passes() {
  syspolicy_passes "$1" dmg && return 0
  syspolicy_only_internal_error "$OUT/syspolicy-dmg.json" || return 1
  echo "the DMG's only finding above Warning is \"$XPROTECT_INTERNAL_ERROR\"; checking a throwaway disk image the same way"
  if ! syspolicy_control_has_internal_error; then
    echo "the control did not show XProtect failing on every disk image here, so the DMG's finding stands"
    return 1
  fi
  echo "$XPROTECT_CANNOT_ASSESS"
}

# syspolicy_only_internal_error <json>: pure. Every finding above Warning is a Fatal "Internal Xprotect Error", and there
# is at least one.
syspolicy_only_internal_error() {
  local json="$1" i=0 level internal=0
  json_has "$json" output || return 1
  while json_has "$json" "output.$i"; do
    level=$(json_value "$json" "output.$i.SyspolicyCheckErrorLevel")
    if [[ "$level" != Warning ]]; then
      [[ "$level" == Fatal && "$(json_value "$json" "output.$i.SyspolicyCheckShortError")" == "$XPROTECT_INTERNAL_ERROR" ]] || return 1
      internal=$((internal + 1))
    fi
    i=$((i + 1))
  done
  (( internal > 0 ))
}

# syspolicy_has_internal_error <json>: pure. One of the findings is a Fatal "Internal Xprotect Error" (others may be
# there too: the control is signed ad hoc and not notarised).
syspolicy_has_internal_error() {
  local json="$1" i=0
  while json_has "$json" "output.$i"; do
    if [[ "$(json_value "$json" "output.$i.SyspolicyCheckErrorLevel")" == Fatal \
      && "$(json_value "$json" "output.$i.SyspolicyCheckShortError")" == "$XPROTECT_INTERNAL_ERROR" ]]; then
      return 0
    fi
    i=$((i + 1))
  done
  return 1
}

# syspolicy_control_has_internal_error: the control. Makes a small disk image with make-dmg.sh from a scratch folder
# holding one text file, signs it ad hoc (as the image seen on the runner was), runs syspolicy_check on it (kept as
# syspolicy-control) and succeeds only if it gets "Internal Xprotect Error". A subshell with its own traps, so on every
# exit, an interruption included, the image is released and the scratch folder removed.
syspolicy_control_has_internal_error() (
  scratch=""
  # shellcheck disable=SC2329 # run by the EXIT trap
  release_control() {
    [[ -n "$scratch" ]] || return 0
    if [[ -e "$scratch/control.dmg" ]] && ! eject_image "$scratch/control.dmg"; then
      echo "error: the control image $scratch/control.dmg is still attached; left in place"
      exit 1
    fi
    rm -rf "$scratch"
  }
  trap release_control EXIT
  trap 'exit 130' INT TERM
  scratch=$(mktemp -d "${TMPDIR:-/tmp}/mdpreview-control.XXXXXX") || { echo "couldn't make the control: no scratch folder"; exit 1; }
  mkdir "$scratch/content"
  echo "A throwaway disk image for syspolicy_check, made by Scripts/release.sh." >"$scratch/content/README.txt"
  if ! "$SCRIPTS_DIR/make-dmg.sh" "$scratch/content" "$scratch/control.dmg" >"$scratch/make.log" 2>&1 \
    || ! codesign --force --sign - "$scratch/control.dmg" >>"$scratch/make.log" 2>&1; then
    echo "couldn't make the control disk image:"
    sed 's/^/  /' "$scratch/make.log"
    exit 1
  fi
  syspolicy_run "$scratch/control.dmg" control
  echo "control: syspolicy_check distribution on a throwaway disk image"
  syspolicy_show control
  if ! json_has "$OUT/syspolicy-control.json" output; then
    echo "syspolicy_check gave no readable findings for the control"
    exit 1
  fi
  syspolicy_has_internal_error "$OUT/syspolicy-control.json"
)

# syspolicy_findings_pass <json>: the verdict on syspolicy_check's JSON, separate so it can be tried on canned output.
# A pass is {"output": []}, or findings that are all Warnings; anything above Warning fails, "Notary Ticket Missing"
# included: both artefacts are notarised.
syspolicy_findings_pass() {
  local json="$1" i=0 level blocking=0
  if ! json_has "$json" output; then
    echo "syspolicy_check gave no readable findings:"
    sed 's/^/  /' "$json"
    return 1
  fi
  while json_has "$json" "output.$i"; do
    level=$(json_value "$json" "output.$i.SyspolicyCheckErrorLevel")
    echo "syspolicy_check: $level: $(json_value "$json" "output.$i.SyspolicyCheckShortError"): $(json_value "$json" "output.$i.SyspolicyCheckLongError")"
    [[ "$level" == "Warning" ]] || blocking=$((blocking + 1))
    i=$((i + 1))
  done
  (( i > 0 )) || echo "syspolicy_check: no findings"
  (( blocking == 0 ))
}

# final_checks <version> <dmg> <archive>: what the finished artefacts must pass, each through report. The DMG's signature,
# its contents and the terminal tool inside the archive are checked always; what needs a notarised file (Gatekeeper's
# source, the stapled tickets, syspolicy_check) is skipped under RELEASE_SKIP_NOTARY.
final_checks() {
  local version="$1" dmg="$2" archive="$3" extracted
  report "Gatekeeper on this machine (spctl --status; recorded, not a check)" gatekeeper_status
  step "Final checks on the disk image"
  report "DMG: signature verifies" signature_verifies "$dmg" || die "the DMG's signature doesn't verify"
  report "DMG: signed by Developer ID Application, team $TEAM" signed_by_team "$dmg" || die "the DMG isn't signed by a Developer ID Application identity for $TEAM"
  report "DMG: identifier $DMG_IDENTIFIER" has_identifier "$dmg" "$DMG_IDENTIFIER" || die "the DMG's signing identifier isn't $DMG_IDENTIFIER"
  report "DMG: secure timestamp" has_timestamp "$dmg" || die "the DMG's signature has no secure timestamp"
  mount_dmg "$dmg"
  report "DMG: holds mdPreview.app and the Applications link" dmg_holds_app_and_link || die "the DMG's contents are wrong"
  report "DMG: the app inside verifies" signature_verifies "$MOUNT/mdPreview.app" || die "the app inside the DMG doesn't verify"
  if (( SKIP_NOTARY == 0 )); then
    report "DMG: Gatekeeper, $NOTARISED_SOURCE" spctl_open "$dmg" || die "Gatekeeper doesn't accept the DMG as notarised Developer ID"
    report "app in the DMG: Gatekeeper, $NOTARISED_SOURCE" spctl_exec "$MOUNT/mdPreview.app" || die "Gatekeeper doesn't accept the app in the DMG as notarised Developer ID"
    validate_ticket "$MOUNT/mdPreview.app" "the app in the DMG"
    validate_ticket "$dmg" "the DMG"
    report "DMG: syspolicy_check distribution" dmg_syspolicy_passes "$dmg" || die "syspolicy_check distribution found a problem with the DMG (its output is kept in $OUT/syspolicy-dmg.json and .err)"
  else
    echo "RELEASE_SKIP_NOTARY=1: Gatekeeper's source, the stapled tickets and syspolicy_check were not checked"
  fi
  detach_dmg || die "couldn't detach $dmg"

  step "Final checks on the terminal tool's archive"
  extracted=$(mktemp -d "${TMPDIR:-/tmp}/mdpreview-extract.XXXXXX")
  EXTRACTED="$extracted"
  tar -xzf "$archive" -C "$extracted" || die "couldn't extract $archive"
  report "archive: holds $TOOL_ARCHIVE_MEMBERS, in that order" archive_members_are_expected "$archive" || die "the archive's contents are wrong"
  report "extracted mdpreview: signature verifies" signature_verifies "$extracted/mdpreview" || die "the extracted tool's signature doesn't verify"
  report "extracted mdpreview: identifier $TOOL_IDENTIFIER" has_identifier "$extracted/mdpreview" "$TOOL_IDENTIFIER" || die "the extracted tool's identifier isn't $TOOL_IDENTIFIER"
  report "extracted mdpreview: version $version" tool_version_is "$version" "$extracted/mdpreview" || die "the extracted tool's version isn't $version"
  if (( SKIP_NOTARY == 0 )); then
    report "extracted mdpreview: Gatekeeper, $NOTARISED_SOURCE" tool_is_notarised "$extracted/mdpreview" || die "Gatekeeper doesn't accept the extracted tool as notarised Developer ID"
  fi
  rm -rf "$extracted"
  EXTRACTED=""
}

# notarise_app: the exported app goes to the notary service as a zip, a carrier only; its ticket is then stapled to the
# app itself, and its signature is checked again (stapling adds the ticket to the bundle and must leave it valid).
notarise_app() {
  local zip="$OUT/notary-carrier-app.zip"
  carrier_zip "$APP" "$zip"
  notarise "$zip" "$OUT/notary-log-app.json"
  rm -f "$zip"
  step "Staple the app"
  xcrun stapler staple "$APP"
  validate_ticket "$APP" "the stapled app"
  report "mdPreview.app: signature still verifies after stapling" signature_verifies "$APP" || die "stapling broke the app's signature"
  report "mdPreview.app: syspolicy_check distribution" syspolicy_passes "$APP" app || die "syspolicy_check distribution found a problem with the stapled app (its output is kept in $OUT/syspolicy-app.json and .err)"
}

# package_dmg <dmg>: the disk image of the (stapled) app, signed, notarised and stapled itself.
package_dmg() {
  local dmg="$1" identity="$2"
  step "Make the disk image"
  report "DMG: created" "$SCRIPTS_DIR/make-dmg.sh" "$APP" "$dmg" || die "make-dmg.sh couldn't make the disk image (its messages are above and in $REPORT)"
  sign_dmg "$dmg" "$identity"
  if (( SKIP_NOTARY == 0 )); then
    notarise "$dmg" "$OUT/notary-log-dmg.json"
    step "Staple the disk image"
    xcrun stapler staple "$dmg"
    validate_ticket "$dmg" "the stapled DMG"
  fi
}

# package_tool <archive>: the terminal tool is zipped as a carrier and notarised. A bare executable can't be stapled (a
# ticket attaches only to a bundle, a package or a disk image), so the archive holds the signed tool and Gatekeeper finds
# the notarisation by asking the notary service online. The same files and commit time give the same archive; two full runs still differ, as the tool is signed afresh.
package_tool() {
  local archive="$1" zip="$OUT/notary-carrier-tool.zip"
  if (( SKIP_NOTARY == 0 )); then
    step "Zip the terminal tool for the notary service"
    carrier_zip "$TOOL" "$zip"
    notarise "$zip" "$OUT/notary-log-tool.json"
    rm -f "$zip"
  fi
  step "Archive the terminal tool"
  make_tool_archive "$TOOL" LICENSE THIRD-PARTY-NOTICES.md Packaging "$archive" "$(git log -1 --format=%ct)"
}

# ---- Sparkle: the update's signature and the appcast ----

# ed_sign <sign_update arguments…>: Sparkle's sign_update with the update key: UPDATE_KEY on its standard input
# (--ed-key-file -, which Sparkle's documentation gives for CI; printf is a shell builtin, so the key is in no process's
# argument list), or at a desk without it, the key in the login keychain under UPDATE_KEY_ACCOUNT. Local and quick: no network, and on CI no
# keychain to wait on.
#
# Nothing sign_update prints reaches the log or the report while the key is in hand: its standard output and error
# are captured together into a variable, never echoed. On failure (and Sparkle's sign_update quotes the text it was
# given when it can't decode a key: "ERROR! Failed to decode base64 encoded key data from: …") only a fixed message is
# printed. With -p, what it printed is passed on only if it is exactly a signature (88 characters of base64). At a desk
# without the secret, its messages (keychain errors, which never hold the key) are shown.
ed_sign() {
  local said status=0
  [[ -x "$SPARKLE_BIN/sign_update" ]] || { echo "error: Sparkle's sign_update isn't at $SPARKLE_BIN/sign_update" >&2; return 1; }
  if [[ -n "$UPDATE_KEY" ]]; then
    said=$(printf '%s\n' "$UPDATE_KEY" | "$SPARKLE_BIN/sign_update" --ed-key-file - "$@" 2>&1) || status=$?
    if (( status != 0 )); then
      echo "error: sign_update failed (exit $status); its output is withheld, as it can quote the key" >&2
      return 1
    fi
  else
    said=$("$SPARKLE_BIN/sign_update" --account "$UPDATE_KEY_ACCOUNT" "$@" 2>&1) || status=$?
    if (( status != 0 )); then
      # shellcheck disable=SC2001 # a per-line prefix is not a plain substitution
      sed 's/^/  sign_update: /' <<<"$said" >&2
      echo "error: sign_update failed (exit $status)" >&2
      return 1
    fi
  fi
  if [[ "${1:-}" == -p ]]; then
    [[ "$said" =~ ^[A-Za-z0-9+/]{86}==$ ]] || { echo "error: sign_update -p didn't print a signature" >&2; return 1; }
    echo "$said"
  fi
}

# ed25519_verifies <public-key> <signature> <file>: the signature verifies with that public key (Scripts/ed25519-verify.swift,
# CryptoKit). sign_update can only check against the private key's own public key, so this is what proves the update is
# signed with the key the app carries, as every installed copy will check it.
ed25519_verifies() { xcrun swift "$SCRIPTS_DIR/ed25519-verify.swift" "$@"; }

# update_key_scratch: writes a small file of fixed text in $OUT for update_key_signs to sign, and prints its path.
update_key_scratch() {
  local scratch="$OUT/update-key-check.txt"
  echo "mdPreview: the update key signs what App/Info.plist's public key verifies" >"$scratch"
  echo "$scratch"
}

# update_key_signs <public-key> <file>: signs the file with the update key (ed_sign, the build's own sign_update) and
# verifies the signature with the public key (ed25519_verifies), so a wrong key (the public key pasted into the secret,
# say, which is_private_key cannot tell from a private one) is found straight after the packages are resolved, before
# the archive and any notary submission, in a dry run as in a release. Neither message names any part of either key,
# and ed_sign withholds what sign_update prints while the secret is in hand.
update_key_signs() {
  local public="$1" file="$2" signature
  step "Check the update key against App/Info.plist's public key"
  signature=$(ed_sign -p "$file") \
    || die "sign_update couldn't sign with the update key; set it again as $UPDATE_KEY_STEP says"
  ed25519_verifies "$public" "$signature" "$file" >/dev/null 2>&1 \
    || die "the update key isn't the private half of the public key in App/Info.plist (SUPublicEDKey); set it again as $UPDATE_KEY_STEP says"
  echo "update key: its signature verifies with App/Info.plist's SUPublicEDKey"
}

# sign_update_feed <version> <dmg> <appcast>: signs the stapled DMG for Sparkle and writes the appcast for it, then signs
# the appcast (the app requires a signed feed) and checks both: the DMG's signature against the SUPublicEDKey of the
# app being released, the appcast's with sign_update --verify, and the appcast with xmllint. The enclosure is the DMG's
# address once the release is published; the length and signature are the stapled DMG's, so it must not change after.
sign_update_feed() {
  local version="$1" dmg="$2" appcast="$3" build minimum public signature length url notes
  step "Sign the update and write the appcast (Sparkle)"
  SPARKLE_BIN="$OUT/$SPARKLE_TOOLS"
  build=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP/Contents/Info.plist")
  minimum=$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" "$APP/Contents/Info.plist")
  public=$(/usr/libexec/PlistBuddy -c "Print :SUPublicEDKey" "$APP/Contents/Info.plist" 2>/dev/null || true)
  is_public_key "$public" || die "the built app carries no well-formed SUPublicEDKey"
  signature=$(ed_sign -p "$dmg") || die "sign_update couldn't sign $(basename "$dmg")"
  report "DMG: Sparkle signature verifies with the app's SUPublicEDKey" ed25519_verifies "$public" "$signature" "$dmg" \
    || die "the update key that signed the DMG isn't the one App/Info.plist's SUPublicEDKey names; see $UPDATE_KEY_STEP"
  length=$(stat -f %z "$dmg")
  url="$DOWNLOAD_BASE/v$version/mdPreview-$version.dmg"
  notes="$OUT/appcast-notes.md"
  "$SCRIPTS_DIR/changelog-section.sh" "$version" >"$notes"
  "$SCRIPTS_DIR/appcast.sh" "$version" "$build" "$url" "$length" "$signature" "$minimum" "$notes" >"$appcast" \
    || die "appcast.sh couldn't write the appcast"
  rm -f "$notes"
  ed_sign "$appcast" >/dev/null || die "sign_update couldn't sign the appcast"
  report "appcast: signature verifies (sign_update --verify)" ed_sign --verify "$appcast" || die "the appcast's signature doesn't verify"
  report "appcast: well-formed XML" xmllint --noout "$appcast" || die "the appcast isn't well-formed XML"
  report "appcast: offers $version (build $build) at $url" grep -F "url=\"$url\" length=\"$length\"" "$appcast" \
    || die "the appcast doesn't name the DMG's address and length"
}

# publish_artefacts <work folder> <out folder>: moves the finished files into place, the last act of a release. Every file
# is built and checked in the work folder under its final name, so a release that stops part-way leaves no file with a
# release name in the out folder.
publish_artefacts() {
  local work="$1" out="$2" file
  for file in "$work"/*; do mv "$file" "$out/"; done
  rmdir "$work"
}

main() {
  cd "$(dirname "${BASH_SOURCE[0]}")/.."
  # Standard output is kept for the two artefacts' paths, printed last; everything else goes to standard error.
  exec 3>&1 1>&2
  trap cleanup EXIT
  trap 'echo "error: interrupted"; exit 130' INT TERM
  capture_update_key

  NOTARY_PROFILE="${NOTARY_PROFILE:-mdpreview-notary}"
  notary_auth=(--keychain-profile "$NOTARY_PROFILE")
  if [[ -n "${NOTARY_KEYCHAIN:-}" ]]; then notary_auth+=(--keychain "$NOTARY_KEYCHAIN"); fi
  [[ "${RELEASE_SKIP_NOTARY:-}" != 1 ]] || SKIP_NOTARY=1
  if (( SKIP_NOTARY == 1 )); then refuse_skip_notary_in_ci; fi

  refuse_unless_clean
  local version identity suffix="" dmg archive
  version=$(Scripts/version.sh)
  refuse_unless_tag_matches "$version"
  refuse_unless_build_raised "$(project_build App/project.yml)"
  refuse_unless_update_key
  if [[ -n "${TAG_VERSION:-}" ]]; then
    Scripts/changelog-section.sh "$version" --require-date >/dev/null
  else
    Scripts/changelog-section.sh "$version" >/dev/null
  fi
  identity=$(developer_id_identity)
  echo "mdPreview $version from $(git rev-parse --short HEAD), signing as $identity"
  if (( SKIP_NOTARY == 1 )); then
    echo "RELEASE_SKIP_NOTARY=1: nothing goes to Apple"
    suffix="-unnotarised"
  else
    refuse_unless_notary_profile
  fi

  rm -rf "$OUT"
  mkdir -p "$OUT"
  {
    echo "mdPreview $version, commit $(git rev-parse HEAD)"
    echo "made $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  } >"$REPORT"

  build_app "$identity"
  build_tool "$identity"
  check_signed_tools "$version"

  # Built and checked in a work folder under their final names, and moved into place only when all of it has passed.
  mkdir -p "$OUT/work"
  dmg="$OUT/work/mdPreview-$version$suffix.dmg"
  archive="$OUT/work/mdpreview-$version-macos-arm64$suffix.tar.gz"
  if (( SKIP_NOTARY == 0 )); then notarise_app; fi
  package_dmg "$dmg" "$identity"
  # Before the tool goes to the notary service: nothing in it depends on the tool, and a failure here wastes less.
  sign_update_feed "$version" "$dmg" "$OUT/work/appcast$suffix.xml"
  package_tool "$archive"

  step "Checksums and release notes"
  write_checksum "$dmg"
  write_checksum "$archive"
  write_notes "$version" "$dmg" "$archive" "$OUT/work/notes$suffix.md"

  final_checks "$version" "$dmg" "$archive"

  publish_artefacts "$OUT/work" "$OUT"
  dmg="$OUT/$(basename "$dmg")"
  archive="$OUT/$(basename "$archive")"
  echo
  echo "Released $version: $dmg and $archive, with checksums, $OUT/notes$suffix.md and $OUT/appcast$suffix.xml (report: $REPORT)"
  echo "$PWD/$dmg" >&3
  echo "$PWD/$archive" >&3
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
