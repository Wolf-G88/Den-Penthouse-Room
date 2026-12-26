//! Notifications from other programs (org.freedesktop.Notifications): cards
//! in the corner, a list behind the bell, and do not disturb. Kept in memory
//! only, never written down.
const std = @import("std");
const bus = @import("bus.zig");
const wl = @import("wl.zig");
const c = wl.c;
const look = @import("look.zig");
const apps = @import("apps.zig");
const pop = @import("pop.zig");
const panel = @import("panel.zig");
const run = @import("run.zig");
const room = @import("room.zig");
const main = @import("main.zig");
const gfx = @import("common").gfx;
const Surf = wl.Surf;
const Paint = wl.Paint;
const gpa = std.heap.c_allocator;

const face = "org.freedesktop.Notifications";
const path = "/org/freedesktop/Notifications";
const W = 360;

const Note = struct {
    id: u32,
    app: []const u8,
    icon: []const u8,
    head: []const u8,
    body: []const u8,
    actions: []const [2][]const u8 = &.{},
    arena: std.heap.ArenaAllocator,
    time: i64,
    urgent: bool = false,
    ms: i64 = 6000,
    surf: ?*Surf = null,
    closed: bool = false,
    /// Ours: what a click runs.
    run: []const u8 = "",
};
var list: std.ArrayList(*Note) = .empty;
var ids: u32 = 0;
pub var quiet = false;
pub var unseen: u32 = 0;

