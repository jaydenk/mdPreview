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

if ((failures > 0)); then
  echo "$failures shell test(s) failed" >&2
  exit 1
fi
echo "All shell tests passed" >&2
