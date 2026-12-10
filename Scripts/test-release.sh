#!/bin/bash
# The shell tests for the release scripts, each run against files in a temporary folder (the scripts take the
# repository root from MDP_ROOT). Prints one ok or FAIL line per case and exits non-zero if any failed.
# Usage: Scripts/test-release.sh (no arguments).
set -euo pipefail

scripts="$(cd "$(dirname "$0")" && pwd)"
# release.sh defines only functions when it is sourced.
# shellcheck source=./release.sh
source "$scripts/release.sh"
work="$(mktemp -d)"
# The images under the work folder are the only ones the tests make, count, detach or look at: the Mac's own images (a
# Simulator runtime, a cryptex) come and go by themselves, and anyone else's are never the tests' business.
# work_images: every disk image file under the work folder, one per line.
work_images() { find "$work" -name '*.dmg' -type f 2>/dev/null; }
# physical_path <path>: the path with its nearest existing folder's links resolved (/var is /private/var), so it can be
# compared even when the file, or folders above it, no longer exist.
physical_path() {
  local dir="$1" rest=""
  while [[ ! -d "$dir" ]]; do rest="/$(basename "$dir")$rest"; dir=$(dirname "$dir"); done
  echo "$(cd "$dir" && pwd -P)$rest"
}
# work_attachments: the device of every attached image whose file is, or was, under the work folder, one per line. It
# reads the attachments themselves (hdiutil info), so an image whose file was deleted while it was attached is still
# found; an image is the tests' only when its path, resolved, begins with the work folder's physical path and a slash.
# Fails when hdiutil info does, so "can't tell" is never read as "none".
work_attachments() {
  local root info entry listed n=0
  root="$(physical_path "$work")/"
  info=$(hdiutil info -plist) || return 1
  while entry=$(plutil -extract "images.$n" xml1 -o - - <<<"$info" 2>/dev/null); do
    listed=$(plutil -extract image-path raw -o - - <<<"$entry" 2>/dev/null || true)
    if [[ -n "$listed" && "$(physical_path "$listed")" == "$root"* ]]; then
      whole_disk <<<"$entry" || true
    fi
    n=$((n + 1))
  done
}
# no_work_image_attached: no image under the work folder is attached; otherwise says which are.
no_work_image_attached() {
  local devices
  devices=$(work_attachments) || { echo "couldn't list the attached disk images (hdiutil info)"; return 1; }
  [[ -z "$devices" ]] || { echo "still attached: $(paste -sd ' ' - <<<"$devices")"; return 1; }
}
# release_test_images: detaches every disk image under the work folder, so a test stopped part-way (Ctrl-C in the soak,
# a failed step between attach and detach) leaves nothing attached. Only images under the work folder are touched: first
# each image file still there, then, by device, any attachment whose file has gone.
release_test_images() {
  local image dev
  while IFS= read -r image; do
    eject_image "$image" >/dev/null 2>&1 || echo "warning: $image is still attached" >&2
  done < <(work_images)
  for dev in $(work_attachments 2>/dev/null || true); do
    diskutil eject "$dev" >/dev/null 2>&1 || diskutil eject force "$dev" >/dev/null 2>&1 \
      || echo "warning: $dev, an image of the tests whose file has gone, is still attached" >&2
  done
}
trap 'release_test_images; rm -rf "$work"' EXIT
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
# Sparkle compares CFBundleVersion, which is CURRENT_PROJECT_VERSION: it must be a whole number.
for build in '1a' '1.0' '' 'x'; do
  bad_build=$(make_root "build-$build" 0.1.0 0.1.0 0.1.0)
  sed -i '' "s/CURRENT_PROJECT_VERSION: \"1\"/CURRENT_PROJECT_VERSION: \"$build\"/" "$bad_build/App/project.yml"
  expect 1 "CURRENT_PROJECT_VERSION" "version.sh: refuses the build number '$build'" version "$bad_build"
done
good_build=$(make_root build-12 0.1.0 0.1.0 0.1.0)
sed -i '' 's/CURRENT_PROJECT_VERSION: "1"/CURRENT_PROJECT_VERSION: 12/' "$good_build/App/project.yml"
expect 0 "0.1.0" "version.sh: a whole-number build (unquoted) passes" version "$good_build"
no_build=$(make_root build-none 0.1.0 0.1.0 0.1.0)
sed -i '' '/CURRENT_PROJECT_VERSION/d' "$no_build/App/project.yml"
expect 1 "CURRENT_PROJECT_VERSION" "version.sh: refuses a project with no build number" version "$no_build"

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

echo "the release job's time limit:" >&2
# Read from the files as written, not from this shell, where later tests change some of them.
# limit_seconds <name>: the value release.sh gives the variable, in seconds.
limit_seconds() { sed -n "s/^$1=\\([0-9][0-9]*\\)\$/\\1/p" "$scripts/release.sh"; }
# job_minutes <workflow>: the job-level timeout-minutes of the workflow's one job (indented four spaces; a step's own,
# indented eight, is not read).
job_minutes() { sed -n 's/^    timeout-minutes: *\([0-9][0-9]*\) *$/\1/p' "$scripts/../.github/workflows/$1"; }
# step_minutes <workflow> <step name>: the timeout-minutes of the named step, or nothing when it has none.
step_minutes() {
  awk -v step="- name: $2" '
    /^ *- / { inside = (index($0, step) > 0 && substr($0, index($0, step)) == step) }
    inside && /^ *timeout-minutes:/ { sub(/^ *timeout-minutes: */, ""); print; exit }' "$scripts/../.github/workflows/$1"
}
# notary_submissions: how many times the release path calls notarise (each call is one submission and one wait).
notary_submissions() { grep -c '^[[:space:]][[:space:]]*notarise "' "$scripts/release.sh"; }
# job_covers_limits: the release job's limit is at least the worst case of what runs in it, in whole minutes: the archive,
# the export, a notary wait for each submission release.sh makes, the wait for the tool's ticket, the checks (the limit
# of the step that runs them) and 15 minutes for everything else (setting up, the credentials check, the tool's build,
# the disk image, the uploads). The package resolution before the archive (Sparkle, from GitHub) has its own limit too.
job_covers_limits() {
  local resolve archive exporting notary submissions ticket checks job steps
  resolve=$(limit_seconds RESOLVE_LIMIT_SECONDS)
  archive=$(limit_seconds ARCHIVE_LIMIT_SECONDS); exporting=$(limit_seconds EXPORT_LIMIT_SECONDS)
  notary=$(limit_seconds NOTARY_LIMIT_SECONDS); ticket=$(limit_seconds TICKET_LIMIT_SECONDS)
  submissions=$(notary_submissions || true)
  checks=$(step_minutes release.yml "Run the CI checks"); job=$(job_minutes release.yml)
  [[ -n "$resolve" && -n "$archive" && -n "$exporting" && -n "$notary" && -n "$ticket" && -n "$checks" && -n "$job" && "$submissions" -gt 0 ]] \
    || { echo "a limit is missing: resolve '$resolve' archive '$archive' export '$exporting' notary '$notary' x '$submissions' ticket '$ticket' checks '$checks' job '$job'"; return 1; }
  steps=$(( (resolve + archive + exporting + submissions * notary + ticket + 59) / 60 + checks + 15 ))
  echo "the job's limit is $job minutes; its steps can take $steps ($submissions notary submissions)"
  (( job >= steps ))
}
expect 0 "" "release.yml: the release job's timeout covers its step limits" job_covers_limits
expect 0 "3" "release.sh: the release path makes three notary submissions" notary_submissions
expect 0 "30" "release.yml: the CI checks step has the limit ci.yml gives the checks" step_minutes release.yml "Run the CI checks"
expect 0 "" "release.yml: and it is ci.yml's limit for the checks" test "$(step_minutes release.yml "Run the CI checks")" == "$(job_minutes ci.yml)"
# comment_above <name>: the comment lines directly above the variable's assignment in release.sh.
comment_above() {
  awk -v name="$1" '/^#/ { block = block $0 "\n"; next } index($0, name "=") == 1 { printf "%s", block; exit } { block = "" }' \
    "$scripts/release.sh"
}
expect 0 "Three submissions (app, DMG, tool)" "release.sh: the notary limit's comment names three submissions" \
  comment_above NOTARY_LIMIT_SECONDS

echo "release.sh app_holds_resource:" >&2
# A stand-in app bundle: only its Resources folder matters here.
resource_app="$work/Resources.app"
mkdir -p "$resource_app/Contents/Resources"
printf 'notices\n' >"$resource_app/Contents/Resources/THIRD-PARTY-NOTICES.md"
expect 0 "is present" "app_holds_resource: a non-empty resource passes" env_call APP="$resource_app" app_holds_resource THIRD-PARTY-NOTICES.md
expect 1 "missing or empty" "app_holds_resource: a missing Credits.html fails" env_call APP="$resource_app" app_holds_resource Credits.html
: >"$resource_app/Contents/Resources/Credits.html"
expect 1 "missing or empty" "app_holds_resource: an empty Credits.html fails" env_call APP="$resource_app" app_holds_resource Credits.html
printf '<p>credits</p>\n' >"$resource_app/Contents/Resources/Credits.html"
expect 0 "is present" "app_holds_resource: a non-empty Credits.html passes" env_call APP="$resource_app" app_holds_resource Credits.html
if grep -q 'report "mdPreview.app: Credits.html in Resources" app_holds_resource Credits.html' "$scripts/release.sh"; then
  echo "ok: check_signed_tools checks Credits.html" >&2
else
  echo "FAIL: check_signed_tools checks Credits.html" >&2
  failures=$((failures + 1))
fi
# The Help lives in the app library's resource bundle, a path with a space in it.
help_path="$resource_app/Contents/Resources/MDPreviewCore_MDPreviewApp.bundle/Contents/Resources/Help/mdPreview Help.md"
expect 1 "missing or empty" "app_holds_resource: a missing Help fails" env_call APP="$resource_app" app_holds_resource "MDPreviewCore_MDPreviewApp.bundle/Contents/Resources/Help/mdPreview Help.md"
mkdir -p "$(dirname "$help_path")"
: >"$help_path"
expect 1 "missing or empty" "app_holds_resource: an empty Help fails" env_call APP="$resource_app" app_holds_resource "MDPreviewCore_MDPreviewApp.bundle/Contents/Resources/Help/mdPreview Help.md"
printf '# mdPreview Help\n' >"$help_path"
expect 0 "is present" "app_holds_resource: a non-empty Help passes" env_call APP="$resource_app" app_holds_resource "MDPreviewCore_MDPreviewApp.bundle/Contents/Resources/Help/mdPreview Help.md"
# shellcheck disable=SC2016 # release.sh holds the literal text $HELP_RESOURCE
if grep -q '^HELP_RESOURCE="MDPreviewCore_MDPreviewApp.bundle/Contents/Resources/Help/mdPreview Help.md"$' "$scripts/release.sh" \
  && grep -q 'report "mdPreview.app: the Help in Resources" app_holds_resource "$HELP_RESOURCE"' "$scripts/release.sh"; then
  echo "ok: check_signed_tools checks the Help" >&2
else
  echo "FAIL: check_signed_tools checks the Help" >&2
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
expect 0 "no entitlement" "has_no_entitlements: an empty entitlements dictionary passes" has_no_entitlements "$(signed_copy empty-entitlements "$plist_head<dict/></plist>")"
expect 1 "get-task-allow" "has_no_entitlements: get-task-allow fails" has_no_entitlements "$(signed_copy debuggable "$plist_head<dict><key>com.apple.security.get-task-allow</key><true/></dict></plist>")"
echo "not signed" >"$work/unsigned-file"
expect 1 "couldn't read the entitlements" "has_no_entitlements: a file codesign can't read fails, not passes" has_no_entitlements "$work/unsigned-file"
expect 1 "not signed at all" "has_no_entitlements: the failure shows codesign's own message" has_no_entitlements "$work/unsigned-file"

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
      if [[ "$STUB_VERDICT" == Hang ]]; then sh -c 'echo "$PPID"' >"$work/hang-pid"; sleep 31; fi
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

echo "release.sh syspolicy_check on the app and the DMG (syspolicy_check, codesign and make-dmg.sh stubbed):" >&2
# The shapes syspolicy_check distribution --json printed on 8 December 2026: "Internal Xprotect Error" is what GitHub's
# hosted runner gave for every disk image, Developer ID or ad hoc; the control here also carries the findings an ad hoc,
# unnotarised image would.
sp_internal_finding='{"SyspolicyCheckErrorLevel" : "Fatal", "SyspolicyCheckShortError" : "Internal Xprotect Error", "SyspolicyCheckLongError" : "One or more files in your application triggered an Xprotect error.", "SyspolicyCheckAdvice" : "Please take a sysdiagnose and file a Feedback using Feedback Assistant.app.", "SyspolicyCheckErrorFile" : "/somewhere/image.dmg", "SyspolicyCheckDocumentationLink" : "", "SyspolicyCheckAdditionalInformation" : ""}'
sp_ticket_finding='{"SyspolicyCheckErrorLevel" : "Fatal", "SyspolicyCheckShortError" : "Notary Ticket Missing", "SyspolicyCheckLongError" : "A Notarization ticket is not stapled to this application.", "SyspolicyCheckAdditionalInformation" : ""}'
sp_internal=$(canned sp-internal.json "{\"output\": [$sp_internal_finding]}")
sp_internal_and_ticket=$(canned sp-internal-and-ticket.json "{\"output\": [$sp_internal_finding,$sp_ticket_finding]}")
sp_control_internal=$(canned sp-control-internal.json "{\"output\": [$sp_ticket_finding,$sp_internal_finding]}")
sp_scripts="$work/sp-scripts"; sp_tmp="$work/sp-tmp"; sp_calls="$work/sp-calls"; sp_report="$work/sp-report.txt"
mkdir -p "$sp_scripts" "$sp_tmp"
# make-dmg.sh replaced by one that records its arguments and writes a file in place of an image (or, with
# STUB_MAKE_DMG=fail, makes nothing and fails).
cat >"$sp_scripts/make-dmg.sh" <<'STUB'
#!/bin/bash
echo "make-dmg.sh $*" >>"$SP_CALLS"
[[ "${STUB_MAKE_DMG:-ok}" == ok ]] || { echo "stub make-dmg.sh: no image made" >&2; exit 1; }
echo "an image of $(ls "$1")" >"$2"
STUB
chmod +x "$sp_scripts/make-dmg.sh"
# syspolicy_check prints the control's JSON for the control image and the target's for anything else, and a line on
# standard error, as the real one does.
# shellcheck disable=SC2329 # called by syspolicy_run
syspolicy_check() {
  echo "syspolicy_check $*" >>"$sp_calls"
  echo "syspolicy_check's own messages about $2" >&2
  case "$2" in
    */control.dmg) cat "$SP_CONTROL" ;;
    *) cat "$SP_TARGET" ;;
  esac
}
# shellcheck disable=SC2329 # called to sign the control image ad hoc
codesign() { echo "codesign $*" >>"$sp_calls"; }
# sp_run <target JSON> <control JSON> [NAME=value...] <command...>: a check as the release runs it (through report), with
# the stubs, a clean calls file, report and syspolicy files, and temporary files in a folder of their own.
sp_run() {
  local target="$1" control="$2"; shift 2
  : >"$sp_calls"; : >"$sp_report"; rm -f "$OUT"/syspolicy-*
  env_call SCRIPTS_DIR="$sp_scripts" TMPDIR="$sp_tmp" REPORT="$sp_report" SP_CALLS="$sp_calls" SP_TARGET="$target" \
    SP_CONTROL="$control" "$@"
}
sp_dmg() { local target="$1" control="$2"; shift 2; sp_run "$target" "$control" "$@" report "DMG: syspolicy_check distribution" dmg_syspolicy_passes "$work/sp-target.dmg"; }
sp_app() { sp_run "$1" "$sp_clean" report "mdPreview.app: syspolicy_check distribution" syspolicy_passes "$work/sp-app" app; }
sp_nothing_left() { expect 0 "" "$1: leaves no scratch folder or control image" test -z "$(ls -A "$sp_tmp")"; }
cannot_assess="XProtect cannot assess disk images on this machine"

