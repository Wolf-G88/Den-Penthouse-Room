//! The short-lived bar that shows sound or brightness changing.
const std = @import("std");
const wl = @import("wl.zig");
const c = wl.c;
const look = @import("look.zig");
const panel = @import("panel.zig");
const run = @import("run.zig");
const gfx = @import("common").gfx;
var surf: ?*wl.Surf = null;
var sign: ?look.Sign = null;
var icon: gfx.Icon = .sun;
var level: f32 = 0;
/// Where the bar ends.
var top: f32 = 1;
var label: []const u8 = "";
const do: wl.Do = .{ .draw = draw, .closed = gone };
fn gone(_: *wl.Surf) void {
    surf = null;
}
pub fn show(s: look.Sign, v: f32, most: f32, l: []const u8) void {
    sign = s;
    top = most;
    up(v, l);
}
pub fn showIcon(i: gfx.Icon, v: f32, l: []const u8) void {
    sign = null;
    top = 1;
    icon = i;
    up(v, l);
}
fn up(v: f32, l: []const u8) void {
    level = v;
    label = l;
    if (surf) |s| s.redraw() else surf = wl.Surf.layered(.{ .name = "den-room-level", .do = &do, .layer = c.ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, .w = 300, .h = 64, .anchor = c.ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM, .margin = .{ 0, 0, 90, 0 }, .out = panel.outHere(), .ghost = true });
    run.after(1300, hide, 0);
}
fn hide(_: usize) void {
    if (surf) |s| s.close();
    surf = null;
}
fn draw(s: *wl.Surf, p: *wl.Paint) void {
    look.card(p, .{ .w = s.w, .h = s.h }, true);
    if (sign) |g| look.sign(p, g, 18, 18, 28, look.th.accent) else p.icon(icon, 18, 18, 28, look.th.accent);
    _ = p.text(.{ .x = 60, .y = 10, .w = 150, .h = 22 }, label, look.font(), look.th.text, .{ .bold = true });
    var b: [8]u8 = undefined;
    _ = p.text(.{ .x = 210, .y = 10, .w = 72, .h = 22 }, std.fmt.bufPrint(&b, "{d:.0}%", .{level * 100}) catch "", look.font(), look.th.dim, .{ .right = true });
    look.soundBar(p, .{ .x = 60, .y = 38, .w = 222, .h = 10 }, level, top, look.th.accent);
}
