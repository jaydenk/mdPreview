#!/usr/bin/env bash
# release.sh: builds the Mac app and the terminal tool for release, signed with Developer ID, from a clean commit. This
# file is functions until its last line, so Scripts/test-release.sh can source it. Everything it prints goes to standard
# error. The workflow runs it on a tag, and it runs the same way at a desk.
#
# It takes no secret: the Developer ID identity is found in the keychain search list, and the notary service (a later
# step) is reached through a notarytool keychain profile, never raw credentials.
#   TAG_VERSION          when set (0.1.0 form), the run is refused unless it equals the version in App/project.yml,
#                        and CHANGELOG.md's heading for it must carry the release date (## [0.1.0] - 2026-12-06)
#   RELEASE_SKIP_NOTARY  1 skips notarisation, for trying the build without uploading anything. Refused when CI or
#                        GITHUB_ACTIONS is set.
#   NOTARY_PROFILE       the notarytool keychain profile's name (default mdpreview-notary)
#   NOTARY_KEYCHAIN      a keychain file holding that profile, passed to notarytool as --keychain
#
# So far it produces, in build/release:
#   export/mdPreview.app   the app, archived and exported with Developer ID
#   tool/mdpreview         the terminal tool, signed with Developer ID
#   signing-report.txt     the output of every check, which must all pass
# plus the archive, export and Swift build logs.
set -euo pipefail

TEAM="X72LEXP4DY"
APP_IDENTIFIER="io.github.jaydenk.mdPreview"
TOOL_IDENTIFIER="io.github.jaydenk.mdpreview"
OUT="build/release"
ARCHIVE="$OUT/mdPreview.xcarchive"
EXPORT="$OUT/export"
APP="$EXPORT/mdPreview.app"
TOOL="$OUT/tool/mdpreview"
REPORT="$OUT/signing-report.txt"
# An archive, a clean build, takes minutes. One that stalls on a keychain prompt and is answered late fails with
# "timestamps differ" anyway, so it is stopped instead.
ARCHIVE_LIMIT_SECONDS=1200
ARCHIVE_STALLED="the archive didn't finish in 20 minutes; a keychain prompt may be waiting (codesign wants to use the Developer ID key: choose Always Allow), then run again from the start"
# On a runner nobody can answer a prompt: the key's access list is what blocks codesign there.
ARCHIVE_STALLED_CI="the archive didn't finish in 20 minutes; the signing key's access list may be blocking codesign"

step() { printf '\n==> %s\n' "$1"; }
# Messages go to standard error, also from inside a command substitution, which would otherwise swallow them.
die() { echo "error: $*" >&2; exit 1; }

# ---- Refusals: each runs before anything is built ----

refuse_unless_clean() {
  local changes
  changes=$(git status --porcelain --untracked-files=normal)
  if [[ -n "$changes" ]]; then
    echo "error: the working tree has changes; a release is built from a commit" >&2
    # shellcheck disable=SC2001 # a per-line prefix is not a plain substitution
    sed 's/^/  /' <<<"$changes" >&2
    exit 1
  fi
}

# refuse_if_generation_changed_tree: generating the Xcode project must leave the tree as committed (the .xcodeproj is
# ignored). Runs after xcodegen, and lists untracked files too.
refuse_if_generation_changed_tree() {
  local changes
  changes=$(git status --porcelain --untracked-files=normal)
  if [[ -n "$changes" ]]; then
    echo "error: generating the project changed the working tree: $(cut -c4- <<<"$changes" | paste -sd ' ' -)" >&2
    exit 1
  fi
}

refuse_skip_notary_in_ci() {
  if [[ -n "${CI:-}" || -n "${GITHUB_ACTIONS:-}" ]]; then die "RELEASE_SKIP_NOTARY is for a desk only"; fi
}

# refuse_unless_tag_matches <version>: with TAG_VERSION set, it must equal the version both tools carry.
refuse_unless_tag_matches() {
  local version="$1"
  if [[ -n "${TAG_VERSION:-}" && "$TAG_VERSION" != "$version" ]]; then
    die "the tag says $TAG_VERSION but the version in App/project.yml is $version"
  fi
}

# developer_id_identity: the full name of the one Developer ID Application identity for the team in the keychain search
# list ("Developer ID Application: Name (TEAM)"), found by team, never by a hash written in the repository. Dies unless
# there is exactly one: with two, which one signs would be a guess.
developer_id_identity() {
  local identities names count
  identities=$(security find-identity -v -p codesigning 2>/dev/null || true)
  names=$(sed -nE "s/^[[:space:]]*[0-9]+\\) [0-9A-F]+ \"(Developer ID Application: .+ \\($TEAM\\))\"\$/\\1/p" <<<"$identities" | sort -u)
  count=$(grep -c . <<<"$names" || true)
  (( count > 0 )) || die "no Developer ID Application identity for $TEAM in the keychain search list"
  (( count == 1 )) || die "$count Developer ID Application identities for $TEAM in the keychain search list; there must be exactly one"
  printf '%s\n' "$names"
}

