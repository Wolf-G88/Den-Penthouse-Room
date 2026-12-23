//! The password window that opens when a program wants to change the system,
//! such as installing software. Polkit decides and checks; we only ask.
//! The password goes straight to polkit's own helper and is wiped after.
const std = @import("std");
const bus = @import("bus.zig");
const wl = @import("wl.zig");
const c = wl.c;
const look = @import("look.zig");
const panel = @import("panel.zig");
const pop = @import("pop.zig");
const run = @import("run.zig");
const conf = @import("common").conf;
const gfx = @import("common").gfx;
const posix = std.posix;
const gpa = std.heap.c_allocator;

const authority = "org.freedesktop.PolicyKit1";
const face = "org.freedesktop.PolicyKit1.AuthenticationAgent";
const path = "/org/den_room/agent";
const helpers = [_][:0]const u8{ "/usr/lib/polkit-1/polkit-agent-helper-1", "/usr/libexec/polkit-agent-helper-1", "/usr/lib/policykit-1/polkit-agent-helper-1" };

const Ask = struct {
    arena: std.heap.ArenaAllocator,
    msg: bus.Msg,
    text: []const u8,
    cookie: []const u8,
    user: [:0]const u8,
    prompt: []const u8 = "Password",
    hide: bool = true,
    wrong: bool = false,
    waiting: bool = true,
    to: i32 = -1,
    from: i32 = -1,
    in: std.ArrayList(u8) = .empty,
    tries: u32 = 0,
    surf: ?*wl.Surf = null,
};
var cur: ?*Ask = null;
var typed: [256]u8 = undefined;
var typed_n: usize = 0;

