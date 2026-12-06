#!/usr/bin/env bash
# The checks GitHub runs on every push (.github/workflows/ci.yml): one version for both tools, the shell tests, a
# release build with no warnings, the test suite, a release build of the Mac app, and the app's smoke test.
# Needs Xcode 27 and XcodeGen. Usage: Scripts/ci.sh (no arguments).
set -euo pipefail

cd "$(dirname "$0")/.."

step() { printf '\n==> %s\n' "$1" >&2; }

step "Check both tools carry one version"
Scripts/version.sh >/dev/null

step "Run the shell tests"
Scripts/test-release.sh

step "Build the package (release, warnings are errors)"
# The package has no dependencies, so every Swift file compiled here is this package's own source.
swift build -c release -Xswiftc -warnings-as-errors

step "Test the package"
swift test

step "Build the Mac app (release)"
Scripts/build-app.sh release

step "Smoke test the Mac app"
Scripts/smoke-app.sh

step "All checks passed"
