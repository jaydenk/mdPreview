#!/usr/bin/env bash
# make-dmg.sh <app> <dmg>
# A compressed (UDZO), read-only DMG with the volume name "mdPreview", holding the app and a link to /Applications, so
# the app can be dragged across in Finder. Apple's tools only; no third-party tool. The DMG is unsigned: release.sh
# signs it.
#
# It is made with diskutil image create from, not hdiutil create, which is deprecated on macOS 27 and was seen to
# return success while one of its own diskimages-helper processes still had the new image attached, holding the image's
# lock, so the next attach failed with "Resource temporarily unavailable" and the attachment never went away by itself.
# Whatever made it, this returns only once the image is free: not attached (hdiutil info lists none for its path) and
# with nobody holding its lock. If either is not so, it says which, detaches its own image by device, removes it and
# fails; it never touches another image.
set -euo pipefail

[[ $# -eq 2 && -d "$1" ]] || { echo "usage: make-dmg.sh <app> <dmg>" >&2; exit 2; }
# shellcheck source=./disk-image.sh
source "$(cd "$(dirname "$0")" && pwd)/disk-image.sh"
APP="${1%/}"; DMG="$2"
STAGE=$(mktemp -d)
DONE=0
# On every exit before the end, whatever stopped it: the stage goes, and so does any attachment of the image this
# script made (and the image, which is then suspect).
finish() {
  rm -rf "$STAGE"
  if (( DONE == 0 )) && [[ -e "$DMG" ]]; then
    eject_image "$DMG" || true
    rm -f "$DMG"
  fi
}
trap finish EXIT
ditto "$APP" "$STAGE/$(basename "$APP")"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
# Its progress and its errors go to standard error; --verbose adds the source and destination, for a failure's context.
diskutil image create --verbose from --format UDZO --volumeName mdPreview "$STAGE" "$DMG" >&2

attached=$(image_devices "$DMG")
if [[ -n "$attached" ]]; then
  echo "error: $DMG is still attached as $(paste -sd ' ' - <<<"$attached") after diskutil image create returned; detaching it and removing the image" >&2
  exit 1
fi
# The lock DiskImages takes on an image file (man hdiutil, EAGAIN). An exclusive flock is had only when no writer holds
# it, as hdiutil create's lingering "write once" attachment did; a read-only attachment is caught by hdiutil info above.
if ! lockf -n -s -k -t 10 "$DMG" true; then
  echo "error: something still holds the lock on $DMG 10 s after it was made; removing the image" >&2
  exit 1
fi
DONE=1
