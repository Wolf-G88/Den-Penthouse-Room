//! The session bus, without ever waiting on another program: answers are
//! handed to a function when they come.
const std = @import("std");
const dbus = @import("common").dbus;
const run = @import("run.zig");
const gpa = std.heap.c_allocator;
pub const Msg = dbus.Msg;
pub const Reader = dbus.Reader;
pub const Writer = dbus.Writer;

pub const Answer = *const fn (?*const Msg, usize) void;
/// Returns true when the message was for it.
pub const Taker = *const fn (*Line, *const Msg) bool;
const Wait = struct { serial: u32, f: Answer, ctx: usize };

pub const Line = struct {
    b: dbus.Bus = undefined,
    up: bool = false,
    waits: std.ArrayList(Wait) = .empty,
    takers: std.ArrayList(Taker) = .empty,

    pub fn open(l: *Line, on_system: bool) bool {
        if (l.up) return true;
        l.b = (if (on_system) dbus.Bus.system() else dbus.Bus.connect()) catch return false;
        l.up = true;
        run.watch(l.b.fd, onData, @intFromPtr(l));
        return true;
    }
    fn onData(p: usize) void {
        const l: *Line = @ptrFromInt(p);
        l.b.fill() catch return l.lost();
        l.work();
    }
    fn lost(l: *Line) void {
        run.unwatch(l.b.fd);
        std.posix.close(l.b.fd);
        l.up = false;
        for (l.waits.items) |w| w.f(null, w.ctx);
        l.waits.clearRetainingCapacity();
    }
    /// Handles what has been received.
    pub fn work(l: *Line) void {
        while (l.up) {
            const m = (l.b.next() catch return l.lost()) orelse return;
            defer m.deinit();
            if (m.kind == 2 or m.kind == 3) {
                const w = for (l.waits.items, 0..) |w, i| {
                    if (w.serial == m.reply_to) break l.waits.swapRemove(i);
                } else continue;
                w.f(if (m.kind == 2) &m else null, w.ctx);
                continue;
            }
            const took = for (l.takers.items) |t| {
                if (t(l, &m)) break true;
            } else false;
            if (!took and m.kind == 1) l.b.fail(&m, "org.freedesktop.DBus.Error.UnknownMethod", "Not here") catch {};
        }
    }
    pub fn call(l: *Line, dest: []const u8, path: []const u8, iface: []const u8, member: []const u8, sig: []const u8, body: []const u8, f: ?Answer, ctx: usize) void {
        if (!l.up) {
            if (f) |g| g(null, ctx);
            return;
        }
        const s = l.b.send(.{ .kind = 1, .dest = dest, .path = path, .iface = iface, .member = member, .sig = sig }, body) catch {
            if (f) |g| g(null, ctx);
            return;
        };
        if (f) |g| l.waits.append(gpa, .{ .serial = s, .f = g, .ctx = ctx }) catch {};
    }
    pub fn emit(l: *Line, path: []const u8, iface: []const u8, member: []const u8, sig: []const u8, body: []const u8) void {
        if (l.up) _ = l.b.send(.{ .kind = 4, .path = path, .iface = iface, .member = member, .sig = sig }, body) catch {};
    }
};
pub var session: Line = .{};
pub var system: Line = .{};
