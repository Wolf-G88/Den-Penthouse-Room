//! Programs that want to see the screen and use the mouse and keyboard, such
//! as one for a VR headset: the RemoteDesktop part of the desktop portal.
//!
//! The picture is still made by the portal for wlroots desktops. A program
//! has one session for picture and control, which the portal splits: control
//! comes here, the choice of a screen goes there. So each session that opens
//! here is opened there too, under the same name.
const std = @import("std");
const bus = @import("bus.zig");
const wl = @import("wl.zig");
const c = wl.c;
const look = @import("look.zig");
const room = @import("room.zig");
const panel = @import("panel.zig");
const pop = @import("pop.zig");
const apps = @import("apps.zig");
const hands = @import("hands.zig");
const common = @import("common");
const conf = common.conf;
const gfx = common.gfx;
const posix = std.posix;
const gpa = std.heap.c_allocator;
const eql = std.mem.eql;

const our_name = "org.freedesktop.impl.portal.desktop.denroom";
const wlr_name = "org.freedesktop.impl.portal.desktop.wlr";
const portal = "/org/freedesktop/portal/desktop";
const face = "org.freedesktop.impl.portal.RemoteDesktop";
const cast = "org.freedesktop.impl.portal.ScreenCast";
const session = "org.freedesktop.impl.portal.Session";
const props = "org.freedesktop.DBus.Properties";
/// Where the screen chooser asks; see `chooser`.
const choice_path = "/org/den_room/screens";
const choice_face = "org.den_room.Screens";

// What the answer to a question of the portal can be.
const yes = 0;
const refused = 1;
const failed = 2;

/// The programs that needn't ask again: remote.conf, a random word for each
/// and the program's name. The portal hands the word back to us next time.
pub const allowed = struct {
    const file = "remote.conf";
    const most = 40;
    pub fn list(a: std.mem.Allocator) []const conf.Line {
        var o: std.ArrayList(conf.Line) = .empty;
        const t = conf.read(a, file) orelse return &.{};
        var it = std.mem.splitScalar(u8, t, '\n');
        while (it.next()) |l| if (conf.split(l)) |x| o.append(a, x) catch break;
        return o.items;
    }
    fn has(id: []const u8) bool {
        var ar: std.heap.ArenaAllocator = .init(gpa);
        defer ar.deinit();
        for (list(ar.allocator())) |x| if (eql(u8, x.key, id)) return true;
        return false;
    }
    fn add(id: []const u8, name: []const u8) !void {
        var ar: std.heap.ArenaAllocator = .init(gpa);
        defer ar.deinit();
        const l = list(ar.allocator());
        // The oldest go, for programs that never bring their word back.
        for (l[0..(l.len + 1) -| most]) |x| conf.set(file, x.key, null) catch {};
        try conf.set(file, id, name);
    }
    pub fn drop(id: []const u8) void {
        conf.set(file, id, null) catch {};
    }
};

const Ses = struct {
    path: []const u8,
    /// Who opened it: the portal. Nobody else may use it.
    owner: []const u8,
    name: []const u8 = "",
    /// Kinds of control asked for: 1 keyboard, 2 mouse.
    kinds: u32 = 3,
    /// How long the program wants its permission remembered; 2 for good.
    keep: u32 = 0,
    word: []const u8 = "",
    screen: []const u8 = "",
    ok: bool = false,
    /// The user said no, or it ended while a question was open.
    no: bool = false,
    /// Its screen was chosen, or is being asked about.
    asked_screen: bool = false,
    live: bool = false,
    streams: [4]Stream = undefined,
    n_streams: usize = 0,
};
const Stream = struct { node: u32, x: i32 = 0, y: i32 = 0, w: i32 = 0, h: i32 = 0, kind: u32 = 1 };
var all: std.ArrayList(*Ses) = .empty;
/// Permissions that last until the program ends are only kept here.
var brief: std.ArrayList([]const u8) = .empty;

fn dupe(s: []const u8) []const u8 {
    return gpa.dupe(u8, s) catch @panic("oom");
}
fn put(slot: *[]const u8, s: []const u8) void {
    const new = if (s.len > 0) dupe(s) else "";
    if (slot.len > 0) gpa.free(slot.*);
    slot.* = new;
}
fn find(path: []const u8) ?*Ses {
    for (all.items) |s| if (eql(u8, s.path, path)) return s;
    return null;
}

