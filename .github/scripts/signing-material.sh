#!/bin/bash
# signing-material.sh install | check | remove: puts the release signing material on a CI runner, and takes it off again
# (release.yml).
#
#   install  a keychain of its own at $KEYCHAIN_PATH (random password), the Developer ID certificate imported into it with
#            its private key non-extractable, the keychain first in the user search list, and the notary credentials
#            stored in it as the notarytool profile mdpreview-notary (the name release.sh defaults to). The key's access
#            list names /usr/bin/codesign, and its partition list allows Apple-signed tools (apple-tool:, apple:) and
#            nothing else, so codesign, xcodebuild and the like can use it without a prompt; the keychain's password is
#            made here and never leaves this process. Each part is proved before it returns. If any part fails,
#            everything this run made is removed again; a keychain already at $KEYCHAIN_PATH is refused and left alone.
#   check    install (which proves the stored notary profile works), prove the certificate is valid and signs (hardened
#            runtime, secure timestamp), then remove on every exit path: proves the secrets without leaving anything behind.
#   remove   deletes the keychain and any decoded file, and restores the user search list exactly as install found it.
#            Tolerates all of it being gone already.
#
# Secrets come only from the environment, under the secrets' own names (DEVELOPER_ID_P12_BASE64,
# DEVELOPER_ID_P12_PASSWORD, NOTARY_APPLE_ID, NOTARY_PASSWORD, NOTARY_TEAM_ID), never from arguments to this script.
# None is a command-line argument of anything it runs, with one written exception: the notary password, to
# `notarytool store-credentials --password` (see the comment at that line). Every password for the security tool (the
# keychain's own, the .p12's) goes in on standard input through `security -i`, so it is in no process's argument list.
# The runner is single-use and GitHub masks the values in its log. Nothing decoded is written to standard output, and
# commands are never traced.
# Also reads KEYCHAIN_PATH (the temporary keychain's file) and RUNNER_TEMP. Runs under macOS's bash 3.2.
#
# Sparkle's update key (SPARKLE_ED_PRIVATE_KEY) is not put in this keychain: that route does not hold. Sparkle 2.10.1's
# sign_update finds a keychain key only as a generic password with service "https://sparkle-project.org", account
# "ed25519" and the protocol attribute kSecAttrProtocolSSH (sign_update/main.swift, findKeysInKeychain, matching what
# generate_keys/main.swift writes), and `security add-generic-password` has no option to set a protocol (its -h lists
# -a -c -C -D -G -j -l -s -w -X -A -T -U only), so no item it makes would ever match. Instead Scripts/release.sh gives
# the key to `sign_update --ed-key-file -` on standard input, which Sparkle's documentation names for CI; it is never an
# argument and never a file.
set -euo pipefail

TEAM="X72LEXP4DY"
NOTARY_PROFILE="mdpreview-notary"
: "${KEYCHAIN_PATH:?KEYCHAIN_PATH must name the temporary keychain}"
: "${RUNNER_TEMP:?RUNNER_TEMP must be set}"
WORK="$RUNNER_TEMP/signing-material"
SEARCH_LIST="$WORK/search-list.txt"

fail() { echo "::error::$*"; exit 1; }

# Set once install has made something that remove must undo, and not before: a run that fails its checks must not
# delete a keychain it didn't create.
# shellcheck disable=SC2034 # read by the EXIT traps below
OWNED=0

# security_run <command and arguments, already quoted for security -i>: runs one security command with its arguments read
# from standard input, so a password in them is in no process's argument list. One command per invocation, because
# security's exit status is that of the last command it ran. Its prompts go nowhere; its errors stay on standard error.
security_run() { printf '%s\n' "$1" | security -i >/dev/null; }

# quoted <text>: the text as one double-quoted argument for security -i. Inside double quotes security reads \" as a
# quote and \\ as a backslash, and everything else, spaces, %, ', $, ` and # included, as itself (tried with each).
# A line break would end the command, so a value holding one is refused before this is used.
quoted() {
  local text="$1"
  text="${text//\\/\\\\}"
  text="${text//\"/\\\"}"
  printf '"%s"' "$text"
}