expect 0 "no findings" "app check: no findings passes" sp_app "$sp_clean"
expect 0 "" "app check: keeps syspolicy_check's JSON as syspolicy-app.json" test -s "$OUT/syspolicy-app.json"
expect 0 "own messages" "app check: keeps its standard error as syspolicy-app.err" cat "$OUT/syspolicy-app.err"
expect 0 "--json" "app check: asks for JSON" cat "$sp_calls"
expect 1 "Internal Xprotect Error" "app check: the internal XProtect error fails it" sp_app "$sp_internal"
expect_absent "app check: never makes a control image" "make-dmg.sh" cat "$sp_calls"
expect 1 "Notary Ticket Missing" "app check: any other Fatal finding fails it" sp_app "$sp_fatal"
expect 1 "no readable findings" "app check: output that isn't JSON fails it" sp_app "$truncated"
sp_nothing_left "app check"

expect 0 "no findings" "DMG check: no findings passes" sp_dmg "$sp_clean" "$sp_control_internal"
expect_absent "DMG check: no findings makes no control image" "make-dmg.sh" cat "$sp_calls"
expect_absent "DMG check: no findings says nothing about XProtect" "$cannot_assess" cat "$sp_report"

expect 0 "$cannot_assess" "DMG check: only the internal error, and the control has it too: passes, saying so" \
  sp_dmg "$sp_internal" "$sp_control_internal"
expect 0 "$cannot_assess" "DMG check: that line is in the signing report" cat "$sp_report"
expect 0 "not a test of the release" "DMG check: the report says the DMG's check tested nothing" cat "$sp_report"
expect 0 "control.dmg --json" "DMG check: the control image is checked the same way" cat "$sp_calls"
expect 0 "codesign --force --sign - " "DMG check: the control image is signed ad hoc" cat "$sp_calls"
for kept in syspolicy-dmg.json syspolicy-dmg.err syspolicy-control.json syspolicy-control.err; do
  expect 0 "" "DMG check: keeps $kept" test -s "$OUT/$kept"
done
expect 0 "own messages about $work/sp-target.dmg" "DMG check: the DMG's standard error is in the report" cat "$sp_report"
expect 0 "One or more files in your application" "DMG check: the DMG's JSON is in the report" cat "$sp_report"
expect 0 "syspolicy-control.json" "DMG check: the report names the control's kept JSON" cat "$sp_report"
sp_nothing_left "DMG check with the control used"

expect 1 "the control" "DMG check: only the internal error, but the control has no findings: fails" sp_dmg "$sp_internal" "$sp_clean"
expect_absent "DMG check: a clean control is not taken as XProtect failing" "$cannot_assess" cat "$sp_report"
sp_nothing_left "DMG check with a clean control"
expect 1 "the control" "DMG check: a control with other findings but not the internal error fails" sp_dmg "$sp_internal" "$sp_fatal"

expect 1 "Notary Ticket Missing" "DMG check: the internal error with another Fatal finding fails" \
  sp_dmg "$sp_internal_and_ticket" "$sp_control_internal"
expect_absent "DMG check: and makes no control image" "make-dmg.sh" cat "$sp_calls"
expect_absent "DMG check: and checks no control image" "control.dmg" cat "$sp_calls"

expect 1 "Notary Ticket Missing" "DMG check: another Fatal finding alone fails" sp_dmg "$sp_fatal" "$sp_control_internal"
expect_absent "DMG check: and makes no control image" "make-dmg.sh" cat "$sp_calls"

expect 1 "couldn't make the control" "DMG check: a control that can't be made fails" \
  sp_dmg "$sp_internal" "$sp_control_internal" STUB_MAKE_DMG=fail
expect 0 "no image made" "DMG check: and shows make-dmg.sh's message" cat "$sp_report"
sp_nothing_left "DMG check with a control that can't be made"

# package_dmg with a make-dmg.sh that fails: the run stops before signing, and the failure, with make-dmg.sh's own
# message, is in the signing report as well as on standard error.
failed_dmg() { sp_run "$sp_clean" "$sp_clean" STUB_MAKE_DMG=fail APP="$work/sp-app" package_dmg "$work/failed.dmg" "Developer ID Application: Test"; }
expect 1 "couldn't make the disk image" "package_dmg: a failed make-dmg.sh stops the run" failed_dmg
expect 1 "no image made" "package_dmg: and shows make-dmg.sh's message" failed_dmg
expect 0 "== DMG: created" "package_dmg: a failed make-dmg.sh is in the signing report" cat "$sp_report"
expect 0 "no image made" "package_dmg: with make-dmg.sh's own message" cat "$sp_report"
expect_absent "package_dmg: and the image is not signed" "codesign" cat "$sp_calls"

expect 1 "no readable findings" "DMG check: output that isn't JSON fails" sp_dmg "$truncated" "$sp_control_internal"
expect_absent "DMG check: and makes no control image" "make-dmg.sh" cat "$sp_calls"
expect 1 "no readable findings" "DMG check: a control whose output isn't JSON fails" sp_dmg "$sp_internal" "$truncated"
sp_nothing_left "DMG check with a control whose output isn't JSON"

# Once with the real make-dmg.sh (one small image, as the make-dmg.sh tests above make): the control image is made,
# released and removed, and no image of the tests is left attached (found from the attachments, so a control whose file
# was removed while still attached is found too).
unset -f codesign
expect 0 "$cannot_assess" "DMG check: with a real control image, passes when it has the internal error too" \
  sp_dmg "$sp_internal" "$sp_control_internal" SCRIPTS_DIR="$scripts"
expect 1 "the control" "DMG check: with a real control image, fails when it has no findings" \
  sp_dmg "$sp_internal" "$sp_clean" SCRIPTS_DIR="$scripts"
sp_nothing_left "DMG check with a real control image"
expect 0 "" "DMG check: a real control image leaves no image of the tests attached" no_work_image_attached
unset -f syspolicy_check

echo "release.sh gatekeeper_status (spctl stubbed):" >&2
# shellcheck disable=SC2329 # called by gatekeeper_status
spctl() { [[ "$1" == --status ]] || return 2; echo "assessments disabled"; return 1; }
expect 0 "assessments disabled" "gatekeeper_status: disabled assessments are recorded, and never fail the run" gatekeeper_status
# shellcheck disable=SC2329 # called by gatekeeper_status
spctl() { [[ "$1" == --status ]] || return 2; echo "assessments enabled"; }
expect 0 "assessments enabled" "gatekeeper_status: enabled assessments are recorded" gatekeeper_status
unset -f spctl

echo "release.sh tool_is_notarised (codesign and spctl stubbed):" >&2
# codesign fails until it has been asked TICKET_AFTER times (the count is kept in a file: expect runs a subshell).
# shellcheck disable=SC2329 # called by ticket_is_visible
codesign() {
  local asked
  asked=$(($(cat "$work/ticket-asked" 2>/dev/null || echo 0) + 1)); echo "$asked" >"$work/ticket-asked"
  if (( asked >= TICKET_AFTER )); then return 0; fi
  echo "test-requirement: code failed to satisfy specified code requirement(s)" >&2; return 3
}
# shellcheck disable=SC2329 # called by gatekeeper_accepts
spctl() { printf '%s: %s\n%s\n' "${!#}" "$SPCTL_SAYS" "$SPCTL_SOURCE"; }
TICKET_POLL_SECONDS=1 SPCTL_SAYS=accepted SPCTL_SOURCE="$NOTARISED_SOURCE"
rm -f "$work/ticket-asked"; TICKET_AFTER=3 TICKET_LIMIT_SECONDS=5
expect 0 "visible online after about 2 seconds" "tool_is_notarised: waits for a ticket that appears late, then passes" tool_is_notarised "$work/tool"
expect 0 "" "tool_is_notarised: asked until the ticket appeared, and no more" test "$(cat "$work/ticket-asked")" -eq 3
rm -f "$work/ticket-asked"; TICKET_AFTER=1000 TICKET_LIMIT_SECONDS=2
expect 1 "no notarisation ticket" "tool_is_notarised: a ticket that never appears fails at the limit" tool_is_notarised "$work/tool"
expect 1 "code failed to satisfy" "tool_is_notarised: and shows codesign's own message" tool_is_notarised "$work/tool"
rm -f "$work/ticket-asked"; TICKET_AFTER=1 SPCTL_SAYS=rejected SPCTL_SOURCE="source=Unnotarized Developer ID"
expect 1 "rejected" "tool_is_notarised: a visible ticket that Gatekeeper still rejects fails" tool_is_notarised "$work/tool"
unset -f codesign spctl
TICKET_LIMIT_SECONDS=900 TICKET_POLL_SECONDS=15

echo "disk-image.sh whole_disk (canned attach results):" >&2
# entity <dev-entry> <content-hint>: one system-entities entry as an attach result's plist has it.
entity() { printf '<dict><key>content-hint</key><string>%s</string><key>dev-entry</key><string>%s</string></dict>' "$2" "$1"; }
# attach_plist <entity>...: an attach result (diskutil image attach --plist, or one image of hdiutil info -plist).
attach_plist() {
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>system-entities</key><array>%s</array></dict></plist>\n' "$*"
}
is_whole_disk() { [[ "$1" =~ ^/dev/disk[0-9]+$ ]]; }
# The entities as an APFS image's attachment listed them on this Mac (hdiutil info -plist, 9 December 2026): the GUID
# partition map's disk, its APFS partition, the synthesised APFS container disk and its volume. Ejecting the partition
# map's disk removes them all; the container disk, also a whole disk, is the wrong one to choose.
gpt=$(entity /dev/disk20 GUID_partition_scheme)
partition=$(entity /dev/disk20s1 7C3457EF-0000-11AA-AA11-00306543ECAC)
container=$(entity /dev/disk21 EF57347C-0000-11AA-AA11-00306543ECAC)
volume=$(entity /dev/disk21s1 41504653-0000-11AA-AA11-00306543ECAC)
whole_disk_of() { attach_plist "$@" | whole_disk; }
expect 0 "/dev/disk20" "whole_disk: picks the GUID partition scheme entity when it is first" whole_disk_of "$gpt" "$partition" "$container" "$volume"
expect 0 "/dev/disk20" "whole_disk: picks the GUID partition scheme entity when it is last" whole_disk_of "$container" "$volume" "$partition" "$gpt"
expect 0 "/dev/disk20" "whole_disk: picks the GUID partition scheme entity when it is in the middle" whole_disk_of "$container" "$gpt" "$volume" "$partition"
expect_absent "whole_disk: never the container disk" "/dev/disk21" whole_disk_of "$container" "$volume" "$partition" "$gpt"
expect 0 "/dev/disk21" "whole_disk: without a GUID partition scheme entity, the first whole disk" whole_disk_of "$partition" "$container" "$volume"
plain=$(entity /dev/disk22 Apple_HFS)
expect 0 "/dev/disk22" "whole_disk: an image with no partition map, a single whole disk" whole_disk_of "$plain"
expect 1 "" "whole_disk: an empty result names no device" whole_disk_of

echo "disk-image.sh image_devices and eject_image, the test's work_attachments (hdiutil and diskutil stubbed):" >&2
# image_entry <image path> <entity>...: one image of hdiutil info -plist.
image_entry() {
  local path="$1"; shift
  printf '<dict><key>image-path</key><string>%s</string><key>system-entities</key><array>%s</array></dict>' "$path" "$*"
}
# A canned hdiutil info -plist: the images in $CANNED_INFO until the stub diskutil has ejected something, then none.
# shellcheck disable=SC2329 # called by image_devices and work_attachments
hdiutil() {
  [[ "$*" == "info -plist" ]] || return 2
  local images=""
  [[ -e "$work/canned-ejected" ]] || images=$(cat "$CANNED_INFO")
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>images</key><array>%s</array></dict></plist>\n' "$images"
}
# shellcheck disable=SC2329 # called by eject_image
diskutil() { echo "diskutil $*" >>"$work/canned-calls"; [[ "$1" == eject ]] && touch "$work/canned-ejected"; }
canned_info="$work/canned-info"; export CANNED_INFO="$canned_info"
rm -f "$work/canned-ejected" "$work/canned-calls"
nogpt="$work/nogpt.dmg"; echo "an image" >"$nogpt"
image_entry "$nogpt" "$plain" >"$canned_info"
expect 0 "/dev/disk22" "image_devices: finds an attachment with no GUID partition scheme entity" image_devices "$nogpt"
expect 0 "" "eject_image: releases an attachment with no GUID partition scheme entity" eject_image "$nogpt"
expect 0 "diskutil eject /dev/disk22" "eject_image: by its device" cat "$work/canned-calls"
rm -f "$work/canned-ejected" "$work/canned-calls" "$nogpt"
# work_attachments finds the tests' images from the attachments themselves, so an image whose file (and folder) is gone
# is still found, whichever way its path is written; nothing outside the work folder is, not even a folder whose name
# merely begins with the work folder's.
work_physical=$(cd "$work" && pwd -P)
{
  image_entry "$work_physical/gone/deleted.dmg" "$(entity /dev/disk30 GUID_partition_scheme)"
  image_entry "$work/gone-too/deleted.dmg" "$(entity /dev/disk31 GUID_partition_scheme)"
  image_entry "/Library/Elsewhere/other.dmg" "$(entity /dev/disk32 GUID_partition_scheme)"
  image_entry "$work_physical-sibling/other.dmg" "$(entity /dev/disk33 GUID_partition_scheme)"
} >"$canned_info"
expect 0 "/dev/disk30" "work_attachments: finds an attachment whose image file no longer exists" work_attachments
expect 0 "/dev/disk31" "work_attachments: and one whose path is written with its links unresolved" work_attachments
expect_absent "work_attachments: never an image outside the work folder" "/dev/disk32" work_attachments
expect_absent "work_attachments: never a folder whose name only begins with the work folder's" "/dev/disk33" work_attachments
expect 1 "still attached: /dev/disk30 /dev/disk31" "no_work_image_attached: names them" no_work_image_attached
unset -f hdiutil diskutil
rm -f "$canned_info"

