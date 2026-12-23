/* Dragging from an X11 program into a Wayland one, which wlroots 0.19 leaves
 * open. Included at the end of xwayland/selection/incoming.c.
 *
 * An X11 program only finds X11 windows to drop on. While the pointer is over
 * a Wayland window, an invisible X11 window that takes drops lies on top of
 * everything. What the program tells that window (enter, position, leave,
 * drop) is passed on to the Wayland program, and its answers go back. The
 * mouse stays with the X11 program all the time. */
#include <wlr/types/wlr_compositor.h>
#include <wlr/types/wlr_seat.h>
#include "types/wlr_data_device.h"

struct x11_drag_source {
	struct wlr_data_source base;
	struct wl_array atoms;
	bool finished;
};

static struct {
	struct wlr_xwm *xwm;
	/* A drag is going on and the button is still down. */
	bool armed;
	bool mapped;
	/* The program that drags, once it has entered our window. */
	xcb_window_t from;
	bool typed;
	struct wl_array types;
	uint32_t actions;
	bool dropped;
	struct x11_drag_source *source;
	/* The Wayland window under the pointer. */
	struct wlr_surface *over;
	double sx, sy;
	/* The program that was told about the drag. */
	struct wlr_seat_client *client;
	struct wl_listener over_destroy;
	struct wl_listener client_destroy;
	struct wl_event_source *timer;
} xd;

void xwm_x11_drag_list(struct wlr_xwm *xwm, xcb_window_t cover);

static void xd_cover(bool on) {
	if (on == xd.mapped || xd.xwm == NULL) {
		return;
	}
	xcb_connection_t *x = xd.xwm->xcb_conn;
	xcb_window_t w = xd.xwm->dnd_selection.window;
	/* Some, Chrome among them, look only at the listed windows. */
	xwm_x11_drag_list(xd.xwm, on ? w : XCB_WINDOW_NONE);
	if (on) {
		/* And of those only at the ones with a name. */
		const char *name = "Wayland window";
		xcb_change_property(x, XCB_PROP_MODE_REPLACE, w, XCB_ATOM_WM_NAME,
			XCB_ATOM_STRING, 8, strlen(name), name);
		xcb_configure_window(x, w, XCB_CONFIG_WINDOW_STACK_MODE,
			(uint32_t[]){ XCB_STACK_MODE_ABOVE });
		xcb_map_window(x, w);
	} else {
		xcb_unmap_window(x, w);
	}
	xd.mapped = on;
	xcb_flush(x);
}

static void xd_tell(enum atom_name type, xcb_client_message_data_t *data) {
	if (xd.from == XCB_WINDOW_NONE) {
		return;
	}
	data->data32[0] = xd.xwm->dnd_selection.window;
	xcb_client_message_event_t event = {
		.response_type = XCB_CLIENT_MESSAGE,
		.format = 32,
		.window = xd.from,
		.type = xd.xwm->atoms[type],
		.data = *data,
	};
	xwm_send_event_with_size(xd.xwm->xcb_conn, 0, xd.from,
		XCB_EVENT_MASK_NO_EVENT, &event, sizeof(event));
	xwm_schedule_flush(xd.xwm);
}

static xcb_atom_t xd_action(void) {
	if (xd.source == NULL || !xd.source->base.accepted) {
		return XCB_ATOM_NONE;
	}
	switch (xd.source->base.current_dnd_action) {
	case WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY:
		return xd.xwm->atoms[DND_ACTION_COPY];
	case WL_DATA_DEVICE_MANAGER_DND_ACTION_MOVE:
		return xd.xwm->atoms[DND_ACTION_MOVE];
	case WL_DATA_DEVICE_MANAGER_DND_ACTION_ASK:
		return xd.xwm->atoms[DND_ACTION_ASK];
	default:
		return XCB_ATOM_NONE;
	}
}

static void xd_status(void) {
	xcb_atom_t action = xd_action();
	xcb_client_message_data_t data = { 0 };
	data.data32[1] = (action != XCB_ATOM_NONE ? 1 : 0) | 2;
	data.data32[4] = action;
	xd_tell(DND_STATUS, &data);
}

static void xd_finished(bool performed) {
	xcb_client_message_data_t data = { 0 };
	data.data32[1] = performed;
	data.data32[2] = performed ? xd_action() : XCB_ATOM_NONE;
	xd_tell(DND_FINISHED, &data);
	xd.from = XCB_WINDOW_NONE;
}

