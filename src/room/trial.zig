//! After a screen got another size or resolution the user has to say that it
//! can be read. Without an answer the old one comes back by itself.
const std = @import("std");
const c = @import("c.zig").c;
const S = @import("server.zig");
const ipc = @import("ipc.zig");
const conf = @import("common").conf;

const seconds = 15;
/// What each changed screen had before; an empty text for no line at all.
var old: std.ArrayList([2][]const u8) = .empty;
var timer: ?*c.wl_event_source = null;

/// Settings has just written another line for this screen; `was` is the one
/// from before.
pub fn begin(name: []const u8, was: []const u8) void {
    if (name.len == 0) return;
    // Several changes in a row go back to where the first one started.
    const known = for (old.items) |o| {
        if (std.mem.eql(u8, o[0], name)) break true;
    } else false;
    if (!known) old.append(S.gpa, .{ S.gpa.dupe(u8, name) catch return, S.gpa.dupe(u8, was) catch return }) catch return;
    if (timer == null) timer = c.wl_event_loop_add_timer(S.loop, late, null);
    _ = c.wl_event_source_timer_update(timer, seconds * 1000);
    var b: [40]u8 = undefined;
    ipc.tell(std.fmt.bufPrint(&b, "do keep-screen {d}", .{seconds}) catch return);
}
fn late(_: ?*anyopaque) callconv(.c) c_int {
    end(false);
    return 0;
}
pub fn end(keep: bool) void {
    if (old.items.len == 0) return;
    _ = c.wl_event_source_timer_update(timer, 0);
    for (old.items) |o| {
        if (!keep) {
            const key = std.fmt.allocPrint(S.gpa, "screen.{s}", .{o[0]}) catch continue;
            defer S.gpa.free(key);
            conf.set("room.conf", key, if (o[1].len > 0) o[1] else null) catch |e| std.log.err("the old screen settings could not be written: {s}", .{@errorName(e)});
        }
        S.gpa.free(o[0]);
        S.gpa.free(o[1]);
    }
    old.clearRetainingCapacity();
    ipc.tell("do keep-screen 0");
    if (!keep) @import("main.zig").reload();
}