pub fn init() void {
    const l = &bus.session;
    if (!l.up or !hands.able()) return;
    if (!(l.b.requestName(our_name) catch false)) return;
    l.b.match("type='signal',sender='" ++ wlr_name ++ "',interface='" ++ session ++ "',member='Closed'");
    l.takers.append(gpa, take) catch {};
}
fn take(l: *bus.Line, m: *const bus.Msg) bool {
    if (m.kind == 4) {
        // The picture ended, for example because the screen was unplugged.
        if (!eql(u8, m.iface, session) or !eql(u8, m.member, "Closed")) return false;
        if (find(m.path)) |s| end(s, true, false);
        return true;
    }
    if (m.kind != 1) return false;
    if (eql(u8, m.path, choice_path) and m.is(choice_face, "Choose")) {
        choose(m);
        return true;
    }
    if (find(m.path)) |s| if (m.is(session, "Close") and eql(u8, m.sender, s.owner)) {
        l.b.reply(m, "", "") catch {};
        end(s, false, true);
        return true;
    };
    if (m.is("org.freedesktop.impl.portal.Request", "Close")) for (asks.items) |*a| if (eql(u8, a.req, m.path)) {
        l.b.reply(m, "", "") catch {};
        a.gone = true;
        next();
        return true;
    };
    if (!eql(u8, m.path, portal)) return false;
    if (eql(u8, m.iface, props)) return property(l, m);
    if (!eql(u8, m.iface, face)) return false;
    call(l, m) catch l.b.fail(m, "org.freedesktop.DBus.Error.InvalidArgs", "Not understood") catch {};
    return true;
}
fn property(l: *bus.Line, m: *const bus.Msg) bool {
    var r: bus.Reader = .{ .d = m.body };
    if (!eql(u8, r.str() catch return false, face)) return false;
    var w: bus.Writer = .{ .a = gpa };
    defer w.b.deinit(gpa);
    const list = [_]struct { []const u8, u32 }{ .{ "AvailableDeviceTypes", 3 }, .{ "version", 2 } };
    if (eql(u8, m.member, "GetAll")) {
        const a = w.begin(8);
        for (list) |x| {
            w.entry(x[0], "u");
            w.u32_(x[1]);
        }
        w.end(a);
        l.b.reply(m, "a{sv}", w.b.items) catch {};
        return true;
    }
    if (!eql(u8, m.member, "Get")) return false;
    const k = r.str() catch return false;
    for (list) |x| if (eql(u8, k, x[0])) {
        w.sig("u");
        w.u32_(x[1]);
        l.b.reply(m, "v", w.b.items) catch {};
        return true;
    };
    return false;
}

fn call(l: *bus.Line, m: *const bus.Msg) !void {
    var r: bus.Reader = .{ .d = m.body };
    if (std.mem.startsWith(u8, m.member, "Notify")) {
        const s = find(try r.str()) orelse return error.Bad;
        if (!s.live or !eql(u8, s.owner, m.sender)) return error.Bad;
        _ = try r.skip("a{sv}", 0);
        try notify(s, m.member[6..], &r);
        return l.b.reply(m, "", "");
    }
    const req = try r.str();
    const path = try r.str();
    const app = try r.str();
    if (eql(u8, m.member, "CreateSession")) {
        if (find(path) != null or all.items.len >= 32) return error.Bad;
        const s = try gpa.create(Ses);
        s.* = .{ .path = dupe(path), .owner = dupe(m.sender) };
        try all.append(gpa, s);
        whoIs(s, app);
        var w: bus.Writer = .{ .a = gpa };
        defer w.b.deinit(gpa);
        for ([_][]const u8{ req, path, app }) |x| w.str(x);
        w.end(w.begin(8));
        // Without that portal there is control but no picture.
        return l.call(wlr_name, portal, cast, "CreateSession", "oosa{sv}", w.b.items, onJoined, @intFromPtr(hold(m)));
    }
    const s = find(path) orelse return error.Bad;
    if (!eql(u8, s.owner, m.sender)) return error.Bad;
    if (eql(u8, m.member, "SelectDevices")) {
        try options(s, &r);
        return answer(m, yes);
    }
    if (eql(u8, m.member, "Start")) {
        if (s.no) return answer(m, refused);
        if (s.ok) return start(m);
        return ask(.{ .ses = s, .msg = hold(m), .req = dupe(req), .starts = true });
    }
    return error.Bad;
}
/// What is needed to answer a call later on.
fn hold(m: *const bus.Msg) *bus.Msg {
    const h = gpa.create(bus.Msg) catch @panic("oom");
    h.* = .{ .raw = &.{}, .kind = 1, .no_reply = m.no_reply, .serial = m.serial, .sender = dupe(m.sender), .path = "" };
    // The body holds the names a later call repeats.
    h.raw = gpa.dupe(u8, m.body) catch @panic("oom");
    h.body = h.raw;
    return h;
}
fn letGo(h: *bus.Msg) void {
    gpa.free(h.sender);
    h.deinit();
    gpa.destroy(h);
}
fn answer(m: *const bus.Msg, code: u32) !void {
    var w: bus.Writer = .{ .a = gpa };
    defer w.b.deinit(gpa);
    w.u32_(code);
    w.end(w.begin(8));
    try bus.session.b.reply(m, "ua{sv}", w.b.items);
}
fn onJoined(_: ?*const bus.Msg, p: usize) void {
    const h: *bus.Msg = @ptrFromInt(p);
    defer letGo(h);
    answer(h, yes) catch {};
}

