#!/bin/bash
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
# fails; if the image won't detach, it says so and leaves the file in place, so the attachment can still be found by
# the image's path. It never touches another image.
set -euo pipefail

[[ $# -eq 2 && -d "$1" ]] || { echo "usage: make-dmg.sh <app> <dmg>" >&2; exit 2; }
# shellcheck source=./disk-image.sh
source "$(cd "$(dirname "$0")" && pwd)/disk-image.sh"
APP="${1%/}"; DMG="$2"
STAGE=$(mktemp -d)
DONE=0
# On every exit before the end, whatever stopped it: the stage goes, and so does any attachment of the image this
# script made (and the image, which is then suspect, once it is detached). The exit status stays the failure's.
finish() {
  rm -rf "$STAGE"
  if (( DONE == 0 )) && [[ -e "$DMG" ]]; then
    if eject_image "$DMG"; then
      rm -f "$DMG"
    else
      # Removing the file would hide the attachment from anyone looking for the image by its path.
      echo "error: couldn't detach $DMG; left in place, still attached, for it to be found and ejected" >&2
    fi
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
