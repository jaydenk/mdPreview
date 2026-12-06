#!/usr/bin/env bash
# The shell tests for the release scripts, each run against files in a temporary folder (the scripts take the
# repository root from MDP_ROOT). Prints one ok or FAIL line per case and exits non-zero if any failed.
# Usage: Scripts/test-release.sh (no arguments).
set -euo pipefail

scripts="$(cd "$(dirname "$0")" && pwd)"
# release.sh defines only functions when it is sourced.
# shellcheck source=./release.sh
source "$scripts/release.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failures=0

# expect <wanted status> <text the output must contain, or ""> <case> <command...>
expect() {
  local want="$1" needle="$2" name="$3"; shift 3
  local got=0 said
  said=$("$@" 2>&1) || got=$?
  if [[ "$got" == "$want" && ( -z "$needle" || "$said" == *"$needle"* ) ]]; then
    echo "ok: $name" >&2
  else
    echo "FAIL: $name (exit $got, wanted $want; output:)" >&2
    # shellcheck disable=SC2001 # a per-line prefix is not a plain substitution
    sed 's/^/    /' <<<"$said" >&2
    failures=$((failures + 1))
  fi
}

# expect_absent <case> <text the output must not contain> <command...>
expect_absent() {
  local name="$1" needle="$2"; shift 2
  local said
  said=$("$@" 2>&1) || true
  if [[ "$said" != *"$needle"* ]]; then
    echo "ok: $name" >&2
  else
    echo "FAIL: $name (output contains '$needle':)" >&2
    # shellcheck disable=SC2001 # a per-line prefix is not a plain substitution
    sed 's/^/    /' <<<"$said" >&2
    failures=$((failures + 1))
  fi
}

# env_call <NAME=value>... <function> [arguments...]: runs a function with those variables set (an empty value counts as
# unset for the refusals, which test with -n), in a subshell.
env_call() {
  (
    while [[ "$1" == *=* ]]; do export "${1?}"; shift; done
    "$@"
  )
}

# A repository root holding just the files version.sh reads: <project version> <terminal version> <plist short version>.
make_root() {
  local dir="$work/$1"
  mkdir -p "$dir/App" "$dir/Sources/MDPreviewTerminal"
  printf 'name: mdPreview\ntargets:\n  mdPreview:\n    settings:\n      base:\n        MARKETING_VERSION: "%s"\n        CURRENT_PROJECT_VERSION: "1"\n' "$2" >"$dir/App/project.yml"
  printf 'enum Arguments {\n    public static let version = "%s"\n}\n' "$3" >"$dir/Sources/MDPreviewTerminal/Arguments.swift"
  printf '<plist><dict>\n\t<key>CFBundleShortVersionString</key>\n\t<string>%s</string>\n</dict></plist>\n' "$4" >"$dir/App/Info.plist"
  echo "$dir"
}

version() { MDP_ROOT="$1" "$scripts/version.sh"; }
section() { local root="$1"; shift; MDP_ROOT="$root" "$scripts/changelog-section.sh" "$@"; }
# A repository root holding just a changelog, given as its text.
make_changelog() {
  mkdir -p "$work/$1"
  printf '%s' "$2" >"$work/$1/CHANGELOG.md"
  echo "$work/$1"
}

echo "version.sh:" >&2
agree=$(make_root agree 0.1.0 0.1.0 0.1.0)
expect 0 "0.1.0" "all three agree: prints the version" version "$agree"
expect_absent "all three agree: prints nothing else" "error" version "$agree"
# shellcheck disable=SC2016 # the plist holds the literal text $(MARKETING_VERSION)
variable=$(make_root variable 0.1.0 0.1.0 '$(MARKETING_VERSION)')
expect 0 "0.1.0" "Info.plist reading \$(MARKETING_VERSION) agrees" version "$variable"
# shellcheck disable=SC2016 # as above
terminal=$(make_root terminal 0.2.0 0.1.0 '$(MARKETING_VERSION)')
expect 1 "Arguments.swift" "terminal version differs: exit 1, names Arguments.swift" version "$terminal"
expect 1 "project.yml" "terminal version differs: names project.yml" version "$terminal"
plist=$(make_root plist 0.1.0 0.1.0 0.0.9)
expect 1 "Info.plist" "Info.plist version differs: exit 1, names Info.plist" version "$plist"
expect 1 "project.yml" "Info.plist version differs: names project.yml" version "$plist"
missing=$(make_root missing 0.1.0 0.1.0 0.1.0)
printf 'name: mdPreview\n' >"$missing/App/project.yml"
expect 1 "MARKETING_VERSION" "no MARKETING_VERSION: exit 1" version "$missing"

