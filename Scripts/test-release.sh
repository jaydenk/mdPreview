#!/usr/bin/env bash
# The shell tests for the release scripts, each run against files in a temporary folder (the scripts take the
# repository root from MDP_ROOT). Prints one ok or FAIL line per case and exits non-zero if any failed.
# Usage: Scripts/test-release.sh (no arguments).
set -euo pipefail

scripts="$(cd "$(dirname "$0")" && pwd)"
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

if ((failures > 0)); then
  echo "$failures shell test(s) failed" >&2
  exit 1
fi
echo "All shell tests passed" >&2