echo "make-dmg.sh, mount_dmg and detach_dmg:" >&2
dummy_app="$work/mdPreview.app"
mkdir -p "$dummy_app/Contents/MacOS"
echo "not a program" >"$dummy_app/Contents/MacOS/mdPreview"
dmg="$work/test.dmg"
expect 0 "" "make-dmg.sh: builds a DMG from a folder named .app" "$scripts/make-dmg.sh" "$dummy_app" "$dmg"
expect 2 "usage" "make-dmg.sh: a missing app is a usage error" "$scripts/make-dmg.sh" "$work/none.app" "$work/none.dmg"
expect 0 "" "make-dmg.sh: the new image is not left attached" test -z "$(image_devices "$dmg")"
expect 0 "" "make-dmg.sh: nothing holds a lock on the new image when it returns" lockf -n -s -k -t 0 "$dmg" true
mount_dmg "$dmg"
expect 0 "/dev/disk" "mount_dmg: knows the attached image's device" echo "$DMG_DEVICE"
expect 0 "" "mount_dmg: the device is a whole disk, not a slice ($DMG_DEVICE)" is_whole_disk "$DMG_DEVICE"
expect 0 "$DMG_DEVICE" "mount_dmg: hdiutil info lists that device for the image" image_devices "$dmg"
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
mounted_at="$MOUNT"
# Here, not through expect, which would run it in a subshell and leave this shell's variables set.
if detach_dmg; then
  echo "ok: detach_dmg: succeeds" >&2
else
  echo "FAIL: detach_dmg: failed" >&2
  failures=$((failures + 1))
fi
expect 0 "" "detach_dmg: the image is no longer attached" test -z "$(image_devices "$dmg")"
expect 0 "" "detach_dmg: the mount point is removed" test ! -e "$mounted_at"
# A failed attach: diskutil's own message is shown, not hidden, and nothing is left attached or behind.
echo "not a disk image" >"$work/junk.dmg"
mkdir -p "$work/attach-tmp"
expect 1 "corrupted" "mount_dmg: a failed attach dies with diskutil's own message" env_call TMPDIR="$work/attach-tmp" mount_dmg "$work/junk.dmg"
expect 0 "" "mount_dmg: a failed attach leaves nothing attached" test -z "$(image_devices "$work/junk.dmg")"
expect 0 "" "mount_dmg: a failed attach leaves no mount point or temporary file" test -z "$(ls -A "$work/attach-tmp")"
expect 0 "attach read-only (failed)" "mount_dmg: a failed attach is recorded in the report" cat "$REPORT"
# A run that stops with the DMG attached: the cleanup trap detaches it.
stop_while_attached() { (trap cleanup EXIT; OUT="$work/cleanup-out"; mount_dmg "$dmg"; exit 3); }
expect 3 "" "cleanup: a run that stops with the DMG attached exits as it would" stop_while_attached
expect 0 "" "cleanup: and leaves the DMG detached" test -z "$(image_devices "$dmg")"
# An attachment made outside mount_dmg (as a half-finished attach or create leaves one): released by the image's path,
# and nothing else is touched.
# Another image of the tests' own, attached beside it, stands in for everyone else's: it must still be attached after.
bystander="$work/bystander.dmg"
cp "$dmg" "$bystander"
diskutil image attach --readOnly --noMount "$bystander" >/dev/null 2>&1 || true
expect 0 "/dev/disk" "eject_image: the bystander image is attached" image_devices "$bystander"
diskutil image attach --readOnly --noMount "$dmg" >/dev/null 2>&1 || true
expect 0 "/dev/disk" "eject_image: finds an attachment of the image made elsewhere" image_devices "$dmg"
expect 0 "" "eject_image: releases it" eject_image "$dmg"
expect 0 "" "eject_image: none of the image's attachments is left" test -z "$(image_devices "$dmg")"
expect 0 "/dev/disk" "eject_image: another image attached beside it is still attached" image_devices "$bystander"
expect 0 "" "eject_image: releases the bystander too" eject_image "$bystander"
rm -f "$bystander"
# make-dmg.sh with a diskutil that leaves the new image attached after creating it (what hdiutil create was seen to do):
# it must fail, say so, release the attachment and leave no image.
mkdir -p "$work/linger-bin"
cat >"$work/linger-bin/diskutil" <<'STUB'
#!/usr/bin/env bash
/usr/sbin/diskutil "$@" || exit
if [[ "$1 $2" == "image create" ]]; then /usr/sbin/diskutil image attach --readOnly --noMount "${!#}" >/dev/null; fi
STUB
chmod +x "$work/linger-bin/diskutil"
lingering="$work/lingering.dmg"
expect 1 "still attached" "make-dmg.sh: an image left attached by its creator fails, saying so" \
  env PATH="$work/linger-bin:$PATH" "$scripts/make-dmg.sh" "$dummy_app" "$lingering"
expect 0 "" "make-dmg.sh: and releases that attachment" test -z "$(image_devices "$lingering")"
expect 0 "" "make-dmg.sh: and leaves no image" test ! -e "$lingering"
# The same, with a diskutil that also refuses every eject: make-dmg.sh can't release its image, so it must say so and
# leave the file in place for its caller to find, not remove it and hide the attachment.
mkdir -p "$work/stuck-bin"
cat >"$work/stuck-bin/diskutil" <<'STUB'
#!/usr/bin/env bash
if [[ "$1" == eject ]]; then echo "stub diskutil: refusing to eject" >&2; exit 1; fi
/usr/sbin/diskutil "$@" || exit
if [[ "$1 $2" == "image create" ]]; then /usr/sbin/diskutil image attach --readOnly --noMount "${!#}" >/dev/null; fi
STUB
chmod +x "$work/stuck-bin/diskutil"
stuck="$work/stuck.dmg"
expect 1 "left in place" "make-dmg.sh: an image it can't detach fails, saying it is left in place" \
  env PATH="$work/stuck-bin:$PATH" "$scripts/make-dmg.sh" "$dummy_app" "$stuck"
expect 0 "" "make-dmg.sh: and keeps that image's file" test -e "$stuck"
expect 0 "/dev/disk" "make-dmg.sh: which is still attached, so it can be found" image_devices "$stuck"
expect 0 "" "make-dmg.sh: (the test releases it)" eject_image "$stuck"
rm -f "$stuck"

# The soak test runs only on request, as it makes and attaches an image hundreds of times (a few seconds each):
#   MDP_TEST_DMG_SOAK=200 Scripts/test-release.sh
# Each cycle makes an image with make-dmg.sh, attaches it with mount_dmg, checks its contents and detaches it; any
# failure, and any attachment of a soak image left behind, fails the test. It only ever detaches its own images.
if [[ -n "${MDP_TEST_DMG_SOAK:-}" ]]; then
  [[ "$MDP_TEST_DMG_SOAK" =~ ^[1-9][0-9]*$ ]] || { echo "error: MDP_TEST_DMG_SOAK must be a number of cycles" >&2; exit 2; }
  echo "make-dmg.sh and the DMG attach, $MDP_TEST_DMG_SOAK cycles (MDP_TEST_DMG_SOAK):" >&2
  soak_dir="$work/soak"; mkdir -p "$soak_dir"
  soak_cycle() (
    "$scripts/make-dmg.sh" "$dummy_app" "$1" || exit 1
    mount_dmg "$1"
    contents=0
    dmg_holds_app_and_link >/dev/null || contents=1
    detach_dmg || exit 1
    exit "$contents"
  )
  soak_failed=0 soak_left=0 soak_started=$SECONDS
  for ((cycle = 1; cycle <= MDP_TEST_DMG_SOAK; cycle++)); do
    soak_dmg="$soak_dir/soak-$cycle.dmg"
    if ! soak_cycle "$soak_dmg" >"$soak_dir/said" 2>&1; then
      soak_failed=$((soak_failed + 1))
      echo "  cycle $cycle failed:" >&2
      sed 's/^/    /' "$soak_dir/said" >&2
    fi
    if [[ -n "$(image_devices "$soak_dmg")" ]]; then
      soak_left=$((soak_left + 1))
      echo "  cycle $cycle left $soak_dmg attached; detaching it" >&2
      eject_image "$soak_dmg" || true
    fi
    rm -f "$soak_dmg"
  done
  # Once more over every cycle's image, by its path (the folder is still there, so the paths still resolve), for an
  # attachment that appeared after its cycle was checked. Only the soak's own images are counted or detached.
  soak_late=0
  for ((cycle = 1; cycle <= MDP_TEST_DMG_SOAK; cycle++)); do
    soak_dmg="$soak_dir/soak-$cycle.dmg"
    if [[ -n "$(image_devices "$soak_dmg")" ]]; then
      soak_late=$((soak_late + 1))
      echo "  $soak_dmg is attached again after its cycle; detaching it" >&2
      eject_image "$soak_dmg" || true
    fi
  done
  echo "  $MDP_TEST_DMG_SOAK cycles in $((SECONDS - soak_started)) s: $soak_failed failed, $soak_left left attached, $soak_late attached again afterwards" >&2
  expect 0 "" "soak: every cycle made, attached, checked and detached its image" test "$soak_failed" -eq 0
  expect 0 "" "soak: no cycle left its image attached" test "$soak_left" -eq 0
  expect 0 "" "soak: none of its images is attached once the cycles are done" test "$soak_late" -eq 0
else
  echo "skipped: the DMG soak test (set MDP_TEST_DMG_SOAK=200 to run it)" >&2
fi

echo "release.sh make_tool_archive:" >&2
tool_stub="$work/tool-stub"; echo "binary" >"$tool_stub"; chmod 755 "$tool_stub"
echo "licence text" >"$work/LICENSE-stub"; echo "notices text" >"$work/NOTICES-stub"
# packaging_stub <folder>: a Packaging folder holding the man page and the three completions, as the repository's does.
packaging_stub() {
  mkdir -p "$1/man" "$1/completions"
  echo ".Dd stub" >"$1/man/mdpreview.1"
  echo "#compdef mdpreview" >"$1/completions/_mdpreview"
  echo "complete -F _mdpreview mdpreview" >"$1/completions/mdpreview.bash"
  echo "complete -c mdpreview" >"$1/completions/mdpreview.fish"
  # A file the archive must leave out: only the named files go in.
  echo "not shipped" >"$1/completions/README"
  chmod 600 "$1/man/mdpreview.1" "$1/completions/_mdpreview"
}
packaging_stub "$work/packaging-stub"
make_tool_archive "$tool_stub" "$work/LICENSE-stub" "$work/NOTICES-stub" "$work/packaging-stub" "$work/first.tar.gz" 1796000000
sleep 1
# The same content in fresh files a second later: new mtimes on disk, and the same bytes in the archive.
cp "$tool_stub" "$work/tool-stub-2"; cp "$work/LICENSE-stub" "$work/LICENSE-stub-2"; cp "$work/NOTICES-stub" "$work/NOTICES-stub-2"
packaging_stub "$work/packaging-stub-2"
make_tool_archive "$work/tool-stub-2" "$work/LICENSE-stub-2" "$work/NOTICES-stub-2" "$work/packaging-stub-2" "$work/second.tar.gz" 1796000000
if cmp -s "$work/first.tar.gz" "$work/second.tar.gz"; then
  echo "ok: make_tool_archive: the same files made a second apart give byte-identical archives" >&2
else
  echo "FAIL: make_tool_archive: the same files made a second apart give different archives" >&2
  failures=$((failures + 1))
fi
# LC_ALL=C: tar writes the date in the reader's own order ("30 Nov" in Australia, "Nov 30" on the runner).
listing=$(LC_ALL=C TZ=UTC tar -tvzf "$work/first.tar.gz")
names=$(awk '{print $NF}' <<<"$listing" | paste -sd ' ' -)
expect 0 "" "make_tool_archive: holds the tool, the licence, the notices, the man page and the three completions, in that order (got: $names)" \
  test "$names" == "mdpreview LICENSE THIRD-PARTY-NOTICES.md mdpreview.1 completions/_mdpreview completions/mdpreview.bash completions/mdpreview.fish"
expect 0 "root   wheel" "make_tool_archive: owner is root:wheel" echo "$listing"
expect 0 "" "make_tool_archive: only the tool is executable" test "$(grep -c '^-rwxr-xr-x' <<<"$listing")" -eq 1
expect 0 "" "make_tool_archive: the six documents are plain files, mode 644 whatever their mode on disk" \
  test "$(grep -c '^-rw-r--r--' <<<"$listing")" -eq 6
expect_absent "make_tool_archive: no AppleDouble or extended-attribute files" "._" echo "$names"
expect 0 "" "make_tool_archive: every member carries the given time" test "$(grep -c 'Nov 30 00:53' <<<"$listing")" -eq 7
make_tool_archive "$tool_stub" "$work/LICENSE-stub" "$work/NOTICES-stub" "$work/packaging-stub" "$work/third.tar.gz" 1796000001
if cmp -s "$work/first.tar.gz" "$work/third.tar.gz"; then
  echo "FAIL: make_tool_archive: a different time gave the same archive" >&2
  failures=$((failures + 1))
else
  echo "ok: make_tool_archive: a different time gives a different archive" >&2
fi
packaging_stub "$work/packaging-no-man"; rm "$work/packaging-no-man/man/mdpreview.1"
expect 1 "man/mdpreview.1" "make_tool_archive: a packaging folder without the man page is refused" \
  make_tool_archive "$tool_stub" "$work/LICENSE-stub" "$work/NOTICES-stub" "$work/packaging-no-man" "$work/no-man.tar.gz" 1796000000
packaging_stub "$work/packaging-no-fish"; rm "$work/packaging-no-fish/completions/mdpreview.fish"
expect 1 "completions/mdpreview.fish" "make_tool_archive: a packaging folder without a completion is refused" \
  make_tool_archive "$tool_stub" "$work/LICENSE-stub" "$work/NOTICES-stub" "$work/packaging-no-fish" "$work/no-fish.tar.gz" 1796000000
expect 0 "" "make_tool_archive: a refused archive is not written" test ! -e "$work/no-man.tar.gz" -a ! -e "$work/no-fish.tar.gz"
# The check final_checks makes on the finished archive: exactly these members, so 0.1.0's three-file shape fails it.
expect 0 "" "archive_members_are_expected: the archive make_tool_archive writes passes" archive_members_are_expected "$work/first.tar.gz"
old_shape="$work/old-shape"; mkdir -p "$old_shape"
cp "$tool_stub" "$old_shape/mdpreview"; cp "$work/LICENSE-stub" "$old_shape/LICENSE"; cp "$work/NOTICES-stub" "$old_shape/THIRD-PARTY-NOTICES.md"
(cd "$old_shape" && COPYFILE_DISABLE=1 tar --format ustar -czf "$work/old-shape.tar.gz" mdpreview LICENSE THIRD-PARTY-NOTICES.md)
expect 1 "" "archive_members_are_expected: an archive without the man page and completions (0.1.0's shape) fails" archive_members_are_expected "$work/old-shape.tar.gz"

