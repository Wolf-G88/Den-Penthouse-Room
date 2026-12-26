//! What the window manager tells us: desktops, windows, screens.
const std = @import("std");
const posix = std.posix;
const gpa = std.heap.c_allocator;

pub const Window = struct { id: u32, desk: u32, focused: bool, minimized: bool, urgent: bool, max: bool, above: bool, whole: bool, app: []const u8, title: []const u8 };
pub const Screen = struct { name: []const u8, x: i32, y: i32, w: i32, h: i32, scale: f32, turn: u32, hz: i32, night: bool, modes: []const []const u8, vrr: bool = false, twin: bool = false, off: bool = false };
pub const State = struct {
    arena: std.heap.ArenaAllocator,
    desk: u32 = 1,
    desks: u32 = 6,
    night: bool = false,
    restarts: u32 = 0,
    windows: std.ArrayList(Window) = .empty,
    screens: std.ArrayList(Screen) = .empty,
    problems: std.ArrayList([]const u8) = .empty,
    /// The keyboard layouts and which is in use, from 1; 0 with only one.
    layout: u32 = 0,
    layouts: []const u8 = "",
};
pub var st: State = .{ .arena = .init(gpa) };
pub var fd: i32 = -1;
var in: std.ArrayList(u8) = .empty;
var next: ?State = null;
pub var on_change: *const fn () void = undefined;
/// Where the mouse was when the last request came.
pub var at_x: i32 = 0;
pub var at_y: i32 = 0;
pub var on_at: *const fn ([]const u8) void = undefined;
pub var on_do: *const fn ([]const u8) void = undefined;

pub fn connect() !void {
    const p = posix.getenv("DEN_ROOM_SOCKET") orelse return error.NoRoom;
    fd = (try std.net.connectUnixSocket(p)).handle;
    send("watch", .{});
}
pub fn send(comptime f: []const u8, args: anytype) void {
    var b: [512]u8 = undefined;
    const s = std.fmt.bufPrint(&b, f ++ "\n", args) catch return;
    if (fd >= 0) _ = posix.send(fd, s, posix.MSG.NOSIGNAL) catch 0;
}
/// Reads what came. False when the window manager is gone.
pub fn read() bool {
    var b: [16384]u8 = undefined;
    const n = posix.read(fd, &b) catch 0;
    if (n == 0) return false;
    in.appendSlice(gpa, b[0..n]) catch {};
    var at: usize = 0;
    while (std.mem.indexOfScalarPos(u8, in.items, at, '\n')) |nl| {
        const l = gpa.dupe(u8, in.items[at..nl]) catch break;
        defer gpa.free(l);
        at = nl + 1;
        line(l);
    }
    in.replaceRangeAssumeCapacity(0, at, "");
    return true;
}
fn line(l: []const u8) void {
    const starts = std.mem.startsWith;
    if (starts(u8, l, "at ")) {
        var w = std.mem.tokenizeScalar(u8, l[3..], ' ');
        const n = w.next() orelse return;
        at_x = std.fmt.parseInt(i32, w.next() orelse "0", 10) catch 0;
        at_y = std.fmt.parseInt(i32, w.next() orelse "0", 10) catch 0;
        return on_at(n);
    }
    if (starts(u8, l, "do ")) return on_do(l[3..]);
    if (std.mem.eql(u8, l, "begin")) {
        if (next) |*o| o.arena.deinit();
        next = .{ .arena = .init(gpa) };
        return;
    }
    const s = if (next) |*x| x else return;
    const a = s.arena.allocator();
    if (std.mem.eql(u8, l, "end")) {
        st.arena.deinit();
        st = s.*;
        next = null;
        return on_change();
    }
    var it = std.mem.tokenizeScalar(u8, l, ' ');
    const k = it.next() orelse return;
    const int = struct {
        fn f(comptime T: type, t: ?[]const u8) T {
            return std.fmt.parseInt(T, t orelse "0", 10) catch 0;
        }
    }.f;
    if (std.mem.eql(u8, k, "desktop")) {
        s.desk = int(u32, it.next());
        s.desks = int(u32, it.next());
    } else if (std.mem.eql(u8, k, "night")) {
        s.night = std.mem.eql(u8, it.next() orelse "", "on");
    } else if (std.mem.eql(u8, k, "restarts")) {
        s.restarts = int(u32, it.next());
    } else if (std.mem.eql(u8, k, "layout")) {
        s.layout = int(u32, it.next());
        s.layouts = a.dupe(u8, it.next() orelse "") catch return;
    } else if (std.mem.eql(u8, k, "problem")) {
        s.problems.append(a, a.dupe(u8, l[8..]) catch return) catch {};
    } else if (std.mem.eql(u8, k, "screen")) {
        var o: Screen = .{ .name = a.dupe(u8, it.next() orelse "") catch return, .x = int(i32, it.next()), .y = int(i32, it.next()), .w = int(i32, it.next()), .h = int(i32, it.next()), .scale = std.fmt.parseFloat(f32, it.next() orelse "1") catch 1, .turn = int(u32, it.next()), .hz = int(i32, it.next()), .night = false, .modes = &.{} };
        o.night = std.mem.eql(u8, it.next() orelse "", "night");
        var m: std.ArrayList([]const u8) = .empty;
        while (it.next()) |x| {
            if (std.mem.eql(u8, x, "vrr")) o.vrr = true else if (std.mem.eql(u8, x, "twin")) o.twin = true else if (std.mem.eql(u8, x, "off")) o.off = true else m.append(a, a.dupe(u8, x) catch return) catch {};
        }
        o.modes = m.items;
        s.screens.append(a, o) catch {};
    } else if (std.mem.eql(u8, k, "window")) {
        var t = std.mem.splitScalar(u8, l, '\t');
        const head = t.next() orelse return;
        var h = std.mem.tokenizeScalar(u8, head, ' ');
        _ = h.next();
        var w: Window = .{ .id = int(u32, h.next()), .desk = int(u32, h.next()), .focused = false, .minimized = false, .urgent = false, .max = false, .above = false, .whole = false, .app = "", .title = "" };
        for (h.next() orelse "") |ch| switch (ch) {
            'f' => w.focused = true,
            'm' => w.minimized = true,
            'u' => w.urgent = true,
            'x' => w.max = true,
            'a' => w.above = true,
            'w' => w.whole = true,
            else => {},
        };
        w.app = a.dupe(u8, t.next() orelse "") catch return;
        w.title = a.dupe(u8, t.rest()) catch return;
        s.windows.append(a, w) catch {};
    }
}
pub fn window(id: u32) ?*Window {
    for (st.windows.items) |*w| if (w.id == id) return w;
    return null;
}
