//! The month behind the clock.
const std = @import("std");
const wl = @import("wl.zig");
const c = wl.c;
const look = @import("look.zig");
const pop = @import("pop.zig");
const panel = @import("panel.zig");
const main = @import("main.zig");
const Surf = wl.Surf;
const Paint = wl.Paint;

const W = 322;
const do: wl.Do = .{ .draw = draw, .act = act, .wheel = wheel, .key = key, .closed = pop.gone };
/// Months from this one.
var off: i32 = 0;
pub fn toggle(s: *Surf, mx: i32) void {
    off = 0;
    const at = panel.nextTo(s, mx, W);
    _ = pop.open(.{ .name = "den-room-month", .do = &do, .w = W, .h = 356, .out = s.o.out }, at[0], at[1]);
}
fn key(s: *Surf, k: wl.Key) void {
    switch (k.sym) {
        c.XKB_KEY_Escape => pop.close(),
        c.XKB_KEY_Left => turn(s, -1),
        c.XKB_KEY_Right => turn(s, 1),
        else => {},
    }
}
fn wheel(s: *Surf, d: f32) void {
    turn(s, if (d < 0) -1 else 1);
}
fn turn(s: *Surf, d: i32) void {
    off = std.math.clamp(off + d, -1200, 1200);
    s.redraw();
}
fn act(s: *Surf, id: u32, _: usize, _: u32) void {
    if (id == 3) off = 0;
    turn(s, if (id == 1) -1 else if (id == 2) 1 else 0);
}
fn draw(s: *Surf, p: *Paint) void {
    const th = &look.th;
    look.card(p, .{ .w = s.w, .h = s.h }, true);
    const now = main.local(std.time.timestamp());
    // The first of the shown month; mktime sorts out years and week days.
    var t = now;
    t.tm_mday = 1;
    t.tm_mon += off;
    t.tm_hour = 12;
    t.tm_isdst = -1;
    _ = c.mktime(&t);
    var b: [64]u8 = undefined;
    _ = p.text(.{ .x = 20, .y = 14, .w = 200, .h = 30 }, main.fmt(&b, "%B %Y", &t), look.font() + 3, th.text, .{ .bold = true });
    for ([_]i32{ s.w - 84, s.w - 48 }, [_]u32{ 1, 2 }, [_]bool{ true, false }) |x, id, back| {
        if (s.hit(.{ .x = x, .y = 14, .w = 30, .h = 30 }, id, 0)) look.lit(p, .{ .x = x, .y = 14, .w = 30, .h = 30 }, false);
        p.icon(if (back) .back else .forward, x + 6, 20, 18, th.accent);
    }
    const cw = @divTrunc(s.w - 32, 7);
    for ([_][]const u8{ "Su", "Mo", "Tu", "We", "Th", "Fr", "Sa" }, 0..) |d, i| _ = p.text(.{ .x = 16 + @as(i32, @intCast(i)) * cw, .y = 54, .w = cw, .h = 24 }, d, look.font() - 2, if (i == 0 or i == 6) th.alert_shine else th.accent, .{ .center = true, .bold = true });
    const leap = @mod(t.tm_year + 1900, 4) == 0 and (@mod(t.tm_year + 1900, 100) != 0 or @mod(t.tm_year + 1900, 400) == 0);
    const days: i32 = switch (t.tm_mon) {
        1 => if (leap) 29 else 28,
        3, 5, 8, 10 => 30,
        else => 31,
    };
    var d: i32 = 1;
    while (d <= days) : (d += 1) {
        const at = t.tm_wday + d - 1;
        const q: @import("common").gfx.Rect = .{ .x = 16 + @mod(at, 7) * cw, .y = 82 + @divTrunc(at, 7) * 38, .w = cw, .h = 34 };
        const today = off == 0 and d == now.tm_mday;
        if (today) look.lit(p, q.inset(1), true);
        _ = p.text(q, std.fmt.bufPrint(&b, "{d}", .{d}) catch "", look.font(), if (today) th.accent_text else th.text, .{ .center = true, .bold = today });
    }
    if (off != 0) {
        const r: @import("common").gfx.Rect = .{ .x = s.w - 96, .y = s.h - 42, .w = 80, .h = 28 };
        look.button(p, r, "Today", .plain, s.hit(r, 3, 0));
    }
}
