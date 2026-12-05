#!/bin/sh
# Builds a release mdPreview.app, opens a copy of a test document in it with MDPREVIEW_APP_SMOKE=1,
# and checks the one line of JSON the app prints before it quits.
#
# Usage: Scripts/smoke-app.sh
#
# Safe to repeat: every run uses its own temporary folder, the app is ended after 30 seconds if it
# has not quit, and only the process this script started is ever signalled. A copy of mdPreview you
# are running yourself is left alone.
#
# Side effect: opening a file from the command line adds it to the app's Open Recent list in the
# real defaults domain (io.github.jaydenk.mdPreview). The file is in a temporary folder, so the entry
# goes stale once the script finishes; clear it with File > Open Recent > Clear Menu.
set -eu

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

fixture="$root/Tests/MDPreviewAppTests/Fixtures/everything.md"
# What everything.md holds: ATX headings, and task list items (including nested ones).
expected_headings=6
expected_tasks=4
timeout_seconds=30

work="$(mktemp -d "${TMPDIR:-/tmp}/mdpreview-smoke.XXXXXX")"
pid=""

# Ends the app if it is still running, then removes the temporary folder. Runs on every exit.
cleanup() {
  status=$?
  trap - EXIT INT TERM HUP
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    kill -TERM "$pid" 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.2
    done
    kill -KILL "$pid" 2>/dev/null || true
  fi
  rm -rf "$work"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

fail() {
  echo "smoke: FAIL: $*" >&2
  if [ -s "$work/stderr.txt" ]; then
    echo "smoke: the app's standard error:" >&2
    sed 's/^/    /' "$work/stderr.txt" >&2
  fi
  exit 1
}

echo "smoke: building the release app"
if ! Scripts/build-app.sh release >"$work/build.log" 2>&1; then
  tail -40 "$work/build.log" >&2
  fail "the release build failed"
fi
app="$(tail -1 "$work/build.log")"
binary="$app/Contents/MacOS/mdPreview"
[ -x "$binary" ] || fail "no executable at $binary"

mkdir "$work/support"
cp "$fixture" "$work/everything.md"

# Processes already running this binary (normally none), so they can be told apart from ours.
before="$(pgrep -f "$binary" || true)"

echo "smoke: launching $binary"
# Under MDPREVIEW_APP_SMOKE=1 the app restores no windows itself; -ApplePersistenceIgnoreState
# also keeps AppKit from reading or writing saved window state for this run.
MDPREVIEW_APP_SMOKE=1 MDPREVIEW_APP_SUPPORT_DIR="$work/support" \
  "$binary" -ApplePersistenceIgnoreState YES "$work/everything.md" \
  >"$work/stdout.txt" 2>"$work/stderr.txt" &
pid=$!

waited=0
limit=$((timeout_seconds * 5))
while kill -0 "$pid" 2>/dev/null; do
  if [ "$waited" -ge "$limit" ]; then
    fail "the app had not quit after $timeout_seconds seconds"
  fi
  sleep 0.2
  waited=$((waited + 1))
done

app_status=0
wait "$pid" || app_status=$?
pid=""
[ "$app_status" -eq 0 ] || fail "the app quit with status $app_status"

lines="$(wc -l <"$work/stdout.txt" | tr -d ' ')"
[ "$lines" -eq 1 ] || fail "expected one line of output, got $lines"
json="$(cat "$work/stdout.txt")"
echo "smoke: the app printed $json"

field() {
  printf '%s' "$json" | plutil -extract "$1" raw -o - - 2>/dev/null || fail "the output has no \"$1\" field"
}
chunks="$(field chunks)"
headings="$(field headings)"
tasks="$(field tasks)"
theme="$(field theme)"
[ "$chunks" -gt 0 ] || fail "chunks is $chunks, expected more than 0"
[ "$headings" -eq "$expected_headings" ] || fail "headings is $headings, expected $expected_headings"
[ "$tasks" -eq "$expected_tasks" ] || fail "tasks is $tasks, expected $expected_tasks"
[ -n "$theme" ] || fail "theme is empty"

cmp -s "$fixture" "$work/everything.md" || fail "the document was changed by opening it"

# Nothing this script started may be left. Anything running this binary that was not running
# before is ours; the user's own copy (in $before) is never touched.
for found in $(pgrep -f "$binary" || true); do
  case " $(echo $before) " in
    *" $found "*) ;;
    *) kill -TERM "$found" 2>/dev/null || true; fail "process $found was left running" ;;
  esac
done

size="$(du -sh "$app" | cut -f1)"
echo "smoke: app size $size"
echo "smoke: PASS"