pub fn init() void {
    const l = &bus.session;
    if (!l.up) return;
    if (!(l.b.requestName(face) catch false)) return;
    l.takers.append(gpa, take) catch {};
}
pub fn setQuiet(on: bool) void {
    quiet = on;
    panel.redraw();
    if (pop.cur) |s| s.redraw();
}
fn take(l: *bus.Line, m: *const bus.Msg) bool {
    if (m.kind != 1 or !std.mem.eql(u8, m.path, path)) return false;
    var w: bus.Writer = .{ .a = gpa };
    defer w.b.deinit(gpa);
    if (m.is(face, "GetCapabilities")) {
        const a = w.begin(4);
        for ([_][]const u8{ "body", "actions", "icon-static", "persistence" }) |s| w.str(s);
        w.end(a);
        l.b.reply(m, "as", w.b.items) catch {};
    } else if (m.is(face, "GetServerInformation")) {
        for ([_][]const u8{ "Den Penthouse Room", "Wolf Tech", @import("options").version, "1.2" }) |s| w.str(s);
        l.b.reply(m, "ssss", w.b.items) catch {};
    } else if (m.is(face, "CloseNotification")) {
        var r: bus.Reader = .{ .d = m.body };
        const id = r.u32_() catch return false;
        l.b.reply(m, "", "") catch {};
        if (byId(id)) |n| {
            closeCard(n, 3);
            drop(n);
        }
    } else if (m.is(face, "Notify")) {
        const n = read(m) catch return false;
        w.u32_(n.id);
        l.b.reply(m, "u", w.b.items) catch {};
        show(n);
    } else return false;
    return true;
}
fn byId(id: usize) ?*Note {
    for (list.items) |n| if (n.id == id) return n;
    return null;
}
fn read(m: *const bus.Msg) !*Note {
    var r: bus.Reader = .{ .d = m.body };
    var ar: std.heap.ArenaAllocator = .init(gpa);
    errdefer ar.deinit();
    const a = ar.allocator();
    const app = try r.str();
    const replaces = try r.u32_();
    var icon = try r.str();
    const head = try r.str();
    const body = try r.str();
    var acts: std.ArrayList([2][]const u8) = .empty;
    const ae = try r.array(4);
    while (r.i < ae) {
        const k = try r.str();
        const v = try r.str();
        if (acts.items.len < 4) try acts.append(a, .{ try a.dupe(u8, k), try a.dupe(u8, v) });
    }
    var urgent = false;
    const he = try r.array(8);
    while (r.i < he) {
        try r.pad(8);
        const k = try r.str();
        const s = try r.sig();
        if (std.mem.eql(u8, k, "urgency") and std.mem.eql(u8, s, "y")) {
            urgent = r.d[r.i] == 2;
            r.i += 1;
        } else if (std.mem.eql(u8, s, "s") and (std.mem.startsWith(u8, k, "image") or std.mem.eql(u8, k, "desktop-entry"))) {
            const v = try r.str();
            if (k[0] == 'i' or icon.len == 0) icon = v;
        } else _ = try r.skip(s, 0);
    }
    const ms: i32 = @bitCast(try r.u32_());
    if (replaces != 0) if (byId(replaces)) |old| {
        closeCard(old, 0);
        drop(old);
    };
    const n = try gpa.create(Note);
    if (replaces == 0) ids += 1;
    n.* = .{
        .id = if (replaces != 0) replaces else ids,
        .app = try a.dupe(u8, app),
        .icon = try a.dupe(u8, if (std.mem.startsWith(u8, icon, "file://")) icon[7..] else icon),
        .head = try plain(a, head),
        .body = try plain(a, body),
        .actions = acts.items,
        .time = std.time.timestamp(),
        .urgent = urgent,
        // Asked to stay, or important: stays until it is clicked.
        .ms = if (urgent or ms == 0) 0 else if (ms < 0) 6000 else std.math.clamp(ms, 1500, 60_000),
        .arena = ar,
    };
    return n;
}
/// Drops markup: the text is shown as plain text, so it can't fake anything.
fn plain(a: std.mem.Allocator, s0: []const u8) ![]const u8 {
    const s = s0[0..@min(s0.len, 2000)];
    var o: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] == '<') if (std.mem.indexOfScalarPos(u8, s, i, '>')) |e| if (e > i + 1 and (std.ascii.isAlphabetic(s[i + 1]) or s[i + 1] == '/')) {
            if (std.mem.startsWith(u8, s[i..], "<br")) try o.append(a, '\n');
            i = e + 1;
            continue;
        };
        if (s[i] == '&') {
            const hit = for ([_]struct { []const u8, u8 }{ .{ "&amp;", '&' }, .{ "&lt;", '<' }, .{ "&gt;", '>' }, .{ "&quot;", '"' }, .{ "&apos;", '\'' }, .{ "&#39;", '\'' } }) |e| {
                if (std.mem.startsWith(u8, s[i..], e[0])) break e;
            } else null;
            if (hit) |e| {
                try o.append(a, e[1]);
                i += e[0].len;
                continue;
            }
        }
        try o.append(a, if (s[i] < 32 and s[i] != '\n') ' ' else s[i]);
        i += 1;
    }
    return o.items;
}
/// A notification of our own, such as a saved screenshot. A click runs `cmd`.
pub fn say(icon: []const u8, head: []const u8, body: []const u8, cmd: []const u8) void {
    const n = gpa.create(Note) catch return;
    ids += 1;
    n.* = .{ .id = ids, .app = "Den Penthouse Room", .icon = "", .head = "", .body = "", .time = std.time.timestamp(), .arena = .init(gpa) };
    const a = n.arena.allocator();
    n.icon = a.dupe(u8, icon) catch "";
    n.head = a.dupe(u8, head) catch "";
    n.body = a.dupe(u8, body) catch "";
    n.run = a.dupe(u8, cmd) catch "";
    show(n);
}
/// One that stays until it is clicked, also while it is meant to be quiet.
pub fn warn(icon: []const u8, head: []const u8, body: []const u8) void {
    next_urgent = true;
    say(icon, head, body, "");
}
var next_urgent = false;
fn show(n: *Note) void {
    if (next_urgent) {
        next_urgent = false;
        n.urgent = true;
        n.ms = 0;
    }
    list.append(gpa, n) catch return;
    if (list.items.len > 60) {
        const o = list.items[0];
        closeCard(o, 1);
        drop(o);
    }
    unseen += 1;
    panel.redraw();
    if (quiet and !n.urgent) return;
    const o = panel.outHere() orelse return;
    var lines: [4][]const u8 = undefined;
    const p: Paint = .{ .cv = undefined, .s = 1, .w = 0, .h = 0 };
    const k: i32 = @intCast(pop.wrap(&p, n.body, look.font() - 1, W - 84, &lines));
    const h = 46 + k * (look.font() + 5) + @as(i32, if (buttons(n) > 0) 42 else 8);
    const T = c.ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP;
    const B = c.ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM;
    n.surf = Surf.layered(.{ .name = "den-room-note", .do = &card_do, .layer = c.ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, .w = W, .h = @max(h, 64), .anchor = @intCast(c.ZWLR_LAYER_SURFACE_V1_ANCHOR_RIGHT | if (panel.top()) T else B), .out = o, .margin = .{ 0, 12, 0, 0 }, .ctx = n });
    restack();
    if (n.ms > 0) run.after(n.ms, expire, n.id);
}
fn buttons(n: *Note) usize {
    var k: usize = 0;
    for (n.actions) |a| if (!std.mem.eql(u8, a[0], "default")) {
        k += 1;
    };
    return k;
}
fn restack() void {
    var y: i32 = 12;
    var i = list.items.len;
    while (i > 0) {
        i -= 1;
        const s = list.items[i].surf orelse continue;
        s.move(if (panel.top()) .{ y, 12, 0, 0 } else .{ 0, 12, y, 0 });
        y += wl.times(s.o.h, s.o.zoom) + 10;
    }
}
fn expire(id: usize) void {
    const n = byId(id) orelse return;
    if (n.surf) |s| if (wl.hover == s) return run.after(1500, expire, id);
    closeCard(n, 1);
}
fn closeCard(n: *Note, why: u32) void {
    run.cancel(expire, n.id);
    if (n.surf) |s| {
        n.surf = null;
        s.close();
        restack();
    }
    if (n.closed or why == 0) return;
    n.closed = true;
    var w: bus.Writer = .{ .a = gpa };
    defer w.b.deinit(gpa);
    w.u32_(n.id);
    w.u32_(why);
    bus.session.emit(path, face, "NotificationClosed", "uu", w.b.items);
}
fn drop(n: *Note) void {
    for (list.items, 0..) |x, i| if (x == n) {
        _ = list.orderedRemove(i);
        break;
    };
    n.arena.deinit();
    gpa.destroy(n);
}
fn invoke(n: *Note, key: []const u8) void {
    if (n.run.len > 0) run.spawn(n.run);
    for (n.actions) |a| if (std.mem.eql(u8, a[0], key)) {
        var w: bus.Writer = .{ .a = gpa };
        defer w.b.deinit(gpa);
        w.u32_(n.id);
        w.str(key);
        bus.session.emit(path, face, "ActionInvoked", "us", w.b.items);
        return;
    };
}

