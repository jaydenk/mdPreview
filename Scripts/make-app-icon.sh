#!/bin/bash
# Rebuilds the app's icon images from the master artwork. Run after changing
# Design/AppIcon/mdPreview-icon-1024.png, then build the app again.
set -euo pipefail
cd "$(dirname "$0")/.."
master=Design/AppIcon/mdPreview-icon-1024.png
set_dir=App/Assets.xcassets/AppIcon.appiconset
for size in 16 32 64 128 256 512 1024; do
    sips -z "$size" "$size" "$master" --out "$set_dir/icon_$size.png" >/dev/null
done
echo "Icon images written to $set_dir"
