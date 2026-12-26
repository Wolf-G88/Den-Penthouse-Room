//! The room's own socket: plain text lines, so scripts can use it too.
//! `den-room do ACTION` and `den-room state` talk to it from a terminal.
const std = @import("std");
const C = @import("c.zig");
const c = C.c;
const S = @import("server.zig");
const view = @import("view.zig");
const actions = @import("actions.zig");
const output = @import("output.zig");
const main = @import("main.zig");
const input = @import("input.zig");
const capture = @import("capture.zig");
const posix = std.posix;
const gpa = S.gpa;

const Client = struct {
    fd: i32,
    src: *c.wl_event_source = undefined,
    in: std.ArrayList(u8) = .empty,
    out: std.ArrayList(u8) = .empty,
    watching: bool = false,
    /// Wants to hear where the windows are.
    places: bool = false,
    pid: i32 = 0,
    dead: bool = false,
};
var clients: std.ArrayList(*Client) = .empty;
var idle: ?*c.wl_event_source = null;
var listen_fd: i32 = -1;
pub var path: [:0]const u8 = "";

pub fn init(name: []const u8) !void {
    const dir = posix.getenv("XDG_RUNTIME_DIR") orelse return error.NoRuntimeDir;
    path = try std.fmt.allocPrintSentinel(gpa, "{s}/den-room-{s}.sock", .{ dir, name }, 0);
    const a = try std.net.Address.initUnix(path);
    posix.unlink(path) catch {};
    listen_fd = try posix.socket(posix.AF.UNIX, posix.SOCK.STREAM | posix.SOCK.CLOEXEC | posix.SOCK.NONBLOCK, 0);
    try posix.bind(listen_fd, &a.any, a.getOsSockLen());
    try posix.listen(listen_fd, 16);
    _ = c.wl_event_loop_add_fd(S.loop, listen_fd, c.WL_EVENT_READABLE, onConnect, null);
}
pub fn deinit() void {
    if (path.len > 0) posix.unlink(path) catch {};
}
fn onConnect(_: c_int, _: u32, _: ?*anyopaque) callconv(.c) c_int {
    const fd = posix.accept(listen_fd, null, null, posix.SOCK.CLOEXEC | posix.SOCK.NONBLOCK) catch return 0;
    const cl = gpa.create(Client) catch return 0;
    cl.* = .{ .fd = fd };
    var who: extern struct { pid: i32, uid: u32, gid: u32 } = undefined;
    if (posix.getsockopt(fd, posix.SOL.SOCKET, posix.SO.PEERCRED, std.mem.asBytes(&who))) cl.pid = who.pid else |_| {}
    cl.src = c.wl_event_loop_add_fd(S.loop, fd, c.WL_EVENT_READABLE, onData, cl) orelse return 0;
    clients.append(gpa, cl) catch {};
    return 0;
}
fn drop(cl: *Client) void {
    _ = c.wl_event_source_remove(cl.src);
    posix.close(cl.fd);
    for (clients.items, 0..) |x, i| if (x == cl) {
        _ = clients.swapRemove(i);
        break;
    };
    cl.in.deinit(gpa);
    cl.out.deinit(gpa);
    gpa.destroy(cl);
}
fn onData(_: c_int, mask: u32, data: ?*anyopaque) callconv(.c) c_int {
    const cl: *Client = @ptrCast(@alignCast(data));
    if (mask & c.WL_EVENT_WRITABLE != 0) flush(cl);
    if (mask & c.WL_EVENT_READABLE != 0) {
        var b: [2048]u8 = undefined;
        const n = posix.read(cl.fd, &b) catch |e| if (e == error.WouldBlock) return 0 else 0;
        if (n == 0) cl.dead = true;
        cl.in.appendSlice(gpa, b[0..n]) catch {};
        if (cl.in.items.len > 64 << 10) cl.dead = true;
        while (!cl.dead) {
            const nl = std.mem.indexOfScalar(u8, cl.in.items, '\n') orelse break;
            const line = gpa.dupe(u8, cl.in.items[0..nl]) catch break;
            defer gpa.free(line);
            cl.in.replaceRangeAssumeCapacity(0, nl + 1, "");
            command(cl, line);
        }
    } else if (mask & (c.WL_EVENT_HANGUP | c.WL_EVENT_ERROR) != 0) cl.dead = true;
    if (cl.dead) drop(cl);
    return 0;
}
fn flush(cl: *Client) void {
    while (cl.out.items.len > 0) {
        const n = posix.send(cl.fd, cl.out.items, posix.MSG.NOSIGNAL | posix.MSG.DONTWAIT) catch |e| {
            if (e != error.WouldBlock) cl.out.clearRetainingCapacity();
            break;
        };
        cl.out.replaceRangeAssumeCapacity(0, n, "");
    }
    _ = c.wl_event_source_fd_update(cl.src, @as(u32, @intCast(c.WL_EVENT_READABLE)) | @as(u32, if (cl.out.items.len > 0) @intCast(c.WL_EVENT_WRITABLE) else 0));
}
fn send(cl: *Client, s: []const u8) void {
    // A shell that stopped reading must not grow us; it gets a fresh state later.
    if (cl.out.items.len > 1 << 20) cl.out.clearRetainingCapacity();
    cl.out.appendSlice(gpa, s) catch return;
    flush(cl);
}

