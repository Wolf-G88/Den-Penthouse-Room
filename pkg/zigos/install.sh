#!/bin/bash
# Puts Room, already built, into the folder ZigOS makes its image from:
#   zig build --release=safe -Dstrip && pkg/zigos/install.sh /path/to/image
set -euo pipefail
to=$(realpath "${1:?say which folder}")
cd "$(dirname "$0")/../.."
pkg/files.sh "$to"
install -Dm 644 pkg/zigos/defaults.conf "$to/usr/share/den-room/defaults.conf"
install -Dm 755 pkg/zigos/den-room-wifi "$to/usr/bin/den-room-wifi"
# Only SDDM and LightDM need this one.
rm "$to/usr/bin/den-room-login"
if [ -e "$to/usr/share/glib-2.0/schemas/org.gnome.desktop.interface.gschema.xml" ]; then
    glib-compile-schemas "$to/usr/share/glib-2.0/schemas"
else
    echo "Run glib-compile-schemas on usr/share/glib-2.0/schemas once the image is complete."
fi
