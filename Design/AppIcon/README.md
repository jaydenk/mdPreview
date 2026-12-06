# App icon

`mdPreview-icon-1024.png` is the current master artwork for the Mac app's
icon: 1024 × 1024 pixels with a transparent background, the tile filling the
standard 824-pixel macOS icon area.

## Where it came from

- The picture was generated with Google Gemini, and its background was removed
  in Pixelmator Pro. `source-artwork.png` is that image as received.
- Three scripts turn the source into the master:
  1. `tidy.swift` places the source on a 1024 canvas, smooths the cut-out edge
     and removes the pale fringe.
  2. `clip.swift` clips the result to a clean outline: a rounded square with
     the top-right corner cut along the page fold.
  3. `fit.swift` scales and centres the tile to the standard icon area.

To rebuild it:

```bash
swift tidy.swift source-artwork.png step1.png
swift clip.swift step1.png step2.png
swift fit.swift step2.png mdPreview-icon-1024.png
```

The master was last revised by hand on 6 December 2026 (a full rounded-square
tile with the page fold drawn inside it), so the scripts above reproduce the
earlier version, not the current file.

After changing the master, run `Scripts/make-app-icon.sh` from the repository
root to rebuild the sizes the app uses, then build the app again.

The outline coordinates in `clip.swift` and `fit.swift` are specific to this
source image. A regenerated picture will need them adjusted.

## Known issue

The magnifying glass covers half of the "m", so the text reads as ".nd" at a
glance. This is part of the generated picture and cannot be fixed by the
scripts. The icon is in use for now and may be replaced.