fn command(cl: *Client, line: []const u8) void {
    var it = std.mem.tokenizeScalar(u8, line, ' ');
    const verb = it.next() orelse return;
    const eql = std.mem.eql;
    if (eql(u8, verb, "watch")) {
        cl.watching = true;
        sendState(cl);
        if (ofShell(cl)) capture.ask();
        return;
    }
    if (eql(u8, verb, "places") or eql(u8, verb, "watch-places")) {
        if (verb.len > 6) cl.places = true;
        const s = places() orelse return;
        defer gpa.free(s);
        return send(cl, s);
    }
    if (eql(u8, verb, "share-windows")) {
        // Only the shell asks the user, so only it can bring the answer.
        const ok = ofShell(cl) and capture.answer(std.mem.trim(u8, line[verb.len..], " "));
        return send(cl, if (ok) "ok\n" else "error: not for programs\n");
    }
    if (eql(u8, verb, "state")) return sendState(cl);
    if (eql(u8, verb, "do")) return send(cl, if (actions.tryRun(std.mem.trim(u8, line[2..], " "))) "ok\n" else "error: no such action\n");
    // The rest is about one window.
    const id = std.fmt.parseInt(u32, it.next() orelse "", 10) catch return send(cl, "error: which window?\n");
    const v = view.byId(id) orelse return send(cl, "error: no such window\n");
    if (eql(u8, verb, "focus")) {
        view.focus(v, true);
    } else if (eql(u8, verb, "toggle")) {
        if (S.focused == v and !v.minimized and v.desk == S.desk) v.setMinimized(true) else view.focus(v, true);
    } else if (eql(u8, verb, "close")) {
        v.close();
    } else if (eql(u8, verb, "minimize")) {
        v.setMinimized(true);
    } else if (eql(u8, verb, "maximize")) {
        view.focus(v, true);
        v.toggleMax();
    } else if (eql(u8, verb, "fullscreen")) {
        view.focus(v, true);
        v.setFull(!v.full);
    } else if (eql(u8, verb, "snap")) {
        const p = std.meta.stringToEnum(view.Place, it.next() orelse "") orelse return send(cl, "error: which place?\n");
        view.focus(v, true);
        v.setPlace(p);
    } else if (eql(u8, verb, "above")) {
        v.above = !v.above;
        view.focus(v, true);
    } else if (eql(u8, verb, "end")) {
        const pid = view.pidOf(v) orelse return send(cl, "error: its process is not known\n");
        std.posix.kill(pid, std.posix.SIG.KILL) catch return send(cl, "error: it could not be ended\n");
    } else if (eql(u8, verb, "send")) {
        const n = std.fmt.parseInt(usize, it.next() orelse "", 10) catch return send(cl, "error: which desktop?\n");
        if (n >= 1) v.moveToDesk(n - 1);
    } else return send(cl, "error: unknown command\n");
    send(cl, "ok\n");
}