echo "changelog-section.sh:" >&2
unreleased=$(make_changelog unreleased '# Changelog

## [0.2.0] - Unreleased

### Added

- A newer thing.

## [0.1.0] - 2026-12-06

### Added

- The app.
- The terminal tool.

### Fixed

- A bug.

[0.1.0]: https://example.invalid/0.1.0
')
expect 0 "- The app." "section present: prints its body" section "$unreleased" 0.1.0
expect_absent "section present: no heading" "## [0.1.0]" section "$unreleased" 0.1.0
expect_absent "section present: stops at the next heading" "A newer thing" section "$unreleased" 0.1.0
expect_absent "section present: stops at the link reference" "example.invalid" section "$unreleased" 0.1.0
expect 1 "no section for 0.3.0" "section missing: exit 1" section "$unreleased" 0.3.0
expect 0 "A newer thing" "last section before older ones: body only" section "$unreleased" 0.2.0
empty=$(make_changelog empty '# Changelog

## [0.1.0] - 2026-12-06

## [0.0.1] - 2026-01-01

- Older.
')
expect 1 "empty" "section empty: exit 1" section "$empty" 0.1.0
headings=$(make_changelog headings '# Changelog

## [0.1.0] - 2026-12-06

### Added

### Fixed

## [0.0.1] - 2026-01-01

- Older.
')
expect 1 "no entries" "only sub-headings with nothing under them: exit 1" section "$headings" 0.1.0
prefix=$(make_changelog prefix '# Changelog

## [0.1.01] - 2026-12-06

- Not it.
')
expect 1 "no section for 0.1.0" "a longer version is not a match" section "$prefix" 0.1.0
nofile="$work/nofile"; mkdir -p "$nofile"
expect 1 "CHANGELOG.md" "no changelog: exit 1" section "$nofile" 0.1.0
draft=$(make_changelog draft '# Changelog

## [0.1.0] - Unreleased

- The app.
')
expect 0 "- The app." "Unreleased without --require-date: exit 0" section "$draft" 0.1.0
expect 1 "date" "Unreleased with --require-date: exit 1" section "$draft" 0.1.0 --require-date
dated=$(make_changelog dated '# Changelog

## [0.1.0] - 2026-12-06

- The app.
')
expect 0 "- The app." "2026-12-06 with --require-date: exit 0" section "$dated" 0.1.0 --require-date
badly=$(make_changelog badly '# Changelog

## [0.1.0] - 2026-13-45x

- The app.
')
expect 1 "date" "malformed date with --require-date: exit 1" section "$badly" 0.1.0 --require-date
expect 2 "usage" "no version: usage error" section "$dated"

echo "release.sh refusals:" >&2
# A git repository in a temporary folder, with one commit; the refusals look at the current directory's repository.
make_repo() {
  local dir="$work/$1"
  mkdir -p "$dir"
  git -C "$dir" init --quiet
  echo "tracked" >"$dir/file.txt"
  git -C "$dir" add file.txt
  git -C "$dir" -c user.name=test -c user.email=test@example.invalid commit --quiet -m "first"
  echo "$dir"
}
in_dir() { (cd "$1" && shift && "$@"); }
clean_repo=$(make_repo clean)
expect 0 "" "refuse_unless_clean: passes in a clean repository" in_dir "$clean_repo" refuse_unless_clean
dirty_repo=$(make_repo dirty)
echo "stray" >"$dirty_repo/untracked.txt"
expect 1 "untracked.txt" "refuse_unless_clean: dies for an untracked file, naming it" in_dir "$dirty_repo" refuse_unless_clean
edited_repo=$(make_repo edited)
echo "changed" >"$edited_repo/file.txt"
expect 1 "file.txt" "refuse_unless_clean: dies for an edited tracked file" in_dir "$edited_repo" refuse_unless_clean
ignored_repo=$(make_repo ignored)
echo "build/" >"$ignored_repo/.gitignore"
git -C "$ignored_repo" add .gitignore
git -C "$ignored_repo" -c user.name=test -c user.email=test@example.invalid commit --quiet -m "ignore build"
mkdir -p "$ignored_repo/build" && echo "output" >"$ignored_repo/build/out"
expect 0 "" "refuse_unless_clean: ignores git-ignored files" in_dir "$ignored_repo" refuse_unless_clean
expect 1 "0.2.0" "refuse_unless_tag_matches: dies for TAG_VERSION 0.2.0 against 0.1.0" env_call TAG_VERSION=0.2.0 refuse_unless_tag_matches 0.1.0
expect 0 "" "refuse_unless_tag_matches: passes when they agree" env_call TAG_VERSION=0.1.0 refuse_unless_tag_matches 0.1.0
expect 0 "" "refuse_unless_tag_matches: passes with no TAG_VERSION" env_call TAG_VERSION= refuse_unless_tag_matches 0.1.0
expect 1 "desk" "refuse_skip_notary_in_ci: dies with GITHUB_ACTIONS set" env_call RELEASE_SKIP_NOTARY=1 GITHUB_ACTIONS=true CI= refuse_skip_notary_in_ci
expect 1 "desk" "refuse_skip_notary_in_ci: dies with CI set" env_call RELEASE_SKIP_NOTARY=1 CI=true GITHUB_ACTIONS= refuse_skip_notary_in_ci
expect 0 "" "refuse_skip_notary_in_ci: passes at a desk" env_call RELEASE_SKIP_NOTARY=1 CI= GITHUB_ACTIONS= refuse_skip_notary_in_ci

echo "release.sh run_with_limit and report:" >&2
limit_log="$work/limit.log"
expect 124 "" "run_with_limit: a command over the limit is stopped, status 124" run_with_limit 1 "$limit_log" sleep 30
expect 3 "" "run_with_limit: a command under the limit keeps its own status" run_with_limit 20 "$limit_log" bash -c 'exit 3'
REPORT="$work/report.txt"
expect 0 "hello" "report: shows the output and succeeds" report "a check" echo hello
expect 1 "" "report: a failing check fails" report "a failing check" false
if grep -q "hello" "$REPORT" && grep -q "== a check" "$REPORT"; then
  echo "ok: report: the output and the title are in the report file" >&2
else
  echo "FAIL: report: the output and the title are in the report file" >&2
  failures=$((failures + 1))
fi

echo "release.sh has_no_entitlements:" >&2
# Ad hoc signed copies of a system tool, with the entitlements each case needs.
signed_copy() {
  local name="$1" plist="$2"
  cp /usr/bin/true "$work/$name"
  if [[ -n "$plist" ]]; then
    printf '%s' "$plist" >"$work/$name.plist"
    codesign --force --sign - --entitlements "$work/$name.plist" "$work/$name" 2>/dev/null
  else
    codesign --force --sign - "$work/$name" 2>/dev/null
  fi
  echo "$work/$name"
}
plist_head='<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0">'
expect 0 "no entitlement" "has_no_entitlements: a signature with none passes" has_no_entitlements "$(signed_copy plain "")"
expect 0 "no entitlement" "has_no_entitlements: an empty entitlements dictionary passes" has_no_entitlements "$(signed_copy empty "$plist_head<dict/></plist>")"
expect 1 "get-task-allow" "has_no_entitlements: get-task-allow fails" has_no_entitlements "$(signed_copy debuggable "$plist_head<dict><key>com.apple.security.get-task-allow</key><true/></dict></plist>")"

echo "release.sh notary_verdict:" >&2
canned() { printf '%s' "$2" >"$work/$1"; echo "$work/$1"; }
ID="2efe2717-52ef-43a5-96dc-0797e4ca1041"
# What notarytool submit --wait -f json prints, and the log notarytool log writes (it names the issues).
submit_accepted=$(canned submit-accepted.json "{\"id\":\"$ID\",\"message\":\"Processing complete\",\"status\":\"Accepted\"}")
submit_in_progress=$(canned submit-in-progress.json "{\"id\":\"$ID\",\"message\":\"Processing\",\"status\":\"In Progress\"}")
log_invalid=$(canned log-invalid.json "{\"logFormatVersion\":1,\"jobId\":\"$ID\",\"status\":\"Invalid\",\"statusSummary\":\"Archive contains critical validation errors\",\"issues\":[{\"severity\":\"error\",\"code\":null,\"path\":\"mdpreview.zip/mdpreview\",\"message\":\"The signature does not include a secure timestamp.\",\"docUrl\":null,\"architecture\":\"arm64\"},{\"severity\":\"error\",\"code\":null,\"path\":\"mdpreview.zip/mdpreview\",\"message\":\"The executable does not have the hardened runtime enabled.\",\"docUrl\":null,\"architecture\":\"arm64\"}]}")
log_accepted=$(canned log-accepted.json "{\"logFormatVersion\":1,\"jobId\":\"$ID\",\"status\":\"Accepted\",\"statusSummary\":\"Ready for distribution\",\"issues\":null}")
truncated=$(canned truncated.json "{\"id\":\"$ID\",\"message\":\"Process")
expect 0 "accepted" "notary_verdict: Accepted prints accepted" notary_verdict "$submit_accepted"
expect 0 "accepted" "notary_verdict: an Accepted log prints accepted" notary_verdict "$log_accepted"
expect 0 "rejected: Archive contains critical validation errors" "notary_verdict: Invalid prints rejected and the summary" notary_verdict "$log_invalid"
expect 0 "secure timestamp" "notary_verdict: Invalid lists the first issue" notary_verdict "$log_invalid"
expect 0 "hardened runtime" "notary_verdict: Invalid lists every issue" notary_verdict "$log_invalid"
expect 0 "unknown" "notary_verdict: a truncated file is unknown" notary_verdict "$truncated"
expect 0 "unknown" "notary_verdict: a wait that ran out (In Progress) is unknown" notary_verdict "$submit_in_progress"
expect 0 "unknown" "notary_verdict: a missing file is unknown" notary_verdict "$work/absent.json"

echo "release.sh notarise (notarytool stubbed):" >&2
OUT="$work/out"
mkdir -p "$OUT"
# shellcheck disable=SC2034 # read by notarise, which release.sh defines
notary_auth=(--keychain-profile test-profile)
STUB_VERDICT=Accepted
# xcrun replaced by a function: submit prints a reply, log writes a log to its last argument.
# shellcheck disable=SC2329 # called by notarise, which release.sh defines
xcrun() {
  [[ "$1" == notarytool ]] || return 99
  case "$2" in
    submit)
      echo "$*" >"$work/submit-arguments"
      if [[ "$STUB_VERDICT" == Hang ]]; then echo "$BASHPID" >"$work/hang-pid"; sleep 31; fi
      printf '{"id":"%s","message":"Processing complete","status":"%s"}' "$ID" "$STUB_VERDICT" ;;
    log)
      if [[ "$STUB_VERDICT" == Accepted ]]; then cat "$log_accepted" >"${!#}"; else cat "$log_invalid" >"${!#}"; fi ;;
  esac
}
carrier="$work/carrier.zip"; echo "zip" >"$carrier"
notary_log="$OUT/notary-log-test.json"
expect 0 "accepted" "notarise: an Accepted submission passes" notarise "$carrier" "$notary_log"
expect 0 "--keychain-profile test-profile --wait" "notarise: submits with the profile and waits" cat "$work/submit-arguments"
expect 0 "-f json" "notarise: asks for JSON output" cat "$work/submit-arguments"
expect 0 "" "notarise: the log is saved under the name given" test "$(json_value "$notary_log" jobId)" == "$ID"
STUB_VERDICT=Invalid
rm -f "$notary_log"
expect 1 "Archive contains critical validation errors" "notarise: an Invalid submission dies with the summary" notarise "$carrier" "$notary_log"
expect 1 "hardened runtime" "notarise: an Invalid submission shows the log's issues" notarise "$carrier" "$notary_log"
expect 0 "" "notarise: the log of a rejected submission is saved too" test -s "$notary_log"
STUB_VERDICT=Hang
rm -f "$notary_log"
expect 1 "time limit" "notarise: a notarytool that outlasts the limit dies with the time-limit message" \
  env_call NOTARY_LIMIT_SECONDS=2 notarise "$carrier" "$notary_log"
# The stub's own pid (it runs the sleep as a child), not a search by name that could match another process.
hang_pid=$(cat "$work/hang-pid" 2>/dev/null || true)
if [[ -z "$hang_pid" ]] || pgrep -P "$hang_pid" >/dev/null || kill -0 "$hang_pid" 2>/dev/null; then
  echo "FAIL: notarise: the stalled notarytool left a child process" >&2
  failures=$((failures + 1))
else
  echo "ok: notarise: the stalled notarytool left no child process" >&2
fi
unset -f xcrun

echo "release.sh syspolicy findings:" >&2
sp_clean=$(canned sp-clean.json '{"output": []}')
sp_warning=$(canned sp-warning.json '{"output": [{"SyspolicyCheckShortError" : "Adhoc Signed App", "SyspolicyCheckErrorLevel" : "Warning", "SyspolicyCheckLongError" : "This app is adhoc signed."}]}')
sp_fatal=$(canned sp-fatal.json '{"output": [{"SyspolicyCheckShortError" : "Notary Ticket Missing", "SyspolicyCheckErrorLevel" : "Fatal", "SyspolicyCheckLongError" : "A Notarization ticket is not stapled."}]}')
expect 0 "no findings" "syspolicy_findings_pass: no findings passes" syspolicy_findings_pass "$sp_clean"
expect 0 "Adhoc Signed App" "syspolicy_findings_pass: a Warning alone passes, and is shown" syspolicy_findings_pass "$sp_warning"
expect 1 "Notary Ticket Missing" "syspolicy_findings_pass: a Fatal finding fails" syspolicy_findings_pass "$sp_fatal"
expect 1 "no readable findings" "syspolicy_findings_pass: output that isn't JSON fails" syspolicy_findings_pass "$truncated"

echo "make-dmg.sh:" >&2
dummy_app="$work/mdPreview.app"
mkdir -p "$dummy_app/Contents/MacOS"
echo "not a program" >"$dummy_app/Contents/MacOS/mdPreview"
dmg="$work/test.dmg"
expect 0 "" "make-dmg.sh: builds a DMG from a folder named .app" "$scripts/make-dmg.sh" "$dummy_app" "$dmg"
expect 2 "usage" "make-dmg.sh: a missing app is a usage error" "$scripts/make-dmg.sh" "$work/none.app" "$work/none.dmg"
mount_dmg "$dmg"
expect 0 "the DMG holds mdPreview.app" "make-dmg.sh: the image holds the app and the link to /Applications" dmg_holds_app_and_link
if [[ "$(diskutil info "$MOUNT" 2>/dev/null | sed -n 's/^ *Volume Name: *//p')" == "mdPreview" ]]; then
  echo "ok: make-dmg.sh: the volume name is mdPreview" >&2
else
  echo "FAIL: make-dmg.sh: the volume name is not mdPreview" >&2
  failures=$((failures + 1))
fi
if touch "$MOUNT/stray" 2>/dev/null; then
  echo "FAIL: make-dmg.sh: the image mounts writable" >&2
  failures=$((failures + 1))
else
  echo "ok: make-dmg.sh: the image mounts read-only" >&2
fi
detach_dmg

echo "release.sh make_tool_archive:" >&2
tool_stub="$work/tool-stub"; echo "binary" >"$tool_stub"; chmod 755 "$tool_stub"
echo "licence text" >"$work/LICENSE-stub"; echo "notices text" >"$work/NOTICES-stub"
make_tool_archive "$tool_stub" "$work/LICENSE-stub" "$work/NOTICES-stub" "$work/first.tar.gz" 1796000000
sleep 1
# The same content in fresh files a second later: new mtimes on disk, and the same bytes in the archive.
cp "$tool_stub" "$work/tool-stub-2"; cp "$work/LICENSE-stub" "$work/LICENSE-stub-2"; cp "$work/NOTICES-stub" "$work/NOTICES-stub-2"
make_tool_archive "$work/tool-stub-2" "$work/LICENSE-stub-2" "$work/NOTICES-stub-2" "$work/second.tar.gz" 1796000000
if cmp -s "$work/first.tar.gz" "$work/second.tar.gz"; then
  echo "ok: make_tool_archive: the same files made a second apart give byte-identical archives" >&2
else
  echo "FAIL: make_tool_archive: the same files made a second apart give different archives" >&2
  failures=$((failures + 1))
fi
listing=$(TZ=UTC tar -tvzf "$work/first.tar.gz")
names=$(awk '{print $NF}' <<<"$listing" | paste -sd ' ' -)
expect 0 "mdpreview LICENSE THIRD-PARTY-NOTICES.md" "make_tool_archive: holds mdpreview, LICENSE and THIRD-PARTY-NOTICES.md, in that order" echo "$names"
expect 0 "root   wheel" "make_tool_archive: owner is root:wheel" echo "$listing"
expect 0 "-rwxr-xr-x" "make_tool_archive: the tool is executable" echo "$listing"
expect 0 "-rw-r--r--" "make_tool_archive: the documents are plain files" echo "$listing"
expect_absent "make_tool_archive: no AppleDouble or extended-attribute files" "._" echo "$names"
expect 0 "30 Nov 00:53" "make_tool_archive: the files carry the given time" echo "$listing"
make_tool_archive "$tool_stub" "$work/LICENSE-stub" "$work/NOTICES-stub" "$work/third.tar.gz" 1796000001
if cmp -s "$work/first.tar.gz" "$work/third.tar.gz"; then
  echo "FAIL: make_tool_archive: a different time gave the same archive" >&2
  failures=$((failures + 1))
else
  echo "ok: make_tool_archive: a different time gives a different archive" >&2
fi

echo "release.sh checksums and notes:" >&2
sums="$work/sums"; mkdir -p "$sums"
echo "image" >"$sums/mdPreview-0.1.0.dmg"; echo "tool" >"$sums/mdpreview-0.1.0-macos-arm64.tar.gz"
write_checksum "$sums/mdPreview-0.1.0.dmg"
write_checksum "$sums/mdpreview-0.1.0-macos-arm64.tar.gz"
expect 0 "  mdPreview-0.1.0.dmg" "write_checksum: the file is named in its .sha256, without a directory" cat "$sums/mdPreview-0.1.0.dmg.sha256"
expect 0 "" "write_checksum: shasum -c accepts it" bash -c "cd '$sums' && shasum -a 256 -c mdPreview-0.1.0.dmg.sha256"
notes_root=$(make_changelog notes '# Changelog

## [0.1.0] - 2026-12-06

### Added

- The app.
')
MDP_ROOT="$notes_root" write_notes 0.1.0 "$sums/mdPreview-0.1.0.dmg" "$sums/mdpreview-0.1.0-macos-arm64.tar.gz" "$sums/notes.md"
expect 0 "- The app." "write_notes: carries the changelog section" cat "$sums/notes.md"
expect 0 "$(shasum -a 256 "$sums/mdPreview-0.1.0.dmg" | cut -d' ' -f1)" "write_notes: carries the DMG's checksum" cat "$sums/notes.md"
expect 0 "$(shasum -a 256 "$sums/mdpreview-0.1.0-macos-arm64.tar.gz" | cut -d' ' -f1)" "write_notes: carries the archive's checksum" cat "$sums/notes.md"
expect 0 "brew install jaydenk/tap/mdpreview" "write_notes: carries the formula's command" cat "$sums/notes.md"
expect 0 "brew install --cask jaydenk/tap/mdpreview-app" "write_notes: carries the cask's command" cat "$sums/notes.md"
expect_absent "write_notes: no heading of the changelog's own" "## [0.1.0]" cat "$sums/notes.md"

echo "check-release-ref.sh:" >&2
refcheck="$scripts/../.github/scripts/check-release-ref.sh"
# A repository with main one commit past the first, a side branch off the first commit with one commit of its own, and
# a clone of it, whose origin/main is what the script compares against (as in the workflow's checkout).
origin="$work/ref-origin"
mkdir -p "$origin"
git -C "$origin" init --quiet --initial-branch=main
git -C "$origin" -c user.name=test -c user.email=test@example.invalid commit --quiet --allow-empty -m "first"
git -C "$origin" -c user.name=test -c user.email=test@example.invalid commit --quiet --allow-empty -m "second, on main"
main_sha=$(git -C "$origin" rev-parse HEAD)
git -C "$origin" checkout --quiet -b side HEAD~1
git -C "$origin" -c user.name=test -c user.email=test@example.invalid commit --quiet --allow-empty -m "side"
side_sha=$(git -C "$origin" rev-parse HEAD)
git -C "$origin" checkout --quiet main
refclone="$work/ref-clone"
git clone --quiet "$origin" "$refclone" 2>/dev/null
git -C "$refclone" fetch --quiet origin side
ref_check() { in_dir "$refclone" "$refcheck" "$@"; }
expect 0 "TAG_VERSION=0.1.0" "check-release-ref: a tag on main prints TAG_VERSION" ref_check refs/tags/v0.1.0 "$main_sha"
expect 0 "TAG_VERSION=12.30.4" "check-release-ref: multi-digit numbers are accepted" ref_check refs/tags/v12.30.4 "$main_sha"
tagged=$(in_dir "$refclone" "$refcheck" refs/tags/v0.1.0 "$main_sha" 2>/dev/null)
if [[ "$tagged" == "TAG_VERSION=0.1.0" ]]; then
  echo "ok: check-release-ref: standard output holds exactly TAG_VERSION=0.1.0" >&2
else
  echo "FAIL: check-release-ref: standard output was '$tagged'" >&2
  failures=$((failures + 1))
fi
expect 0 "TAG_VERSION=0.1.0" "check-release-ref: a tag on an older commit of main passes" ref_check refs/tags/v0.1.0 "$(git -C "$refclone" rev-parse HEAD~1)"
expect 1 "isn't on main" "check-release-ref: a tag on a side branch fails" ref_check refs/tags/v0.1.0 "$side_sha"
for malformed in v1 v1.2.3-rc1 vfoo v1.2 v1.2.3.4 1.2.3 'v1.2.3 '; do
  expect 1 "isn't of the form vX.Y.Z" "check-release-ref: the tag '$malformed' fails" ref_check "refs/tags/$malformed" "$main_sha"
done
dry=$(in_dir "$refclone" "$refcheck" refs/heads/main "$main_sha" 2>/dev/null)
if [[ -z "$dry" ]]; then
  echo "ok: check-release-ref: refs/heads/main prints nothing on standard output" >&2
else
  echo "FAIL: check-release-ref: refs/heads/main printed '$dry'" >&2
  failures=$((failures + 1))
fi
expect 0 "" "check-release-ref: refs/heads/main passes" ref_check refs/heads/main "$main_sha"
expect 1 "not refs/heads/other" "check-release-ref: refs/heads/other fails" ref_check refs/heads/other "$main_sha"
expect 1 "not refs/pull/1/merge" "check-release-ref: a pull request ref fails" ref_check refs/pull/1/merge "$main_sha"
expect 2 "usage" "check-release-ref: a missing argument is a usage error" ref_check refs/heads/main
nomain="$work/ref-nomain"
git init --quiet --initial-branch=main "$nomain"
git -C "$nomain" -c user.name=test -c user.email=test@example.invalid commit --quiet --allow-empty -m "first"
expect 1 "origin/main isn't in this checkout" "check-release-ref: a tag with no origin/main fails, saying why" \
  in_dir "$nomain" "$refcheck" refs/tags/v0.1.0 "$(git -C "$nomain" rev-parse HEAD)"

echo "signing-material.sh (a throwaway certificate and keychain, notarytool stubbed):" >&2
signing="$scripts/../.github/scripts/signing-material.sh"
# Only the user keychain search list is touched on this Mac, and only while a case runs; whatever happens, the trap puts
# it back as it was. Nothing is added to the login keychain: the certificate goes into a keychain of its own, in $work.
search_list_now() { security list-keychains -d user; }
original_search_list=$(search_list_now)
restore_search_list() {
  local paths=() line
  if [[ "$(search_list_now)" != "$original_search_list" ]]; then
    while IFS= read -r line; do
      line="${line#"${line%%[![:space:]]*}"}"; line="${line#\"}"; line="${line%\"}"
      if [[ -n "$line" ]]; then paths+=("$line"); fi
    done <<<"$original_search_list"
    security list-keychains -d user -s "${paths[@]}"
  fi
}
trap 'restore_search_list; rm -rf "$work"' EXIT
sign_dir="$work/signing"
mkdir -p "$sign_dir/bin"
# A self-signed code-signing certificate named like Developer ID's, and its .p12 (a throwaway password, not a secret).
cat >"$sign_dir/cert.cnf" <<'CONF'
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = Developer ID Application: Throwaway Test (X72LEXP4DY)
[ext]
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:false
CONF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 2 -config "$sign_dir/cert.cnf" \
  -keyout "$sign_dir/key.pem" -out "$sign_dir/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$sign_dir/key.pem" -in "$sign_dir/cert.pem" -passout pass:throwaway-password \
  -out "$sign_dir/cert.p12" 2>/dev/null
p12_base64=$(base64 <"$sign_dir/cert.p12" | tr -d '\n')
# A notarytool that records what it was asked and succeeds (or, with STUB_NOTARY_FAIL=store, refuses the credentials).
cat >"$sign_dir/bin/xcrun" <<'STUB'
#!/usr/bin/env bash
[[ "$1" == notarytool ]] || exit 99
shift
sub="$1"
case "$sub" in
  store-credentials)
    # Records everything but the password's value.
    out=(); skip=0
    for arg in "$@"; do
      if (( skip )); then skip=0; out+=("<password>"); continue; fi
      [[ "$arg" == --password ]] && skip=1
      out+=("$arg")
    done
    echo "${out[*]}" >>"$STUB_LOG"
    [[ "${STUB_NOTARY_FAIL:-}" != store ]] || exit 1 ;;
  history) echo "history $*" >>"$STUB_LOG" ;;
  *) exit 98 ;;
esac
STUB
chmod +x "$sign_dir/bin/xcrun"
# A security that records its arguments (never its standard input) and then runs the real one.
cat >"$sign_dir/bin/security" <<'WRAPPER'
#!/usr/bin/env bash
echo "$*" >>"$SECURITY_ARGV_LOG"
exec /usr/bin/security "$@"
WRAPPER
chmod +x "$sign_dir/bin/security"
# A second certificate file whose password holds a space, double quotes, a backslash, a percent sign and more.
# shellcheck disable=SC2016 # the characters are meant literally
odd_password='odd pa"ss wor\d %s %d '"'"'q'"'"' $x `y` #z;'
P12PW="$odd_password" /usr/bin/openssl pkcs12 -export -inkey "$sign_dir/key.pem" -in "$sign_dir/cert.pem" \
  -passout env:P12PW -out "$sign_dir/odd.p12" 2>/dev/null
odd_base64=$(base64 <"$sign_dir/odd.p12" | tr -d '\n')
# signing_run <command> [NAME=value...]: the script as the workflow runs it, in a clean environment of its own.
signing_run() {
  local command="$1"; shift
  env -i HOME="$HOME" PATH="$sign_dir/bin:$PATH" RUNNER_TEMP="$sign_dir/runner" \
    KEYCHAIN_PATH="$sign_dir/runner/release.keychain-db" STUB_LOG="$sign_dir/stub.log" \
    SECURITY_ARGV_LOG="$sign_dir/security-argv.log" \
    DEVELOPER_ID_P12_BASE64="$p12_base64" DEVELOPER_ID_P12_PASSWORD=throwaway-password \
    NOTARY_APPLE_ID=test@example.invalid NOTARY_PASSWORD=app-specific-test NOTARY_TEAM_ID=X72LEXP4DY \
    "$@" "$signing" "$command"
}
mkdir -p "$sign_dir/runner"
keychain_file="$sign_dir/runner/release.keychain-db"
# no_signing_trace: nothing the script made is left, and the search list is what it was.
no_signing_trace() {
  [[ ! -e "$keychain_file" ]] || { echo "the keychain file is still there"; return 1; }
  [[ ! -e "$sign_dir/runner/signing-material" ]] || { echo "the working folder is still there"; return 1; }
  [[ "$(search_list_now)" == "$original_search_list" ]] || { echo "the search list differs: $(search_list_now)"; return 1; }
}
: >"$sign_dir/stub.log"
: >"$sign_dir/security-argv.log"
expect 0 "in place" "signing-material install: succeeds with a good certificate" signing_run install
expect 0 "" "signing-material install: the keychain file exists" test -f "$keychain_file"
expect 0 "release.keychain-db" "signing-material install: the keychain is in the search list" search_list_now
first_listed=$(search_list_now | head -1)
if [[ "$first_listed" == *release.keychain-db* ]]; then
  echo "ok: signing-material install: the keychain is first in the search list" >&2
else
  echo "FAIL: signing-material install: first in the list was $first_listed" >&2
  failures=$((failures + 1))
fi
expect 0 "Developer ID Application: Throwaway Test (X72LEXP4DY)" "signing-material install: the identity is in the keychain" \
  security find-identity -p codesigning "$keychain_file"
expect 0 "store-credentials mdpreview-notary --apple-id test@example.invalid --team-id X72LEXP4DY --password <password> --keychain $keychain_file" \
  "signing-material install: stores the notary profile mdpreview-notary in the temporary keychain" cat "$sign_dir/stub.log"
expect 0 "history --keychain-profile mdpreview-notary --keychain $keychain_file" \
  "signing-material install: proves the stored profile with notarytool history" cat "$sign_dir/stub.log"
# No password in any security argument: the four commands that take one are driven through security -i.
argv_log="$sign_dir/security-argv.log"
expect 0 "-i" "signing-material install: drives security through -i" cat "$argv_log"
for word in create-keychain unlock-keychain set-key-partition-list throwaway-password; do
  expect_absent "signing-material install: '$word' is in no security argument" "$word" cat "$argv_log"
done
expect_absent "signing-material install: security import isn't given its password as an argument" "import " cat "$argv_log"
expect_absent "signing-material install: never prints a secret" "app-specific-test" signing_run remove
expect 0 "" "signing-material remove: leaves no keychain, no folder, and the search list as it was" no_signing_trace
expect 0 "" "signing-material remove: again, with nothing left, succeeds" signing_run remove
expect 0 "" "signing-material remove: still leaves nothing" no_signing_trace
# A password with a space, quotes, a backslash and shell and format characters is passed through intact...
expect 0 "in place" "signing-material install: an odd .p12 password (space, quotes, backslash, %, \$, backtick) works" \
  signing_run install DEVELOPER_ID_P12_BASE64="$odd_base64" DEVELOPER_ID_P12_PASSWORD="$odd_password"
expect_absent "signing-material install: the odd password is in no security argument" "pa\"ss" cat "$argv_log"
expect 0 "" "signing-material remove: after the odd password" signing_run remove
expect 0 "" "signing-material remove: leaves nothing after the odd password" no_signing_trace
# ...and one with a line break, which would end the security -i command, is refused before anything is made.
expect 1 "line break" "signing-material install: a .p12 password with a line break is refused" \
  signing_run install DEVELOPER_ID_P12_PASSWORD=$'throwaway-password\n'
expect 0 "" "signing-material install: the refused password leaves nothing behind" no_signing_trace
# A keychain that was there before this run is refused and left alone.
echo "not a keychain" >"$keychain_file"
expect 1 "exists already" "signing-material install: an existing keychain file is refused" signing_run install
expect 0 "not a keychain" "signing-material install: the refusal leaves the existing file alone" cat "$keychain_file"
rm -f "$keychain_file"
# A wrong .p12 password: fails, names the secrets to check, and leaves nothing behind.
expect 1 "DEVELOPER_ID_P12_PASSWORD" "signing-material install: a wrong .p12 password fails, naming the secret" \
  signing_run install DEVELOPER_ID_P12_PASSWORD=wrong-password
expect 0 "" "signing-material install: a wrong .p12 password leaves nothing behind" no_signing_trace
expect 1 "isn't valid base64" "signing-material install: garbage for the certificate fails" \
  signing_run install DEVELOPER_ID_P12_BASE64='!!!not base64!!!'
expect 0 "" "signing-material install: garbage for the certificate leaves nothing behind" no_signing_trace
expect 1 "NOTARY_PASSWORD" "signing-material install: a missing secret fails, naming it" signing_run install NOTARY_PASSWORD=
expect 0 "" "signing-material install: a missing secret leaves nothing behind" no_signing_trace
expect 1 "notary credentials" "signing-material install: refused notary credentials fail" signing_run install STUB_NOTARY_FAIL=store
expect 0 "" "signing-material install: refused notary credentials leave nothing behind" no_signing_trace
# check on this certificate: it installs, then fails (the throwaway chain isn't Apple's, so it isn't valid), and removes.
expect 1 "isn't valid on this runner" "signing-material check: an invalid certificate fails the check" signing_run check
expect 0 "" "signing-material check: removes everything on a failure too" no_signing_trace
expect 2 "usage" "signing-material: an unknown command is a usage error" signing_run bogus
restore_search_list
if [[ "$(search_list_now)" == "$original_search_list" ]]; then
  echo "ok: signing-material: the user keychain search list is exactly as the tests found it" >&2
else
  echo "FAIL: signing-material: the user keychain search list changed" >&2
  failures=$((failures + 1))
fi

echo "release.sh keeps release names until the end:" >&2
# A rejected notarisation of the DMG, with codesign and make-dmg.sh stubbed: nothing with a release name may be left
# outside the work folder.
fail_out="$work/fail-out"; mkdir -p "$fail_out/work"
fail_app="$work/fail.app"; mkdir -p "$fail_app/Contents"
# shellcheck disable=SC2329 # called by sign_dmg
codesign() { return 0; }
# shellcheck disable=SC2329 # called by notarise
xcrun() {
  case "$2" in
    submit) printf '{"id":"%s","status":"Invalid"}' "$ID" ;;
    log) cat "$log_invalid" >"${!#}" ;;
  esac
}
expect 1 "was not notarised" "package_dmg: a rejected notarisation dies" \
  env_call OUT="$fail_out" APP="$fail_app" SKIP_NOTARY=0 package_dmg "$fail_out/work/mdPreview-0.1.0.dmg" "identity"
unset -f codesign xcrun
leftover=$(find "$fail_out" -mindepth 1 -maxdepth 1 \( -name '*.dmg' -o -name '*.tar.gz' -o -name '*.sha256' -o -name 'notes*.md' \) | paste -sd ' ' -)
if [[ -z "$leftover" ]]; then
  echo "ok: a failed notarisation leaves no file with a release name outside the work folder" >&2
else
  echo "FAIL: release-named files left outside the work folder: $leftover" >&2
  failures=$((failures + 1))
fi
ok_out="$work/ok-out"; mkdir -p "$ok_out/work"
touch "$ok_out/work/a.dmg" "$ok_out/work/a.dmg.sha256" "$ok_out/work/notes.md"
publish_artefacts "$ok_out/work" "$ok_out"
if [[ -e "$ok_out/a.dmg" && -e "$ok_out/a.dmg.sha256" && -e "$ok_out/notes.md" && ! -e "$ok_out/work" ]]; then
  echo "ok: publish_artefacts moves every file into place and removes the work folder" >&2
else
  echo "FAIL: publish_artefacts left files behind" >&2
  failures=$((failures + 1))
fi
MDP_ROOT="$notes_root" env_call SKIP_NOTARY=1 write_notes 0.1.0 "$sums/mdPreview-0.1.0.dmg" "$sums/mdpreview-0.1.0-macos-arm64.tar.gz" "$sums/notes-u.md"
expect 0 "UNNOTARISED" "write_notes: an unnotarised build says so" cat "$sums/notes-u.md"

if ((failures > 0)); then
  echo "$failures shell test(s) failed" >&2
  exit 1
fi
echo "All shell tests passed" >&2