pub fn init() void {
    const id = posix.getenv("XDG_SESSION_ID") orelse return;
    const l = &bus.system;
    if (!l.open(true)) return;
    l.takers.append(gpa, take) catch return;
    var w: bus.Writer = .{ .a = gpa };
    defer w.b.deinit(gpa);
    w.pad(8);
    w.str("unix-session");
    const a = w.begin(8);
    w.entry("session-id", "s");
    w.str(id);
    w.end(a);
    w.str(posix.getenv("LANG") orelse "C");
    w.str(path);
    l.call(authority, "/org/freedesktop/PolicyKit1/Authority", "org.freedesktop.PolicyKit1.Authority", "RegisterAuthenticationAgent", "(sa{sv})ss", w.b.items, onRegistered, 0);
}
fn onRegistered(m: ?*const bus.Msg, _: usize) void {
    // Another agent may already serve this login. Then it does the asking.
    if (m == null) std.log.info("no password window of our own: polkit did not take it", .{});
}
fn take(l: *bus.Line, m: *const bus.Msg) bool {
    if (m.kind != 1 or !std.mem.eql(u8, m.path, path)) return false;
    if (m.is(face, "BeginAuthentication")) {
        begin(m) catch l.b.fail(m, authority ++ ".Error.Failed", "Not possible right now") catch {};
        return true;
    }
    if (m.is(face, "CancelAuthentication")) {
        l.b.reply(m, "", "") catch {};
        if (cur != null) finish(false);
        return true;
    }
    return false;
}
fn begin(m: *const bus.Msg) !void {
    if (cur != null) return error.Busy;
    var ar: std.heap.ArenaAllocator = .init(gpa);
    errdefer ar.deinit();
    const a = ar.allocator();
    var r: bus.Reader = .{ .d = m.body };
    _ = try r.str();
    const text = try a.dupe(u8, try r.str());
    _ = try r.str();
    _ = try r.skip("a{ss}", 0);
    const cookie = try a.dupe(u8, try r.str());
    if (std.mem.indexOfScalar(u8, cookie, '\n') != null) return error.Bad;
    // Who may say yes: ourselves if we can, else the first administrator.
    const me = std.os.linux.getuid();
    var uid: ?u32 = null;
    const e = try r.array(8);
    while (r.i < e) {
        try r.pad(8);
        const kind = try r.str();
        const de = try r.array(8);
        while (r.i < de) {
            try r.pad(8);
            const k = try r.str();
            const s = try r.sig();
            if (std.mem.eql(u8, kind, "unix-user") and std.mem.eql(u8, k, "uid") and std.mem.eql(u8, s, "u")) {
                const v = try r.u32_();
                if (uid == null or v == me) uid = v;
            } else _ = try r.skip(s, 0);
        }
    }
    const user = try userName(a, uid orelse return error.Nobody);
    const q = try gpa.create(Ask);
    q.* = .{ .arena = ar, .msg = .{ .raw = &.{}, .kind = 1, .serial = m.serial, .sender = undefined }, .text = text, .cookie = cookie, .user = user };
    q.msg.sender = q.arena.allocator().dupe(u8, m.sender) catch "";
    cur = q;
    start(q) catch {
        finish(false);
        return;
    };
    pop.close();
    q.surf = wl.Surf.layered(.{ .name = "den-room-password", .do = &do, .layer = c.ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, .w = 460, .h = 236, .keys = c.ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_EXCLUSIVE, .out = panel.outHere() });
}
fn userName(a: std.mem.Allocator, uid: u32) ![:0]const u8 {
    const t = try std.fs.cwd().readFileAlloc(a, "/etc/passwd", 4 << 20);
    var it = std.mem.splitScalar(u8, t, '\n');
    while (it.next()) |l| {
        var f = std.mem.splitScalar(u8, l, ':');
        const n = f.next() orelse continue;
        _ = f.next();
        if ((std.fmt.parseInt(u32, f.next() orelse continue, 10) catch continue) == uid) return a.dupeZ(u8, n);
    }
    return error.Nobody;
}
fn start(q: *Ask) !void {
    const helper = for (helpers) |h| {
        if (std.fs.cwd().access(h, .{})) |_| break h else |_| {}
    } else return error.NoHelper;
    const in = try posix.pipe2(.{ .CLOEXEC = true });
    const out = try posix.pipe2(.{ .CLOEXEC = true });
    const pid = std.c.fork();
    if (pid == 0) {
        // Twice, so nothing is left for us to wait for.
        if (std.c.fork() != 0) std.c._exit(0);
        posix.dup2(in[0], 0) catch {};
        posix.dup2(out[1], 1) catch {};
        const argv = [_:null]?[*:0]const u8{ helper, q.user };
        _ = std.c.execve(helper, &argv, std.c.environ);
        std.c._exit(127);
    }
    posix.close(in[0]);
    posix.close(out[1]);
    if (pid > 0) _ = std.c.waitpid(pid, null, 0);
    q.to = in[1];
    q.from = out[0];
    q.waiting = true;
    q.in.clearRetainingCapacity();
    _ = try posix.write(q.to, q.cookie);
    _ = try posix.write(q.to, "\n");
    run.watch(q.from, onHelper, 0);
}
fn hang(q: *Ask) void {
    if (q.from >= 0) {
        run.unwatch(q.from);
        posix.close(q.from);
        posix.close(q.to);
    }
    q.from = -1;
    q.to = -1;
}
fn onHelper(_: usize) void {
    const q = cur orelse return;
    var b: [1024]u8 = undefined;
    const n = posix.read(q.from, &b) catch 0;
    q.in.appendSlice(q.arena.allocator(), b[0..n]) catch {};
    while (std.mem.indexOfScalar(u8, q.in.items, '\n')) |nl| {
        const l = q.arena.allocator().dupe(u8, q.in.items[0..nl]) catch return;
        q.in.replaceRangeAssumeCapacity(0, nl + 1, "");
        const starts = std.mem.startsWith;
        if (starts(u8, l, "PAM_PROMPT_ECHO_O")) {
            q.hide = starts(u8, l, "PAM_PROMPT_ECHO_OFF");
            const p = l[@min(l.len, @as(usize, if (q.hide) 20 else 19))..];
            q.prompt = std.mem.trim(u8, p, " :");
            q.waiting = false;
        } else if (starts(u8, l, "SUCCESS")) {
            return finish(true);
        } else if (starts(u8, l, "FAILURE")) {
            return again(q);
        }
    }
    if (n == 0) return again(q);
    if (q.surf) |s| s.redraw();
}
fn again(q: *Ask) void {
    hang(q);
    q.tries += 1;
    q.wrong = true;
    if (q.tries >= 3) return finish(false);
    start(q) catch return finish(false);
    if (q.surf) |s| s.redraw();
}
fn finish(ok: bool) void {
    const q = cur orelse return;
    cur = null;
    wipe();
    hang(q);
    if (ok) bus.system.b.reply(&q.msg, "", "") catch {} else bus.system.b.fail(&q.msg, authority ++ ".Error.Cancelled", "Cancelled") catch {};
    if (q.surf) |s| s.close();
    q.arena.deinit();
    gpa.destroy(q);
}
fn wipe() void {
    std.crypto.secureZero(u8, &typed);
    typed_n = 0;
}
fn send() void {
    const q = cur orelse return;
    if (q.waiting) return;
    typed[typed_n] = '\n';
    _ = posix.write(q.to, typed[0 .. typed_n + 1]) catch 0;
    wipe();
    q.waiting = true;
    q.wrong = false;
}

