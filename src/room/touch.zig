//! Touch screens. Programs that understand touch get it as it is; for the
//! rest, title bars and everything the shell draws, a finger is the mouse.
const std = @import("std");
const C = @import("c.zig");
const c = C.c;
const S = @import("server.zig");
const input = @import("input.zig");
const view = @import("view.zig");

const zl = std.mem.zeroes(c.wl_listener);
var links = struct { down: c.wl_listener = zl, up: c.wl_listener = zl, motion: c.wl_listener = zl, cancel: c.wl_listener = zl, frame: c.wl_listener = zl }{};

/// Fingers on programs that take touch: where their surface starts.
const Finger = struct { id: i32, x: f64, y: f64 };
var fingers: std.ArrayList(Finger) = .empty;
/// The finger that is the mouse, where it came down, and when.
var mouse: ?i32 = null;
var from: [2]f64 = .{ 0, 0 };
var moved = false;
var hold: ?*c.wl_event_source = null;
/// A finger that rests is the right button.
const hold_ms = 600;

pub fn init() void {
    C.hook(&links, "down", &S.cursor.events.touch_down, onDown);
    C.hook(&links, "up", &S.cursor.events.touch_up, onUp);
    C.hook(&links, "motion", &S.cursor.events.touch_motion, onMotion);
    C.hook(&links, "cancel", &S.cursor.events.touch_cancel, onCancel);
    C.hook(&links, "frame", &S.cursor.events.touch_frame, onFrame);
    hold = c.wl_event_loop_add_timer(S.loop, onHold, null);
}
pub fn letGo() void {
    C.unhookAll(&links);
}
fn spot(t: *c.wlr_touch, x: f64, y: f64) [2]f64 {
    var lx: f64 = 0;
    var ly: f64 = 0;
    c.wlr_cursor_absolute_to_layout_coords(S.cursor, &t.base, x, y, &lx, &ly);
    return .{ lx, ly };
}
fn onDown(_: *@TypeOf(links), d: ?*anyopaque) void {
    const e: *c.wlr_touch_down_event = @ptrCast(@alignCast(d));
    // The touch that wakes the screen does nothing else.
    if (input.wake()) return;
    const p = spot(e.touch, e.x, e.y);
    const h = input.at(p[0], p[1]);
    if (h.surface) |s| if (mouse == null and !@import("overview.zig").active() and c.wlr_surface_accepts_touch(s, S.seat)) {
        if (h.owner) |o| if (o.* == .view and !o.view.loose()) view.focus(o.view, true);
        if (c.wlr_seat_touch_notify_down(S.seat, s, e.time_msec, e.touch_id, h.x, h.y) != 0) {
            fingers.append(S.gpa, .{ .id = e.touch_id, .x = p[0] - h.x, .y = p[1] - h.y }) catch {};
            return;
        }
    };
    if (mouse != null) return;
    mouse = e.touch_id;
    from = p;
    moved = false;
    input.goTo(e.time_msec, p[0], p[1]);
    input.click(e.time_msec, c.BTN_LEFT, true);
    _ = c.wl_event_source_timer_update(hold, hold_ms);
}
fn onHold(_: ?*anyopaque) callconv(.c) c_int {
    if (mouse == null or moved or input.busy()) return 0;
    const t = input.now();
    input.click(t, c.BTN_LEFT, false);
    input.click(t, c.BTN_RIGHT, true);
    input.click(t, c.BTN_RIGHT, false);
    mouse = null;
    return 0;
}
fn onMotion(_: *@TypeOf(links), d: ?*anyopaque) void {
    const e: *c.wlr_touch_motion_event = @ptrCast(@alignCast(d));
    _ = input.wake();
    const p = spot(e.touch, e.x, e.y);
    if (mouse == e.touch_id) {
        if (!moved and @abs(p[0] - from[0]) < 8 and @abs(p[1] - from[1]) < 8) return;
        moved = true;
        return input.goTo(e.time_msec, p[0], p[1]);
    }
    for (fingers.items) |f| if (f.id == e.touch_id) return c.wlr_seat_touch_notify_motion(S.seat, e.time_msec, e.touch_id, p[0] - f.x, p[1] - f.y);
}
fn onUp(_: *@TypeOf(links), d: ?*anyopaque) void {
    const e: *c.wlr_touch_up_event = @ptrCast(@alignCast(d));
    if (mouse == e.touch_id) {
        mouse = null;
        _ = c.wl_event_source_timer_update(hold, 0);
        return input.click(e.time_msec, c.BTN_LEFT, false);
    }
    drop(e.touch_id);
    _ = c.wlr_seat_touch_notify_up(S.seat, e.time_msec, e.touch_id);
}
fn onCancel(_: *@TypeOf(links), d: ?*anyopaque) void {
    const e: *c.wlr_touch_cancel_event = @ptrCast(@alignCast(d));
    if (mouse == e.touch_id) {
        mouse = null;
        _ = c.wl_event_source_timer_update(hold, 0);
        return input.click(e.time_msec, c.BTN_LEFT, false);
    }
    drop(e.touch_id);
    if (@as(?*c.wlr_touch_point, @ptrCast(c.wlr_seat_touch_get_point(S.seat, e.touch_id)))) |p| c.wlr_seat_touch_notify_cancel(S.seat, p.client);
}
fn drop(id: i32) void {
    for (fingers.items, 0..) |f, i| if (f.id == id) {
        _ = fingers.swapRemove(i);
        return;
    };
}
fn onFrame(_: *@TypeOf(links), _: ?*anyopaque) void {
    if (fingers.items.len > 0) c.wlr_seat_touch_notify_frame(S.seat) else c.wlr_seat_pointer_notify_frame(S.seat);
}