/// Puts a name to it that means something to the user.
fn whoIs(s: *Ses, app: []const u8) void {
    if (app.len > 0) return named(s, app);
    // The session is called after the program's own name on the bus.
    const at = std.mem.indexOf(u8, s.path, "/session/") orelse return;
    const rest = s.path[at + 9 ..];
    var b: [64]u8 = undefined;
    const who = std.fmt.bufPrint(&b, ":{s}", .{rest[0 .. std.mem.indexOfScalar(u8, rest, '/') orelse rest.len]}) catch return;
    std.mem.replaceScalar(u8, @constCast(who), '_', '.');
    var w: bus.Writer = .{ .a = gpa };
    defer w.b.deinit(gpa);
    w.str(who);
    bus.session.call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "GetConnectionUnixProcessID", "s", w.b.items, onPid, @intFromPtr(s));
}
fn onPid(m: ?*const bus.Msg, p: usize) void {
    var r: bus.Reader = .{ .d = (m orelse return).body };
    const pid = r.u32_() catch return;
    const s = for (all.items) |x| {
        if (@intFromPtr(x) == p) break x;
    } else return;
    var pb: [64]u8 = undefined;
    var b: [4096]u8 = undefined;
    const t = std.fs.cwd().readFile(std.fmt.bufPrint(&pb, "/proc/{d}/cmdline", .{pid}) catch return, &b) catch return;
    var it = std.mem.tokenizeScalar(u8, t, 0);
    const first = std.fs.path.basename(it.next() orelse return);
    // A script is known by its own name, not by what runs it.
    if (std.mem.startsWith(u8, first, "python") or eql(u8, first, "node") or eql(u8, first, "sh") or eql(u8, first, "bash")) {
        while (it.next()) |x| if (x[0] != '-') return named(s, std.fs.path.basename(x));
    }
    named(s, first);
}
fn named(s: *Ses, raw: []const u8) void {
    var b: [80]u8 = undefined;
    const n = if (apps.ofWindow(raw)) |a| a.name else raw;
    var end_ = @min(n.len, b.len);
    while (end_ > 0 and end_ < n.len and n[end_] & 0xc0 == 0x80) end_ -= 1;
    for (n[0..end_], 0..) |ch, i| b[i] = if (ch < 32) ' ' else ch;
    put(&s.name, std.mem.trim(u8, b[0..end_], " "));
}
fn nameOf(s: *const Ses) []const u8 {
    return if (s.name.len > 0) s.name else "A program";
}

