#!/bin/bash
# Builds both programs and the .deb into dist/.
set -euo pipefail
cd "$(dirname "$0")/.."
zig=${ZIG:-zig}
v=$(sed -n 's/^pub const version = "\(.*\)";/\1/p' build.zig)
"$zig" build --release=safe -Dstrip
rm -rf dist; mkdir -p dist
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
r=$d/deb; chmod 755 "$d"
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
m=io.github.wolf_g88.denroom.metainfo.xml
grep -q "version=\"$v\"" "pkg/$m" || { echo "add $v to the releases in pkg/$m"; exit 1; }
install -Dm 644 "pkg/$m" "$r/usr/share/metainfo/$m"
for f in pkg/icons/*.png; do s=$(basename "$f" .png); install -Dm 644 "$f" "$r/usr/share/icons/hicolor/${s}x$s/apps/den-penthouse-room.png"; done
# Software centers such as Discover only show a program's own page when they
# know its package. The metainfo file can't say that; this list can.
cat_dir=$r/usr/share/swcatalog
mkdir -p "$cat_dir/xml"
{
    echo '<?xml version="1.0" encoding="UTF-8"?>'
    echo '<components version="0.16" origin="den-penthouse-room">'
    sed -e '/^<?xml/d' -e '/<metadata_license>/d' \
        -e 's|^  <launchable|  <pkgname>den-penthouse-room</pkgname>\n&|' \
        -e 's|^  <icon type="stock">.*|&\n  <icon type="cached" width="64" height="64">den-penthouse-room.png</icon>\n  <icon type="cached" width="128" height="128">den-penthouse-room.png</icon>|' \
        "pkg/$m"
    echo '</components>'
} > "$cat_dir/xml/den-penthouse-room.xml"
for s in 64 128; do install -Dm 644 pkg/icons/$s.png "$cat_dir/icons/den-penthouse-room/${s}x$s/den-penthouse-room.png"; done
install -Dm 644 pkg/copyright "$r/usr/share/doc/den-penthouse-room/copyright"
gzip -9nc pkg/changelog > "$r/usr/share/doc/den-penthouse-room/changelog.gz"
install -Dm 644 README.md "$r/usr/share/doc/den-penthouse-room/README.md"
install -Dm 644 src/room/shortcuts.conf "$r/usr/share/doc/den-penthouse-room/shortcuts.conf"
mkdir -p "$r/DEBIAN"
echo /etc/xdg/xdg-desktop-portal-wlr/DenRoom > "$r/DEBIAN/conffiles"
cat > "$r/DEBIAN/control" <<C
Package: den-penthouse-room
Version: $v
Architecture: amd64
Maintainer: Wolf Tech <Wolf-G88@users.noreply.github.com>
Homepage: https://github.com/Wolf-G88/Den-Penthouse-Room
Section: x11
Priority: optional
Installed-Size: $(du -sk "$r/usr" | cut -f1)
Depends: libc6 (>= 2.39), libdrm2, libegl1, libgbm1, libgles2, libinput10, libpixman-1-0, libseat1, libudev1, libwayland-client0 (>= 1.22), libwayland-server0 (>= 1.22), libxcb1, libxcb-composite0, libxcb-ewmh2, libxcb-icccm4, libxcb-render0, libxcb-res0, libxcb-xfixes0, libxkbcommon0, dbus, fonts-noto-core | fonts-dejavu-core
Recommends: xwayland, den-penthouse, swaylock, wireplumber | pulseaudio-utils, pulseaudio-utils, xdg-utils, libglib2.0-bin, fontconfig, xdg-desktop-portal, xdg-desktop-portal-gtk, xdg-desktop-portal-wlr, libgdk-pixbuf2.0-bin, webp-pixbuf-loader, libavif-gdk-pixbuf, heif-gdk-pixbuf, libheif-plugin-libde265, libjxl-gdk-pixbuf
Suggests: den-task-manager, network-manager, bluez, power-profiles-daemon, playerctl, foot, papirus-icon-theme
Description: lean desktop that only runs what you choose
 Den Penthouse Room is a complete Wayland desktop in two small programs: a
 window manager with six virtual desktops, and a shell with panel, start menu,
 widgets, notifications and settings. The shell can restart without closing a
 window. It installs next to other desktops and is chosen on the login screen.
C
dpkg-deb --root-owner-group -Zxz --build "$r" "dist/den-penthouse-room_${v}_amd64.deb" >/dev/null
cp "dist/den-penthouse-room_${v}_amd64.deb" "dist/Den Penthouse Room.deb"
ls -l dist