static void xd_source_send(struct wlr_data_source *base, const char *mime_type,
		int32_t fd) {
	struct x11_drag_source *source = wl_container_of(base, source, base);
	if (xd.xwm == NULL) {
		close(fd);
		return;
	}
	source_send(&xd.xwm->dnd_selection, &base->mime_types, &source->atoms,
		mime_type, fd);
}

static void xd_source_accept(struct wlr_data_source *base, uint32_t serial,
		const char *mime_type) {
	if (!xd.dropped) {
		xd_status();
	}
}

static void xd_source_action(struct wlr_data_source *base,
		enum wl_data_device_manager_dnd_action action) {
	if (!xd.dropped) {
		xd_status();
	}
}

static void xd_source_finish(struct wlr_data_source *base) {
	struct x11_drag_source *source = wl_container_of(base, source, base);
	if (xd.source == source && xd.dropped && !source->finished) {
		source->finished = true;
		xd_finished(true);
	}
}

static void xd_source_destroy(struct wlr_data_source *base) {
	struct x11_drag_source *source = wl_container_of(base, source, base);
	if (xd.source == source) {
		if (xd.dropped && !source->finished) {
			xd_finished(false);
		}
		xd.source = NULL;
		xd.dropped = false;
	}
	wl_array_release(&source->atoms);
	free(source);
}

static const struct wlr_data_source_impl xd_source_impl = {
	.send = xd_source_send,
	.accept = xd_source_accept,
	.destroy = xd_source_destroy,
	.dnd_finish = xd_source_finish,
	.dnd_action = xd_source_action,
};

static void xd_client_gone(struct wl_listener *listener, void *data) {
	wl_list_remove(&xd.client_destroy.link);
	xd.client = NULL;
}

/* The Wayland program no longer has the drag over it. */
static void xd_wl_leave(void) {
	if (xd.client == NULL) {
		return;
	}
	struct wlr_data_offer *offer, *tmp;
	wl_list_for_each_safe(offer, tmp, &xd.client->seat->drag_offers, link) {
		if (xd.source != NULL && offer->source == &xd.source->base) {
			/* The offer goes, the source may be offered again. */
			offer->source = NULL;
			data_offer_destroy(offer);
		}
	}
	struct wl_resource *device;
	wl_resource_for_each(device, &xd.client->data_devices) {
		wl_data_device_send_leave(device);
	}
	wl_list_remove(&xd.client_destroy.link);
	xd.client = NULL;
	if (xd.source != NULL) {
		xd.source->base.accepted = false;
		xd.source->base.current_dnd_action = WL_DATA_DEVICE_MANAGER_DND_ACTION_NONE;
	}
}

static void xd_drop_source(void) {
	if (xd.source != NULL) {
		wlr_data_source_destroy(&xd.source->base);
	}
}

static void xd_wl_motion(uint32_t time) {
	if (xd.client == NULL || xd.over == NULL || xd.dropped) {
		return;
	}
	struct wl_resource *device;
	wl_resource_for_each(device, &xd.client->data_devices) {
		wl_data_device_send_motion(device, time, wl_fixed_from_double(xd.sx),
			wl_fixed_from_double(xd.sy));
	}
}

static void xd_wl_enter(void) {
	if (xd.client != NULL || xd.over == NULL || xd.dropped || !xd.typed ||
			xd.xwm->seat == NULL) {
		return;
	}
	struct wlr_seat_client *client = wlr_seat_client_for_wl_client(
		xd.xwm->seat, wl_resource_get_client(xd.over->resource));
	if (client == NULL || wl_list_empty(&client->data_devices)) {
		return;
	}
	if (xd.source == NULL) {
		struct x11_drag_source *source = calloc(1, sizeof(*source));
		if (source == NULL) {
			return;
		}
		wlr_data_source_init(&source->base, &xd_source_impl);
		wl_array_init(&source->atoms);
		xcb_atom_t *atom;
		wl_array_for_each(atom, &xd.types) {
			char *mime = xwm_mime_type_from_atom(xd.xwm, *atom);
			if (mime == NULL) {
				continue;
			}
			if (strchr(mime, '/') == NULL) {
				free(mime);
				continue;
			}
			char **m = wl_array_add(&source->base.mime_types, sizeof(*m));
			if (m == NULL) {
				free(mime);
				break;
			}
			*m = mime;
			xcb_atom_t *a = wl_array_add(&source->atoms, sizeof(*a));
			if (a == NULL) {
				source->base.mime_types.size -= sizeof(*m);
				free(mime);
				break;
			}
			*a = *atom;
		}
		xd.source = source;
	}
	xd.source->base.actions = xd.actions;
	xd.source->base.accepted = false;
	xd.source->base.current_dnd_action = WL_DATA_DEVICE_MANAGER_DND_ACTION_NONE;

	xd.client = client;
	xd.client_destroy.notify = xd_client_gone;
	wl_signal_add(&client->events.destroy, &xd.client_destroy);

	uint32_t serial = wl_display_next_serial(xd.xwm->xwayland->wl_display);
	struct wl_resource *device;
	wl_resource_for_each(device, &client->data_devices) {
		struct wlr_data_offer *offer =
			data_offer_create(device, &xd.source->base, WLR_DATA_OFFER_DRAG);
		if (offer == NULL) {
			wl_resource_post_no_memory(device);
			return;
		}
		data_offer_update_action(offer);
		if (wl_resource_get_version(offer->resource) >=
				WL_DATA_OFFER_SOURCE_ACTIONS_SINCE_VERSION) {
			wl_data_offer_send_source_actions(offer->resource, xd.actions);
		}
		wl_data_device_send_enter(device, serial, xd.over->resource,
			wl_fixed_from_double(xd.sx), wl_fixed_from_double(xd.sy),
			offer->resource);
	}
}