fn options(s: *Ses, r: *bus.Reader) !void {
    // Allowed so far; asking for more afterwards needs a new answer.
    const had = s.ok;
    const before = s.kinds;
    defer if (had and s.kinds & ~before != 0) {
        s.ok = false;
    };
    const e = try r.array(8);
    while (r.i < e) {
        try r.pad(8);
        const k = try r.str();
        const t = try r.sig();
        if (eql(u8, k, "types") and eql(u8, t, "u")) {
            const v = try r.u32_() & 3;
            if (v != 0) s.kinds = v;
        } else if (eql(u8, k, "persist_mode") and eql(u8, t, "u")) {
            s.keep = @min(2, try r.u32_());
        } else if (eql(u8, k, "restore_data") and eql(u8, t, "(suv)")) {
            try r.pad(8);
            const vendor = try r.str();
            const version = try r.u32_();
            const v = try r.sig();
            if (eql(u8, vendor, "denroom") and version == 1 and eql(u8, v, "a{sv}")) try known(s, r) else _ = try r.skip(v, 0);
        } else _ = try r.skip(t, 0);
    }
}
/// It was allowed before, and brings the word it got then.
fn known(s: *Ses, r: *bus.Reader) !void {
    const e = try r.array(8);
    var kinds: u32 = 0;
    var word: []const u8 = "";
    var on: []const u8 = "";
    while (r.i < e) {
        try r.pad(8);
        const k = try r.str();
        const t = try r.sig();
        if (eql(u8, t, "s")) {
            const v = try r.str();
            if (eql(u8, k, "word")) word = v;
            if (eql(u8, k, "screen")) on = v;
        } else if (eql(u8, k, "kinds") and eql(u8, t, "u")) kinds = try r.u32_() else _ = try r.skip(t, 0);
    }
    if (word.len != 32) return;
    if (!isKept(word)) return;
    put(&s.word, word);
    put(&s.screen, on);
    // Asking for more than it was given needs a new answer.
    s.ok = s.kinds & ~kinds == 0;
}

fn isKept(word: []const u8) bool {
    for (brief.items) |x| if (eql(u8, x, word)) return true;
    return allowed.has(word);
}

fn notify(s: *Ses, what: []const u8, r: *bus.Reader) !void {
    const mouse = s.kinds & 2 != 0;
    const keys = s.kinds & 1 != 0;
    const What = enum { PointerMotion, PointerMotionAbsolute, PointerButton, PointerAxis, PointerAxisDiscrete, KeyboardKeycode, KeyboardKeysym };
    const w = std.meta.stringToEnum(What, what) orelse return error.Bad;
    if (!(if (w == .KeyboardKeycode or w == .KeyboardKeysym) keys else mouse)) return error.Bad;
    switch (w) {
        .PointerMotion => {
            const x = try r.f64_();
            hands.moveBy(x, try r.f64_());
        },
        .PointerMotionAbsolute => {
            const node = try r.u32_();
            const x = try r.f64_();
            const y = try r.f64_();
            const on = for (s.streams[0..s.n_streams]) |*t| {
                if (t.node == node) break t;
            } else return error.Bad;
            hands.moveTo(x + @as(f64, @floatFromInt(on.x)), y + @as(f64, @floatFromInt(on.y)));
        },
        .PointerButton => {
            const b = try r.i32_();
            if (b < c.BTN_MISC or b > 0x2ff) return error.Bad;
            hands.button(@intCast(b), try r.u32_() != 0);
        },
        .PointerAxis => {
            const x = try r.f64_();
            hands.scroll(x, try r.f64_(), false);
        },
        .PointerAxisDiscrete => {
            const axis = try r.u32_();
            hands.wheel(axis, try r.i32_());
        },
        .KeyboardKeycode, .KeyboardKeysym => {
            const k = std.math.cast(u32, try r.i32_()) orelse return error.Bad;
            const press = try r.u32_() != 0;
            if (w == .KeyboardKeycode) hands.key(k, press) else hands.sym(k, press);
        },
    }
}

