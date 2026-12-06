#!/usr/bin/env bash
# Prints the body of a version's changelog section: the lines after "## [<version>] - <date or Unreleased>" in
# CHANGELOG.md, up to the next "## [" heading or link reference, without the heading or any leading or trailing blank
# lines. A release's notes are this text. Exits 1, saying why, when the section is missing, empty, or holds only
# sub-headings; with --require-date, also when the heading does not end in a YYYY-MM-DD date.
# Usage: Scripts/changelog-section.sh <version> [--require-date]. MDP_ROOT overrides the repository root.
set -euo pipefail

require_date=0
if [[ $# -eq 2 && "$2" == "--require-date" ]]; then
  require_date=1
elif [[ $# -ne 1 ]]; then
  echo "usage: changelog-section.sh <version> [--require-date]" >&2
  exit 2
fi
version="$1"
[[ -n "$version" ]] || { echo "usage: changelog-section.sh <version> [--require-date]" >&2; exit 2; }
root="${MDP_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
file="$root/CHANGELOG.md"
[[ -f "$file" ]] || { echo "error: CHANGELOG.md not found" >&2; exit 1; }

# index() is a literal match, so the version's dots match only dots, and the closing bracket stops 0.1.0 matching
# 0.1.01. The heading is printed first, then the body lines, each prefixed so blank lines survive the capture.
section=$(awk -v heading="## [$version]" '
  index($0, heading) == 1 { found = 1; print "heading " $0; next }
  found && (/^## \[/ || /^\[[^]]+\]: /) { exit }
  found { print "line " $0 }
' "$file")

if [[ -z "$section" ]]; then
  echo "error: CHANGELOG.md has no section for $version (a heading starting '## [$version]')" >&2
  exit 1
fi
heading=$(sed -n '1s/^heading //p' <<<"$section")
if ((require_date)) && ! [[ "$heading" =~ \ -\ [0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
  echo "error: CHANGELOG.md's heading for $version is '$heading', which does not end in a YYYY-MM-DD date" >&2
  exit 1
fi

# Drop the heading and the prefixes, then the leading and trailing blank lines.
body=$(sed -e '1d' -e 's/^line //' <<<"$section" | awk '
  NF { while (blanks > 0) { print ""; blanks-- } started = 1; print; next }
  started { blanks++ }
')
if [[ -z "$body" ]]; then
  echo "error: CHANGELOG.md's section for $version is empty" >&2
  exit 1
fi
# Sub-headings (### Added) with nothing under them say nothing about the release.
if ! grep -qvE '^[[:space:]]*(#+([[:space:]].*)?)?$' <<<"$body"; then
  echo "error: CHANGELOG.md's section for $version has no entries under its headings" >&2
  exit 1
fi
printf '%s\n' "$body"