static void xd_over_gone(struct wl_listener *listener, void *data);

static void xd_set_over(struct wlr_surface *surface) {
	if (surface == xd.over) {
		return;
	}
	if (!xd.dropped) {
		xd_wl_leave();
	}
	if (xd.over != NULL) {
		wl_list_remove(&xd.over_destroy.link);
	}
	xd.over = surface;
	if (surface != NULL) {
		xd.over_destroy.notify = xd_over_gone;
		wl_signal_add(&surface->events.destroy, &xd.over_destroy);
	}
}

static void xd_over_gone(struct wl_listener *listener, void *data) {
	xd_set_over(NULL);
}

/* Everything back to how it was before the drag. */
static void xd_reset(void) {
	xd_set_over(NULL);
	if (xd.client != NULL) {
		wl_list_remove(&xd.client_destroy.link);
		xd.client = NULL;
	}
	xd_drop_source();
	xd_cover(false);
	xd.armed = false;
	xd.typed = false;
	xd.dropped = false;
	xd.from = XCB_WINDOW_NONE;
	xd.types.size = 0;
	if (xd.timer != NULL) {
		wl_event_source_timer_update(xd.timer, 0);
	}
}

static int xd_timeout(void *data) {
	/* The button is up and no drop came. */
	if (!xd.dropped) {
		xd_reset();
	}
	return 0;
}

/* Another X11 program took the drag selection, or it is gone. */
void xwm_x11_drag_owner(struct wlr_xwm *xwm, xcb_window_t owner);
void xwm_x11_drag_forget(struct wlr_xwm *xwm);
bool xwm_x11_drag_message(struct wlr_xwm *xwm, xcb_client_message_event_t *ev);

void xwm_x11_drag_owner(struct wlr_xwm *xwm, xcb_window_t owner) {
	if (owner == XCB_WINDOW_NONE && xd.dropped) {
		return;
	}
	if (xd.xwm != NULL) {
		xd_reset();
	}
	if (owner == XCB_WINDOW_NONE || xwm->seat == NULL ||
			xwm->seat->drag != NULL ||
			xwm->seat->pointer_state.button_count == 0) {
		return;
	}
	if (xd.timer == NULL) {
		xd.timer = wl_event_loop_add_timer(
			wl_display_get_event_loop(xwm->xwayland->wl_display),
			xd_timeout, NULL);
		wl_array_init(&xd.types);
	}
	xd.xwm = xwm;
	xd.armed = true;
}

/* Xwayland is going away. */
void xwm_x11_drag_forget(struct wlr_xwm *xwm) {
	if (xd.xwm == xwm) {
		xd_reset();
		xd.xwm = NULL;
	}
	if (xd.timer != NULL) {
		wl_event_source_remove(xd.timer);
		xd.timer = NULL;
		wl_array_release(&xd.types);
		wl_array_init(&xd.types);
	}
}

static void xd_read_types(xcb_client_message_data_t *data) {
	xd.types.size = 0;
	if (data->data32[1] & 1) {
		xcb_get_property_reply_t *reply = xcb_get_property_reply(
			xd.xwm->xcb_conn, xcb_get_property(xd.xwm->xcb_conn, 0, xd.from,
				xd.xwm->atoms[DND_TYPE_LIST], XCB_ATOM_ATOM, 0, 1024), NULL);
		if (reply == NULL) {
			return;
		}
		if (reply->type == XCB_ATOM_ATOM && reply->format == 32) {
			size_t n = reply->value_len * sizeof(xcb_atom_t);
			void *to = wl_array_add(&xd.types, n);
			if (to != NULL) {
				memcpy(to, xcb_get_property_value(reply), n);
			}
		}
		free(reply);
		return;
	}
	for (size_t i = 2; i < 5; i++) {
		if (data->data32[i] != XCB_ATOM_NONE) {
			xcb_atom_t *a = wl_array_add(&xd.types, sizeof(*a));
			if (a != NULL) {
				*a = data->data32[i];
			}
		}
	}
}