fn start(m: *const bus.Msg) void {
    const h = hold(m);
    // The other portal gets the same call: same names, same types.
    bus.session.call(wlr_name, portal, cast, "Start", "oossa{sv}", m.body, onPicture, @intFromPtr(h));
}
fn onPicture(m: ?*const bus.Msg, p: usize) void {
    const h: *bus.Msg = @ptrFromInt(p);
    defer letGo(h);
    var r: bus.Reader = .{ .d = h.body };
    _ = r.str() catch return;
    const s = find(r.str() catch return) orelse return answer(h, failed) catch {};
    var code: u32 = yes;
    if (m) |x| code = picture(s, x.body) catch failed else if (s.screen.len > 0) code = failed;
    if (code != yes) {
        std.log.warn("remote control: no picture of {s} for {s}", .{ s.screen, nameOf(s) });
        answer(h, code) catch {};
        return;
    }
    s.live = true;
    hands.take();
    panel.redraw();
    std.log.info("remote control: {s} has started", .{nameOf(s)});
    var w: bus.Writer = .{ .a = gpa };
    defer w.b.deinit(gpa);
    result(s, &w);
    bus.session.b.reply(h, "ua{sv}", w.b.items) catch {};
}
/// Reads which streams there are.
fn picture(s: *Ses, body: []const u8) !u32 {
    var r: bus.Reader = .{ .d = body };
    const code = try r.u32_();
    if (code != yes) return code;
    const e = try r.array(8);
    while (r.i < e) {
        try r.pad(8);
        const k = try r.str();
        const t = try r.sig();
        if (!eql(u8, k, "streams") or !eql(u8, t, "a(ua{sv})")) {
            _ = try r.skip(t, 0);
            continue;
        }
        const se = try r.array(8);
        while (r.i < se) {
            try r.pad(8);
            var o: Stream = .{ .node = try r.u32_() };
            const oe = try r.array(8);
            while (r.i < oe) {
                try r.pad(8);
                const ok = try r.str();
                const ot = try r.sig();
                if (eql(u8, ot, "(ii)")) {
                    try r.pad(8);
                    const a = try r.i32_();
                    const b = try r.i32_();
                    if (eql(u8, ok, "position")) {
                        o.x = a;
                        o.y = b;
                    }
                    if (eql(u8, ok, "size")) {
                        o.w = a;
                        o.h = b;
                    }
                } else if (eql(u8, ok, "source_type") and eql(u8, ot, "u")) o.kind = try r.u32_() else _ = try r.skip(ot, 0);
            }
            if (s.n_streams == s.streams.len) continue;
            s.streams[s.n_streams] = o;
            s.n_streams += 1;
        }
    }
    return if (s.n_streams > 0) yes else failed;
}
fn result(s: *const Ses, w: *bus.Writer) void {
    w.u32_(yes);
    const a = w.begin(8);
    w.entry("devices", "u");
    w.u32_(s.kinds);
    w.entry("clipboard_enabled", "b");
    w.u32_(0);
    if (s.n_streams > 0) {
        w.entry("streams", "a(ua{sv})");
        const l = w.begin(8);
        for (s.streams[0..s.n_streams]) |o| {
            w.pad(8);
            w.u32_(o.node);
            const d = w.begin(8);
            for ([_]struct { []const u8, i32, i32 }{ .{ "position", o.x, o.y }, .{ "size", o.w, o.h } }) |x| {
                w.entry(x[0], "(ii)");
                w.pad(8);
                w.i32_(x[1]);
                w.i32_(x[2]);
            }
            w.entry("source_type", "u");
            w.u32_(o.kind);
            w.end(d);
        }
        w.end(l);
    }
    const keep = if (s.word.len > 0) s.keep else 0;
    w.entry("persist_mode", "u");
    w.u32_(keep);
    if (keep > 0) {
        w.entry("restore_data", "(suv)");
        w.pad(8);
        w.str("denroom");
        w.u32_(1);
        w.sig("a{sv}");
        const d = w.begin(8);
        w.entry("word", "s");
        w.str(s.word);
        w.entry("screen", "s");
        w.str(s.screen);
        w.entry("kinds", "u");
        w.u32_(s.kinds);
        w.end(d);
    }
    w.end(a);
}
/// `tell` lets the program know, `other` ends the picture too.
fn end(s: *Ses, tell: bool, other: bool) void {
    for (all.items, 0..) |x, i| if (x == s) {
        _ = all.swapRemove(i);
        break;
    };
    if (tell) bus.session.emit(s.path, session, "Closed", "", "");
    if (other) bus.session.call(wlr_name, s.path, session, "Close", "", "", null, 0);
    if (s.live) {
        std.log.info("remote control: {s} has ended", .{nameOf(s)});
        panel.redraw();
    }
    for (all.items) |x| {
        if (x.live) break;
    } else hands.letGo();
    var waiting = false;
    for (asks.items) |*a| if (a.ses == s) {
        a.ses = null;
        a.gone = true;
        waiting = true;
    };
    for ([_]*[]const u8{ &s.path, &s.owner, &s.name, &s.word, &s.screen }) |x| if (x.len > 0) gpa.free(x.*);
    gpa.destroy(s);
    if (waiting) next();
}

// The sign on the panel