echo "the man page and the shell completions:" >&2
packaging="$scripts/../Packaging"
expect 0 "" "mandoc -T lint: the man page reports nothing" bash -c 'out=$(mandoc -T lint "$1") && [[ -z "$out" ]] || { echo "$out"; exit 1; }' _ "$packaging/man/mdpreview.1"
expect 0 "MDPREVIEW" "mandoc: the man page renders, with its title" bash -c 'mandoc -T utf8 "$1" | col -b' _ "$packaging/man/mdpreview.1"
expect 0 "3.2" "the bash checks run under macOS's bash 3.2" /bin/bash -c 'echo "$BASH_VERSION"'
expect 0 "" "bash -n (3.2): the bash completion parses" /bin/bash -n "$packaging/completions/mdpreview.bash"
expect 0 "-F _mdpreview" "bash 3.2: the bash completion loads and registers for mdpreview" \
  /bin/bash -c 'source "$1" && complete -p mdpreview' _ "$packaging/completions/mdpreview.bash"
expect 0 "" "zsh -n: the zsh completion parses" zsh -n "$packaging/completions/_mdpreview"
expect 0 "#compdef mdpreview" "zsh: the completion's first line names the command, as compinit needs" head -1 "$packaging/completions/_mdpreview"
# bash_complete <folder> <words...>: what the bash completion offers (one per line) for a command line whose last word is
# being completed, run under /bin/bash 3.2 in <folder>.
bash_complete() {
  local dir="$1"; shift
  (cd "$dir" && /bin/bash -c '
    source "$1"; shift
    COMP_WORDS=("$@"); COMP_CWORD=$(( $# - 1 )); COMP_LINE="$*"; COMP_POINT=${#COMP_LINE}
    _mdpreview mdpreview "${COMP_WORDS[COMP_CWORD]}" "${COMP_WORDS[COMP_CWORD-1]}"
    printf "%s\n" "${COMPREPLY[@]}"' _ "$packaging/completions/mdpreview.bash" "$@")
}
completion_dir="$work/completion-files"; mkdir -p "$completion_dir/mixed/notes" "$completion_dir/plain"
touch "$completion_dir/mixed/plan.md" "$completion_dir/mixed/guide.markdown" "$completion_dir/mixed/data.txt" "$completion_dir/plain/data.txt"
mixed=$(bash_complete "$completion_dir/mixed" mdpreview "")
expect 0 "plan.md" "bash: Markdown files are offered" echo "$mixed"
expect 0 "guide.markdown" "bash: every Markdown extension counts" echo "$mixed"
expect 0 "notes" "bash: folders are offered beside them" echo "$mixed"
expect_absent "bash: other files wait while a Markdown file matches" "data.txt" echo "$mixed"
expect 0 "data.txt" "bash: other files are offered when no Markdown file matches" bash_complete "$completion_dir/plain" mdpreview ""
expect 0 "--color=" "bash: --col offers the colour options" bash_complete "$completion_dir/plain" mdpreview --col
expect 0 "--version" "bash: -- lists the options" bash_complete "$completion_dir/plain" mdpreview --
# Bash splits --color=a at the = (COMP_WORDBREAKS), so the word being completed is what follows it.
expect 0 "always" "bash: --color= completes the choice after the =" bash_complete "$completion_dir/plain" mdpreview --color = a
# Bash 3.2 keeps --color=a as one word, but readline still replaces only the text after the =, so the reply is the bare
# choice.
expect 0 "" "bash 3.2: --color=al, one word, completes to the bare choice" \
  test "$(bash_complete "$completion_dir/plain" mdpreview --color=al)" == always
# The two Tabs as bash 3.2 presents them. The completion is registered with -o filenames, so readline quotes what it
# inserts: a reply holding = would go in as \= (the shell reads it the same, but the next Tab would see a backslash),
# and a single reply gets a space after it. readline inserts the longest prefix the replies share; with more than one
# reply it adds no space and lists them.
# common_prefix: the longest prefix of the lines on standard input.
common_prefix() {
  local line prefix="" first=1
  while IFS= read -r line; do
    if ((first)); then prefix=$line; first=0; continue; fi
    while [[ "${line#"$prefix"}" == "$line" && -n "$prefix" ]]; do prefix=${prefix%?}; done
  done
  printf '%s' "$prefix"
}
# tab_inserts <word> <words...>: what readline would put in place of the word being completed (the last of the words).
tab_inserts() { bash_complete "$completion_dir/plain" "$@" | common_prefix; }
tab_choices() { bash_complete "$completion_dir/plain" "$@" | grep -c .; }
expect 0 "" "bash 3.2, first Tab on --colo: nothing with an = goes in (got: $(tab_inserts mdpreview --colo))" \
  test "$(tab_inserts mdpreview --colo)" == --colo
expect 0 "" "bash 3.2, first Tab on --colo: several choices, so no space is added" test "$(tab_choices mdpreview --colo)" -gt 1
expect 0 "" "bash 3.2, Tab on --colou: --colour goes in, with no space after it (got: $(tab_inserts mdpreview --colou))" \
  test "$(tab_inserts mdpreview --colou)" == --colour -a "$(tab_choices mdpreview --colou)" -gt 1
expect 0 "--color=" "bash 3.2: the choices listed show the = form to type" bash_complete "$completion_dir/plain" mdpreview --colo
# The reader then types =, and bash 3.2 hands over --color= as one word; readline replaces only the text after the =.
expect 0 "" "bash 3.2, Tab after --color=: the three choices, bare" \
  test "$(bash_complete "$completion_dir/plain" mdpreview --color= | paste -sd ' ' -)" == "auto always never"
expect 0 "" "bash 3.2, Tab after --colour=n: never" test "$(bash_complete "$completion_dir/plain" mdpreview --colour=n)" == never
# A word that already holds an escaped = (from a readline set to menu-complete, or typed so): readline does not break
# the word at a quoted =, so it replaces the whole word, and the reply carries its option.
expect 0 "" "bash 3.2, Tab after --color\\=al: the whole word, --color=always" \
  test "$(bash_complete "$completion_dir/plain" mdpreview '--color\=al')" == --color=always
expect 0 "" "bash 3.2, Tab after --color\\=: the three choices, whole" \
  test "$(bash_complete "$completion_dir/plain" mdpreview '--color\=' | paste -sd ' ' -)" == "--color=auto --color=always --color=never"
expect_absent "bash: --width takes a number, so no file is offered after it" "data.txt" bash_complete "$completion_dir/plain" mdpreview --width ""
expect 0 "" "bash: - is offered, for standard input" bash -c 'grep -qx -- - <<<"$1"' _ "$(bash_complete "$completion_dir/plain" mdpreview -)"
expect 0 "read the document from standard input" "zsh: - is offered, as reading standard input" cat "$packaging/completions/_mdpreview"
expect 0 "data.txt" "bash: after --, every word is a file" bash_complete "$completion_dir/plain" mdpreview -- ""
# Preflight item 13: fish is installed on CI by .github/actions/setup-tools, so this check never skips there; a run
# without fish fails, saying why, rather than passing untested.
if command -v fish >/dev/null 2>&1; then
  expect 0 "" "fish -n: the fish completion parses" fish --no-config -n "$packaging/completions/mdpreview.fish"
  # shellcheck disable=SC2016 # $argv is fish's, expanded by fish
  fish_complete() { (cd "$1" && fish --no-config -c 'source $argv[1]; complete -C $argv[2]' "$packaging/completions/mdpreview.fish" "$2"); }
  expect 0 "" "fish: Markdown files come first (got: $(fish_complete "$completion_dir/mixed" 'mdpreview ' | head -1))" \
    test "$(fish_complete "$completion_dir/mixed" 'mdpreview ' | head -1 | cut -f1)" == guide.markdown
  expect 0 "data.txt" "fish: other files are still offered" fish_complete "$completion_dir/mixed" 'mdpreview '
  expect 0 "--color=always" "fish: --color= completes the colour choices" fish_complete "$completion_dir/plain" 'mdpreview --color='
  expect 0 "--width" "fish: -- lists the options" fish_complete "$completion_dir/plain" 'mdpreview --'
  expect 0 "" "fish: - is offered, as reading standard input" \
    bash -c 'grep -qxF -- "$(printf -- "-\tRead the document from standard input")" <<<"$1"' _ "$(fish_complete "$completion_dir/plain" 'mdpreview -')"
else
  echo "FAIL: fish is not installed, so the fish completion is not checked (brew install fish; CI installs it in .github/actions/setup-tools)" >&2
  failures=$((failures + 1))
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
trap 'restore_search_list; release_test_images; rm -rf "$work"' EXIT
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
# A logged argument list that is exactly -i: a substring match would also pass on find-identity.
expect 0 "" "signing-material install: drives security through -i" grep -qxF -- -i "$argv_log"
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
# A third certificate file: the same key under another team's name, as when the wrong certificate is exported.
sed 's/(X72LEXP4DY)/(ABCDE12345)/' "$sign_dir/cert.cnf" >"$sign_dir/other.cnf"
/usr/bin/openssl req -x509 -new -key "$sign_dir/key.pem" -days 2 -config "$sign_dir/other.cnf" -out "$sign_dir/other.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$sign_dir/key.pem" -in "$sign_dir/other.pem" -passout pass:throwaway-password \
  -out "$sign_dir/other.p12" 2>/dev/null
expect 1 "Throwaway Test (ABCDE12345)" "signing-material install: a certificate for another team fails, listing what the file held" \
  signing_run install DEVELOPER_ID_P12_BASE64="$(base64 <"$sign_dir/other.p12" | tr -d '\n')"
expect 0 "" "signing-material install: a certificate for another team leaves nothing behind" no_signing_trace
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

echo "appcast.sh:" >&2
appcast_script="$scripts/appcast.sh"
appcast_url="https://github.com/jaydenk/mdPreview/releases/download/v0.2.0/mdPreview-0.2.0.dmg"
# A signature's shape: 64 bytes in base64 (what sign_update -p prints); made up, not a real signature.
appcast_signature=$(head -c 64 /dev/urandom | base64 | tr -d '\n')
# Notes that try to break out of the XML: a CDATA end, a script tag, an ampersand, a control character.
appcast_notes="$work/appcast-notes.md"
printf '## [0.2.0] - 2026-12-20\n\n- Check for Updates… ]]> <script>alert(1)</script> & more\n- A bell \a here\n' >"$appcast_notes"
appcast_xml="$work/appcast.xml"
expect 1 "github.com/jaydenk/mdPreview/releases/download/v0.2.0/" "appcast.sh: without --local-test, another https host is refused" \
  "$appcast_script" 0.2.0 2 "https://example.com/mdPreview-0.2.0.dmg" 1 "$appcast_signature" 27.0 "$appcast_notes"
expect 1 "releases/download/v0.2.0/" "appcast.sh: without --local-test, another version's download is refused" \
  "$appcast_script" 0.2.0 2 "https://github.com/jaydenk/mdPreview/releases/download/v0.1.0/mdPreview-0.2.0.dmg" 1 "$appcast_signature" 27.0 "$appcast_notes"
expect 1 "releases/download/v0.2.0/" "appcast.sh: without --local-test, http://127.0.0.1 is refused" \
  "$appcast_script" 0.2.0 2 "http://127.0.0.1:8000/mdPreview-0.2.0.dmg" 1 "$appcast_signature" 27.0 "$appcast_notes"
expect 0 "" "appcast.sh: --local-test takes http://127.0.0.1" bash -c '"$1" --local-test 0.2.1 3 "http://127.0.0.1:8000/mdPreview-0.2.1-unnotarised.dmg" 1 "$2" 27.0 "$3" >/dev/null' \
  _ "$appcast_script" "$appcast_signature" "$appcast_notes"
expect 1 "127.0.0.1" "appcast.sh: --local-test takes nothing else" \
  "$appcast_script" --local-test 0.2.1 3 "https://example.com/a.dmg" 1 "$appcast_signature" 27.0 "$appcast_notes"
expect 0 "" "release.sh and the workflow never pass --local-test" \
  bash -c '! grep -q -- "--local-test" "$1/release.sh" "$1/../.github/workflows/release.yml"' _ "$scripts"
expect 0 "" "appcast.sh: writes an appcast for fixture values" \
  bash -c '"$1" 0.2.0 2 "$2" 12345678 "$3" 27.0 "$4" >"$5"' _ "$appcast_script" "$appcast_url" "$appcast_signature" "$appcast_notes" "$appcast_xml"
expect 0 "" "appcast.sh: xmllint accepts it" xmllint --noout "$appcast_xml"
# appcast_value <xpath>: what the path gives in the appcast (names by local-name, so Sparkle's prefix needn't be bound).
appcast_value() { xmllint --xpath "$1" "$appcast_xml"; }
expect 0 "2" "appcast.sh: sparkle:version is the build" appcast_value 'string(//item/*[local-name()="version"])'
expect 0 "0.2.0" "appcast.sh: sparkle:shortVersionString is the version" appcast_value 'string(//item/*[local-name()="shortVersionString"])'
expect 0 "27.0.0" "appcast.sh: sparkle:minimumSystemVersion is 27.0, in Sparkle's three-part form" appcast_value 'string(//item/*[local-name()="minimumSystemVersion"])'
expect 0 "$appcast_url" "appcast.sh: the enclosure is the versioned DMG URL" appcast_value 'string(//item/enclosure/@url)'
expect 0 "12345678" "appcast.sh: the enclosure has the DMG's length" appcast_value 'string(//item/enclosure/@length)'
expect 0 "$appcast_signature" "appcast.sh: the enclosure has the EdDSA signature" appcast_value 'string(//item/enclosure/@*[local-name()="edSignature"])'
expect 0 "markdown" "appcast.sh: the notes are Markdown (Sparkle 2.9)" appcast_value 'string(//item/description/@*[local-name()="format"])'
expect 0 "]]> <script>alert(1)</script> & more" "appcast.sh: the notes come back whole, CDATA end and all" appcast_value 'string(//item/description)'
expect 0 "1" "appcast.sh: one item" appcast_value 'count(//item)'
expect 0 "0" "appcast.sh: the notes made no element" appcast_value 'count(//script)'
expect_absent "appcast.sh: the control character is gone" $'\a' cat "$appcast_xml"
expect 0 "http://www.andymatuschak.org/xml-namespaces/sparkle" "appcast.sh: Sparkle's namespace" cat "$appcast_xml"
appcast_try() { "$appcast_script" "$@" >/dev/null; }
expect 1 "version" "appcast.sh: refuses a version that is not X.Y.Z" appcast_try 0.2 2 "$appcast_url" 1 "$appcast_signature" 27.0 "$appcast_notes"
expect 1 "build" "appcast.sh: refuses a build that is not a whole number" appcast_try 0.2.0 2a "$appcast_url" 1 "$appcast_signature" 27.0 "$appcast_notes"
expect 1 "download address" "appcast.sh: refuses an http URL" appcast_try 0.2.0 2 "http://example.com/a.dmg" 1 "$appcast_signature" 27.0 "$appcast_notes"
expect 1 "download address" "appcast.sh: --local-test refuses http to any other host" appcast_try --local-test 0.2.0 2 "http://127.0.0.1.example.com/a.dmg" 1 "$appcast_signature" 27.0 "$appcast_notes"
expect 1 "download address" "appcast.sh: refuses a URL that could break the attribute" appcast_try 0.2.0 2 'https://github.com/jaydenk/mdPreview/releases/download/v0.2.0/a".dmg' 1 "$appcast_signature" 27.0 "$appcast_notes"
expect 1 "length" "appcast.sh: refuses a length that is not a number" appcast_try 0.2.0 2 "$appcast_url" 12x "$appcast_signature" 27.0 "$appcast_notes"
expect 1 "signature" "appcast.sh: refuses a signature that is not 64 bytes of base64" appcast_try 0.2.0 2 "$appcast_url" 1 'abc"def' 27.0 "$appcast_notes"
expect 1 "minimum" "appcast.sh: refuses a minimum macOS that is not a version" appcast_try 0.2.0 2 "$appcast_url" 1 "$appcast_signature" 'x' "$appcast_notes"
expect 1 "notes" "appcast.sh: refuses missing notes" appcast_try 0.2.0 2 "$appcast_url" 1 "$appcast_signature" 27.0 "$work/absent.md"
expect 2 "usage" "appcast.sh: refuses the wrong number of arguments" appcast_try 0.2.0 2

echo "release.sh refuse_unless_update_key:" >&2
# A repository root holding just an Info.plist with the given SUPublicEDKey (or none).
key_root() {
  local dir="$work/key-$1"
  mkdir -p "$dir/App"
  if [[ -n "$2" ]]; then
    printf '<plist version="1.0"><dict>\n\t<key>SUPublicEDKey</key>\n\t<string>%s</string>\n</dict></plist>\n' "$2" >"$dir/App/Info.plist"
  else
    printf '<plist version="1.0"><dict>\n</dict></plist>\n' >"$dir/App/Info.plist"
  fi
  echo "$dir"
}
# Throwaway values with a key's shape, made here: never a real key.
fake_public=$(head -c 32 /dev/urandom | base64)
fake_private=$(head -c 32 /dev/urandom | base64)
placeholder_root=$(key_root placeholder "NO KEY YET: replace this text with the public key from Sparkle's generate_keys (docs/releasing.md)")
absent_root=$(key_root absent "")
short_root=$(key_root short "${fake_public%?}")
good_root=$(key_root good "$fake_public")
update_key_in() { local dir="$1"; shift; (cd "$dir" && env_call "$@" refuse_unless_update_key); }
expect 1 "docs/releasing.md" "refuse_unless_update_key: the placeholder is refused, naming the step" update_key_in "$placeholder_root" UPDATE_KEY="$fake_private"
expect 1 "SUPublicEDKey" "refuse_unless_update_key: no SUPublicEDKey is refused" update_key_in "$absent_root" UPDATE_KEY="$fake_private"
expect 1 "SUPublicEDKey" "refuse_unless_update_key: a key one character short is refused" update_key_in "$short_root" UPDATE_KEY="$fake_private"
expect 1 "SPARKLE_ED_PRIVATE_KEY" "refuse_unless_update_key: on CI, a missing secret is refused" update_key_in "$good_root" UPDATE_KEY= GITHUB_ACTIONS=true CI=true
expect 1 "docs/releasing.md" "refuse_unless_update_key: the refusal names the step" update_key_in "$good_root" UPDATE_KEY= GITHUB_ACTIONS=true CI=true
expect 1 "SPARKLE_ED_PRIVATE_KEY" "refuse_unless_update_key: a secret that is not a key is refused" update_key_in "$good_root" UPDATE_KEY='not a key' GITHUB_ACTIONS=true
expect_absent "refuse_unless_update_key: never prints the secret" "not a key" update_key_in "$good_root" UPDATE_KEY='not a key' GITHUB_ACTIONS=true
expect 0 "" "refuse_unless_update_key: a well-formed key and secret pass" update_key_in "$good_root" UPDATE_KEY="$fake_private" GITHUB_ACTIONS=true
expect 0 "login keychain" "refuse_unless_update_key: at a desk without the secret, the login keychain's key is used" update_key_in "$good_root" UPDATE_KEY= GITHUB_ACTIONS= CI=
# Strictly the two forms sign_update decodes (common_cli/Secret.swift): a 32-byte seed (44 characters ending in =) or
# the older 96-byte key (128 characters). base64 --decode would forgive a space or a carriage return that sign_update
# then fails on, printing the text it was given; so anything else is refused here, before sign_update sees it, and the
# refusal holds no part of the secret.
old_form=$(head -c 96 /dev/urandom | base64)
expect 0 "" "refuse_unless_update_key: the older 96-byte form passes" update_key_in "$good_root" UPDATE_KEY="$old_form" GITHUB_ACTIONS=true
zero_public=$(head -c 32 /dev/zero | base64)
zero_root=$(key_root zero "$zero_public")
expect 1 "SUPublicEDKey" "refuse_unless_update_key: an all-zero public key is refused" update_key_in "$zero_root" UPDATE_KEY="$fake_private" GITHUB_ACTIONS=true
key_body="${fake_private%=}"
for bad in "$fake_private " " $fake_private" "$fake_private"$'\r' "$fake_private"$'\n' "${fake_private:0:20}"$'\n'"${fake_private:20}" \
  "$key_body" "${fake_private}=" "$(head -c 33 /dev/urandom | base64)" "${old_form}="; do
  case "$bad" in
    *' '*) shape="a space" ;; *$'\r'*) shape="a carriage return" ;; *$'\n'*) shape="a line break" ;; *) shape="the wrong length (${#bad})" ;;
  esac
  expect 1 "isn't a Sparkle private key" "refuse_unless_update_key: a secret with $shape is refused" update_key_in "$good_root" UPDATE_KEY="$bad" GITHUB_ACTIONS=true
  expect_absent "refuse_unless_update_key: the refusal of a secret with $shape quotes none of it" "${key_body:4:12}" update_key_in "$good_root" UPDATE_KEY="$bad" GITHUB_ACTIONS=true