# ---- Running a command with a time limit (bash only: macOS has no timeout(1)) ----

# tree_of <pid>: the process and all its descendants, one per line.
tree_of() {
  local child
  echo "$1"
  for child in $(pgrep -P "$1" 2>/dev/null || true); do tree_of "$child"; done
}

# kill_tree <pid>: stops a process and everything it started (xcodebuild runs codesign and others as children), so none
# is left behind holding a keychain prompt. Each round lists the tree again under every process known so far that is
# still alive and signals all of them at once: TERM for up to 5 s, then KILL until none is left.
kill_tree() {
  local known="$1" alive pid round
  for round in 1 2 3 4 5 6 7 8 9 10; do
    alive=""
    for pid in $known; do
      if kill -0 "$pid" 2>/dev/null; then alive="$alive $(tree_of "$pid" | paste -sd ' ' -)"; fi
    done
    alive=$(tr ' ' '\n' <<<"$alive" | grep -v '^$' | sort -un | paste -sd ' ' - || true)
    [[ -n "$alive" ]] || return 0
    known=$(tr ' ' '\n' <<<"$known $alive" | grep -v '^$' | sort -un | paste -sd ' ' -)
    # shellcheck disable=SC2086 # the pids are meant to split
    if (( round <= 5 )); then kill -TERM $alive 2>/dev/null || true; else kill -KILL $alive 2>/dev/null || true; fi
    sleep 1
  done
}

# watchdog <pid> <seconds> <marker>: stops the process at the limit and leaves the marker file to say so.
watchdog() {
  local pid="$1" limit="$2" marker="$3" start=$SECONDS
  while kill -0 "$pid" 2>/dev/null; do
    if (( SECONDS - start >= limit )); then
      : >"$marker"
      kill_tree "$pid"
      return 0
    fi
    sleep 1
  done
}

RUNNING_PID=""
# run_with_limit <seconds> <log> <command…>: runs the command with its output in the log. Its exit status, or 124
# when the limit stopped it.
run_with_limit() {
  local limit="$1" log="$2"; shift 2
  local marker watcher status=0
  marker=$(mktemp "${TMPDIR:-/tmp}/mdpreview-limit.XXXXXX")
  rm -f "$marker"
  "$@" >"$log" 2>&1 &
  RUNNING_PID=$!
  watchdog "$RUNNING_PID" "$limit" "$marker" &
  watcher=$!
  wait "$RUNNING_PID" 2>/dev/null || status=$?
  RUNNING_PID=""
  # When the watchdog fired, it is still stopping what's left of the tree: let it finish rather than cut it short.
  if [[ ! -e "$marker" ]]; then kill "$watcher" 2>/dev/null || true; fi
  wait "$watcher" 2>/dev/null || true
  if [[ -e "$marker" ]]; then
    rm -f "$marker"
    return 124
  fi
  return "$status"
}

# ---- Checks ----

# report <title> <command…>: runs a check, its output both shown and added to the signing report under the title; its
# status is the check's.
report() {
  local title="$1"; shift
  { echo; echo "== $title"; echo "\$ $*"; } >>"$REPORT"
  "$@" 2>&1 | tee -a "$REPORT"
}

# signature <path>: codesign's description of the path (it writes it to standard error).
signature() { codesign -dvv "$1" 2>&1; }

# signature_verifies <path>: the strict, deep verification, which prints what it checked.
signature_verifies() { codesign --verify --deep --strict --verbose=2 "$1"; }

# signed_by_team <path>: the authority chain names a Developer ID Application identity and the team, which also rules
# out an ad hoc signature.
signed_by_team() {
  local sig
  sig=$(signature "$1")
  grep -E '^(Identifier|Authority|TeamIdentifier)=' <<<"$sig"
  grep -qE "^Authority=Developer ID Application: .+ \\($TEAM\\)\$" <<<"$sig" \
    && grep -qxF "TeamIdentifier=$TEAM" <<<"$sig"
}

# has_runtime_and_timestamp <path>: the hardened runtime flag, and a secure timestamp (an ad hoc or untimestamped
# signature has only "Signed Time", never "Timestamp=").
has_runtime_and_timestamp() {
  local sig
  sig=$(signature "$1")
  grep -E '^(CodeDirectory|Timestamp)' <<<"$sig"
  grep -E '^CodeDirectory .*flags=0x[0-9a-f]+\(.*runtime.*\)' <<<"$sig" >/dev/null \
    && grep -qE '^Timestamp=' <<<"$sig"
}