const card_do: wl.Do = .{ .draw = drawCard, .act = actCard, .closed = goneCard };
fn goneCard(s: *Surf) void {
    s.ctx(Note).surf = null;
}
fn drawCard(s: *Surf, p: *Paint) void {
    const n = s.ctx(Note);
    look.card(p, .{ .w = s.w, .h = s.h }, true);
    _ = s.hit(.{ .w = s.w, .h = s.h }, 1, 0);
    face_(s, p, n, 0, s.w);
    const x: gfx.Rect = .{ .x = s.w - 34, .y = 8, .w = 26, .h = 26 };
    if (s.hit(x, 2, 0)) p.round(x, 5, look.th.alert);
    p.icon(.close, x.x + 5, x.y + 5, 16, look.th.dim);
    if (buttons(n) == 0) return;
    var bx: i32 = 60;
    for (n.actions, 0..) |a, i| {
        if (std.mem.eql(u8, a[0], "default")) continue;
        const w = @min(p.width(a[1], look.font(), false) + 24, 140);
        const r: gfx.Rect = .{ .x = bx, .y = s.h - 40, .w = w, .h = 28 };
        if (r.x + r.w > s.w - 8) break;
        look.button(p, r, a[1], .plain, s.hit(r, 3, i));
        bx += w + 8;
    }
}
fn face_(s: *Surf, p: *Paint, n: *Note, y: i32, w: i32) void {
    _ = s;
    const th = &look.th;
    if (n.icon.len > 0 or n.app.len > 0) {
        const app = apps.ofWindow(n.app);
        apps.drawIcon(p, if (n.icon.len > 0) n.icon else if (app) |a| a.icon else "", if (n.app.len > 0) n.app else n.head, 16, y + 14, 32);
    }
    if (n.urgent) p.fill(.{ .x = 0, .y = y + 14, .w = 3, .h = 32 }, th.alert_shine);
    _ = p.text(.{ .x = 60, .y = y + 10, .w = w - 100, .h = 24 }, n.head, look.font() + 1, th.text, .{ .bold = true });
    var lines: [4][]const u8 = undefined;
    const k = pop.wrap(p, n.body, look.font() - 1, w - 84, &lines);
    for (lines[0..k], 0..) |l, i| _ = p.text(.{ .x = 60, .y = y + 36 + @as(i32, @intCast(i)) * (look.font() + 5), .w = w - 76, .h = look.font() + 5 }, l, look.font() - 1, th.dim, .{});
}
fn actCard(s: *Surf, id: u32, arg: usize, b: u32) void {
    const n = s.ctx(Note);
    if (id == 1 and b != c.BTN_RIGHT) invoke(n, "default");
    if (id == 3) invoke(n, n.actions[arg][0]);
    closeCard(n, 2);
    if (unseen > 0) unseen -= 1;
    drop(n);
    panel.redraw();
}

// The list behind the bell