fn ofShell(cl: *const Client) bool {
    return cl.pid > 0 and cl.pid == main.shell_pid;
}
/// Tells the shell to do something, such as open its menu.
pub fn tell(s: []const u8) void {
    tellWho(s, false);
}
/// The same, heard by nobody else.
pub fn tellShell(s: []const u8) void {
    tellWho(s, true);
}
fn tellWho(s: []const u8, only_shell: bool) void {
    var wb: [200]u8 = undefined;
    const at = if (S.cursorOutput()) |o| std.fmt.bufPrint(&wb, "at {s} {d} {d}\n", .{ C.str(o.out.name), @as(i32, @intFromFloat(S.cursor.x)) - o.full.x, @as(i32, @intFromFloat(S.cursor.y)) - o.full.y }) catch "" else "";
    var i: usize = 0;
    while (i < clients.items.len) : (i += 1) {
        const cl = clients.items[i];
        if (!cl.watching or (only_shell and !ofShell(cl))) continue;
        send(cl, at);
        send(cl, s);
        send(cl, "\n");
    }
}
/// Windows, desktops or screens changed. Sent once per round of events.
pub fn changed() void {
    if (idle != null or S.quitting) return;
    idle = c.wl_event_loop_add_idle(S.loop, onIdle, null);
    moved();
}
/// A window has another place or size. Sent once per round of events, and
/// only when it says something new.
pub fn moved() void {
    if (idle_places != null or S.quitting) return;
    idle_places = c.wl_event_loop_add_idle(S.loop, onMoved, null);
}
var idle_places: ?*c.wl_event_source = null;
var last_places: u64 = 0;
fn onMoved(_: ?*anyopaque) callconv(.c) void {
    idle_places = null;
    for (clients.items) |cl| {
        if (cl.places) break;
    } else return;
    const s = places() orelse return;
    defer gpa.free(s);
    const h = std.hash.Wyhash.hash(0, s);
    if (h == last_places) return;
    last_places = h;
    for (clients.items) |cl| if (cl.places) send(cl, s);
}
/// Where the windows are: the inside, which is what a picture of the window
/// shows, and then the whole of it with our frame.
fn places() ?[]u8 {
    var o: std.ArrayList(u8) = .empty;
    o.print(gpa, "begin-places\ndesktop {d} {d}\n", .{ S.desk + 1, S.desks() }) catch return null;
    const ids = byAge() orelse return null;
    defer gpa.free(ids);
    for (ids) |v| {
        const b = v.box;
        const t = v.barH();
        const e = v.border();
        o.print(gpa, "place {d} {s} {d} {s} {d} {d} {d} {d} {d} {d} {d} {d}\n", .{ v.id, capture.nameOf(v), v.desk + 1, flags(v).slice(), b.x, b.y, b.width, b.height, b.x - e, b.y - t - e, b.width + 2 * e, b.height + t + 2 * e }) catch {};
    }
    o.appendSlice(gpa, "end-places\n") catch {};
    return o.toOwnedSlice(gpa) catch null;
}
const Flags = struct {
    b: [8]u8 = undefined,
    n: usize = 0,
    fn slice(f: *const Flags) []const u8 {
        return f.b[0..f.n];
    }
};
fn flags(v: *view.View) Flags {
    var f: Flags = .{};
    for ([_]struct { bool, u8 }{ .{ S.focused == v, 'f' }, .{ v.minimized, 'm' }, .{ v.urgent, 'u' }, .{ v.place == .max, 'x' }, .{ v.above, 'a' }, .{ v.full, 'w' }, .{ true, '.' } }) |x| if (x[0]) {
        f.b[f.n] = x[1];
        f.n += 1;
    };
    return f;
}
/// Oldest first, so buttons on the panel do not jump around.
fn byAge() ?[]*view.View {
    var ids: std.ArrayList(*view.View) = .empty;
    for (S.views.items) |v| if (!v.unlisted()) ids.append(gpa, v) catch return null;
    std.mem.sort(*view.View, ids.items, {}, struct {
        fn lt(_: void, a: *view.View, b: *view.View) bool {
            return a.id < b.id;
        }
    }.lt);
    return ids.toOwnedSlice(gpa) catch null;
}
fn onIdle(_: ?*anyopaque) callconv(.c) void {
    idle = null;
    var n: usize = 0;
    for (clients.items) |cl| {
        if (cl.watching) n += 1;
    }
    if (n == 0) return;
    const s = state() orelse return;
    defer gpa.free(s);
    for (clients.items) |cl| if (cl.watching) send(cl, s);
}
fn sendState(cl: *Client) void {
    const s = state() orelse return;
    defer gpa.free(s);
    send(cl, s);
}
fn clean(o: *std.ArrayList(u8), s: []const u8) void {
    for (s[0..@min(s.len, 400)]) |ch| o.append(gpa, if (ch < 32) ' ' else ch) catch {};
}
fn state() ?[]u8 {
    var o: std.ArrayList(u8) = .empty;
    o.print(gpa, "begin\ndesktop {d} {d}\nnight {s}\nrestarts {d}\n", .{ S.desk + 1, S.desks(), if (output.nightOn()) "on" else "off", main.shell_restarts }) catch return null;
    if (std.mem.indexOfScalar(u8, input.layouts, ',') != null) o.print(gpa, "layout {d} {s}\n", .{ input.layoutNow() + 1, input.layouts }) catch {};
    for (S.outputs.items) |x| {
        const e = x.out;
        o.print(gpa, "screen {s} {d} {d} {d} {d} {d:.2} {d} {d} {s}{s}{s}", .{ e.name, x.full.x, x.full.y, x.full.width, x.full.height, e.scale, e.transform, e.refresh, if (x.night_ok) "night" else "nonight", if (e.adaptive_sync_supported) " vrr" else "", if (x.twin) " twin" else if (!e.enabled and !output.asleep) " off" else "" }) catch {};
        var last: [2]i32 = .{ 0, 0 };
        var m = e.modes.next;
        while (m != &e.modes) : (m = m.*.next) {
            const md: *c.wlr_output_mode = @fieldParentPtr("link", @as(*c.wl_list, @ptrCast(m)));
            if (md.width == last[0] and md.height == last[1]) continue;
            last = .{ md.width, md.height };
            o.print(gpa, " {d}x{d}@{d}", .{ md.width, md.height, @divTrunc(md.refresh + 500, 1000) }) catch {};
        }
        o.append(gpa, '\n') catch {};
    }
    const ids = byAge() orelse return null;
    defer gpa.free(ids);
    for (ids) |v| {
        o.print(gpa, "window {d} {d} {s}\t", .{ v.id, v.desk + 1, flags(v).slice() }) catch {};
        clean(&o, v.appId());
        o.append(gpa, '\t') catch {};
        clean(&o, v.title());
        o.append(gpa, '\n') catch {};
    }
    for (main.problems()) |list| for (list) |p| {
        o.appendSlice(gpa, "problem ") catch {};
        clean(&o, p);
        o.append(gpa, '\n') catch {};
    };
    o.appendSlice(gpa, "end\n") catch {};
    return o.toOwnedSlice(gpa) catch null;
}

/// The other end, for `den-room do ...` and `den-room state`.
pub fn ask(line: []const u8) !u8 {
    const p = posix.getenv("DEN_ROOM_SOCKET") orelse {
        std.debug.print("Den Penthouse Room is not running here.\n", .{});
        return 1;
    };
    const s = std.net.connectUnixSocket(p) catch {
        std.debug.print("Den Penthouse Room does not answer.\n", .{});
        return 1;
    };
    defer s.close();
    try s.writeAll(line);
    try s.writeAll("\n");
    const whole = std.mem.eql(u8, line, "state");
    var got: std.ArrayList(u8) = .empty;
    var b: [4096]u8 = undefined;
    while (true) {
        const n = try s.read(&b);
        if (n == 0) break;
        try got.appendSlice(gpa, b[0..n]);
        if (if (whole) std.mem.endsWith(u8, got.items, "\nend\n") else std.mem.endsWith(u8, got.items, "\n")) break;
    }
    try std.fs.File.stdout().writeAll(got.items);
    return if (std.mem.startsWith(u8, got.items, "error")) 1 else 0;
}