# has_identifier <path> <identifier>: the code signing identifier is the one the project fixes.
has_identifier() {
  local sig
  sig=$(signature "$1")
  grep -E '^Identifier=' <<<"$sig"
  grep -qxF "Identifier=$2" <<<"$sig"
}

# has_no_entitlements <path>: the signature carries no entitlement keys (a release has no use for any; get-task-allow
# would also let a debugger attach). Xcode embeds an empty entitlements dictionary on the hardened-runtime app, which is
# none: it is the keys that count.
has_no_entitlements() {
  local entitlements keys
  entitlements=$(codesign -d --entitlements - --xml "$1" 2>/dev/null || true)
  keys=$(plutil -convert json -o - - <<<"${entitlements:-<plist><dict/></plist>}" 2>/dev/null || echo "unreadable")
  if [[ "$keys" != "{}" ]]; then
    echo "entitlements found: $keys"
    return 1
  fi
  echo "no entitlement keys"
}

# is_arm64_only <executable>: lipo lists exactly arm64.
is_arm64_only() {
  local archs
  archs=$(lipo -archs "$1")
  echo "architectures: $archs"
  [[ "$archs" == "arm64" ]]
}

# app_version_is <version>: the exported app's CFBundleShortVersionString.
app_version_is() {
  local short
  short=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist" 2>/dev/null || true)
  echo "CFBundleShortVersionString=$short"
  [[ "$short" == "$1" ]]
}

# tool_version_is <version>: what the terminal tool says for --version ("mdpreview <version>").
tool_version_is() {
  local said
  said=$("$TOOL" --version 2>&1 || true)
  echo "$said"
  [[ "$said" == "mdpreview $1" ]]
}

# app_holds_notices: the third-party notices are in the app's Resources.
app_holds_notices() {
  local file="$APP/Contents/Resources/THIRD-PARTY-NOTICES.md"
  [[ -s "$file" ]] || { echo "$file is missing or empty"; return 1; }
  echo "$file is present ($(wc -c <"$file" | tr -d ' ') bytes)"
}

# check_signed_tools <version>: every check on both tools, each through report; stops at the first failure, but only
# after printing it, so the report shows which.
check_signed_tools() {
  local version="$1" path name
  step "Check the signatures"
  for path in "$APP" "$TOOL"; do
    name=$(basename "$path")
    report "$name: signature verifies (deep, strict)" signature_verifies "$path" || die "$name's signature doesn't verify"
    report "$name: signed by Developer ID Application, team $TEAM" signed_by_team "$path" || die "$name isn't signed by a Developer ID Application identity for $TEAM"
    report "$name: hardened runtime and secure timestamp" has_runtime_and_timestamp "$path" || die "$name lacks the hardened runtime or a secure timestamp"
    report "$name: no entitlements" has_no_entitlements "$path" || die "$name carries entitlements"
  done
  report "mdPreview.app: identifier $APP_IDENTIFIER" has_identifier "$APP" "$APP_IDENTIFIER" || die "the app's signing identifier isn't $APP_IDENTIFIER"
  report "mdpreview: identifier $TOOL_IDENTIFIER" has_identifier "$TOOL" "$TOOL_IDENTIFIER" || die "the tool's signing identifier isn't $TOOL_IDENTIFIER"
  report "mdPreview.app: arm64 only" is_arm64_only "$APP/Contents/MacOS/mdPreview" || die "the app's executable isn't arm64 only"
  report "mdpreview: arm64 only" is_arm64_only "$TOOL" || die "the tool isn't arm64 only"
  report "mdPreview.app: version $version" app_version_is "$version" || die "the app's version isn't $version"
  report "mdpreview: version $version" tool_version_is "$version" || die "the tool's version isn't $version"
  report "mdPreview.app: THIRD-PARTY-NOTICES.md in Resources" app_holds_notices || die "the app doesn't hold THIRD-PARTY-NOTICES.md in Resources"
}

# ---- The builds ----

cleanup() {
  if [[ -n "$RUNNING_PID" ]]; then kill_tree "$RUNNING_PID"; fi
}

# write_export_options <identity>: the export options, written into build/release so the identity's name is not in the
# repository. developer-id export, manual signing, no provisioning profiles (the app has none).
write_export_options() {
  cat >"$OUT/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>developer-id</string>
	<key>signingStyle</key>
	<string>manual</string>
	<key>teamID</key>
	<string>$TEAM</string>
	<key>signingCertificate</key>
	<string>$1</string>
	<key>destination</key>
	<string>export</string>
</dict>
</plist>
EOF
}