done
# capture_update_key: the secret moves into a variable this script keeps, and no longer reaches any command it runs.
captured() { env SPARKLE_ED_PRIVATE_KEY=throwaway-secret bash -c 'source "$1"; capture_update_key; echo "kept=${UPDATE_KEY}"; env | grep -c "^SPARKLE_ED_PRIVATE_KEY=" || true' _ "$scripts/release.sh"; }
expect 0 "kept=throwaway-secret" "capture_update_key: keeps the secret in the script" captured
expect 0 $'\n0' "capture_update_key: and a command run afterwards does not inherit it" captured
# main_order <first> <second>: in main, a line holding the first comes before one holding the second.
main_order() {
  awk '/^main\(\) \{/ { inside = 1 } inside { print } inside && /^}/ { exit }' "$scripts/release.sh" \
    | awk -v a="$1" -v b="$2" 'index($0, a) && !x { x = NR } index($0, b) && !y { y = NR } END { exit !(x && y && x < y) }'
}
expect 0 "" "release.sh: main refuses before anything is built" main_order refuse_unless_update_key 'build_app "'
expect 0 "" "release.sh: main captures the secret first" main_order capture_update_key 'refuse_unless_clean'
expect 0 "" "release.yml: the credentials check refuses a missing update key too" \
  grep -q 'source Scripts/release.sh && capture_update_key && refuse_unless_update_key' "$scripts/../.github/workflows/release.yml"
expect 0 "" "release.yml: signing-material.sh check runs without the update key in its environment" \
  grep -q '^          env -u SPARKLE_ED_PRIVATE_KEY .github/scripts/signing-material.sh check$' "$scripts/../.github/workflows/release.yml"

echo "release.sh refuse_unless_build_raised (a throwaway repository):" >&2
# build_repo <name>: a repository holding App/project.yml with the build given, committed.
build_repo() {
  local dir="$work/builds-$1"
  mkdir -p "$dir/App"
  git -C "$dir" init --quiet
  echo "$dir"
}
# build_commit <repo> <build or "none" or "no-project"> [tag]: commits App/project.yml with that build (or with no build
# line, or removes the file), and tags the commit when a tag is given.
build_commit() {
  local dir="$1" build="$2" tag="${3:-}"
  case "$build" in
    no-project) rm -f "$dir/App/project.yml"; echo "$RANDOM" >"$dir/other.txt" ;;
    none) printf 'name: mdPreview\n        MARKETING_VERSION: "0.1.0"\n' >"$dir/App/project.yml" ;;
    *) printf 'name: mdPreview\n        MARKETING_VERSION: "0.1.0"\n        CURRENT_PROJECT_VERSION: "%s"\n' "$build" >"$dir/App/project.yml" ;;
  esac
  git -C "$dir" add -A
  git -C "$dir" -c user.name=test -c user.email=test@example.invalid commit --quiet --allow-empty -m "build $build"
  if [[ -n "$tag" ]]; then git -C "$dir" tag "$tag"; fi
}
raised_in() { (cd "$1" && refuse_unless_build_raised "$2"); }
raised=$(build_repo raised); build_commit "$raised" 1 v0.1.0; build_commit "$raised" 2
expect 0 "build 2 is higher than v0.1.0's (1)" "refuse_unless_build_raised: build 2 after v0.1.0's build 1 passes" raised_in "$raised" 2
same=$(build_repo same); build_commit "$same" 1 v0.1.0; build_commit "$same" 1
expect 1 "CURRENT_PROJECT_VERSION is 1, not higher than v0.1.0's 1" "refuse_unless_build_raised: the same build as the last release is refused" raised_in "$same" 1
lower=$(build_repo lower); build_commit "$lower" 5 v0.3.0; build_commit "$lower" 4
expect 1 "not higher than v0.3.0's 5" "refuse_unless_build_raised: a lower build is refused" raised_in "$lower" 4
on_tag=$(build_repo on-tag); build_commit "$on_tag" 1 v0.1.0; build_commit "$on_tag" 2 v0.2.0
expect 0 "higher than v0.1.0's (1)" "refuse_unless_build_raised: on the release's own tag, the tag before it is compared" raised_in "$on_tag" 2
newest=$(build_repo newest); build_commit "$newest" 1 v0.1.0; build_commit "$newest" 2 v0.2.0; build_commit "$newest" 2
expect 1 "not higher than v0.2.0's 2" "refuse_unless_build_raised: the newest earlier tag is the one compared" raised_in "$newest" 2
untagged=$(build_repo untagged); build_commit "$untagged" 1
expect 0 "no earlier release tag" "refuse_unless_build_raised: with no earlier v* tag there is nothing to compare, and it says so" raised_in "$untagged" 1
other_tag=$(build_repo other-tag); build_commit "$other_tag" 7 test-tag; build_commit "$other_tag" 1
expect 0 "no earlier release tag" "refuse_unless_build_raised: only v* tags count" raised_in "$other_tag" 1
before_app=$(build_repo before-app); build_commit "$before_app" no-project v0.0.1; build_commit "$before_app" 1
expect 0 "no App/project.yml" "refuse_unless_build_raised: a tag from before the app (no App/project.yml) counts as build 0" raised_in "$before_app" 1
no_build=$(build_repo no-build); build_commit "$no_build" none v0.1.0; build_commit "$no_build" 2
expect 1 "v0.1.0's App/project.yml has no whole-number CURRENT_PROJECT_VERSION" "refuse_unless_build_raised: a tag whose project has no build number is refused (it can't be compared)" raised_in "$no_build" 2
expect 0 "" "release.sh: main checks the build before anything is built" main_order refuse_unless_build_raised 'build_app "'

echo "release.sh refuse_unless_sparkle_pinned:" >&2
pinned_sha="ab7d71291238df6e0492143b120c9b696a35f603"
expect 0 "$pinned_sha" "release.sh reads Sparkle's pinned revision from App/project.yml" pinned_sparkle_revision "$scripts/../App/project.yml"
# workspace_state <file> <revision>: the package state SwiftPM writes after resolving, with Sparkle at that revision.
workspace_state() {
  printf '{"object":{"dependencies":[{"packageRef":{"identity":"other","kind":"remoteSourceControl"},"state":{"checkoutState":{"revision":"%s"}}},{"packageRef":{"identity":"sparkle","kind":"remoteSourceControl","location":"https://github.com/sparkle-project/Sparkle","name":"Sparkle"},"state":{"checkoutState":{"revision":"%s","version":"2.10.1"},"name":"sourceControlCheckout"}}]},"version":7}' \
    "0000000000000000000000000000000000000000" "$2" >"$1"
  echo "$1"
}
state_good=$(workspace_state "$work/state-good.json" "$pinned_sha")
state_moved=$(workspace_state "$work/state-moved.json" "1111111111111111111111111111111111111111")
printf '{"object":{"dependencies":[]},"version":7}' >"$work/state-none.json"
expect 0 "$pinned_sha" "resolved_sparkle_revision: reads Sparkle's revision from the package state" resolved_sparkle_revision "$state_good"
expect 0 "Sparkle resolved to $pinned_sha" "refuse_unless_sparkle_pinned: the pinned revision passes" refuse_unless_sparkle_pinned "$state_good" "$pinned_sha"
expect 1 "1111111111111111111111111111111111111111" "refuse_unless_sparkle_pinned: another revision is refused, naming both" refuse_unless_sparkle_pinned "$state_moved" "$pinned_sha"
expect 1 "no resolved Sparkle" "refuse_unless_sparkle_pinned: a state without Sparkle is refused" refuse_unless_sparkle_pinned "$work/state-none.json" "$pinned_sha"
expect 1 "no resolved Sparkle" "refuse_unless_sparkle_pinned: a missing state is refused" refuse_unless_sparkle_pinned "$work/absent-state.json" "$pinned_sha"
expect 1 "not a commit" "refuse_unless_sparkle_pinned: a pin that is not a 40-hex commit is refused" refuse_unless_sparkle_pinned "$state_good" "2.10.1"
# build_app_order <first> <second>: in build_app, a line holding the first comes before one holding the second.
build_app_order() {
  awk '/^build_app\(\) \{/ { inside = 1 } inside { print } inside && /^}/ { exit }' "$scripts/release.sh" \
    | awk -v a="$1" -v b="$2" 'index($0, a) && !x { x = NR } index($0, b) && !y { y = NR } END { exit !(x && y && x < y) }'
}
expect 0 "" "release.sh: build_app resolves the packages before checking the pin" build_app_order 'resolve_packages' 'refuse_unless_sparkle_pinned'
expect 0 "" "release.sh: and checks the pin before the archive signs anything" build_app_order 'refuse_unless_sparkle_pinned' ' archive || status'
expect 0 "" "release.sh: the archive may not resolve to anything but the checked state" build_app_order '-disableAutomaticPackageResolution' ' archive || status'