const LW = 380;
var scroll: i32 = 0;
const list_do: wl.Do = .{ .draw = drawList, .act = actList, .wheel = wheelList, .key = keyList, .closed = pop.gone };
pub fn toggle(s: *Surf, mx: i32) void {
    unseen = 0;
    scroll = 0;
    panel.redraw();
    const at = panel.nextTo(s, mx, LW);
    _ = pop.open(.{ .name = "den-room-notes", .do = &list_do, .w = LW, .h = 480, .out = s.o.out }, at[0], at[1]);
}
fn keyList(_: *Surf, k: wl.Key) void {
    if (k.sym == c.XKB_KEY_Escape) pop.close();
}
fn wheelList(s: *Surf, d: f32) void {
    scroll = std.math.clamp(scroll + @as(i32, @intFromFloat(d * 3)), 0, @max(0, @as(i32, @intCast(list.items.len)) * 84 - 330));
    s.redraw();
}
fn drawList(s: *Surf, p: *Paint) void {
    const th = &look.th;
    look.card(p, .{ .w = s.w, .h = s.h }, true);
    _ = p.text(.{ .x = 20, .y = 12, .w = 200, .h = 28 }, "Notifications", look.font() + 3, th.text, .{ .bold = true });
    if (list.items.len > 0) {
        const r: gfx.Rect = .{ .x = s.w - 106, .y = 12, .w = 90, .h = 28 };
        look.button(p, r, "Clear all", .plain, s.hit(r, 1, 0));
    }
    const half = @divTrunc(s.w - 42, 2);
    tile(s, p, .{ .x = 16, .y = 50, .w = half, .h = 44 }, .bell, "Do not disturb", quiet, 2);
    tile(s, p, .{ .x = 26 + half, .y = 50, .w = half, .h = 44 }, .moon, "Night light", room.st.night, 3);
    const top = 106;
    const old = p.cv.push(p.r(.{ .y = top, .w = s.w, .h = s.h - top - 14 }));
    if (list.items.len == 0) _ = p.text(.{ .y = top, .w = s.w, .h = 120 }, "Nothing new", look.font(), th.dim, .{ .center = true });
    var y: i32 = top - scroll;
    var i = list.items.len;
    while (i > 0) : (y += 84) {
        i -= 1;
        if (y < top - 84 or y > s.h) continue;
        const n = list.items[i];
        p.round(.{ .x = 10, .y = y + 2, .w = s.w - 20, .h = 78 }, 6, gfx.mix(th.surface, th.raised, 110));
        const full = p.cv.push(p.r(.{ .x = 10, .y = @max(top, y + 2), .w = s.w - 20, .h = 78 - @max(0, top - y - 2) }));
        face_(s, p, n, y, s.w);
        var b: [32]u8 = undefined;
        _ = p.text(.{ .x = s.w - 130, .y = y + 12, .w = 84, .h = 20 }, main.timeOf(&b, n.time), look.font() - 3, th.dim, .{ .right = true });
        p.cv.clip = full;
        if (y > top - 10) {
            const x: gfx.Rect = .{ .x = s.w - 42, .y = y + 10, .w = 24, .h = 24 };
            if (s.hit(x, 4, n.id)) p.round(x, 5, th.alert);
            p.icon(.close, x.x + 5, x.y + 5, 14, th.dim);
        }
    }
    p.cv.clip = old;
}
pub fn tile(s: *Surf, p: *Paint, r: gfx.Rect, g: look.Sign, label: []const u8, on: bool, id: u32) void {
    const hot = s.hit(r, id, 0);
    look.lit(p, r, on);
    if (hot and !on) p.shade(r, look.th.accent, 30);
    const col = if (on) look.th.accent_text else look.th.text;
    look.sign(p, g, r.x + 10, r.y + @divTrunc(r.h - 20, 2), 20, col);
    _ = p.text(.{ .x = r.x + 38, .y = r.y, .w = r.w - 42, .h = r.h }, label, look.font() - 1, col, .{ .bold = on });
}
pub fn held() usize {
    return list.items.len;
}
pub fn clearAll() void {
    while (list.items.len > 0) {
        const n = list.items[list.items.len - 1];
        closeCard(n, 2);
        drop(n);
    }
    unseen = 0;
    panel.redraw();
}
fn actList(s: *Surf, id: u32, arg: usize, _: u32) void {
    switch (id) {
        1 => clearAll(),
        2 => setQuiet(!quiet),
        3 => room.send("do night", .{}),
        4 => if (byId(arg)) |n| {
            closeCard(n, 2);
            drop(n);
        },
        else => {},
    }
    s.redraw();
}
test "markup is dropped, text kept" {
    var ar = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer ar.deinit();
    try std.testing.expectEqualStrings("a b & 1 < 2", try plain(ar.allocator(), "<b>a</b> b &amp; 1 < 2"));
}
