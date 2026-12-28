//! Locks the screen before the computer goes to sleep, whoever sent it there.
//! logind waits a few seconds for those who ask it to, which is long enough
//! for the lock to cover the screen.
const std = @import("std");
const c = @import("c.zig").c;
const S = @import("server.zig");
const dbus = @import("common").dbus;
const lock = @import("lock.zig");

var bus: ?dbus.Bus = null;
/// Held open, this makes the system wait for us.
var ours: i32 = -1;
var timer: ?*c.wl_event_source = null;
const face = "org.freedesktop.login1.Manager";
const place = "/org/freedesktop/login1";

pub fn init() void {
    // Then machine.zig locks first.
    if (@import("machine.zig").alone()) return;
    connect() catch |e| std.log.warn("no lock before sleep: {s}", .{@errorName(e)});
}
fn connect() !void {
    bus = try dbus.Bus.systemFds();
    timer = c.wl_event_loop_add_timer(S.loop, onTimer, null);
    bus.?.match("type='signal',interface='" ++ face ++ "',member='PrepareForSleep',path='" ++ place ++ "'");
    try hold();
    source = c.wl_event_loop_add_fd(S.loop, bus.?.fd, c.WL_EVENT_READABLE, onBus, null);
    lock.on_locked = covered;
}
var source: ?*c.wl_event_source = null;
fn hold() !void {
    if (ours >= 0) return;
    var b: [1024]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&b);
    var w: dbus.Writer = .{ .a = fixed.allocator() };
    try w.b.ensureTotalCapacity(w.a, 200);
    for ([_][]const u8{ "sleep", "Den Penthouse Room", "Locks the screen first", "delay" }) |s| w.str(s);
    _ = try bus.?.send(.{ .kind = 1, .dest = "org.freedesktop.login1", .path = place, .iface = face, .member = "Inhibit", .sig = "ssss" }, w.b.items);
}
fn onBus(_: c_int, _: u32, _: ?*anyopaque) callconv(.c) c_int {
    const b = &bus.?;
    if (b.fillFd() catch return drop()) |fd| {
        if (ours >= 0) std.posix.close(ours);
        ours = fd;
    }
    while (b.next() catch return drop()) |m| {
        defer m.deinit();
        if (m.kind != 4 or !m.is(face, "PrepareForSleep")) continue;
        var r: dbus.Reader = .{ .d = m.body };
        if (r.boolean() catch continue) {
            if (!S.cfg.s.lock_sleep or S.locked) {
                letGo();
                continue;
            }
            lock.ask();
            // Without a lock program it goes to sleep all the same.
            _ = c.wl_event_source_timer_update(timer, 4000);
        } else hold() catch {};
    }
    return 0;
}
/// The lock covers the screen: one more moment for that to be drawn.
fn covered() void {
    if (ours >= 0) _ = c.wl_event_source_timer_update(timer, 250);
}
fn onTimer(_: ?*anyopaque) callconv(.c) c_int {
    letGo();
    return 0;
}
fn letGo() void {
    if (ours >= 0) std.posix.close(ours);
    ours = -1;
}
fn drop() c_int {
    letGo();
    _ = c.wl_event_source_remove(source);
    source = null;
    std.posix.close(bus.?.fd);
    bus.?.in.deinit(S.gpa);
    bus = null;
    lock.on_locked = null;
    return 0;
}
