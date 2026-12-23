#!/bin/bash
# Builds the bundled wlroots and libdisplay-info as static libraries in .deps/.
# They are built in so one package runs on Debian 13, Ubuntu 24.04 and later,
# whatever versions those ship. All are MIT licensed.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
stamp=$(cat vendor/build-wlroots.sh vendor/compat.h vendor/x11drag.c | sha256sum)
[ "$(cat .deps/stamp 2>/dev/null)" != "$stamp" ] || exit 0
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
# Drags from X11 programs into Wayland ones, which this wlroots has as a TODO.
python3 - "$root" <<'P'
import sys
root = sys.argv[1]
def patch(path, *pairs):
    text = open(path).read()
    for old, new in pairs:
        assert text.count(old) == 1, (path, old)
        text = text.replace(old, new)
    open(path, 'w').write(text)
sel = '.deps/src/xwayland/selection/'
patch(sel + 'incoming.c',
    ('#include "xwayland/xwm.h"\n', '#include "xwayland/xwm.h"\n\nvoid xwm_x11_drag_owner(struct wlr_xwm *xwm, xcb_window_t owner);\n'),
    ('\t\t\t\t// TODO: DND\n', '\t\t\t\txwm_x11_drag_owner(xwm, XCB_WINDOW_NONE);\n'),
    ('\t// doing this will give a selection notify', '\tif (selection == &xwm->dnd_selection) {\n\t\txwm_x11_drag_owner(xwm, event->owner);\n\t\treturn 1;\n\t}\n\n\t// doing this will give a selection notify'))
open(sel + 'incoming.c', 'a').write('\n#include "%s/vendor/x11drag.c"\n' % root)
patch(sel + 'dnd.c',
    ('int xwm_handle_selection_client_message(struct wlr_xwm *xwm,\n\t\txcb_client_message_event_t *ev) {\n',
     'bool xwm_x11_drag_message(struct wlr_xwm *xwm, xcb_client_message_event_t *ev);\n\n'
     'int xwm_handle_selection_client_message(struct wlr_xwm *xwm,\n\t\txcb_client_message_event_t *ev) {\n\tif (xwm_x11_drag_message(xwm, ev)) {\n\t\treturn 1;\n\t}\n'))
patch('.deps/src/xwayland/xwm.c',
    ('static void xwm_set_net_client_list_stacking(struct wlr_xwm *xwm) {\n',
     'static xcb_window_t drag_cover;\nstatic void xwm_set_net_client_list_stacking(struct wlr_xwm *xwm) {\n'),
    ('xcb_window_t *windows = malloc(sizeof(xcb_window_t) * num_surfaces);\n\tif (!windows) {\n\t\treturn;\n\t}\n\n\tsize_t i = 0;\n\tstruct wlr_xwayland_surface *xsurface;\n\twl_list_for_each(xsurface, &xwm->surfaces_in_stack_order',
     'xcb_window_t *windows = malloc(sizeof(xcb_window_t) * (num_surfaces + 1));\n\tif (!windows) {\n\t\treturn;\n\t}\n\n\tsize_t i = 0;\n\tstruct wlr_xwayland_surface *xsurface;\n\twl_list_for_each(xsurface, &xwm->surfaces_in_stack_order'),
    ('\txcb_change_property(xwm->xcb_conn, XCB_PROP_MODE_REPLACE, xwm->screen->root,\n\t\t\txwm->atoms[NET_CLIENT_LIST_STACKING]',
     '\tif (drag_cover != XCB_WINDOW_NONE) {\n\t\twindows[i++] = drag_cover;\n\t\tnum_surfaces++;\n\t}\n\txcb_change_property(xwm->xcb_conn, XCB_PROP_MODE_REPLACE, xwm->screen->root,\n\t\t\txwm->atoms[NET_CLIENT_LIST_STACKING]'),
    ('static void xsurface_set_net_wm_state(struct wlr_xwayland_surface *xsurface);\n',
     'void xwm_x11_drag_list(struct wlr_xwm *xwm, xcb_window_t cover) {\n\tdrag_cover = cover;\n\txwm_set_net_client_list_stacking(xwm);\n}\n\nstatic void xsurface_set_net_wm_state(struct wlr_xwayland_surface *xsurface);\n'),
    ('void xwm_destroy(struct wlr_xwm *xwm) {\n\tif (!xwm) {\n\t\treturn;\n\t}\n',
     'void xwm_x11_drag_forget(struct wlr_xwm *xwm);\n\nvoid xwm_destroy(struct wlr_xwm *xwm) {\n\tif (!xwm) {\n\t\treturn;\n\t}\n\txwm_x11_drag_forget(xwm);\n'))
P
meson setup .deps/build .deps/src "${opts[@]}" -Dexamples=false -Dbackends=drm,libinput \
    -Drenderers=gles2 -Dallocators=gbm -Dxwayland=enabled -Dxcb-errors=disabled \
    -Dlibliftoff=disabled -Dcolor-management=disabled -Dc_args="-D_DEFAULT_SOURCE $(pkg-config --cflags pixman-1) -include $root/vendor/compat.h"
ninja -C .deps/build install
echo "$stamp" >.deps/stamp
