//! Lock, sleep, log out, restart, shut down.
const std = @import("std");
const wl = @import("wl.zig");
const c = wl.c;
const look = @import("look.zig");
const pop = @import("pop.zig");
const panel = @import("panel.zig");
const desk = @import("desk.zig");
const room = @import("room.zig");
const run = @import("run.zig");
const gfx = @import("common").gfx;

const do: wl.Do = .{ .draw = draw, .act = act, .key = key, .closed = pop.gone };
const list = [_]struct { look.Sign, []const u8 }{ .{ .lock, "Lock" }, .{ .sleep, "Sleep" }, .{ .logout, "Log out" }, .{ .restart, "Restart" }, .{ .power, "Shut down" } };
/// The lit one, which Enter picks. The mouse and the arrow keys both move it,
/// and it stays where it is when the mouse is between the buttons.
var at: usize = 0;
var under: ?usize = null;
pub fn open() void {
    const o = panel.outHere() orelse return;
    const z = desk.sizeOf(o);
    at = 0;
    under = null;
    _ = pop.open(.{ .name = "den-room-power", .do = &do, .w = 640, .h = 210, .out = o }, @divTrunc(z[0] - wl.times(640, wl.zoom("den-room-power")), 2), @divTrunc(z[1] - wl.times(210, wl.zoom("den-room-power")), 2));
}
fn draw(s: *wl.Surf, p: *wl.Paint) void {
    look.card(p, .{ .w = s.w, .h = s.h }, true);
    _ = p.text(.{ .y = 14, .w = s.w, .h = 34 }, "Leaving the room?", look.font() + 5, look.th.text, .{ .center = true, .bold = true });
    const now: ?usize = if (s.hot) |h| h.arg else null;
    if (now) |i| if (under != now) {
        at = i;
    };
    under = now;
    for (list, 0..) |x, i| {
        const r: gfx.Rect = .{ .x = 20 + @as(i32, @intCast(i)) * 121, .y = 62, .w = 115, .h = 100 };
        _ = s.hit(r, 1, i);
        const hot = at == i;
        look.lit(p, r, hot);
        look.sign(p, x[0], r.x + 38, r.y + 16, 40, if (hot) look.th.accent_text else if (i == 4) look.th.alert_shine else look.th.accent);
        _ = p.text(.{ .x = r.x, .y = r.y + 64, .w = r.w, .h = 26 }, x[1], look.font(), if (hot) look.th.accent_text else look.th.text, .{ .center = true });
    }
    _ = p.text(.{ .y = 170, .w = s.w, .h = 26 }, "Arrow keys and Enter work too. Esc stays.", look.font() - 2, look.th.dim, .{ .center = true });
}
fn act(_: *wl.Surf, _: u32, i: usize, _: u32) void {
    go(i);
}
pub fn go(i: usize) void {
    pop.close();
    switch (i) {
        0 => room.send("do lock", .{}),
        1 => run.spawn("systemctl suspend"),
        2 => room.send("do logout", .{}),
        3 => run.spawn("den-room-levels save; systemctl reboot"),
        else => run.spawn("den-room-levels save; systemctl poweroff"),
    }
}
fn key(s: *wl.Surf, k: wl.Key) void {
    switch (k.sym) {
        c.XKB_KEY_Escape => return pop.close(),
        c.XKB_KEY_Left => at = (at + 4) % 5,
        c.XKB_KEY_Right, c.XKB_KEY_Tab => at = (at + 1) % 5,
        c.XKB_KEY_Return, c.XKB_KEY_KP_Enter => return go(at),
        else => {},
    }
    s.redraw();
}
