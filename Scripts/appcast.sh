#!/bin/bash
# Prints, on standard output, the appcast Sparkle reads for one release: an RSS feed holding one item, the DMG that
# release attaches. Sparkle's "Publishing an update" page gives the shape: sparkle:version (the build, CFBundleVersion,
# which Sparkle compares), sparkle:shortVersionString (the version readers see), sparkle:minimumSystemVersion (three
# parts), an enclosure with the download's URL, length and EdDSA signature, and the notes in <description> as Markdown
# (sparkle:format="markdown", Sparkle 2.9 and later).
# Usage: Scripts/appcast.sh [--local-test] <version> <build> <dmg-url> <length> <ed-signature> <minimum-os> <notes.md>
#   <dmg-url>       the DMG in this repository's release for the version, under exactly
#                   https://github.com/jaydenk/mdPreview/releases/download/v<version>/, with only characters that need no
#                   escaping in an XML attribute. With --local-test (the release checklist's local update test, and
#                   nothing else: release.sh and the workflow never pass it) only http://127.0.0.1[:port]/… instead.
#   <ed-signature>  what `sign_update -p` prints for the DMG: 64 bytes in base64
#   <minimum-os>    LSMinimumSystemVersion (27.0), written as Sparkle asks (27.0.0)
#   <notes.md>      the changelog's section for the version; any text, kept whole inside CDATA
# The feed itself is signed afterwards (`sign_update` on the written file embeds the signature), because the app sets
# SURequireSignedFeed.
set -euo pipefail

local_test=0
if [[ "${1:-}" == --local-test ]]; then local_test=1; shift; fi
if [[ $# -ne 7 ]]; then
  echo "usage: appcast.sh [--local-test] <version> <build> <dmg-url> <length> <ed-signature> <minimum-os> <notes.md>" >&2
  exit 2
fi
version="$1" build="$2" url="$3" length="$4" signature="$5" minimum="$6" notes="$7"

fail() { echo "error: $*" >&2; exit 1; }
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "the version '$version' is not like 0.2.0"
[[ "$build" =~ ^[0-9]+$ ]] || fail "the build '$build' is not a whole number"
release_base="https://github.com/jaydenk/mdPreview/releases/download/v$version/"
if (( local_test )); then
  [[ "$url" =~ ^http://127\.0\.0\.1(:[0-9]+)?/[A-Za-z0-9._~/%+-]+$ ]] \
    || fail "with --local-test the download address must be http://127.0.0.1[:port]/…, with no characters needing escapes: '$url'"
else
  # The version is X.Y.Z (checked above), so its dots are the only characters the pattern needs to escape.
  [[ "$url" =~ ^https://github\.com/jaydenk/mdPreview/releases/download/v${version//./\\.}/[A-Za-z0-9._-]+$ ]] \
    || fail "the download address must be a file under $release_base, with no characters needing escapes: '$url'"
fi
[[ "$length" =~ ^[0-9]+$ ]] || fail "the length '$length' is not a number of bytes"
# 64 bytes are 88 base64 characters, the last two "=".
[[ "$signature" =~ ^[A-Za-z0-9+/]{86}==$ ]] || fail "the signature is not 64 bytes of base64 (sign_update -p)"
case "$minimum" in
  *[!0-9.]* | "" | .* | *. | *..*) fail "the minimum macOS '$minimum' is not a version" ;;
esac
[[ -f "$notes" ]] || fail "the notes file '$notes' does not exist"

# Sparkle wants major.minor.patch.
IFS=. read -r major minor patch <<<"$minimum"
minimum="$major.${minor:-0}.${patch:-0}"

# The notes go inside CDATA, which ends only at "]]>": each one is split across two sections, so the text comes back
# whole and nothing in it becomes markup. Characters XML 1.0 does not allow (controls other than tab, line feed and
# carriage return) are dropped.
notes_text=$(LC_ALL=C tr -d '\000-\010\013\014\016-\037\177' <"$notes")
notes_text="${notes_text//]]>/]]]]><![CDATA[>}"
published=$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')

cat <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>mdPreview</title>
    <link>https://github.com/jaydenk/mdPreview</link>
    <description>Updates to mdPreview, the Markdown viewer.</description>
    <language>en-au</language>
    <item>
      <title>mdPreview $version</title>
      <pubDate>$published</pubDate>
      <sparkle:version>$build</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$minimum</sparkle:minimumSystemVersion>
      <description sparkle:format="markdown"><![CDATA[$notes_text]]></description>
      <enclosure url="$url" length="$length" type="application/octet-stream" sparkle:edSignature="$signature"/>
    </item>
  </channel>
</rss>
XML
