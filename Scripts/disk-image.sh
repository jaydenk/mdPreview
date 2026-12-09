#!/bin/bash
# disk-image.sh: functions for the release's disk image, sourced by make-dmg.sh and release.sh; it runs nothing itself.
# An attached image is always found and detached by its device (/dev/diskN), never by a mount point, which a failed or
# half-finished attach never has. hdiutil's attach, create and detach are deprecated on macOS 27 in favour of
# diskutil image and diskutil eject (man hdiutil, "DEPRECATION NOTICE"); hdiutil info, which lists every attached image
# by its file's path, is not, and is the one hdiutil verb used here.

# whole_disk: reads an attach result as a plist on standard input (diskutil image attach --plist, or one entry of
# hdiutil info -plist) and prints its whole-disk device as /dev/diskN: the dev-entry of the system entity whose
# content-hint is GUID_partition_scheme, the disk holding the image's partition map, wherever it is in the list. An
# APFS image also brings a synthesised container disk, another whole disk with no slice number, and nothing promises
# which comes first; ejecting the partition map's disk removes both. The images these scripts make (diskutil image
# create from) have a GUID partition map. An attachment without one (an image with no partition map has a single
# whole disk) gets the first whole disk listed, so that every attachment is still seen, and so released; this also
# decides whether image_devices counts an image as attached at all.
whole_disk() {
  local plist entity dev first="" k=0
  plist=$(cat)
  while entity=$(plutil -extract "system-entities.$k" xml1 -o - - <<<"$plist" 2>/dev/null); do
    dev=$(plutil -extract dev-entry raw -o - - <<<"$entity" 2>/dev/null || true)
    if [[ "$dev" =~ ^(/dev/)?disk[0-9]+$ ]]; then
      if [[ "$(plutil -extract content-hint raw -o - - <<<"$entity" 2>/dev/null || true)" == GUID_partition_scheme ]]; then
        echo "/dev/${dev#/dev/}"
        return 0
      fi
      [[ -n "$first" ]] || first="/dev/${dev#/dev/}"
    fi
    k=$((k + 1))
  done
  [[ -n "$first" ]] || return 1
  echo "$first"
}

# image_real_path <file>: the file's path with its folders' links resolved (/var is /private/var), or the path as given
# when its folder no longer exists.
image_real_path() {
  local dir
  if dir=$(cd "$(dirname "$1")" 2>/dev/null && pwd -P); then echo "$dir/$(basename "$1")"; else echo "$1"; fi
}

# image_devices <image>: the whole-disk device of every attachment of the image, one per line; nothing when it isn't
# attached. hdiutil info names an image by the path it was attached with, which may or may not have its links resolved
# (/var/folders/… or /private/var/folders/…), so both sides are resolved before they are compared, and the same file
# by device and inode matches too. Fails when hdiutil info fails, so "can't tell" is never read as "not attached".
image_devices() {
  local path info entry listed n=0
  path=$(image_real_path "$1")
  info=$(hdiutil info -plist) || return 1
  while entry=$(plutil -extract "images.$n" xml1 -o - - <<<"$info" 2>/dev/null); do
    listed=$(plutil -extract image-path raw -o - - <<<"$entry" 2>/dev/null || true)
    if [[ -n "$listed" ]] && { [[ "$(image_real_path "$listed")" == "$path" ]] || [[ -e "$listed" && "$listed" -ef "$1" ]]; }; then
      whole_disk <<<"$entry" || true
    fi
    n=$((n + 1))
  done
}

# eject_image <image>: detaches every attachment of that one image file, by device, with diskutil's messages on standard
# error, and checks that none is left. Touches nothing attached from any other file.
eject_image() {
  local devices dev left
  devices=$(image_devices "$1") || { echo "error: couldn't list the attached disk images (hdiutil info)" >&2; return 1; }
  for dev in $devices; do
    diskutil eject "$dev" >&2 || true
  done
  left=$(image_devices "$1") || { echo "error: couldn't list the attached disk images (hdiutil info)" >&2; return 1; }
  # Something may still have a file on the volume open (Gatekeeper has just read the app). These images are only ever
  # read, so nothing is lost by insisting; a refusal here would otherwise stop a release after its notary submissions.
  if [[ -n "$left" ]]; then
    for dev in $left; do
      echo "  $dev would not eject; ejecting it with force" >&2
      diskutil eject force "$dev" >&2 || true
    done
    left=$(image_devices "$1") || { echo "error: couldn't list the attached disk images (hdiutil info)" >&2; return 1; }
  fi
  if [[ -n "$left" ]]; then
    echo "error: $1 is still attached as $(paste -sd ' ' - <<<"$left")" >&2
    return 1
  fi
}