pub fn inControl() bool {
    return firstLive() != null;
}
fn firstLive() ?*Ses {
    for (all.items) |s| if (s.live) return s;
    return null;
}
pub fn firstName() []const u8 {
    return nameOf(firstLive() orelse return "A program");
}
pub fn firstUses() []const u8 {
    return using((firstLive() orelse return "mouse and keyboard").kinds);
}
fn using(kinds: u32) []const u8 {
    return switch (kinds) {
        1 => "keyboard",
        2 => "mouse",
        else => "mouse and keyboard",
    };
}
/// The menu of that sign: who it is, and a way to end it.
pub fn rows(a: std.mem.Allocator) void {
    for (all.items) |s| if (s.live) {
        pop.add(.{ .label = std.fmt.allocPrint(a, "{s} is in control", .{nameOf(s)}) catch "A program is in control" });
        pop.add(.{ .label = "Stop it now", .go = stop, .arg = @intFromPtr(s), .danger = true });
        if (s.word.len > 0) pop.add(.{ .label = "Stop it, and ask next time", .go = stopAndAsk, .arg = @intFromPtr(s), .danger = true });
        pop.add(.{ .label = "", .line = true });
    };
}
/// It may have ended while the menu was open.
fn still(p: usize) ?*Ses {
    for (all.items) |s| if (@intFromPtr(s) == p) return s;
    return null;
}
fn stop(p: usize) void {
    end(still(p) orelse return, true, true);
}
fn stopAndAsk(p: usize) void {
    const s = still(p) orelse return;
    for (brief.items, 0..) |x, i| if (eql(u8, x, s.word)) {
        gpa.free(brief.swapRemove(i));
        break;
    };
    allowed.drop(s.word);
    end(s, true, true);
}

/// The list of allowed programs may have changed: who is off it stops now.
pub fn recheck() void {
    var i = all.items.len;
    while (i > 0) {
        i -= 1;
        const s = all.items[i];
        if (s.word.len == 0 or !s.ok or isKept(s.word)) continue;
        end(s, true, true);
        i = @min(i, all.items.len);
    }
}

// Which screen

/// `den-room-shell choose-screen`, which the portal for the picture runs to
/// learn which screen to show. Prints its name, or nothing for no.
pub fn chooser() u8 {
    var b = common.dbus.Bus.connect() catch return 1;
    b.patience = -1;
    const m = b.ask(our_name, choice_path, choice_face, "Choose", "", "") catch return 1;
    defer m.deinit();
    var r: bus.Reader = .{ .d = m.body };
    const name = r.str() catch return 1;
    if (name.len == 0) return 1;
    const out = std.fs.File.stdout();
    out.writeAll(name) catch return 1;
    out.writeAll("\n") catch return 1;
    return 0;
}
fn usable(s: *const room.Screen) bool {
    return !s.off and !s.twin;
}
fn count() usize {
    var n: usize = 0;
    for (room.st.screens.items) |*s| n += @intFromBool(usable(s));
    return n;
}
fn isThere(name: []const u8) bool {
    for (room.st.screens.items) |*s| if (usable(s) and eql(u8, s.name, name)) return true;
    return false;
}
fn only() []const u8 {
    for (room.st.screens.items) |*s| if (usable(s)) return s.name;
    return "";
}
fn sayScreen(m: *const bus.Msg, name: []const u8) void {
    var w: bus.Writer = .{ .a = gpa };
    defer w.b.deinit(gpa);
    w.str(name);
    bus.session.b.reply(m, "s", w.b.items) catch {};
}
fn choose(m: *const bus.Msg) void {
    // The other portal does one thing at a time, so this is about the newest
    // session that has no screen yet, or else about plain screen sharing.
    var i = all.items.len;
    const s = while (i > 0) {
        i -= 1;
        const x = all.items[i];
        if (!x.live and !x.no and !x.asked_screen) break x;
    } else null;
    if (s) |x| {
        x.asked_screen = true;
        if (x.ok and (isThere(x.screen) or count() == 1)) {
            if (!isThere(x.screen)) put(&x.screen, only());
            return sayScreen(m, x.screen);
        }
        x.ok = false;
    } else if (count() < 2) return sayScreen(m, only());
    ask(.{ .ses = s, .msg = hold(m), .req = dupe("") });
}

// The question

const Ask = struct {
    /// Null for plain screen sharing.
    ses: ?*Ses,
    msg: *bus.Msg,
    req: []const u8,
    /// Asked at the start, without a screen to choose.
    starts: bool = false,
    /// No answer is wanted any more.
    gone: bool = false,
};
var asks: std.ArrayList(Ask) = .empty;
var surf: ?*wl.Surf = null;
var remember = true;
var picked: []const u8 = "";
const W = 460;
const do: wl.Do = .{ .draw = draw, .act = act, .closed = closed };

