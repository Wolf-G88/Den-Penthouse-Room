#!/bin/bash
# Builds the bundled wlroots and libdisplay-info as static libraries in .deps/.
# They are built in so one package runs on Debian 13, Ubuntu 24.04 and later,
# whatever versions those ship. All are MIT licensed.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
[ ! -e .deps/lib/libwlroots-0.19.a ] || exit 0
sha256sum -c --quiet <<S
804bd3eab10f03556628c4e977351b0b1b17bc34084342dfaff5086c54ce1fa0  vendor/wlroots-0.19.2.tar.bz2
915cc6713b7b2e173a90f9db248fb8994f9668171fecc1e9fded5e36bb34d890  vendor/libdisplay-info-0.3.0.tar.bz2
c6d416e207d4d80d2577c316ce1554062b37f6e8776f81f25fb4f5a3515590f7  vendor/wayland-1.24.0.tar.gz
S
rm -rf .deps; mkdir -p .deps/src .deps/info .deps/way
tar -C .deps/src --strip-components=1 -xf vendor/wlroots-0.19.2.tar.bz2
tar -C .deps/info --strip-components=1 -xf vendor/libdisplay-info-0.3.0.tar.bz2
tar -C .deps/way --strip-components=1 -xf vendor/wayland-1.24.0.tar.gz
opts=(--prefix="$root/.deps" --libdir=lib --buildtype=release -Ddefault_library=static -Dwerror=false)
export PKG_CONFIG_PATH=$root/.deps/lib/pkgconfig PATH=$root/.deps/bin:$PATH

# Only the code generator from this one; the library is the system's.
meson setup .deps/build-way .deps/way "${opts[@]}" -Dlibraries=false -Dtests=false -Ddocumentation=false -Ddtd_validation=false
ninja -C .deps/build-way install
meson setup .deps/build-info .deps/info "${opts[@]}"
ninja -C .deps/build-info install

# Accept Ubuntu 24.04's libraries; compat.h fills in what they lack. Version 2
# of wl_shm only adds a tidier way to disconnect.
sed -i -e "s/'c_std=' + .*$/'c_std=c11',/; s/>=1\.23\.1/>=1.22/; s/>=0\.43\.0/>=0.42/" .deps/src/meson.build
sed -i -e '/^\t\.release = shm_handle_release,/d' -e 's/^#define SHM_VERSION 2/#define SHM_VERSION 1/' \
    -e 's/^static void shm_handle_release/__attribute__((unused)) &/' .deps/src/types/wlr_shm.c
sed -i 's/create_with_renderer(wl_display, 2, r)/create_with_renderer(wl_display, 1, r)/' .deps/src/render/wlr_renderer.c
meson setup .deps/build .deps/src "${opts[@]}" -Dexamples=false -Dbackends=drm,libinput \
    -Drenderers=gles2 -Dallocators=gbm -Dxwayland=enabled -Dxcb-errors=disabled \
    -Dlibliftoff=disabled -Dcolor-management=disabled -Dc_args="-D_DEFAULT_SOURCE $(pkg-config --cflags pixman-1) -include $root/vendor/compat.h"
ninja -C .deps/build install
