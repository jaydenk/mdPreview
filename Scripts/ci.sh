#!/bin/bash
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
# One test at a time. Many tests start processes and must see a result within a few seconds; run all at once on
# GitHub's small runner they took 11-19 s, and half the runs failed, each on a different test. One at a time passed
# 5 runs out of 5, and the tests took about 2 minutes 15 seconds instead of 45.
# A test that hangs prints nothing: the run would sit silent until the job's time limit and leave no clue. So the tests
# run under a watchdog: after TEST_LIMIT_SECONDS (the tests take about 4 minutes on GitHub's runner) it prints a stack
# sample of every test process, which names the test that is stuck, then ends them so the step fails at once.
#
# The tests run under a pseudo-terminal (script). Into a pipe, as CI's log is, the test process holds its output back in
# blocks: a run that hung printed nothing for its last several suites, so the log's last line named a test that had
# long finished, and ending the process threw the held lines away. To a terminal each line is written as it happens,
# so the last test the log shows as started and not ended is the one that is stuck. script passes on the exit status
# (script(1)). NO_COLOR and SWT_SF_SYMBOLS_ENABLED=0 keep the plain marks a log can show and a search can find.
TEST_LIMIT_SECONDS=900
test_processes() { pgrep -f 'swiftpm-testing|xctest|\.build/.*PackageTests' || true; }
NO_COLOR=1 SWT_SF_SYMBOLS_ENABLED=0 script -q /dev/null swift test --no-parallel </dev/null &
tests=$!
(
  waited=0
  while kill -0 "$tests" 2>/dev/null; do
    if (( waited >= TEST_LIMIT_SECONDS )); then
      echo "error: the tests have run for $TEST_LIMIT_SECONDS seconds; sampling the test processes, then ending them" >&2
      for pid in $(test_processes); do sample "$pid" 3 2>&1 | head -400 >&2 || true; done
      for pid in $(test_processes); do kill -9 "$pid" 2>/dev/null || true; done
      kill "$tests" 2>/dev/null || true
      exit 0
    fi
    sleep 5
    waited=$(( waited + 5 ))
  done
) &
watchdog=$!
status=0
wait "$tests" || status=$?
kill "$watchdog" 2>/dev/null || true
wait "$watchdog" 2>/dev/null || true
(( status == 0 )) || { echo "error: the tests failed or were ended (status $status)" >&2; exit "$status"; }

step "Build the Mac app (release)"
Scripts/build-app.sh release

step "Smoke test the Mac app"
Scripts/smoke-app.sh

step "All checks passed"
