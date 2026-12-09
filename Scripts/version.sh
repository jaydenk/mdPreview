#!/bin/bash
# Prints the version both tools carry: MARKETING_VERSION in App/project.yml. Exits 1, naming the files, if the terminal
# tool's constant (Arguments.version in Sources/MDPreviewTerminal/Arguments.swift) or the app's Info.plist
# (CFBundleShortVersionString) says anything else, or if the build (CURRENT_PROJECT_VERSION) is not a whole number. The
# Info.plist reads $(MARKETING_VERSION), so only the terminal tool's constant can drift. Usage: Scripts/version.sh (no arguments). MDP_ROOT overrides the repository root.
set -euo pipefail

[[ $# -eq 0 ]] || { echo "usage: version.sh" >&2; exit 2; }
root="${MDP_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
project="App/project.yml"
terminal="Sources/MDPreviewTerminal/Arguments.swift"
plist="App/Info.plist"
for file in "$project" "$terminal" "$plist"; do
  [[ -f "$root/$file" ]] || { echo "error: $file not found" >&2; exit 1; }
done

# MARKETING_VERSION: "0.1.0" (quotes optional), as the target's setting.
version=$(sed -nE 's/^[[:space:]]*MARKETING_VERSION:[[:space:]]*"?([^"[:space:]]+)"?[[:space:]]*$/\1/p' "$root/$project" | head -n 1)
[[ -n "$version" ]] || { echo "error: $project has no MARKETING_VERSION" >&2; exit 1; }
# CURRENT_PROJECT_VERSION: "2" (quotes optional), the build: CFBundleVersion, which Sparkle compares to decide whether a
# release is newer, so it must be a whole number (raised by one for each release).
build=$(sed -nE 's/^[[:space:]]*CURRENT_PROJECT_VERSION:[[:space:]]*"?([^"[:space:]]*)"?[[:space:]]*$/\1/p' "$root/$project" | head -n 1)
[[ "$build" =~ ^[0-9]+$ ]] || { echo "error: $project's CURRENT_PROJECT_VERSION is '${build}', not a whole number (Sparkle compares it)" >&2; exit 1; }

# public static let version = "0.1.0"
in_terminal=$(sed -nE 's/^[[:space:]]*(public )?static let version = "([^"]*)".*$/\2/p' "$root/$terminal" | head -n 1)
# The string after the CFBundleShortVersionString key.
in_plist=$(awk '/<key>CFBundleShortVersionString<\/key>/ { getline; print; exit }' "$root/$plist" | sed -E 's/^[[:space:]]*<string>(.*)<\/string>[[:space:]]*$/\1/')

failed=0
if [[ "$in_terminal" != "$version" ]]; then
  echo "error: $terminal says '${in_terminal:-nothing}' but $project says MARKETING_VERSION $version" >&2
  failed=1
fi
# shellcheck disable=SC2016 # the plist holds the literal text $(MARKETING_VERSION)
if [[ "$in_plist" != '$(MARKETING_VERSION)' && "$in_plist" != "$version" ]]; then
  echo "error: $plist says '${in_plist:-nothing}' but $project says MARKETING_VERSION $version" >&2
  failed=1
fi
((failed == 0)) || exit 1
echo "$version"
