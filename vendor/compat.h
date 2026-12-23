/* Lets wlroots 0.19 build on Ubuntu 24.04, whose libraries lack a few newer
 * helpers. Does nothing on Debian 13 and later. */
#pragma once
#include <pixman.h>
#if PIXMAN_VERSION < PIXMAN_VERSION_ENCODE(0, 43, 0)
#define pixman_region32_empty(r) (!pixman_region32_not_empty(r))
#endif
#include <wayland-version.h>
#if WAYLAND_VERSION_MAJOR == 1 && WAYLAND_VERSION_MINOR < 23
#define wl_proxy_get_queue(p) ((struct wl_event_queue *)0)
#define WL_SHM_RELEASE_SINCE_VERSION 2
#define wl_shm_release wl_shm_destroy
#define wl_output_transform_is_valid(v, version) ((v) <= 7)
#endif