/* Messages to our invisible window. Returns whether it was one. */
bool xwm_x11_drag_message(struct wlr_xwm *xwm, xcb_client_message_event_t *ev) {
	if (ev->window != xwm->dnd_selection.window) {
		return false;
	}
	xcb_client_message_data_t *data = &ev->data;
	if (ev->type == xwm->atoms[DND_ENTER]) {
		if (xd.xwm != xwm || xd.dropped) {
			return true;
		}
		xd_wl_leave();
		xd_drop_source();
		xd.from = data->data32[0];
		xd_read_types(data);
		xd.typed = false;
		return true;
	} else if (ev->type == xwm->atoms[DND_POSITION]) {
		if (xd.xwm != xwm || xd.dropped) {
			return true;
		}
		if (xd.from != data->data32[0]) {
			/* Some send a position before they enter. */
			xcb_window_t from = xd.from;
			xd.from = data->data32[0];
			xd_status();
			xd.from = from;
			return true;
		}
		xcb_atom_t action = data->data32[4];
		xd.actions = action == xwm->atoms[DND_ACTION_MOVE] ?
				WL_DATA_DEVICE_MANAGER_DND_ACTION_MOVE :
			action == xwm->atoms[DND_ACTION_ASK] ?
				WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY |
				WL_DATA_DEVICE_MANAGER_DND_ACTION_MOVE |
				WL_DATA_DEVICE_MANAGER_DND_ACTION_ASK :
				WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY;
		if (xd.source != NULL && xd.client != NULL &&
				xd.source->base.actions != (int32_t)xd.actions) {
			/* Ctrl or Shift was pressed: offer it anew. */
			xd_wl_leave();
		}
		xd.typed = xd.types.size > 0;
		xd_wl_enter();
		/* Browsers ask the page only when something moves, and a quick hand
		 * lets go before the next real movement. */
		xd_wl_motion(data->data32[3]);
		xd_status();
		return true;
	} else if (ev->type == xwm->atoms[DND_LEAVE]) {
		if (xd.xwm == xwm && xd.from == data->data32[0] && !xd.dropped) {
			xd_wl_leave();
			xd_drop_source();
			xd.typed = false;
			xd.from = XCB_WINDOW_NONE;
			if (!xd.armed) {
				xd_reset();
			}
		}
		return true;
	} else if (ev->type == xwm->atoms[DND_DROP]) {
		if (xd.xwm != xwm || xd.from != data->data32[0] || xd.dropped) {
			return true;
		}
		if (xd.client == NULL || xd_action() == XCB_ATOM_NONE) {
			xd_finished(false);
			xd_reset();
			return true;
		}
		xd.dropped = true;
		xd.armed = false;
		struct wl_resource *device;
		wl_resource_for_each(device, &xd.client->data_devices) {
			wl_data_device_send_drop(device);
		}
		wl_list_remove(&xd.client_destroy.link);
		xd.client = NULL;
		xd_set_over(NULL);
		xd_cover(false);
		return true;
	}
	return false;
}

/* For the compositor: whether an X11 program drags something right now. */
bool wlr_xwayland_x11_drag_active(void) {
	return xd.armed && !xd.dropped;
}

/* For the compositor: the pointer moved during such a drag. `surface` is the
 * Wayland window under it or NULL. `x11` says that an X11 window is under it,
 * which the program can find by itself; everything else is covered, so that
 * nothing lands in a window hidden below. */
void wlr_xwayland_x11_drag_motion(struct wlr_surface *surface, bool x11,
		double sx, double sy, uint32_t time) {
	if (!xd.armed || xd.dropped) {
		return;
	}
	xd.sx = sx;
	xd.sy = sy;
	xd_set_over(surface);
	xd_cover(!x11);
	xd_wl_enter();
	xd_wl_motion(time);
}

/* For the compositor: the button was let go. The drop itself comes from the
 * X11 program, a moment later. */
void wlr_xwayland_x11_drag_release(void) {
	if (!xd.armed) {
		return;
	}
	if (xd.over == NULL) {
		/* Over the panel or the desktop: nothing takes it. */
		xd_reset();
		return;
	}
	xd.armed = false;
	wl_event_source_timer_update(xd.timer, 700);
}