echo "release.sh ed_sign (sign_update stubbed):" >&2
sparkle_stub="$work/sparkle-bin"; mkdir -p "$sparkle_stub"
# A sign_update that records its arguments and what reached its standard input, and prints a made-up signature.
cat >"$sparkle_stub/sign_update" <<'STUB'
#!/bin/bash
echo "$*" >"$STUB_DIR/sign-argv"
if [[ " $* " == *" --ed-key-file - "* ]]; then cat >"$STUB_DIR/sign-stdin"; fi
echo "SSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSS=="
STUB
chmod +x "$sparkle_stub/sign_update"
echo "update" >"$work/update.dmg"
ed_sign_with() { env_call STUB_DIR="$work" SPARKLE_BIN="$sparkle_stub" "$@"; }
rm -f "$work/sign-stdin"
expect 0 "SSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSS==" "ed_sign: signs with the secret on standard input" ed_sign_with UPDATE_KEY=throwaway-secret ed_sign -p "$work/update.dmg"
expect 0 "--ed-key-file - -p $work/update.dmg" "ed_sign: the key file is standard input" cat "$work/sign-argv"
expect_absent "ed_sign: the secret is in no argument" "throwaway-secret" cat "$work/sign-argv"
expect 0 "throwaway-secret" "ed_sign: the secret reached standard input" cat "$work/sign-stdin"
rm -f "$work/sign-stdin"
expect 0 "SSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSSS==" "ed_sign: at a desk without the secret, the keychain's key" ed_sign_with UPDATE_KEY= ed_sign -p "$work/update.dmg"
expect 0 "" "ed_sign: and then nothing on standard input" test ! -e "$work/sign-stdin"
expect_absent "ed_sign: and no key file named" "ed-key-file" cat "$work/sign-argv"
expect 0 "--account mdpreview -p $work/update.dmg" "ed_sign: and the keychain's key is mdPreview's own, by its account" cat "$work/sign-argv"
expect 1 "sign_update" "ed_sign: a missing sign_update fails, naming it" env_call SPARKLE_BIN="$work/absent-bin" UPDATE_KEY=x ed_sign -p "$work/update.dmg"
# A sign_update that fails the way the real one does on a key it can't decode: it prints the text it was given.
leaky_stub="$work/leaky-bin"; mkdir -p "$leaky_stub"
cat >"$leaky_stub/sign_update" <<'STUB'
#!/bin/bash
key=$(cat)
echo "ERROR! Failed to decode base64 encoded key data from: $key"
echo "and on standard error too: $key" >&2
exit 1
STUB
chmod +x "$leaky_stub/sign_update"
expect 1 "its output is withheld" "ed_sign: a failure with the secret prints a fixed message" env_call SPARKLE_BIN="$leaky_stub" UPDATE_KEY=throwaway-secret-text ed_sign -p "$work/update.dmg"
expect_absent "ed_sign: and nothing sign_update printed reaches the log" "throwaway-secret-text" env_call SPARKLE_BIN="$leaky_stub" UPDATE_KEY=throwaway-secret-text ed_sign -p "$work/update.dmg"
expect_absent "ed_sign: nor through a report" "throwaway-secret-text" env_call SPARKLE_BIN="$leaky_stub" UPDATE_KEY=throwaway-secret-text REPORT="$work/leak-report.txt" report "a check" ed_sign --verify "$work/update.dmg"
expect_absent "ed_sign: nor into the report file" "throwaway-secret-text" cat "$work/leak-report.txt"
# A sign_update -p that prints something other than a signature: it is not passed on.
odd_stub="$work/odd-bin"; mkdir -p "$odd_stub"
printf '#!/bin/bash\ncat >/dev/null\necho "not a signature"\n' >"$odd_stub/sign_update"; chmod +x "$odd_stub/sign_update"
expect 1 "didn't print a signature" "ed_sign: -p output that is not a signature is refused" env_call SPARKLE_BIN="$odd_stub" UPDATE_KEY=x ed_sign -p "$work/update.dmg"
expect_absent "ed_sign: and is not shown" "not a signature" env_call SPARKLE_BIN="$odd_stub" UPDATE_KEY=x ed_sign -p "$work/update.dmg"

echo "Scripts/ed25519-verify.swift:" >&2
# A throwaway key pair and signature made here with CryptoKit, never a real key; then the verifier must accept the
# right key and refuse a wrong one, a changed file and a malformed key.
verify_dir="$work/ed25519"; mkdir -p "$verify_dir"
echo "payload" >"$verify_dir/file"
cat >"$verify_dir/make.swift" <<'SWIFT'
import CryptoKit
import Foundation
let key = Curve25519.Signing.PrivateKey()
let other = Curve25519.Signing.PrivateKey()
let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let signature = try key.signature(for: data)
print(key.publicKey.rawRepresentation.base64EncodedString())
print(other.publicKey.rawRepresentation.base64EncodedString())
print(signature.base64EncodedString())
SWIFT
if made=$(xcrun swift "$verify_dir/make.swift" "$verify_dir/file" 2>"$verify_dir/make.err"); then
  right_key=$(sed -n 1p <<<"$made"); wrong_key=$(sed -n 2p <<<"$made"); made_sig=$(sed -n 3p <<<"$made")
  expect 0 "verifies" "ed25519_verifies: the right key verifies" ed25519_verifies "$right_key" "$made_sig" "$verify_dir/file"
  expect 1 "does not verify" "ed25519_verifies: another key does not" ed25519_verifies "$wrong_key" "$made_sig" "$verify_dir/file"
  echo "changed" >"$verify_dir/changed"
  expect 1 "does not verify" "ed25519_verifies: a changed file does not" ed25519_verifies "$right_key" "$made_sig" "$verify_dir/changed"
  expect 1 "not a public key" "ed25519_verifies: a malformed key is refused" ed25519_verifies "${right_key%?}" "$made_sig" "$verify_dir/file"
  expect 2 "usage" "ed25519-verify.swift: the wrong number of arguments is a usage error" xcrun swift "$scripts/ed25519-verify.swift" "$right_key"
else
  echo "FAIL: ed25519-verify: couldn't make a throwaway key pair:" >&2
  sed 's/^/    /' "$verify_dir/make.err" >&2
  failures=$((failures + 1))
fi

echo "release.sh update_key_signs (sign_update stubbed, a throwaway key from above):" >&2
# A sign_update that prints the throwaway signature made above for $verify_dir/file, as a key pair's private half would.
if [[ -n "${made_sig:-}" ]]; then
  key_stub="$work/key-check-bin"; mkdir -p "$key_stub"
  printf '#!/bin/bash\ncat >/dev/null\necho "%s"\n' "$made_sig" >"$key_stub/sign_update"; chmod +x "$key_stub/sign_update"
  key_check() { env_call SPARKLE_BIN="$key_stub" UPDATE_KEY=throwaway-secret-text update_key_signs "$@"; }
  expect 0 "" "update_key_signs: the private key that matches App/Info.plist's public key passes" key_check "$right_key" "$verify_dir/file"
  expect 1 "isn't the private half" "update_key_signs: a key that doesn't match (the public key pasted in, say) is refused" key_check "$wrong_key" "$verify_dir/file"
  expect_absent "update_key_signs: the refusal names no part of the secret" "throwaway-secret-text" key_check "$wrong_key" "$verify_dir/file"
  expect_absent "update_key_signs: nor of the public key" "$wrong_key" key_check "$wrong_key" "$verify_dir/file"
  expect 1 "couldn't sign" "update_key_signs: a key sign_update can't use is refused" env_call SPARKLE_BIN="$leaky_stub" UPDATE_KEY=throwaway-secret-text update_key_signs "$right_key" "$verify_dir/file"
  expect_absent "update_key_signs: and its output is withheld" "throwaway-secret-text" env_call SPARKLE_BIN="$leaky_stub" UPDATE_KEY=throwaway-secret-text update_key_signs "$right_key" "$verify_dir/file"
fi
# The check runs straight after the packages are resolved and checked, before the archive (and so before any notary
# submission), in a dry run as in a release: build_app runs in both.
expect 0 "" "release.sh: build_app checks the update key after checking the pin" build_app_order 'refuse_unless_sparkle_pinned' 'update_key_signs'
expect 0 "" "release.sh: and before the archive signs anything" build_app_order 'update_key_signs' ' archive || status'
# The update is signed and its appcast written before the terminal tool goes to the notary service (main_order is above).
# shellcheck disable=SC2016 # the text to find in release.sh, not to expand
expect 0 "" "release.sh: main signs the update before packaging the terminal tool" main_order 'sign_update_feed "' 'package_tool "$archive"'

