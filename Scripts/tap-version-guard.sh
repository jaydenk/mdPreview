#!/usr/bin/env bash
# Decides whether the tap workflow may write a release into the tap: prints "update" when the tap's formula is absent or
# holds this version or an older one, and "keep" when it holds a newer one (a release published after a newer one must
# not put the tap back). The version the tap holds is the formula's one version line; a formula with none, or with more
# than one, is an error, never a guess. Every failure exits non-zero, so a caller that assigns the output on a line of
# its own stops there. Usage: Scripts/tap-version-guard.sh <version> <path to the tap's Formula/mdpreview.rb>
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "usage: tap-version-guard.sh <version> <formula>" >&2
  exit 2
fi
version="$1" formula="$2"
scripts="$(cd "$(dirname "$0")" && pwd)"

if [[ ! -e "$formula" ]]; then
  echo update
  exit 0
fi
# Every line that sets a version, whatever its form, so a second or malformed one is counted, not skipped.
version_lines=$(grep -E '^[[:space:]]*version[[:space:]]' "$formula" || true)
count=$(grep -c . <<<"$version_lines" || true)
if (( count != 1 )); then
  echo "error: the tap's formula holds $count version lines; it must hold exactly one" >&2
  exit 1
fi
if [[ ! "$version_lines" =~ ^\ \ version\ \"([0-9]+\.[0-9]+\.[0-9]+)\"$ ]]; then
  echo "error: the tap's formula's version line is not 'version \"X.Y.Z\"': $version_lines" >&2
  exit 1
fi
held="${BASH_REMATCH[1]}"
standing=$("$scripts/version-compare.sh" "$version" "$held")
if [[ "$standing" == older ]]; then
  echo "the tap holds mdpreview $held, newer than $version" >&2
  echo keep
else
  echo update
fi
