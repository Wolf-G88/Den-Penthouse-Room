#!/bin/bash
# Copies what "zig build" made and everything beside it into a folder, laid out
# as on the finished system. For the .deb and for systems without packages.
set -euo pipefail
r=$(realpath -m "${1:?say which folder}")
cd "$(dirname "$0")/.."
for f in den-room den-room-shell; do install -Dm 755 "zig-out/bin/$f" "$r/usr/bin/$f"; done
for f in den-room-session den-room-login den-room-levels; do install -Dm 755 "pkg/$f" "$r/usr/bin/$f"; done
install -Dm 644 pkg/denroom.desktop "$r/usr/share/wayland-sessions/denroom.desktop"
install -Dm 644 pkg/den-room-settings.desktop "$r/usr/share/applications/den-room-settings.desktop"
install -Dm 644 pkg/denroom-mimeapps.list "$r/usr/share/applications/denroom-mimeapps.list"
install -Dm 644 pkg/wolf-tech.jpg "$r/usr/share/den-room/wolf-tech.jpg"
install -Dm 644 pkg/denroom-portals.conf "$r/usr/share/xdg-desktop-portal/denroom-portals.conf"
install -Dm 644 pkg/denroom.portal "$r/usr/share/xdg-desktop-portal/portals/denroom.portal"
install -Dm 644 pkg/denroom-portal-wlr "$r/etc/xdg/xdg-desktop-portal-wlr/DenRoom"
install -Dm 644 pkg/90_den-room.gschema.override "$r/usr/share/glib-2.0/schemas/90_den-room.gschema.override"
install -Dm 644 pkg/copyright "$r/usr/share/doc/den-penthouse-room/copyright"
gzip -9nc pkg/changelog > "$r/usr/share/doc/den-penthouse-room/changelog.gz"
install -Dm 644 README.md "$r/usr/share/doc/den-penthouse-room/README.md"
install -Dm 644 src/room/shortcuts.conf "$r/usr/share/doc/den-penthouse-room/shortcuts.conf"
for f in pkg/icons/*.png; do s=$(basename "$f" .png); install -Dm 644 "$f" "$r/usr/share/icons/hicolor/${s}x$s/apps/den-penthouse-room.png"; done