# The user keychain search list, one path per line, without security's quotes and indentation.
search_list() {
  local keychain
  security list-keychains -d user | while IFS= read -r keychain; do
    keychain="${keychain#"${keychain%%[![:space:]]*}"}"
    keychain="${keychain#\"}"
    keychain="${keychain%\"}"
    if [[ -n "$keychain" ]]; then echo "$keychain"; fi
  done
}

require_secrets() {
  local variable
  for variable in DEVELOPER_ID_P12_BASE64 DEVELOPER_ID_P12_PASSWORD NOTARY_APPLE_ID NOTARY_PASSWORD NOTARY_TEAM_ID; do
    [[ -n "${!variable:-}" ]] || fail "the secret $variable is empty or missing in the release environment"
  done
}

install() {
  require_secrets
  [[ ! -e "$KEYCHAIN_PATH" ]] || fail "$KEYCHAIN_PATH exists already; remove runs first"
  # A line break in the .p12 password would end its security -i command and start another: refused, not mis-handled.
  case "$DEVELOPER_ID_P12_PASSWORD" in
    *$'\n'*|*$'\r'*) fail "DEVELOPER_ID_P12_PASSWORD holds a line break, which can't be passed safely; set the secret without a trailing newline" ;;
  esac
  OWNED=1
  mkdir -p "$WORK"
  search_list >"$SEARCH_LIST"

  # GitHub's "Sign Xcode applications" sequence. The password is made here and never leaves this process: the keychain
  # stays unlocked for 6 hours (-lut 21600), longer than the job may run.
  local password certificate identities
  password=$(openssl rand -hex 24)
  echo "::add-mask::$password"
  security_run "create-keychain -p $(quoted "$password") $(quoted "$KEYCHAIN_PATH")"
  security set-keychain-settings -lut 21600 "$KEYCHAIN_PATH"
  security_run "unlock-keychain -p $(quoted "$password") $(quoted "$KEYCHAIN_PATH")"
  certificate="$WORK/developer-id.p12"
  printf '%s' "$DEVELOPER_ID_P12_BASE64" | base64 --decode >"$certificate" \
    || fail "DEVELOPER_ID_P12_BASE64 isn't valid base64"
  # The private key can't be exported again (-x) and only codesign may use it (-T), not any application (-A).
  if ! security_run "import $(quoted "$certificate") -P $(quoted "$DEVELOPER_ID_P12_PASSWORD") -x -t cert -f pkcs12 -k $(quoted "$KEYCHAIN_PATH") -T /usr/bin/codesign"; then
    rm -f "$certificate"
    fail "importing the Developer ID certificate failed: check DEVELOPER_ID_P12_BASE64 and DEVELOPER_ID_P12_PASSWORD"
  fi
  rm -f "$certificate"
  # Lets Apple's signing tools use the key without a prompt.
  security_run "set-key-partition-list -S apple-tool:,apple: -k $(quoted "$password") $(quoted "$KEYCHAIN_PATH")"
  # First in the search list (release.sh looks for the identity there), the keychains already listed after it.
  local listed=() keychain
  while IFS= read -r keychain; do listed+=("$keychain"); done <"$SEARCH_LIST"
  security list-keychains -d user -s "$KEYCHAIN_PATH" ${listed[@]+"${listed[@]}"}

  # Without -v: whether the certificate is valid (its chain reaches Apple's root) is for check to prove.
  identities=$(security find-identity -p codesigning "$KEYCHAIN_PATH")
  if ! grep -Eq "\"Developer ID Application: .+ \\($TEAM\\)\"" <<<"$identities"; then
    # What the file did hold, so the wrong export can be told from a certificate without its private key (none listed).
    echo "The imported file holds these signing identities (a certificate without its private key is not one):" >&2
    sed -n 's/^ *[0-9]*) [0-9A-F]* /  /p' <<<"$identities" | LC_ALL=C sort -u >&2
    fail "no Developer ID Application identity for $TEAM in the imported certificate"
  fi

  # The one secret on a command line: notarytool store-credentials takes the password as --password or from an
  # interactive prompt, and driving a prompt through a pseudo-terminal would be fragile. The exposure: this one command,
  # on a single-use runner, in a process list nobody else reads, masked in the log, for an app-specific password that
  # can be revoked on its own at account.apple.com. It checks the credentials with Apple before storing them; history proves the stored profile works the way
  # release.sh uses it (--keychain-profile with --keychain).
  xcrun notarytool store-credentials "$NOTARY_PROFILE" --apple-id "$NOTARY_APPLE_ID" --team-id "$NOTARY_TEAM_ID" \
    --password "$NOTARY_PASSWORD" --keychain "$KEYCHAIN_PATH" >/dev/null \
    || fail "Apple refused the notary credentials: check NOTARY_APPLE_ID, NOTARY_PASSWORD and NOTARY_TEAM_ID"
  xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" --keychain "$KEYCHAIN_PATH" >/dev/null \
    || fail "the stored notary profile can't be used (notarytool history failed)"
  echo "The Developer ID identity and the notary profile are in place"
}

