//! Logging out, restarting and shutting down. Every window is asked to close
//! first, as if its close button had been pressed, so a program with unsaved
//! work can ask about it. While something stays open the shell shows what it
//! is, and the user decides.
const std = @import("std");
const c = @import("c.zig").c;
const S = @import("server.zig");
const ipc = @import("ipc.zig");
const main = @import("main.zig");
const power = @import("power.zig");

pub const Way = enum { logout, restart, @"shut-down" };
var way: ?Way = null;
var timer: ?*c.wl_event_source = null;
var ticks: u32 = 0;
/// How long programs get before the user is told about them.
const patience = 10;
/// Behind the lock or a shut lid nobody sees the question. The power button
/// still has to work there, so it goes ahead after 15 seconds.
const unseen = 100;
const step = 150;

fn left() usize {
    var n: usize = 0;
    for (S.views.items) |v| if (v.mapped and !v.loose()) {
        n += 1;
    };
    return n;
}
pub fn ask(w: Way) void {
    const again = way != null;
    way = w;
    if (left() == 0) return go();
    ticks = 0;
    if (timer == null) timer = c.wl_event_loop_add_timer(S.loop, tick, null);
    // Closing one can take others with it, so the list is made first.
    var ids: std.ArrayList(u32) = .empty;
    defer ids.deinit(S.gpa);
    for (S.views.items) |v| if (v.mapped and !v.loose()) ids.append(S.gpa, v.id) catch {};
    for (ids.items) |id| if (@import("view.zig").byId(id)) |v| v.close();
    if (again) tell();
    _ = c.wl_event_source_timer_update(timer, step);
}
fn tick(_: ?*anyopaque) callconv(.c) c_int {
    if (way == null) return 0;
    if (left() == 0) {
        go();
        return 0;
    }
    ticks += 1;
    if (ticks == patience) tell();
    if (ticks >= unseen and (S.locked or power.inTheDark())) {
        go();
        return 0;
    }
    _ = c.wl_event_source_timer_update(timer, step);
    return 0;
}
fn tell() void {
    var b: [60]u8 = undefined;
    ipc.tell(std.fmt.bufPrint(&b, "do leaving {s}", .{@tagName(way orelse return)}) catch return);
}
/// The user would rather stay, or go whatever is still open.
pub fn answer(anyway: bool) void {
    if (way == null) return;
    if (anyway) return go();
    way = null;
    ipc.tell("do leaving stay");
}
fn go() void {
    const w = way orelse return;
    way = null;
    ipc.tell("do leaving stay");
    switch (w) {
        .logout => main.quit(),
        .restart => S.spawn("den-room-levels save; systemctl reboot"),
        .@"shut-down" => S.spawn("den-room-levels save; systemctl poweroff"),
    }
}
