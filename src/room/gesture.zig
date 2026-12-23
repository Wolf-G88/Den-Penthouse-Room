//! Touchpad gestures (pinch, swipe, hold) go to the program under the mouse.
const std = @import("std");
const C = @import("c.zig");
const S = @import("server.zig");
const c = C.c;

const zl = std.mem.zeroes(c.wl_listener);
var links = struct {
    swipe_begin: c.wl_listener = zl,
    swipe_update: c.wl_listener = zl,
    swipe_end: c.wl_listener = zl,
    pinch_begin: c.wl_listener = zl,
    pinch_update: c.wl_listener = zl,
    pinch_end: c.wl_listener = zl,
    hold_begin: c.wl_listener = zl,
    hold_end: c.wl_listener = zl,
}{};
var to: *c.wlr_pointer_gestures_v1 = undefined;

pub fn init() void {
    to = c.wlr_pointer_gestures_v1_create(S.display) orelse return;
    inline for (std.meta.fields(@TypeOf(links))) |f| {
        const W = struct {
            fn on(_: *@TypeOf(links), d: ?*anyopaque) void {
                const e: *@field(c, "wlr_pointer_" ++ f.name ++ "_event") = @ptrCast(@alignCast(d));
                const send = @field(c, "wlr_pointer_gestures_v1_send_" ++ f.name);
                if (comptime std.mem.endsWith(u8, f.name, "_begin")) {
                    send(to, S.seat, e.time_msec, e.fingers);
                } else if (comptime std.mem.endsWith(u8, f.name, "_end")) {
                    send(to, S.seat, e.time_msec, e.cancelled);
                } else if (comptime std.mem.eql(u8, f.name, "pinch_update")) {
                    send(to, S.seat, e.time_msec, e.dx, e.dy, e.scale, e.rotation);
                } else send(to, S.seat, e.time_msec, e.dx, e.dy);
            }
        };
        C.hook(&links, f.name, &@field(S.cursor.events, f.name), W.on);
    }
}