const do: wl.Do = .{ .draw = draw, .act = act, .key = key, .closed = closed };
fn closed(_: *wl.Surf) void {
    if (cur) |q| q.surf = null;
    finish(false);
}
fn draw(s: *wl.Surf, p: *wl.Paint) void {
    const th = &look.th;
    look.card(p, .{ .w = s.w, .h = s.h }, true);
    const q = cur orelse return;
    look.sign(p, .lock, 22, 22, 36, th.alert_shine);
    _ = p.text(.{ .x = 74, .y = 16, .w = s.w - 90, .h = 26 }, "Your permission is needed", look.font() + 2, th.text, .{ .bold = true });
    var lines: [3][]const u8 = undefined;
    const n = pop.wrap(p, q.text, look.font() - 1, s.w - 96, &lines);
    for (lines[0..n], 0..) |l, i| _ = p.text(.{ .x = 74, .y = 44 + @as(i32, @intCast(i)) * 20, .w = s.w - 90, .h = 20 }, l, look.font() - 1, th.dim, .{});
    var b: [200]u8 = undefined;
    _ = p.text(.{ .x = 22, .y = 108, .w = s.w - 44, .h = 22 }, if (q.wrong) "That was not right. Try again." else std.fmt.bufPrint(&b, "{s} for {s}", .{ if (q.prompt.len > 0) q.prompt else "Password", q.user }) catch "Password", look.font() - 1, if (q.wrong) th.alert_shine else th.accent, .{});
    const r: gfx.Rect = .{ .x = 22, .y = 132, .w = s.w - 44, .h = 38 };
    p.round(r, 7, if (q.waiting) th.line else th.accent);
    p.round(r.inset(1), 6, gfx.mix(th.surface, 0, 60));
    var dots: [96]u8 = undefined;
    const count = @min(32, std.unicode.utf8CountCodepoints(typed[0..typed_n]) catch typed_n);
    for (0..count) |i| @memcpy(dots[i * 3 ..][0..3], "•");
    const t: []const u8 = if (q.waiting) "Checking..." else if (q.hide) dots[0 .. count * 3] else typed[0..typed_n];
    const w = p.text(.{ .x = r.x + 14, .y = r.y, .w = r.w - 28, .h = r.h }, t, look.font() + 1, if (q.waiting) th.dim else th.text, .{});
    if (!q.waiting) p.fill(.{ .x = r.x + 15 + w, .y = r.y + 9, .w = 2, .h = 20 }, th.accent);
    const no: gfx.Rect = .{ .x = s.w - 246, .y = 186, .w = 106, .h = 34 };
    const yes: gfx.Rect = .{ .x = s.w - 130, .y = 186, .w = 108, .h = 34 };
    look.button(p, no, "Cancel", .plain, s.hit(no, 1, 0));
    look.button(p, yes, "Allow", .main, s.hit(yes, 2, 0));
}
fn act(s: *wl.Surf, id: u32, _: usize, _: u32) void {
    if (id == 1) return finish(false);
    send();
    s.redraw();
}
fn key(s: *wl.Surf, k: wl.Key) void {
    switch (k.sym) {
        c.XKB_KEY_Escape => return finish(false),
        c.XKB_KEY_Return, c.XKB_KEY_KP_Enter => send(),
        c.XKB_KEY_BackSpace => while (typed_n > 0) {
            typed_n -= 1;
            const ch = typed[typed_n];
            typed[typed_n] = 0;
            if (ch & 0xc0 != 0x80) break;
        },
        else => if (!k.mods.ctrl and !k.mods.alt and typed_n + k.text.len < typed.len - 1) {
            @memcpy(typed[typed_n..][0..k.text.len], k.text);
            typed_n += k.text.len;
        },
    }
    s.redraw();
}