fn ask(a: Ask) void {
    asks.append(gpa, a) catch return;
    if (asks.items.len == 1) open();
}
fn drop(a: Ask) void {
    letGo(a.msg);
    gpa.free(a.req);
}
/// Clears away what nobody waits for and shows the next question.
fn next() void {
    const first = if (asks.items.len > 0) asks.items[0].msg else null;
    var i: usize = 0;
    while (i < asks.items.len) {
        const a = asks.items[i];
        if (!a.gone) {
            i += 1;
            continue;
        }
        _ = asks.orderedRemove(i);
        if (a.starts) answer(a.msg, refused) catch {} else sayScreen(a.msg, "");
        if (a.ses) |s| s.no = true;
        drop(a);
    }
    if (asks.items.len > 0 and asks.items[0].msg == first and surf != null) return;
    if (surf) |x| x.close();
    surf = null;
    if (asks.items.len > 0) open();
}
fn chips() bool {
    return asks.items.len > 0 and !asks.items[0].starts and count() > 1;
}
fn canKeep() bool {
    return asks.items.len > 0 and if (asks.items[0].ses) |s| s.keep > 0 else false;
}
fn tall() i32 {
    return 150 + @as(i32, if (chips()) 44 else 0) + @as(i32, if (canKeep()) 38 else 0);
}
fn open() void {
    const o = panel.outHere() orelse return;
    remember = true;
    const was = if (asks.items[0].ses) |s| s.screen else "";
    put(&picked, if (isThere(was)) was else if (o.name.len > 0 and isThere(o.name)) o.name else only());
    const a = panel.area(o);
    const h = tall();
    const z = @min(wl.zoom("den-room-question"), @min(@as(f32, @floatFromInt(a.w - 16)) / W, @as(f32, @floatFromInt(a.h - 16)) / @as(f32, @floatFromInt(h))));
    pop.close();
    surf = wl.Surf.layered(.{
        .name = "den-room-question",
        .do = &do,
        .layer = c.ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY,
        .anchor = c.ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT,
        .zone = -1,
        .margin = .{ a.y + @divTrunc(a.h - wl.times(h, z), 3), 0, 0, a.x + @divTrunc(a.w - wl.times(W, z), 2) },
        .w = W,
        .h = h,
        .out = o,
        .zoom = z,
        // Without the keys, so that Enter meant for a program allows nothing.
        .keys = c.ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE,
    });
}
/// The screens have other places or sizes now.
pub fn moved() void {
    if (surf) |x| {
        x.close();
        surf = null;
        open();
    } else if (asks.items.len > 0) open();
}
fn closed(_: *wl.Surf) void {
    surf = null;
    // Its screen went away; `moved` opens it again on another.
}
fn draw(s: *wl.Surf, p: *wl.Paint) void {
    const th = &look.th;
    const fs = look.font();
    look.card(p, .{ .w = s.w, .h = s.h }, true);
    if (asks.items.len == 0) return;
    const a = asks.items[0];
    look.sign(p, .screen, 22, 20, 32, th.alert_shine);
    _ = p.text(.{ .x = 70, .y = 14, .w = s.w - 86, .h = 28 }, if (a.ses != null) "Allow remote control?" else "Share a screen?", fs + 3, th.text, .{ .bold = true });
    var b: [200]u8 = undefined;
    const line = if (a.ses) |x| std.fmt.bufPrint(&b, "{s} wants to {s}use your {s}.", .{ nameOf(x), if (a.starts) "" else "see your screen and ", using(x.kinds) }) catch "" else "A program wants to show a screen. Which one?";
    var lines: [2][]const u8 = undefined;
    const n = pop.wrap(p, line, fs, s.w - 92, &lines);
    for (lines[0..n], 0..) |l, i| _ = p.text(.{ .x = 70, .y = 44 + @as(i32, @intCast(i)) * 24, .w = s.w - 86, .h = 24 }, l, fs, th.dim, .{});
    var y: i32 = 98;
    if (chips()) {
        const k: i32 = @intCast(count());
        const w = @divTrunc(s.w - 92 - 8 * (k - 1), k);
        var x: i32 = 70;
        for (room.st.screens.items, 0..) |*o, i| if (usable(o)) {
            const r: gfx.Rect = .{ .x = x, .y = y, .w = w, .h = 34 };
            look.button(p, r, o.name, if (eql(u8, o.name, picked)) .main else .plain, s.hit(r, 4, i));
            x += w + 8;
        };
        y += 44;
    }
    if (canKeep()) {
        const r: gfx.Rect = .{ .x = 62, .y = y - 3, .w = s.w - 78, .h = 32 };
        look.knob(p, .{ .x = 70, .y = y, .w = 52, .h = 26 }, remember, s.hit(r, 3, 0));
        _ = p.text(.{ .x = 134, .y = y, .w = s.w - 150, .h = 26 }, if (asks.items[0].ses.?.keep == 2) "Don't ask again for this program" else "Don't ask again until it is closed", fs, th.text, .{});
    }
    const no: gfx.Rect = .{ .x = s.w - 292, .y = s.h - 50, .w = 130, .h = 34 };
    const ok: gfx.Rect = .{ .x = s.w - 152, .y = s.h - 50, .w = 130, .h = 34 };
    look.button(p, no, "Don't allow", .plain, s.hit(no, 1, 0));
    look.button(p, ok, "Allow", .main, s.hit(ok, 2, 0));
}
fn act(s: *wl.Surf, id: u32, arg: usize, _: u32) void {
    if (asks.items.len == 0) return;
    switch (id) {
        3 => remember = !remember,
        4 => if (arg < room.st.screens.items.len) put(&picked, room.st.screens.items[arg].name),
        1 => {
            asks.items[0].gone = true;
            return next();
        },
        else => return allow(),
    }
    s.redraw();
}
fn allow() void {
    const a = asks.orderedRemove(0);
    defer drop(a);
    if (a.ses) |s| {
        s.ok = true;
        if (!a.starts) put(&s.screen, picked);
        if (s.keep > 0 and remember) grant(s) else put(&s.word, "");
        if (a.starts) start(a.msg);
    }
    if (!a.starts) sayScreen(a.msg, picked);
    if (surf) |x| x.close();
    surf = null;
    if (asks.items.len > 0) open();
}
/// Gives it a word that says it was allowed.
fn grant(s: *Ses) void {
    var raw: [16]u8 = undefined;
    std.crypto.random.bytes(&raw);
    const word = std.fmt.bytesToHex(raw, .lower);
    put(&s.word, &word);
    if (s.keep == 2) allowed.add(&word, nameOf(s)) catch {
        // Not written down, so it asks again next time.
        put(&s.word, "");
    } else brief.append(gpa, dupe(&word)) catch {};
}