# build_app <identity>: archives the app, then exports it with Developer ID to build/release/export. The everyday
# settings in App/project.yml sign ad hoc; the release settings are passed here, on the command line.
build_app() {
  local identity="$1" status=0
  step "Generate the Xcode project"
  xcodegen generate --spec App/project.yml --quiet
  refuse_if_generation_changed_tree

  # Its own derived data under build/release, emptied at the start, so every release is a clean build.
  step "Archive the app (Release, Developer ID, arm64; several minutes)"
  run_with_limit "$ARCHIVE_LIMIT_SECONDS" "$OUT/archive.log" \
    xcodebuild -project App/mdPreview.xcodeproj -scheme mdPreview -configuration Release \
      -destination 'generic/platform=macOS' -archivePath "$ARCHIVE" -derivedDataPath "$OUT/DerivedData" \
      ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
      CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$identity" DEVELOPMENT_TEAM="$TEAM" \
      OTHER_CODE_SIGN_FLAGS=--timestamp ENABLE_HARDENED_RUNTIME=YES archive || status=$?
  if (( status == 124 )); then
    if [[ -n "${GITHUB_ACTIONS:-}" ]]; then die "$ARCHIVE_STALLED_CI"; fi
    die "$ARCHIVE_STALLED"
  elif (( status != 0 )); then
    tail -40 "$OUT/archive.log" >&2
    die "the archive failed, full log in $OUT/archive.log"
  fi
  grep -E "ARCHIVE SUCCEEDED" "$OUT/archive.log" || die "xcodebuild exited 0 without ARCHIVE SUCCEEDED ($OUT/archive.log)"

  step "Export the app (Developer ID)"
  write_export_options "$identity"
  if ! xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$OUT/ExportOptions.plist" \
      -exportPath "$EXPORT" >"$OUT/export.log" 2>&1; then
    tail -40 "$OUT/export.log" >&2
    die "the export failed, full log in $OUT/export.log"
  fi
  grep -E "EXPORT SUCCEEDED" "$OUT/export.log" || die "xcodebuild exited 0 without EXPORT SUCCEEDED ($OUT/export.log)"
  [[ -d "$APP" ]] || die "the export holds no $APP"
}

# build_tool <identity>: builds the terminal tool for arm64 in release, copies it to build/release/tool and signs it
# with the hardened runtime and a secure timestamp. A bare executable carries its identifier in the signature only.
build_tool() {
  local identity="$1" bin
  step "Build the terminal tool (release, arm64)"
  if ! swift build -c release --arch arm64 --product mdpreview --scratch-path "$OUT/swift-build" >"$OUT/swift-build.log" 2>&1; then
    tail -40 "$OUT/swift-build.log" >&2
    die "swift build failed, full log in $OUT/swift-build.log"
  fi
  bin=$(swift build -c release --arch arm64 --product mdpreview --scratch-path "$OUT/swift-build" --show-bin-path)
  [[ -x "$bin/mdpreview" ]] || die "swift build produced no $bin/mdpreview"
  mkdir -p "$(dirname "$TOOL")"
  cp "$bin/mdpreview" "$TOOL"

  step "Sign the terminal tool"
  codesign --force --options runtime --timestamp --identifier "$TOOL_IDENTIFIER" --sign "$identity" "$TOOL"
}

main() {
  cd "$(dirname "${BASH_SOURCE[0]}")/.."
  exec 1>&2
  trap cleanup EXIT
  trap 'echo "error: interrupted"; exit 130' INT TERM

  NOTARY_PROFILE="${NOTARY_PROFILE:-mdpreview-notary}"
  local skip_notary=0
  [[ "${RELEASE_SKIP_NOTARY:-}" != 1 ]] || skip_notary=1
  if (( skip_notary == 1 )); then refuse_skip_notary_in_ci; fi

  refuse_unless_clean
  local version identity
  version=$(Scripts/version.sh)
  refuse_unless_tag_matches "$version"
  if [[ -n "${TAG_VERSION:-}" ]]; then
    Scripts/changelog-section.sh "$version" --require-date >/dev/null
  else
    Scripts/changelog-section.sh "$version" >/dev/null
  fi
  identity=$(developer_id_identity)
  echo "mdPreview $version from $(git rev-parse --short HEAD), signing as $identity"
  if (( skip_notary == 1 )); then echo "RELEASE_SKIP_NOTARY=1: nothing goes to Apple"; fi

  rm -rf "$OUT"
  mkdir -p "$OUT"
  {
    echo "mdPreview $version, commit $(git rev-parse HEAD)"
    echo "made $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  } >"$REPORT"

  build_app "$identity"
  build_tool "$identity"
  check_signed_tools "$version"

  echo
  echo "Both tools are built, signed and checked: $APP and $TOOL (report: $REPORT)"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