# prove_signing: the certificate is valid (Apple's chain, which a runner without the Developer ID G2 intermediate lacks)
# and signs a copy of a system tool the way release.sh signs, with the hardened runtime and a secure timestamp.
prove_signing() {
  local identity copy="$WORK/signed-copy"
  identity=$(security find-identity -v -p codesigning "$KEYCHAIN_PATH" \
    | sed -nE "s/^[[:space:]]*[0-9]+\\) [0-9A-F]+ \"(Developer ID Application: .+ \\($TEAM\\))\"\$/\\1/p" | sort -u)
  [[ -n "$identity" ]] \
    || fail "the Developer ID certificate isn't valid on this runner (\"0 valid identities\" can mean it lacks Apple's Developer ID G2 intermediate certificate)"
  cp /usr/bin/true "$copy"
  codesign --force --sign "$identity" --keychain "$KEYCHAIN_PATH" --options runtime --timestamp "$copy" \
    || fail "codesign couldn't sign with the Developer ID certificate"
  codesign --verify --strict "$copy" || fail "the signature codesign made doesn't verify"
  rm -f "$copy"
  echo "A test signature with the Developer ID certificate verifies"
}

remove() {
  local listed=() keychain
  if [[ -e "$KEYCHAIN_PATH" ]]; then
    security delete-keychain "$KEYCHAIN_PATH" || echo "::warning::couldn't delete $KEYCHAIN_PATH"
    rm -f "$KEYCHAIN_PATH"
    echo "Deleted the temporary keychain"
  fi
  # The list as install found it, whatever has happened to it since.
  if [[ -f "$SEARCH_LIST" ]]; then
    while IFS= read -r keychain; do listed+=("$keychain"); done <"$SEARCH_LIST"
    if (( ${#listed[@]} > 0 )); then
      security list-keychains -d user -s "${listed[@]}" || echo "::warning::couldn't restore the keychain search list"
    fi
  fi
  rm -rf "$WORK"
  # Captured first: grep -q exiting early under pipefail could hide a match behind the writer's SIGPIPE.
  local remaining
  remaining=$(search_list)
  if grep -qF "$(basename "$KEYCHAIN_PATH")" <<<"$remaining"; then
    fail "$KEYCHAIN_PATH is still in the keychain search list"
  fi
}

case "${1:-}" in
  install)
    # A failed install leaves nothing behind: whatever it made is removed.
    trap 'status=$?; if (( status != 0 && OWNED )); then remove || true; fi' EXIT
    install
    ;;
  remove) remove ;;
  check)
    trap 'if (( OWNED )); then remove; fi' EXIT
    install
    prove_signing
    echo "The signing credentials work; removing them until the release step"
    ;;
  *) echo "usage: $0 install | check | remove" >&2; exit 2 ;;
esac