test "more than was allowed is asked about again" {
    var w: bus.Writer = .{ .a = gpa };
    defer w.b.deinit(gpa);
    const a = w.begin(8);
    w.entry("types", "u");
    w.u32_(3);
    w.end(a);
    for ([_]u32{ 2, 3 }) |had| {
        var s: Ses = .{ .path = "", .owner = "", .ok = true, .kinds = had };
        var r: bus.Reader = .{ .d = w.b.items };
        try options(&s, &r);
        try std.testing.expectEqual(had == 3, s.ok);
    }
}
test "an answer reads back as the permission it gave" {
    var s: Ses = .{ .path = "", .owner = "", .word = "0123456789abcdef0123456789abcdef", .screen = "DP-1", .keep = 2, .n_streams = 1 };
    s.streams[0] = .{ .node = 7, .x = 1920, .w = 1280, .h = 720 };
    var w: bus.Writer = .{ .a = gpa };
    defer w.b.deinit(gpa);
    result(&s, &w);
    var back: Ses = .{ .path = "", .owner = "" };
    try std.testing.expectEqual(@as(u32, yes), try picture(&back, w.b.items));
    try std.testing.expectEqual(@as(usize, 1), back.n_streams);
    try std.testing.expectEqual(s.streams[0], back.streams[0]);
    // The word counts only while it is kept.
    var r: bus.Reader = .{ .d = w.b.items };
    _ = try r.u32_();
    try brief.append(gpa, s.word);
    defer brief.clearAndFree(gpa);
    try options(&back, &r);
    try std.testing.expect(back.ok);
    try std.testing.expectEqualStrings("DP-1", back.screen);
    brief.clearRetainingCapacity();
    var other: Ses = .{ .path = "", .owner = "" };
    r = .{ .d = w.b.items };
    _ = try r.u32_();
    try options(&other, &r);
    try std.testing.expect(!other.ok);
}