echo "the documents' sign_update paths:" >&2
# docs_sign_update_paths: every path to sign_update under a package checkout that the documents name, one per line.
docs_sign_update_paths() {
  # shellcheck disable=SC2016 # backquotes in a pattern, not a command
  grep -ohE '[^ `(]*SourcePackages[^ `)]*/sign_update' "$scripts/../README.md" "$scripts"/../docs/*.md | sort -u
}
# every_docs_path_is_releases: each such path is the one release.sh signs with ($OUT/$SPARKLE_TOOLS, OUT as release.sh
# sets it: the tests above move OUT into the work folder), at the end of whichever checkout the step names; none named
# at all is a failure, since the update path proof needs them.
every_docs_path_is_releases() {
  local paths path out
  out=$(sed -n 's/^OUT="\(.*\)"$/\1/p' "$scripts/release.sh")
  [[ -n "$out" ]] || { echo "release.sh sets no OUT"; return 1; }
  paths=$(docs_sign_update_paths)
  [[ -n "$paths" ]] || { echo "no sign_update path in the documents"; return 1; }
  while IFS= read -r path; do
    [[ "$path" == *"/$out/$SPARKLE_TOOLS/sign_update" ]] || { echo "not release.sh's path: $path"; return 1; }
  done <<<"$paths"
}
expect 0 "" "docs: every sign_update path they name is the one release.sh uses" every_docs_path_is_releases

echo "release.sh check_sparkle (codesign stubbed with canned output):" >&2
# A stand-in Sparkle.framework holding Mach-O files where the real one has them (copies of a system tool) and a
# resource that is not code.
fake_sparkle="$work/Sparkle.framework"
for code in Versions/B/Sparkle Versions/B/Autoupdate Versions/B/Updater.app/Contents/MacOS/Updater \
  Versions/B/XPCServices/Downloader.xpc/Contents/MacOS/Downloader Versions/B/XPCServices/Installer.xpc/Contents/MacOS/Installer; do
  mkdir -p "$(dirname "$fake_sparkle/$code")"
  cp /usr/bin/true "$fake_sparkle/$code"
done
mkdir -p "$fake_sparkle/Versions/B/Resources"
echo "body {}" >"$fake_sparkle/Versions/B/Resources/ReleaseNotesColorStyle.css"
ln -s B "$fake_sparkle/Versions/Current"
ln -s Versions/Current/Sparkle "$fake_sparkle/Sparkle"
count_code() { sparkle_code "$1" | grep -c .; }
expect 0 "5" "sparkle_code: finds every Mach-O under the framework once (links not followed), and nothing else" count_code "$fake_sparkle"
# What codesign -dvv says for a Developer ID signature with the hardened runtime and a timestamp, and for less.
good_signature="Identifier=org.sparkle-project.Sparkle
CodeDirectory v=20500 size=1116 flags=0x10000(runtime) hashes=28+3 location=embedded
Authority=Developer ID Application: Test Owner (X72LEXP4DY)
Authority=Developer ID Certification Authority
Authority=Apple Root CA
Timestamp=8 Dec 2026 at 10:00:00
TeamIdentifier=X72LEXP4DY"
adhoc_signature="Identifier=Autoupdate
CodeDirectory v=20500 size=1012 flags=0x10002(adhoc,runtime) hashes=20+7 location=embedded
Signature=adhoc
TeamIdentifier=not set"
untimestamped="${good_signature/Timestamp=8 Dec 2026 at 10:00:00/Signed Time=8 Dec 2026 at 10:00:00}"
no_runtime="${good_signature/flags=0x10000(runtime)/flags=0x0(none)}"
# shellcheck disable=SC2329 # called by check_sparkle, which release.sh defines
codesign() {
  local target="${!#}"
  case "$1" in
    -dvv) if [[ "$target" == *"${CANNED_BAD_PATH:-/nothing/}"* ]]; then printf '%s\n' "$CANNED_BAD" >&2; else printf '%s\n' "$good_signature" >&2; fi ;;
    -d) printf '<?xml version="1.0"?><plist version="1.0"><dict/></plist>' ;;
    --verify) return 0 ;;
  esac
}
sparkle_report() { env_call REPORT="$work/sparkle-report.txt" CANNED_BAD_PATH="${1:-/nothing/}" CANNED_BAD="${2:-}" check_sparkle "$fake_sparkle"; }
expect 0 "" "check_sparkle: every part signed by the team, with the runtime and a timestamp, passes" sparkle_report
expect 0 "Downloader.xpc: entitlements (recorded, not a check)" "check_sparkle: records the Downloader service's entitlements" cat "$work/sparkle-report.txt"
expect 1 "Autoupdate" "check_sparkle: an ad hoc Autoupdate fails, naming it" sparkle_report /Versions/B/Autoupdate "$adhoc_signature"
expect 1 "Updater" "check_sparkle: Updater.app without a timestamp fails" sparkle_report /Updater.app/ "$untimestamped"
expect 1 "Installer" "check_sparkle: the Installer service without the runtime fails" sparkle_report /Installer.xpc/ "$no_runtime"
expect 1 "Sparkle.framework" "check_sparkle: a missing framework fails" env_call REPORT="$work/sparkle-report.txt" check_sparkle "$work/absent.framework"
unset -f codesign
expect 0 "" "release.sh: check_signed_tools checks Sparkle inside the app" \
  grep -q 'check_sparkle "$APP/Contents/Frameworks/Sparkle.framework"' "$scripts/release.sh"
expect 0 "" "release.sh: the update is signed after the DMG is stapled" main_order 'package_dmg "' 'sign_update_feed "'
expect 0 "" "release.sh: and before the checksums and the final checks" main_order 'sign_update_feed "' 'write_checksum "'
expect 0 "" "release.yml: the draft carries appcast.xml" grep -q 'build/release/appcast.xml' "$scripts/../.github/workflows/release.yml"
# The everyday ad hoc build leaves the hardened runtime off (an ad hoc process with it cannot load Sparkle.framework), so
# the release's archive must turn it on itself.
expect 0 "" "release.sh: the archive turns the hardened runtime on (App/project.yml leaves it off for ad hoc builds)" \
  grep -q 'OTHER_CODE_SIGN_FLAGS=--timestamp ENABLE_HARDENED_RUNTIME=YES archive' "$scripts/release.sh"
expect 0 "" "App/project.yml: the everyday ad hoc build has no hardened runtime" \
  grep -qE '^ +ENABLE_HARDENED_RUNTIME: NO$' "$scripts/../App/project.yml"
expect 0 "" "release.sh: sparkle_code compares file's answer as a string (no grep -q under pipefail)" \
  bash -c '! awk "/^sparkle_code\\(\\) \\{/,/^}/" "$1" | grep -q "grep -q"' _ "$scripts/release.sh"

echo "release.sh sign_update_feed, end to end (sign_update and the verifier stubbed):" >&2
# A stand-in exported app, a stapled DMG, a changelog, and a sign_update where the archive's package state puts it. The
# stub logs each call in order; -p prints a fixed signature, an .xml file gets Sparkle's signature block appended, and
# --verify succeeds unless STUB_VERIFY_FAILS is set.
feed_dir="$work/feed"; mkdir -p "$feed_dir/out/work" "$feed_dir/app/mdPreview.app/Contents" "$feed_dir/root"
feed_sig=$(head -c 64 /dev/urandom | base64 | tr -d '\n')
feed_public=$(head -c 32 /dev/urandom | base64)
cat >"$feed_dir/app/mdPreview.app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleVersion</key><string>2</string>
<key>LSMinimumSystemVersion</key><string>27.0</string>
<key>SUPublicEDKey</key><string>$feed_public</string>
</dict></plist>
PLIST
printf '# Changelog\n\n## [0.2.0] - 2026-12-20\n\n### Added\n\n- Check for Updates.\n' >"$feed_dir/root/CHANGELOG.md"
head -c 5000 /dev/urandom >"$feed_dir/out/work/mdPreview-0.2.0.dmg"
feed_bin="$feed_dir/out/SourcePackages/artifacts/sparkle/Sparkle/bin"; mkdir -p "$feed_bin"
cat >"$feed_bin/sign_update" <<'STUB'
#!/bin/bash
cat >/dev/null
echo "sign_update $*" >>"$FEED_LOG"
last="${!#}"
case " $* " in
  *" -p "*) echo "$FEED_SIG" ;;
  *" --verify "*) [[ -z "${STUB_VERIFY_FAILS:-}" ]] || { echo "Error: failed to pass signing verification."; exit 1; } ;;
  *) printf '<!-- sparkle-signatures:\nedSignature: %s\nlength: 10\n-->\n' "$FEED_SIG" >>"$last"; echo "<!-- Updated signature -->" ;;
esac
STUB
chmod +x "$feed_bin/sign_update"
# The verifier stubbed as a function: logs its arguments and passes unless FEED_KEY_MISMATCH is set.
# shellcheck disable=SC2329 # called by sign_update_feed
ed25519_verifies() { echo "ed25519_verifies $*" >>"$FEED_LOG"; [[ -z "${FEED_KEY_MISMATCH:-}" ]] && echo verifies; }
feed_run() {
  : >"$feed_dir/log"; rm -f "$feed_dir/out/work/appcast.xml"
  env_call FEED_LOG="$feed_dir/log" FEED_SIG="$feed_sig" OUT="$feed_dir/out" APP="$feed_dir/app/mdPreview.app" \
    MDP_ROOT="$feed_dir/root" REPORT="$feed_dir/report.txt" UPDATE_KEY="$fake_private" "$@" \
    sign_update_feed 0.2.0 "$feed_dir/out/work/mdPreview-0.2.0.dmg" "$feed_dir/out/work/appcast.xml"
}
expect 0 "" "sign_update_feed: signs, proves, writes and signs the appcast" feed_run
feed_xml="$feed_dir/out/work/appcast.xml"
# The calls, in order, with the paths shortened to their names.
feed_calls() { sed "s#$feed_dir/out/work/##g" "$feed_dir/log" | paste -sd '|' -; }
expect 0 "sign_update --ed-key-file - -p mdPreview-0.2.0.dmg|ed25519_verifies $feed_public $feed_sig mdPreview-0.2.0.dmg|sign_update --ed-key-file - appcast.xml|sign_update --ed-key-file - --verify appcast.xml" \
  "sign_update_feed: signs the DMG, proves it with the app's SUPublicEDKey, then signs and verifies the appcast" feed_calls
expect 0 "https://github.com/jaydenk/mdPreview/releases/download/v0.2.0/mdPreview-0.2.0.dmg" "sign_update_feed: the enclosure is the versioned download" \
  xmllint --xpath 'string(//enclosure/@url)' "$feed_xml"
expect 0 "5000" "sign_update_feed: the enclosure's length is the DMG's" xmllint --xpath 'string(//enclosure/@length)' "$feed_xml"
expect 0 "$feed_sig" "sign_update_feed: the enclosure carries the DMG's signature" xmllint --xpath 'string(//enclosure/@*[local-name()="edSignature"])' "$feed_xml"
expect 0 "2" "sign_update_feed: the build comes from the exported app" xmllint --xpath 'string(//*[local-name()="version"])' "$feed_xml"
expect 0 "27.0.0" "sign_update_feed: the minimum macOS comes from the exported app" xmllint --xpath 'string(//*[local-name()="minimumSystemVersion"])' "$feed_xml"
expect 0 "Check for Updates." "sign_update_feed: the notes are the changelog's section" xmllint --xpath 'string(//item/description)' "$feed_xml"
expect 0 "sparkle-signatures" "sign_update_feed: the appcast was signed in place" cat "$feed_xml"
expect 0 "" "sign_update_feed: the notes file it made is gone" test ! -e "$feed_dir/out/appcast-notes.md"
expect 1 "isn't the one App/Info.plist's SUPublicEDKey names" "sign_update_feed: a key that doesn't match the app's public key stops it" feed_run FEED_KEY_MISMATCH=1
expect 0 "" "sign_update_feed: and then no appcast is written" test ! -e "$feed_xml"
expect 1 "the appcast's signature doesn't verify" "sign_update_feed: an appcast signature that doesn't verify stops it" feed_run STUB_VERIFY_FAILS=1
echo "release.sh keeps release names until the end:" >&2
# A rejected notarisation of the DMG, with codesign and notarytool stubbed (make-dmg.sh runs for real, on an empty
# app): nothing with a release name may be left outside the work folder.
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

echo "tap-files.sh:" >&2
tap_script="$scripts/tap-files.sh"
dmg_digest=$(printf 'a%.0s' {1..64}); tool_digest=$(printf 'b%.0s' {1..64})
tap_out="$work/tap-out"
expect 0 "" "tap-files.sh: writes the files for a version and two checksums" "$tap_script" 0.1.0 "$dmg_digest" "$tool_digest" "$tap_out"
expect 0 'version "0.1.0"' "tap-files.sh: the formula states its version" cat "$tap_out/Formula/mdpreview.rb"
expect_absent "tap-files.sh: the formula has no #{version} to read before it is known" '#{version}' cat "$tap_out/Formula/mdpreview.rb"
expect 0 "sha256 \"$tool_digest\"" "tap-files.sh: the formula carries the tool's checksum" cat "$tap_out/Formula/mdpreview.rb"
expect_absent "tap-files.sh: the formula does not carry the DMG's checksum" "$dmg_digest" cat "$tap_out/Formula/mdpreview.rb"
expect 0 'url "https://github.com/jaydenk/mdPreview/releases/download/v0.1.0/mdpreview-0.1.0-macos-arm64.tar.gz"' "tap-files.sh: the formula downloads the release's archive" cat "$tap_out/Formula/mdpreview.rb"
expect 0 "depends_on arch: :arm64" "tap-files.sh: the formula needs Apple silicon" cat "$tap_out/Formula/mdpreview.rb"
expect 0 "depends_on macos: :golden_gate" "tap-files.sh: the formula needs macOS 27" cat "$tap_out/Formula/mdpreview.rb"
expect 0 'bin.install "mdpreview"' "tap-files.sh: the formula installs the tool into bin" cat "$tap_out/Formula/mdpreview.rb"
expect 0 "sha256 \"$dmg_digest\"" "tap-files.sh: the cask carries the DMG's checksum" cat "$tap_out/Casks/mdpreview-app.rb"
expect_absent "tap-files.sh: the cask does not carry the tool's checksum" "$tool_digest" cat "$tap_out/Casks/mdpreview-app.rb"
# shellcheck disable=SC2016 # #{version} is Ruby's
expect 0 'url "https://github.com/jaydenk/mdPreview/releases/download/v#{version}/mdPreview-#{version}.dmg"' "tap-files.sh: the cask downloads the release's DMG" cat "$tap_out/Casks/mdpreview-app.rb"
expect 0 'app "mdPreview.app"' "tap-files.sh: the cask installs the app" cat "$tap_out/Casks/mdpreview-app.rb"
expect 0 "strategy :github_latest" "tap-files.sh: the cask checks the latest GitHub release" cat "$tap_out/Casks/mdpreview-app.rb"
expect 0 "io.github.jaydenk.mdPreview.savedState" "tap-files.sh: the cask's zap names the saved state" cat "$tap_out/Casks/mdpreview-app.rb"
# Sparkle keeps its downloads under ~/Library/Caches/<bundle identifier>/org.sparkle-project.Sparkle
# (SPULocalCacheDirectory.m), so from 0.2.0 the zap removes the app's cache folder; an older cask, whose app has no
# Sparkle, does not name it.
expect_absent "tap-files.sh: 0.1.0's zap does not name the cache folder" "Library/Caches" cat "$tap_out/Casks/mdpreview-app.rb"
"$tap_script" 0.2.0 "$dmg_digest" "$tool_digest" "$work/tap-zap" 2>/dev/null
expect 0 '"~/Library/Caches/io.github.jaydenk.mdPreview",' "tap-files.sh: 0.2.0's zap removes the app's cache folder, where Sparkle keeps downloads" cat "$work/tap-zap/Casks/mdpreview-app.rb"
expect 0 "" "tap-files.sh: the cache line goes through ships_from 0.2.0" grep -q 'if ships_from 0.2.0; then zap_cache_line=' "$tap_script"
expect 0 "jaydenk/homebrew-tap" "tap-files.sh: the tap's README is copied in" cat "$tap_out/README.md"
# Review Focus 5: the man page and completions ship from 0.2.0, so a formula for an earlier release (0.1.0 written again,
# or a tap rebuilt from older tags) must not install them: brew would stop on the missing file.
shipped_lines=('man1.install "mdpreview.1"' 'bash_completion.install "completions/mdpreview.bash" => "mdpreview"'
  'zsh_completion.install "completions/_mdpreview"' 'fish_completion.install "completions/mdpreview.fish"')
for line in "${shipped_lines[@]}"; do
  expect_absent "tap-files.sh: 0.1.0's formula does not install what its archive lacks ($line)" "$line" cat "$tap_out/Formula/mdpreview.rb"
done
for shipping in 0.2.0 0.2.1 0.10.0 1.0.0; do
  "$tap_script" "$shipping" "$dmg_digest" "$tool_digest" "$work/tap-$shipping" 2>/dev/null
  for line in "${shipped_lines[@]}"; do
    expect 0 "$line" "tap-files.sh: $shipping's formula installs it ($line)" cat "$work/tap-$shipping/Formula/mdpreview.rb"
  done
  expect 0 'bin.install "mdpreview"' "tap-files.sh: $shipping's formula still installs the tool" cat "$work/tap-$shipping/Formula/mdpreview.rb"
done
# The app updates itself with Sparkle from 0.2.0, so its cask says so from then on (Homebrew's Cask Cookbook), through
# the same gate as the formula's lines.
expect_absent "tap-files.sh: 0.1.0's cask does not claim to update itself" "auto_updates" cat "$tap_out/Casks/mdpreview-app.rb"
for shipping in 0.2.0 0.2.1 0.10.0 1.0.0; do
  expect 0 "  auto_updates true" "tap-files.sh: $shipping's cask updates itself (auto_updates true)" cat "$work/tap-$shipping/Casks/mdpreview-app.rb"
done
# The Cookbook's stanza order: livecheck, then auto_updates, then depends_on.
cask_order() { grep -E '^  (livecheck|auto_updates|depends_on arch)' "$1" | awk '{print $1}' | paste -sd ' ' -; }
expect 0 "livecheck auto_updates depends_on" "tap-files.sh: auto_updates sits between livecheck and depends_on" cask_order "$work/tap-0.2.0/Casks/mdpreview-app.rb"
expect 0 "" "tap-files.sh: there is one version gate (ships_from), used for the cask too" \
  test "$(grep -c 'version-compare.sh' "$tap_script")" -eq 1
expect 0 "" "tap-files.sh: auto_updates goes through ships_from 0.2.0" grep -q 'if ships_from 0.2.0; then auto_updates_line=' "$tap_script"
"$tap_script" 0.1.9 "$dmg_digest" "$tool_digest" "$work/tap-0.1.9" 2>/dev/null
expect_absent "tap-files.sh: 0.1.9 is before 0.2.0 too (numbers, not text)" "man1.install" cat "$work/tap-0.1.9/Formula/mdpreview.rb"
# Both sides against real archives: every file a formula's install block names is in the archive of that release's shape.
# formula_installs <formula>: the source path of each .install line, one a line.
formula_installs() { sed -n 's/^ *[a-z0-9_]*\.install "\([^"]*\)".*/\1/p' "$1"; }
# installs_only_members <formula> <archive>: fails, naming it, on any installed path the archive does not hold.
installs_only_members() {
  local members path missing=0
  members=$(tar -tzf "$2") || return 1
  while IFS= read -r path; do
    grep -qxF "$path" <<<"$members" || { echo "not in the archive: $path"; missing=1; }
  done < <(formula_installs "$1")
  return "$missing"
}
expect 0 "mdpreview.1" "formula_installs: reads the paths a formula installs" formula_installs "$work/tap-0.2.0/Formula/mdpreview.rb"
expect 0 "" "tap-files.sh: 0.1.0's formula installs only files 0.1.0's archive holds" installs_only_members "$tap_out/Formula/mdpreview.rb" "$work/old-shape.tar.gz"
expect 0 "" "tap-files.sh: 0.2.0's formula installs only files the new archive holds" installs_only_members "$work/tap-0.2.0/Formula/mdpreview.rb" "$work/first.tar.gz"
expect 1 "not in the archive: mdpreview.1" "tap-files.sh: 0.2.0's formula against 0.1.0's archive would fail (the check can fail)" installs_only_members "$work/tap-0.2.0/Formula/mdpreview.rb" "$work/old-shape.tar.gz"
expect 0 "" "tap-files.sh: ships_from is the one version gate (preflight 21)" grep -q '^ships_from()' "$tap_script"
MDP_DOWNLOAD_BASE="file:///some/where/" "$tap_script" 0.1.0 "$dmg_digest" "$tool_digest" "$work/tap-base" 2>/dev/null
expect 0 'url "file:///some/where/mdpreview-0.1.0-macos-arm64.tar.gz"' "tap-files.sh: MDP_DOWNLOAD_BASE replaces the formula's download folder" cat "$work/tap-base/Formula/mdpreview.rb"
# shellcheck disable=SC2016 # #{version} is Ruby's
expect 0 'url "file:///some/where/mdPreview-#{version}.dmg"' "tap-files.sh: MDP_DOWNLOAD_BASE replaces the cask's download folder" cat "$work/tap-base/Casks/mdpreview-app.rb"
expect 2 "usage" "tap-files.sh: too few arguments are a usage error" "$tap_script" 0.1.0 "$dmg_digest" "$tool_digest"
expect 2 "usage" "tap-files.sh: too many arguments are a usage error" "$tap_script" 0.1.0 "$dmg_digest" "$tool_digest" "$work/tap-x" extra
expect 1 "64 hex digits" "tap-files.sh: a short DMG checksum is refused" "$tap_script" 0.1.0 "${dmg_digest:1}" "$tool_digest" "$work/tap-x"
expect 1 "64 hex digits" "tap-files.sh: a tool checksum with a non-hex character is refused" "$tap_script" 0.1.0 "$dmg_digest" "${tool_digest:1}g" "$work/tap-x"
expect 1 "64 hex digits" "tap-files.sh: an upper-case checksum is refused" "$tap_script" 0.1.0 "$(tr a-f A-F <<<"$dmg_digest")" "$tool_digest" "$work/tap-x"
expect 1 "not a version" "tap-files.sh: a version that is not X.Y.Z is refused" "$tap_script" v0.1.0 "$dmg_digest" "$tool_digest" "$work/tap-x"
expect 1 "not a version" "tap-files.sh: a version carrying a quote is refused" "$tap_script" '0.1.0"' "$dmg_digest" "$tool_digest" "$work/tap-x"
if [[ ! -e "$work/tap-x" ]]; then
  echo "ok: tap-files.sh: a refused call writes nothing" >&2
else
  echo "FAIL: tap-files.sh: a refused call wrote files" >&2
  failures=$((failures + 1))
fi

echo "tap-files.sh MDP_DOWNLOAD_BASE refusals:" >&2
for bad in 'file:///a"b' 'file:///a\b' 'file:///a#{version}b' $'file:///a\nb' $'file:///a\rb'; do
  expect 1 "MDP_DOWNLOAD_BASE" "tap-files.sh: a download base with a quote, backslash, #{ or line break is refused ($(printf %q "$bad"))" \
    env_call MDP_DOWNLOAD_BASE="$bad" "$tap_script" 0.1.0 "$dmg_digest" "$tool_digest" "$work/tap-bad-base"
done
if [[ ! -e "$work/tap-bad-base" ]]; then
  echo "ok: tap-files.sh: a refused download base writes nothing" >&2
else
  echo "FAIL: tap-files.sh: a refused download base wrote files" >&2
  failures=$((failures + 1))
fi

echo "version-compare.sh:" >&2
compare="$scripts/version-compare.sh"
expect 0 "newer" "version-compare.sh: 0.2.0 is newer than 0.1.0" "$compare" 0.2.0 0.1.0
expect 0 "older" "version-compare.sh: 0.1.0 is older than 0.2.0" "$compare" 0.1.0 0.2.0
expect 0 "same" "version-compare.sh: 0.1.0 is the same as 0.1.0" "$compare" 0.1.0 0.1.0
expect 0 "newer" "version-compare.sh: 0.10.0 is newer than 0.9.0 (numbers, not text)" "$compare" 0.10.0 0.9.0
expect 0 "older" "version-compare.sh: 0.9.0 is older than 0.10.0" "$compare" 0.9.0 0.10.0
expect 0 "newer" "version-compare.sh: 1.0.0 is newer than 0.99.99" "$compare" 1.0.0 0.99.99
expect 0 "newer" "version-compare.sh: 0.1.10 is newer than 0.1.9" "$compare" 0.1.10 0.1.9
expect 0 "same" "version-compare.sh: 0.08.0 is the same as 0.8.0 (no octal)" "$compare" 0.08.0 0.8.0
expect 1 "not a version" "version-compare.sh: a version that is not X.Y.Z is refused" "$compare" 0.1 0.1.0
expect 1 "not a version" "version-compare.sh: an empty version is refused" "$compare" 0.1.0 ""
expect 2 "usage" "version-compare.sh: one argument is a usage error" "$compare" 0.1.0

echo "tap-version-guard.sh:" >&2
guard="$scripts/tap-version-guard.sh"
# formula <name> <lines...>: a formula file holding the given lines.
formula() { local file="$work/formula-$1.rb"; shift; printf '%s\n' 'class Mdpreview < Formula' "$@" 'end' >"$file"; echo "$file"; }
held_020=$(formula held020 '  version "0.2.0"')
expect 0 "update" "tap-version-guard.sh: no formula yet: update" "$guard" 0.1.0 "$work/no-such-formula.rb"
expect 0 "update" "tap-version-guard.sh: a newer release than the tap's: update" "$guard" 0.3.0 "$held_020"
expect 0 "update" "tap-version-guard.sh: the same release: update (the push step finds nothing to change)" "$guard" 0.2.0 "$held_020"
expect 0 "keep" "tap-version-guard.sh: an older release than the tap's: keep" "$guard" 0.1.0 "$held_020"
two=$(formula two '  version "0.2.0"' '  version "0.9.0"')
expect 1 "2 version lines" "tap-version-guard.sh: two version lines fail, not let the release through" "$guard" 0.1.0 "$two"
odd=$(formula odd '  version "0.2.0"' '  version "v0.9"')
expect 1 "2 version lines" "tap-version-guard.sh: a second, malformed version line is counted too" "$guard" 0.1.0 "$odd"
none=$(formula none '  desc "no version"')
expect 1 "0 version lines" "tap-version-guard.sh: no version line fails" "$guard" 0.1.0 "$none"
bad=$(formula bad '  version "0.2"')
expect 1 "is not 'version" "tap-version-guard.sh: a version line not of the form X.Y.Z fails" "$guard" 0.1.0 "$bad"
expect 1 "not a version" "tap-version-guard.sh: a release version not of the form X.Y.Z fails" "$guard" v0.1.0 "$held_020"
expect 2 "usage" "tap-version-guard.sh: one argument is a usage error" "$guard" 0.1.0
# The way the workflow calls it, under errexit: a failing guard must stop the step before anything is pushed.
guard_step() { bash -eo pipefail -c 'decision=$("$1" "$2" "$3"); [[ "$decision" == keep ]] && exit 0; echo pushed' _ "$guard" "$@"; }
expect 1 "" "tap-version-guard.sh: in the workflow's form, two version lines stop the step" guard_step 0.1.0 "$two"
expect_absent "tap-version-guard.sh: in the workflow's form, two version lines push nothing" "pushed" guard_step 0.1.0 "$two"
expect 0 "pushed" "tap-version-guard.sh: in the workflow's form, a newer release is pushed" guard_step 0.3.0 "$held_020"

# The Homebrew test installs the formula from a temporary tap on this machine's Homebrew, so it runs only on request:
#   MDP_TEST_BREW=1 Scripts/test-release.sh
# It needs the unnotarised artefacts Scripts/release.sh leaves with RELEASE_SKIP_NOTARY=1 in build/release (named
# mdpreview-<version>-macos-arm64-unnotarised.tar.gz and mdPreview-<version>-unnotarised.dmg, each with a .sha256), which
# it serves from a temporary folder under the real names. It changes this machine's Homebrew only by the tap
# mdpreview-test/tmp, the trust Homebrew asks for in that tap (required by default since Homebrew 6.0.0), the formula mdpreview installed from it, their
# cache entries and developer mode (which brew tap-new turns on); it puts all of those back on every exit path,
# and installs no cask (the cask is checked with brew style, audit and fetch only). It stops without changing anything
# if the tap, an installed mdpreview formula or $(brew --prefix)/bin/mdpreview already exists. brew style also
# installs Homebrew's own style gems the first time, which this does not undo.
brew_test_tap="mdpreview-test/tmp"
# Whether a line of a command's output is exactly the given text (no pipe, which pipefail makes a race for grep -q).
brew_lists() { local listed; listed=$("${@:2}" 2>/dev/null) || true; grep -qxF "$1" <<<"$listed"; }
# Homebrew's cache entries for anything named mdpreview (any case): the downloads, the links to them and half-finished ones.
brew_cache_entries() { find "$(brew --cache)" -maxdepth 2 -iname '*mdpreview*' -not -path '*/api/*' 2>/dev/null | sort; }
brew_developer_state() { git -C "$(brew --repository)" config --get homebrew.devcmdrun 2>/dev/null || echo false; }
# Runs a command with its output on standard error; a failure says which command, and is the caller's to act on.
must() { "$@" >&2 || { echo "error: failed: $*" >&2; return 1; }; }
brew_tap_test() {
  # No automatic update, cleanup or removal of other formulae that nothing needs (uninstalling would otherwise
  # remove those too).
  export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_AUTOREMOVE=1 HOMEBREW_NO_ENV_HINTS=1 HOMEBREW_NO_ANALYTICS=1
  local tap="$brew_test_tap" release="$scripts/../build/release" version served tool_sha dmg_sha tap_dir printed said
  local zeros; zeros=$(printf '0%.0s' {1..64})
  # This runs where errexit is off (expect calls it in a command substitution, in a || list), so every command that
  # matters is checked by hand: "|| return 1" after each, and must for the Homebrew commands, which show their output.
  version=$("$scripts/version.sh") || return 1
  if brew_lists "$tap" brew tap || brew_lists mdpreview brew list --formula || [[ -e "$(brew --prefix)/bin/mdpreview" ]]; then
    echo "error: the tap $tap, an installed mdpreview formula or $(brew --prefix)/bin/mdpreview exists; not touching it" >&2
    return 1
  fi
  served="$work/brew-served"; mkdir -p "$served" || return 1
  cp "$release/mdpreview-$version-macos-arm64-unnotarised.tar.gz" "$served/mdpreview-$version-macos-arm64.tar.gz" || return 1
  cp "$release/mdPreview-$version-unnotarised.dmg" "$served/mdPreview-$version.dmg" || return 1
  tool_sha=$(shasum -a 256 "$served/mdpreview-$version-macos-arm64.tar.gz" | cut -d' ' -f1) || return 1
  dmg_sha=$(shasum -a 256 "$served/mdPreview-$version.dmg" | cut -d' ' -f1) || return 1
  export MDP_DOWNLOAD_BASE="file://$served"

  # Registered before anything is created, so a failure at any point removes whatever exists by then.
  brew_developer_was=$(brew_developer_state)
  brew_cache_before="$work/brew-cache-before"
  brew_cache_entries >"$brew_cache_before"
  trap brew_tap_cleanup EXIT
  must brew tap-new --no-git "$tap" || return 1
  tap_dir=$(brew --repository "$tap") || return 1
  # Since Homebrew 6.0.0 a non-official tap's files load only once they are trusted (docs.brew.sh/Tap-Trust).
  must brew trust --formula "$tap/mdpreview" || return 1
  must brew trust --cask "$tap/mdpreview-app" || return 1

  echo "-- a wrong checksum makes brew fetch fail, on the checksum" >&2
  "$tap_script" "$version" "$dmg_sha" "$zeros" "$tap_dir" 2>/dev/null || return 1
  if said=$(brew fetch --formula --force "$tap/mdpreview" 2>&1); then echo "error: the formula with a wrong checksum was fetched" >&2; return 1; fi
  [[ "$said" == *"reports different checksum"* ]] || { echo "error: the formula failed, but not on its checksum: $said" >&2; return 1; }
  echo "the formula: refused on its checksum" >&2
  "$tap_script" "$version" "$zeros" "$tool_sha" "$tap_dir" 2>/dev/null || return 1
  if said=$(brew fetch --cask --force "$tap/mdpreview-app" 2>&1); then echo "error: the cask with a wrong checksum was fetched" >&2; return 1; fi
  [[ "$said" == *"reports different checksum"* ]] || { echo "error: the cask failed, but not on its checksum: $said" >&2; return 1; }
  echo "the cask: refused on its checksum" >&2

  echo "-- the right checksums fetch, and style and audit report nothing" >&2
  "$tap_script" "$version" "$dmg_sha" "$tool_sha" "$tap_dir" 2>/dev/null || return 1
  must brew fetch --formula --force "$tap/mdpreview" || return 1
  must brew fetch --cask --force "$tap/mdpreview-app" || return 1
  must brew style "$tap_dir/Formula/mdpreview.rb" "$tap_dir/Casks/mdpreview-app.rb" || return 1
  must brew audit --strict --formula "$tap/mdpreview" || return 1
  must brew audit --strict --cask "$tap/mdpreview-app" || return 1

  echo "-- the formula installs, and the tool prints its version" >&2
  must brew install --formula "$tap/mdpreview" || return 1
  printed=$("$(brew --prefix)/bin/mdpreview" --version) || return 1
  [[ "$printed" == *"$version"* ]] || { echo "error: mdpreview --version printed '$printed', not $version" >&2; return 1; }
  echo "mdpreview --version printed: $printed" >&2
  must brew test "$tap/mdpreview" || return 1
  # From 0.2.0 the formula also installs the man page and the completions, linked into Homebrew's prefix.
  if [[ "$("$scripts/version-compare.sh" "$version" 0.2.0)" != older ]]; then
    local installed
    for installed in share/man/man1/mdpreview.1 etc/bash_completion.d/mdpreview share/zsh/site-functions/_mdpreview \
      share/fish/vendor_completions.d/mdpreview.fish; do
      [[ -f "$(brew --prefix)/$installed" ]] || { echo "error: $(brew --prefix)/$installed was not installed" >&2; return 1; }
    done
    echo "the man page and the three completions are installed" >&2
  fi
}
# Removes the installed formula, the trust, the temporary tap and the downloads cached for them, turns developer mode
# off again if it was off, and says what it did. Runs as the exit trap of brew_tap_test's subshell.
brew_tap_cleanup() {
  local tap="$brew_test_tap" cached
  if brew_lists mdpreview brew list --formula; then brew uninstall --formula --force "$tap/mdpreview" >&2 || true; fi
  # The cache entries this run added (downloads, and the links to them): those named for the tool or the app that were
  # not there when it began.
  while IFS= read -r cached; do
    grep -qxF "$cached" "$brew_cache_before" || rm -f "$cached"
  done < <(brew_cache_entries)
  brew untrust --formula "$tap/mdpreview" >&2 || true
  brew untrust --cask "$tap/mdpreview-app" >&2 || true
  if brew_lists "$tap" brew tap; then brew untap "$tap" >&2 || true; fi
  if [[ "${brew_developer_was:-true}" != true ]]; then brew developer off >&2 || true; fi
  echo "removed the temporary tap $tap, the formula installed from it, its trust and its cached downloads" >&2
}

if [[ "${MDP_TEST_BREW:-}" == 1 ]]; then
  echo "tap files in a temporary Homebrew tap (MDP_TEST_BREW=1):" >&2
  expect 0 "mdpreview --version printed" "Homebrew accepts, installs and checksums the generated files" brew_tap_test
  if brew_lists mdpreview-test/tmp brew tap || brew_lists mdpreview brew list --formula; then
    echo "FAIL: the temporary tap or the formula is still there" >&2
    failures=$((failures + 1))
  else
    echo "ok: the temporary tap and the installed formula are gone" >&2
  fi
else
  echo "skipped: the Homebrew install test (set MDP_TEST_BREW=1 to run it)" >&2
fi

if ((failures > 0)); then
  echo "$failures shell test(s) failed" >&2
  exit 1
fi
echo "All shell tests passed" >&2
