//! The panel: menu, desktops, pinned programs, windows, tray, clock.
//! What is on it and in which order is the user's choice (panel.left,
//! panel.right in room.conf).
const std = @import("std");
const wl = @import("wl.zig");
const c = wl.c;
const look = @import("look.zig");
const room = @import("room.zig");
const apps = @import("apps.zig");
const pop = @import("pop.zig");
const menu = @import("menu.zig");
const run = @import("run.zig");
const sys = @import("sys.zig");
const tray = @import("tray.zig");
const quick = @import("quick.zig");
const notify = @import("notify.zig");
const clip = @import("clip.zig");
const desk = @import("desk.zig");
const tasks = @import("tasks.zig");
const more = @import("more.zig");
const main = @import("main.zig");
const remote = @import("remote.zig");
const common = @import("common");
const gfx = common.gfx;
const Surf = wl.Surf;
const Paint = wl.Paint;
const gpa = wl.gpa;

var bars: std.ArrayList(*Surf) = .empty;
/// The screen the last shortcut was used on.
pub var here: []const u8 = "";

const do: wl.Do = .{ .draw = draw, .act = act, .press = press, .release = release, .motion = motion, .leave = leave, .wheel = wheel, .closed = gone, .stretch = &.{ .sides = sides, .limits = limits, .done = pulled, .grip = 4 } };
fn sides(_: *Surf) wl.Sides {
    return if (top()) .{ .b = true } else .{ .t = true };
}
fn limits(_: *Surf) [4]i32 {
    return .{ 0, 32, 0, 96 };
}
/// Its edge was dragged: every screen's panel gets the new height.
fn pulled(_: *Surf, r: gfx.Rect) void {
    look.cfg.s.panel_size = r.h;
    for (bars.items) |b| {
        c.zwlr_layer_surface_v1_set_exclusive_zone(b.layer, r.h);
        c.wl_surface_commit(b.wl);
        b.resize(0, r.h);
    }
    desk.place();
    var b: [8]u8 = undefined;
    main.save("panel.size", std.fmt.bufPrint(&b, "{d}", .{r.h}) catch return);
}
fn gone(s: *Surf) void {
    for (bars.items, 0..) |b, i| if (b == s) {
        _ = bars.swapRemove(i);
        return;
    };
}
pub fn top() bool {
    return look.cfg.s.panel_side == .top;
}
pub fn height() i32 {
    return look.cfg.s.panel_size;
}
pub fn screens() void {
    outer: for (wl.outs.items) |o| {
        if (!o.ready) continue;
        for (bars.items) |b| if (b.o.out == o) continue :outer;
        const A = c.ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_RIGHT;
        const s = Surf.layered(.{ .name = "den-room-panel", .do = &do, .layer = c.ZWLR_LAYER_SHELL_V1_LAYER_TOP, .h = height(), .zone = height(), .anchor = @intCast(if (top()) A | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP else A | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM), .out = o, .clear = false }) orelse continue;
        bars.append(gpa, s) catch {};
    }
}
pub fn rebuild() void {
    for (bars.items) |b| b.close();
    bars.clearRetainingCapacity();
    screens();
}
pub fn redraw() void {
    for (bars.items) |b| b.redraw();
    if (pop.cur) |s| if (s.o.do == &strip_do) s.redraw();
}
pub fn outHere() ?*wl.Out {
    for (wl.outs.items) |o| if (o.ready and std.mem.eql(u8, o.name, here)) return o;
    for (wl.outs.items) |o| if (o.ready) return o;
    return null;
}
/// Space on a screen for menus: all of it but the panel, with a small gap.
pub fn area(o: *wl.Out) gfx.Rect {
    const z = desk.sizeOf(o);
    const g = 6;
    return .{ .x = g, .y = if (top()) height() + g else g, .w = z[0] - 2 * g, .h = z[1] - height() - 2 * g };
}
/// Opens a list next to the panel, centered on x.
pub fn nextTo(s: *Surf, x: i32, w: i32) [2]i32 {
    const z = desk.sizeOf(s.o.out.?);
    // `w` is the drawn width; pop.open keeps it on the screen.
    return .{ x - @divTrunc(w, 2), if (top()) height() + 6 else z[1] };
}

const Id = enum(u32) { menu = 1, desk, task, tray, sound, network, battery, clipboard, bell, clock, cpu, memory, speed, showdesktop, arrow, layout, remote, _ };
pub const task_id = @intFromEnum(Id.task);

/// What can stand at the right end, in its usual order, and its name.
pub const parts = [_][2][]const u8{
    .{ "tray", "Icons of programs" }, .{ "clipboard", "Clipboard" }, .{ "cpu", "Processor bars" }, .{ "memory", "Memory bar" },
    .{ "speed", "Network speed" },    .{ "network", "Network" },     .{ "sound", "Sound" },        .{ "battery", "Battery" },
    .{ "layout", "Keyboard layout" }, .{ "clock", "Clock" },            .{ "bell", "Notifications" },  .{ "showdesktop", "Show desktop" },
};
pub const Where = enum { bar, hidden, off };
pub const where_names = [_][]const u8{ "On the panel", "Behind the arrow", "Off" };
pub fn listed(list: []const u8, w: []const u8) bool {
    var it = std.mem.tokenizeScalar(u8, list, ' ');
    while (it.next()) |x| if (std.mem.eql(u8, x, w)) return true;
    return false;
}
pub fn whereIs(name: []const u8) Where {
    const s = &look.cfg.s;
    return if (listed(s.panel_right, name)) .bar else if (listed(s.panel_hidden, name)) .hidden else .off;
}
/// `list` with the part in it, in front of those that usually follow it, or
/// without it.
fn with(a: std.mem.Allocator, list: []const u8, i: usize, in: bool) []const u8 {
    var o: std.ArrayList(u8) = .empty;
    var done = !in;
    var it = std.mem.tokenizeScalar(u8, list, ' ');
    while (it.next()) |x| {
        if (std.mem.eql(u8, x, parts[i][0])) continue;
        for (parts[i + 1 ..]) |n| if (!done and std.mem.eql(u8, n[0], x)) {
            done = true;
            o.print(a, " {s}", .{parts[i][0]}) catch {};
        };
        o.print(a, " {s}", .{x}) catch {};
    }
    if (!done) o.print(a, " {s}", .{parts[i][0]}) catch {};
    return std.mem.trimLeft(u8, o.items, " ");
}
/// Moves a part of the right end: `v` is its number times 3 plus where to.
pub fn moveTo(v: usize) void {
    const i = v / 3;
    const to: Where = @enumFromInt(v % 3);
    if (whereIs(parts[i][0]) == to) return;
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const right = with(ar.allocator(), look.cfg.s.panel_right, i, to == .bar);
    const hidden = with(ar.allocator(), look.cfg.s.panel_hidden, i, to == .hidden);
    main.save("panel.right", right);
    main.save("panel.hidden", hidden);
}

pub fn draw(s: *Surf, p: *Paint) void {
    const th = &look.th;
    const h = s.h;
    if (drag) |*d| if (d.s == s) {
        d.stale = false;
    };
    p.fill(.{ .w = s.w, .h = h }, th.panel);
    // The edge towards the desktop: blue, warming to crimson at the ends.
    const ey: i32 = if (top()) h - 2 else 0;
    const n = 48;
    for (0..n) |i| {
        const x0 = @divTrunc(s.w * @as(i32, @intCast(i)), n);
        const x1 = @divTrunc(s.w * @as(i32, @intCast(i + 1)), n);
        const d = @abs(@as(i32, @intCast(i)) * 2 - n + 1);
        const t: u32 = @intCast(@max(0, @as(i32, @intCast(d)) - 34) * 18);
        p.fill(.{ .x = x0, .y = ey, .w = x1 - x0, .h = 2 }, gfx.mix(th.accent_deep, th.alert_shine, @min(256, t)));
    }
    // The right side first: it keeps its size, windows take what is left.
    const right = look.cfg.s.panel_right;
    // The show desktop strip reaches into the corner.
    var rx = if (std.mem.endsWith(u8, right, "showdesktop")) s.w else s.w - 6;
    var it = std.mem.splitBackwardsScalar(u8, right, ' ');
    while (it.next()) |name| rx -= piece(s, p, name, rx, h, true, 0);
    // Icons of programs the user wants here although the rest is not.
    if (!listed(right, "tray")) rx -= piece(s, p, "tray", rx, h, true, 0);
    // It also shows while something is dragged that could go there.
    if (anyHidden() or (if (drag) |d| d.on and d.id != task_id else false)) rx -= piece(s, p, "arrow", rx, h, true, 0);
    // Whatever the user put on the panel, nobody else moves the mouse unseen.
    if (remote.inControl()) rx -= piece(s, p, "remote", rx, h, true, 0);
    var x: i32 = 4;
    var jt = std.mem.tokenizeScalar(u8, look.cfg.s.panel_left, ' ');
    while (jt.next()) |name| x += piece(s, p, name, x, h, false, rx - 8);
}
fn anyHidden() bool {
    var it = std.mem.tokenizeScalar(u8, look.cfg.s.panel_hidden, ' ');
    while (it.next()) |n| if (!std.mem.eql(u8, n, "tray") and whereIs(n) == .hidden and wide(n, height()) > 0) return true;
    for (tray.items.items) |t| if (tray.where(t) == .hidden) return true;
    return false;
}
/// How wide a part of the right end is on a panel of height h; 0 when it has
/// nothing to show.
fn wide(name: []const u8, h: i32) i32 {
    const eql = std.mem.eql;
    const fs = textSize(h);
    const tw = common.text.width;
    if (eql(u8, name, "clock")) {
        var b1: [32]u8 = undefined;
        var b2: [48]u8 = undefined;
        return @max(tw(main.timeText(&b1, false), fs + 1, true), if (h >= 40) tw(main.dateText(&b2), fs - 2, false) else 0) + 22;
    }
    if (eql(u8, name, "cpu")) {
        const k: i32 = @intCast(@min(sys.cores, 32));
        return k * (@as(i32, if (k > 12) 4 else 6) + 1) + 12;
    }
    if (eql(u8, name, "memory")) return 25;
    if (eql(u8, name, "speed")) return 92;
    if (eql(u8, name, "battery")) return if (sys.battery == null) 0 else slotOf(h) + if (look.cfg.s.battery_percent) tw("100%", fs - 2, false) + 2 else 0;
    if (eql(u8, name, "layout")) return if (room.st.layout == 0) 0 else tw(layoutSign(), fs, true) + 16;
    if (eql(u8, name, "showdesktop")) return 12;
    for ([_][]const u8{ "arrow", "sound", "network", "clipboard", "bell" }) |x| if (eql(u8, x, name)) return slotOf(h);
    return 0;
}

/// The layout in use, such as US.
var layout_sign: [8]u8 = undefined;
fn layoutSign() []const u8 {
    var it = std.mem.splitScalar(u8, room.st.layouts, ',');
    var i: u32 = 1;
    while (it.next()) |l| : (i += 1) if (i == room.st.layout) return std.ascii.upperString(&layout_sign, l[0..@min(l.len, layout_sign.len)]);
    return "";
}

// Behind the arrow

const strip_do: wl.Do = .{ .draw = drawStrip, .act = act, .motion = stripMotion, .release = stripRelease, .leave = stripLeave, .wheel = wheel, .key = keyStrip, .closed = stripGone };
const edge = 6;
/// Icons in rows of this many, like a small box of them.
const across = 5;
const Cell = struct { name: []const u8, item: usize = 0, x: i32, y: i32, w: i32 };
var cells: [64]Cell = undefined;
fn cellSize() i32 {
    return @max(@max(40, height()), slotOf(height()));
}
/// Works out where everything hidden goes; returns the size of it all.
fn lay() struct { []Cell, i32, i32 } {
    const z = cellSize();
    var n: usize = 0;
    var x: i32 = 0;
    var y: i32 = 0;
    var most: i32 = 1;
    const add = struct {
        fn f(k: *usize, px: *i32, py: *i32, m: *i32, name: []const u8, item: usize, want: i32) void {
            if (k.* == cells.len) return;
            // Wide ones, like the clock, take more than one place.
            const places = std.math.clamp(@divTrunc(want + cellSize() - 1, cellSize()), 1, across);
            if (px.* + places > across) {
                px.* = 0;
                py.* += 1;
            }
            cells[k.*] = .{ .name = name, .item = item, .x = px.*, .y = py.*, .w = places };
            k.* += 1;
            px.* += places;
            m.* = @max(m.*, px.*);
        }
    }.f;
    for (tray.items.items, 0..) |t, i| if (tray.where(t) == .hidden) add(&n, &x, &y, &most, "tray", i, z);
    var it = std.mem.tokenizeScalar(u8, look.cfg.s.panel_hidden, ' ');
    while (it.next()) |q| if (!std.mem.eql(u8, q, "tray") and whereIs(q) == .hidden) {
        const w = wide(q, z);
        if (w > 0) add(&n, &x, &y, &most, q, 0, w);
    };
    return .{ cells[0..n], most * z + 2 * edge, (y + 1) * z + 2 * edge };
}
fn openStrip(s: *Surf, mx: i32) void {
    const l = lay();
    const at = nextTo(s, mx, wl.times(l[1], wl.zoom("den-room-hidden")));
    _ = pop.open(.{ .name = "den-room-hidden", .do = &strip_do, .w = l[1], .h = l[2], .out = s.o.out }, at[0], if (top()) at[1] else at[1] - height() - 6 - wl.times(l[2], wl.zoom("den-room-hidden")));
}
fn keyStrip(_: *Surf, k: wl.Key) void {
    if (k.sym == c.XKB_KEY_Escape) pop.close();
}
fn stripGone(s: *Surf) void {
    if (drag) |d| if (d.s == s) dropHeld();
    pop.gone(s);
}
fn drawStrip(s: *Surf, p: *Paint) void {
    p.round(.{ .w = s.w, .h = s.h }, 8, look.th.accent_deep);
    p.round((gfx.Rect{ .w = s.w, .h = s.h }).inset(1), 7, look.th.panel);
    const l = lay();
    // A program came or went while this was open.
    if (l[1] != s.o.w or l[2] != s.o.h) s.resize(l[1], l[2]);
    const z = cellSize();
    for (l[0]) |q| {
        const y = edge + q.y * z;
        if (p.n(y + z) > p.cv.h) break;
        // Each row is a small panel of its own, so its parts draw as on it.
        var row = p.*;
        row.h = z;
        row.cv = gfx.Canvas.init(p.cv.px[@intCast(p.n(y) * p.cv.w)..], p.cv.w, p.n(y + z) - p.n(y));
        const before = s.hits.items.len;
        const left = edge + q.x * z;
        const w = q.w * z;
        const r: gfx.Rect = .{ .x = left, .y = 0, .w = w, .h = z };
        const id: ?Id = std.meta.stringToEnum(Id, q.name);
        // The whole place can be pressed, not only the icon in it.
        if (id) |k| if (s.hit(r, @intFromEnum(k), q.item)) look.lit(&row, r.inset(2), false);
        const under = s.hits.items.len;
        if (std.mem.eql(u8, q.name, "tray")) {
            const iz = traySize(height());
            tray.draw(&row, tray.items.items[q.item], left + @divTrunc(w - iz, 2), @divTrunc(z - iz, 2), iz);
        } else _ = piece(s, &row, q.name, left + @divTrunc(w - wide(q.name, z), 2), z, false, 0);
        s.hits.shrinkRetainingCapacity(under);
        for (s.hits.items[before..]) |*h| h.r.y += y;
    }
}
fn stripMotion(s: *Surf, x: f32, y: f32) void {
    if (drag == null) return aim(s);
    const d = &drag.?;
    if (d.s != s) return;
    if (!d.on and @abs(x - d.from) < 7 and @abs(y - d.from_y) < 7) return;
    if (!d.on) hold(d);
    d.on = true;
    moveHeld(s, x, y);
}
fn stripRelease(s: *Surf, b: u32, x: f32, y: f32) void {
    if (b != c.BTN_LEFT) return;
    const d = drag orelse return;
    dropHeld();
    if (d.s != s) return;
    if (!d.on) return click(s, d.id, d.arg, b);
    if (x >= 0 and y >= 0 and x < @as(f32, @floatFromInt(s.w)) and y < @as(f32, @floatFromInt(s.h))) return s.redraw();
    // Let go outside: it goes onto the panel.
    send(d, .bar);
    pop.close();
    for (bars.items) |b2| b2.redraw();
}
fn stripLeave(_: *Surf) void {
    hideTip();
}
/// Puts what was dragged on the panel or behind the arrow.
fn send(d: Drag, to: Where) void {
    if (d.id == @intFromEnum(Id.tray)) {
        // Its program may have quit meanwhile.
        for (tray.items.items) |t| if (t == d.item) return tray.setWhere(tray.nameOf(t), to);
    } else if (partOf(d.id)) |i| moveTo(i * 3 + @intFromEnum(to));
}

// The icon that follows the mouse

var held: ?*Surf = null;
const held_do: wl.Do = .{ .draw = drawHeld, .closed = heldGone };
fn heldGone(_: *Surf) void {
    held = null;
}
fn hold(d: *Drag) void {
    hideTip();
    wl.shape(c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_GRABBING);
    const z = cellSize();
    const w = if (d.id == @intFromEnum(Id.tray)) z else if (partOf(d.id)) |i| @max(z, wide(parts[i][0], z)) else z;
    held = Surf.layered(.{ .name = "den-room-held", .do = &held_do, .layer = c.ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, .anchor = c.ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT, .zone = -1, .ghost = true, .w = w, .h = z, .out = d.s.o.out, .margin = .{ -400, 0, 0, -400 } });
}
fn moveHeld(s: *Surf, x: f32, y: f32) void {
    const g = held orelse return;
    const z = desk.sizeOf(s.o.out.?);
    const at_y = if (s.o.do == &strip_do) s.o.margin[0] else if (top()) 0 else z[1] - height();
    const at_x = if (s.o.do == &strip_do) s.o.margin[3] else 0;
    const gx = at_x + @as(i32, @intFromFloat(x * s.o.zoom)) - @divTrunc(g.o.w, 2);
    const gy = at_y + @as(i32, @intFromFloat(y * s.o.zoom)) - @divTrunc(g.o.h, 2);
    g.move(.{ gy, 0, 0, gx });
}
fn dropHeld() void {
    drag = null;
    if (held) |g| g.close();
    held = null;
    wl.shape(c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT);
}
fn drawHeld(s: *Surf, p: *Paint) void {
    const d = drag orelse return;
    p.round((gfx.Rect{ .w = s.w, .h = s.h }).inset(2), 6, look.th.raised);
    const iz = traySize(height());
    if (d.id == @intFromEnum(Id.tray)) {
        for (tray.items.items) |t| if (t == d.item) tray.draw(p, t, @divTrunc(s.w - iz, 2), @divTrunc(s.h - iz, 2), iz);
    } else if (partOf(d.id)) |i| _ = piece(s, p, parts[i][0], @divTrunc(s.w - wide(parts[i][0], s.h), 2), s.h, false, 0);
    s.hits.clearRetainingCapacity();
}
fn trayIcon(s: *Surf, p: *Paint, t: *tray.Item, i: usize, x: i32, h: i32) void {
    const z = traySize(h);
    const w = slotOf(h);
    if (s.hit(.{ .x = x, .w = w, .h = h }, @intFromEnum(Id.tray), i)) lift(p, x, w, h);
    tray.draw(p, t, x + @divTrunc(w - z, 2), @divTrunc(h - z, 2), z);
}
/// The light under an icon the mouse is on.
fn lift(p: *Paint, x: i32, w: i32, h: i32) void {
    look.lit(p, .{ .x = x, .y = part(h, 7), .w = w, .h = h - 2 * part(h, 7) }, false);
}
/// The room one icon by the clock takes.
fn slotOf(h: i32) i32 {
    return traySize(h) + look.cfg.s.tray_icon_space;
}

/// Draws one part at x and returns its width. For the right side x is where
/// it ends.
fn piece(s: *Surf, p: *Paint, name: []const u8, x: i32, h: i32, right: bool, limit: i32) i32 {
    const th = &look.th;
    const eql = std.mem.eql;
    // Everything on the panel grows and shrinks with it; made for 52.
    const own = look.cfg.s.panel_icon_size;
    const isz = iconSize(h);
    const cell = part(h, 36);
    const small = traySize(h);
    const slot = slotOf(h);
    const fs = textSize(h);
    const Simple = struct { []const u8, Id, look.Sign };
    if (eql(u8, name, "menu")) {
        const z = if (own > 0) isz else cell;
        const w = z + part(h, 22);
        const r = place(x, w, h, right);
        const hot = s.hit(r, 1, 0) or menu.isOpen();
        if (hot) look.lit(p, r.inset(4), false);

        look.sign(p, .paw, r.x + @divTrunc(w - z, 2), @divTrunc(h - z, 2), z, if (hot) th.alert_shine else th.accent);
        return w + sep(p, x + w, h, right);
    }
    if (eql(u8, name, "desktops")) {
        const bw = cell;
        const n: i32 = @intCast(room.st.desks);
        const w = n * (bw + 6) + 4;
        const x0 = if (right) x - w else x;
        for (0..room.st.desks) |i| {
            const r: gfx.Rect = .{ .x = x0 + 5 + @as(i32, @intCast(i)) * (bw + 6), .y = @divTrunc(h - bw, 2), .w = bw, .h = bw };
            const on = i + 1 == room.st.desk;
            var used = false;
            var urgent = false;
            for (room.st.windows.items) |win| if (win.desk == i + 1) {
                used = true;
                urgent = urgent or win.urgent;
            };
            const hot = s.hit(r, 2, i);
            p.round(r, 5, if (urgent) th.alert_shine else if (on or hot) th.accent else gfx.mix(th.panel, th.line, 190));
            if (!on) p.round(r.inset(1), 4, if (urgent) th.alert else if (hot) th.raised else th.panel);
            var b: [4]u8 = undefined;
            _ = p.text(r, std.fmt.bufPrint(&b, "{d}", .{i + 1}) catch "", fs + 2, if (on) th.panel else th.panel_text, .{ .center = true, .bold = true });
            if (used and !on) p.fill(.{ .x = r.x + @divTrunc(bw, 2) - 5, .y = r.y + bw - 5, .w = 10, .h = 2 }, th.accent);
        }
        return w + sep(p, x0 + w, h, right);
    }
    if (eql(u8, name, "pins") or eql(u8, name, "windows")) {
        // Pins and windows share their buttons, where the first of them is.
        const left = look.cfg.s.panel_left;
        const pins = listed(left, "pins");
        const both = pins and listed(left, "windows");
        if (right or (both and !eql(u8, name, if (std.mem.indexOf(u8, left, "pins").? < std.mem.indexOf(u8, left, "windows").?) "pins" else "windows"))) return 0;
        return tasks.draw(s, p, x, h, limit, pins, both or !pins);
    }
    if (eql(u8, name, "arrow")) {
        const w = wide(name, h);
        const r = place(x, w, h, right);
        const open = pop.isOpen(&strip_do);
        const hot = s.hit(r, @intFromEnum(Id.arrow), 0);
        // Something is held over it, to be put away.
        if (into) p.round(.{ .x = r.x, .y = part(h, 7), .w = w, .h = h - 2 * part(h, 7) }, 6, th.accent_deep) else if (hot or open) lift(p, r.x, w, h);
        const q = @as(f32, @floatFromInt(small)) * 0.23;
        const mx = @as(f32, @floatFromInt(r.x)) + @as(f32, @floatFromInt(w)) / 2;
        const my = @as(f32, @floatFromInt(h)) / 2;
        const d: f32 = if (top()) -q / 2 else q / 2;
        p.line(mx - q, my + d, mx, my - d, 2, th.panel_text);
        p.line(mx, my - d, mx + q, my + d, 2, th.panel_text);
        return w;
    }
    if (eql(u8, name, "showdesktop")) {
        const w = wide(name, h);
        const r = place(x, w, h, right);
        const hot = s.hit(r, @intFromEnum(Id.showdesktop), 0);
        if (hot) p.fill(.{ .x = r.x + 4, .y = 2, .w = w - 4, .h = h - 2 }, th.raised);
        p.fill(.{ .x = r.x + 4, .y = 8, .w = 1, .h = h - 16 }, if (hot) th.accent else gfx.mix(th.panel, th.line, 230));
        return w;
    }
    if (eql(u8, name, "clock")) {
        var b1: [32]u8 = undefined;
        var b2: [48]u8 = undefined;
        const t1 = main.timeText(&b1, false);
        const t2 = main.dateText(&b2);
        // A thin panel has room for the time alone.
        const two = h >= 40;
        const w = wide(name, h);
        const r = place(x, w, h, right);
        if (s.hit(r, @intFromEnum(Id.clock), 0)) look.lit(p, r.inset(3), false);
        const mid = @divTrunc(h, 2);
        const up = part(h, 20);
        _ = p.text(if (two) .{ .x = r.x, .y = mid - up + 1, .w = w, .h = up } else r, t1, fs + 1, th.panel_text, .{ .center = true, .bold = true });
        if (two) _ = p.text(.{ .x = r.x, .y = mid, .w = w, .h = part(h, 17) }, t2, fs - 2, th.dim, .{ .center = true });
        return w;
    }
    if (eql(u8, name, "tray")) {
        var w: i32 = 0;
        for (tray.items.items) |t| {
            if (tray.where(t) == .bar) w += slot;
        }
        var at = if (right) x - w else x;
        for (tray.items.items, 0..) |t, i| if (tray.where(t) == .bar) {
            trayIcon(s, p, t, i, at, h);
            at += slot;
        };
        return w;
    }
    if (eql(u8, name, "cpu") or eql(u8, name, "memory")) {
        // Small upright bars on the panel itself.
        const cpu = eql(u8, name, "cpu");
        const k: i32 = if (cpu) @intCast(@min(sys.cores, 32)) else 1;
        const cw: i32 = if (cpu) (if (k > 12) 4 else 6) else 12;
        const w = wide(name, h);
        const r = place(x, w, h, right);
        _ = s.hit(r, @intFromEnum(if (cpu) Id.cpu else Id.memory), 0);
        for (0..@intCast(k)) |i| {
            const v = if (cpu) sys.core[i] else @as(f32, @floatFromInt(sys.mem_used)) / @as(f32, @floatFromInt(sys.mem_all));
            look.column(p, .{ .x = r.x + 6 + @as(i32, @intCast(i)) * (cw + 1), .y = 10, .w = cw, .h = h - 20 }, v, look.level(v));
        }
        return w;
    }
    if (eql(u8, name, "speed")) {
        const w = wide(name, h);
        const r = place(x, w, h, right);
        _ = s.hit(r, @intFromEnum(Id.speed), 0);
        var b: [32]u8 = undefined;
        var q: [40]u8 = undefined;
        const mid = @divTrunc(h, 2);
        _ = p.text(.{ .x = r.x, .y = mid - 17, .w = w - 6, .h = 17 }, std.fmt.bufPrint(&q, "↓ {s}/s", .{sys.size(&b, sys.down)}) catch "", look.font() - 3, th.accent, .{ .right = true });
        _ = p.text(.{ .x = r.x, .y = mid, .w = w - 6, .h = 17 }, std.fmt.bufPrint(&q, "↑ {s}/s", .{sys.size(&b, sys.up)}) catch "", look.font() - 3, th.alert_shine, .{ .right = true });
        return w;
    }
    if (eql(u8, name, "layout")) {
        const w = wide(name, h);
        if (w == 0) return 0;
        const r = place(x, w, h, right);
        if (s.hit(r, @intFromEnum(Id.layout), 0)) lift(p, r.x, w, h);
        _ = p.text(r, layoutSign(), fs, th.panel_text, .{ .center = true, .bold = true });
        return w;
    }
    if (eql(u8, name, "remote")) {
        const w = slot + part(h, 8);
        const r = place(x, w, h, right);
        const hot = s.hit(r, @intFromEnum(Id.remote), 0);
        const m = part(h, 9);
        p.round(.{ .x = r.x + 2, .y = m, .w = w - 4, .h = h - 2 * m }, 6, if (hot) th.alert_shine else th.alert);
        look.sign(p, .pointer, r.x + @divTrunc(w - small, 2), @divTrunc(h - small, 2), small, 0xffffff);
        return w;
    }
    if (eql(u8, name, "battery")) {
        const bt = sys.battery orelse return 0;
        const w = wide(name, h);
        const r = place(x, w, h, right);
        if (s.hit(r, @intFromEnum(Id.battery), 0)) lift(p, r.x, w, h);
        const y = @divTrunc(h - small, 2);
        const bx = r.x + @divTrunc(slot - small, 2);
        const col = if (bt.pct <= 15 and !bt.charging) th.alert_shine else th.accent;
        p.fill(.{ .x = bx + @divTrunc(small * 4, 22), .y = y + @divTrunc(small * 8, 22), .w = @divTrunc(@as(i32, @intCast(bt.pct)) * small * 13, 2200), .h = @divTrunc(small * 7, 22) }, col);
        look.sign(p, .battery, bx, y, small, th.panel_text);
        if (bt.charging) {
            // A small bolt across it.
            const k = @as(f32, @floatFromInt(small)) / 22;
            const fx: f32 = @floatFromInt(bx);
            const fy: f32 = @floatFromInt(y);
            p.line(fx + 11.5 * k, fy + 6 * k, fx + 8.5 * k, fy + 11.5 * k, @max(1.4, 2 * k), th.alert_shine);
            p.line(fx + 8.5 * k, fy + 11.5 * k, fx + 12 * k, fy + 11.5 * k, @max(1.4, 2 * k), th.alert_shine);
            p.line(fx + 12 * k, fy + 11.5 * k, fx + 9 * k, fy + 17 * k, @max(1.4, 2 * k), th.alert_shine);
        }
        if (!look.cfg.s.battery_percent) return w;
        var b: [8]u8 = undefined;
        _ = p.text(.{ .x = r.x + slot, .y = 0, .w = w - slot, .h = h }, std.fmt.bufPrint(&b, "{d}%", .{bt.pct}) catch "", fs - 2, if (bt.charging) th.accent else th.panel_text, .{});
        return w;
    }
    inline for ([_]Simple{ .{ "sound", .sound, .speaker }, .{ "network", .network, .wifi }, .{ "clipboard", .clipboard, .clipboard }, .{ "bell", .bell, .bell } }) |q| if (eql(u8, name, q[0])) {
        const w = slot;
        const r = place(x, w, h, right);
        if (s.hit(r, @intFromEnum(q[1]), 0)) lift(p, r.x, w, h);
        const g: look.Sign = switch (q[1]) {
            .sound => if (quick.muted or quick.volume == 0) .mute else .speaker,
            .network => switch (quick.link) {
                .none => .nonet,
                .wired => .wired,
                .wifi => .wifi,
            },
            else => q[2],
        };
        look.sign(p, g, r.x + @divTrunc(w - small, 2), @divTrunc(h - small, 2), small, if (q[1] == .bell and notify.quiet) th.dim else th.panel_text);
        if (q[1] == .bell and notify.unseen > 0) p.round(.{ .x = r.x + @divTrunc(w + small, 2) - 6, .y = @divTrunc(h - small, 2) - 1, .w = 8, .h = 8 }, 4, th.alert_shine);
        return w;
    };
    return 0;
}
pub fn textSize(h: i32) i32 {
    return std.math.clamp(@divTrunc(look.font() * h, 44), look.font() - 3, look.font() * 2);
}
/// How big tray icons are, and the signs next to them, on a panel of `h`.
pub fn traySize(h: i32) i32 {
    const own = look.cfg.s.tray_icon_size;
    return if (own > 0) @min(own, h - 4) else part(h, 20);
}
pub fn iconSize(h: i32) i32 {
    const own = look.cfg.s.panel_icon_size;
    return if (own > 0) @min(own, h - 4) else part(h, 28);
}
/// A size that fits a panel of 52, for one of `h`.
pub fn part(h: i32, v: i32) i32 {
    return @divTrunc(v * h + 26, 52);
}
fn place(x: i32, w: i32, h: i32, right: bool) gfx.Rect {
    return .{ .x = if (right) x - w else x, .y = 0, .w = w, .h = h };
}
fn sep(p: *Paint, x: i32, h: i32, right: bool) i32 {
    if (right) return 0;
    p.fill(.{ .x = x + 3, .y = 12, .w = 1, .h = h - 24 }, gfx.mix(look.th.panel, look.th.line, 180));
    return 8;
}

pub fn byId(id: []const u8) ?*apps.App {
    apps.load();
    for (apps.list.items) |*x| if (std.mem.eql(u8, x.id, id)) return x;
    return null;
}
pub fn pinIcon(p: *Paint, id: []const u8, x: i32, y: i32, z: i32) void {
    const th = &look.th;
    if (std.mem.eql(u8, id, "files")) return if (byId("penthouse")) |a| apps.drawIcon(p, a.icon, a.name, x, y, z) else p.icon(.folder, x, y, z, gfx.folder_col);
    if (std.mem.eql(u8, id, "terminal")) return look.sign(p, .terminal, x, y, z, th.accent);
    if (std.mem.eql(u8, id, "browser")) return look.sign(p, .globe, x, y, z, th.accent);
    if (std.mem.eql(u8, id, "settings")) return look.sign(p, .gear, x, y, z, th.accent);
    if (byId(id)) |a| return apps.drawIcon(p, a.icon, a.name, x, y, z);
    apps.drawIcon(p, id, id, x, y, z);
}
pub fn openPin(id: []const u8) void {
    if (std.mem.eql(u8, id, "files") or std.mem.eql(u8, id, "terminal")) return room.send("do {s}", .{id});
    if (std.mem.eql(u8, id, "settings")) return main.settings("");
    if (std.mem.eql(u8, id, "browser")) return browser();
    if (byId(id)) |a| apps.open(a);
}
pub fn browser() void {
    const b = look.cfg.s.apps_browser;
    run.start(if (b.len > 0) b else "d=$(xdg-mime query default x-scheme-handler/https 2>/dev/null); [ -n \"$d\" ] || d=$(xdg-settings get default-web-browser 2>/dev/null); [ -n \"$d\" ] && command -v gtk-launch >/dev/null && exec gtk-launch \"${d%.desktop}\"; for b in x-www-browser firefox firefox-esr google-chrome chromium brave-browser falkon; do command -v $b >/dev/null && exec $b; done; exit 127", "Web browser");
}

fn act(s: *Surf, id: u32, arg: usize, b: u32) void {
    here = s.o.out.?.name;
    hideTip();
    const i: Id = @enumFromInt(id);
    // These can be dragged, so a click only counts when it ends.
    if (b == c.BTN_LEFT and (i == .task or (partOf(id) != null and i != .showdesktop))) {
        into = false;
        for (s.hits.items) |q| if (q.id == id and q.arg == arg) {
            drag = .{ .s = s, .id = id, .arg = arg, .from = wl.mouse_x, .from_y = wl.mouse_y, .item = if (i == .tray and arg < tray.items.items.len) tray.items.items[arg] else null, .off = wl.mouse_x - @as(f32, @floatFromInt(q.r.x)), .w = q.r.w };
        };
        return;
    }
    click(s, id, arg, b);
}
fn click(s: *Surf, id: u32, arg: usize, b: u32) void {
    const right = b == c.BTN_RIGHT;
    const in_strip = s.o.do == &strip_do;
    const m: i32 = @intFromFloat(wl.mouse_x);
    // Where that is on the screen.
    const mx = if (in_strip) s.o.margin[3] + wl.times(m, s.o.zoom) else m;
    if (in_strip) pop.close();
    quick.forgetFor();
    if (right and id != @intFromEnum(Id.task) and id != @intFromEnum(Id.tray)) return more.own(s, mx, std.enums.tagName(Id, @enumFromInt(id)) orelse "", arg);
    switch (@as(Id, @enumFromInt(id))) {
        .menu => menu.toggle(),
        .desk => room.send("do desktop {d}", .{arg + 1}),
        .task => tasks.press(s, arg, b, mx),
        .tray => {
            const z = desk.sizeOf(s.o.out.?);
            tray.press(arg, b, mx, if (top()) height() else z[1] - height());
        },
        .sound => if (b == c.BTN_MIDDLE) quick.volumeAct("mute") else quick.toggle(.sound, s, mx),
        .network => quick.toggle(.network, s, mx),
        .battery => quick.toggle(.power, s, mx),
        .clipboard => clip.toggle(s, mx),
        .bell => if (b == c.BTN_MIDDLE) notify.setQuiet(!notify.quiet) else notify.toggle(s, mx),
        .clock => @import("calendar.zig").toggle(s, mx),
        .layout => room.send("do layout next", .{}),
        .showdesktop => room.send("do show-desktop", .{}),
        .remote => more.own(s, mx, "remote", 0),
        .arrow => openStrip(s, mx),
        else => {},
    }
}
/// Which part of the right end this is, if it is one.
fn partOf(id: u32) ?usize {
    return partNo(std.enums.tagName(Id, @enumFromInt(id)) orelse return null);
}
/// A right click that came to the sheet behind an open menu.
pub fn through(o: *wl.Out, x: f32, y0: f32) void {
    const y = y0 - @as(f32, @floatFromInt(if (top()) 0 else desk.sizeOf(o)[1] - height()));
    if (y < 0 or y >= @as(f32, @floatFromInt(height()))) return;
    for (bars.items) |s| if (s.o.out == o) {
        wl.mouse_x = x;
        wl.mouse_y = y;
        if (s.at(x, y)) |h| act(s, h.id, h.arg, c.BTN_RIGHT) else press(s, c.BTN_RIGHT, x, y);
        return;
    };
}
fn press(s: *Surf, b: u32, x: f32, _: f32) void {
    here = s.o.out.?.name;
    if (b == c.BTN_RIGHT) more.own(s, @intFromFloat(x), "", 0);
}

// Dragging buttons and icons into another order

const Drag = struct { s: *Surf, id: u32, arg: usize, from: f32, from_y: f32, item: ?*tray.Item = null, off: f32, w: i32, on: bool = false, stale: bool = false };
var drag: ?Drag = null;
/// What is dragged is over the arrow.
var into = false;
/// Where a button that is being dragged is drawn.
pub fn heldX(s: *Surf, i: usize) ?i32 {
    const d = drag orelse return null;
    if (!d.on or d.s != s or d.id != task_id or d.arg != i) return null;
    return @intFromFloat(wl.mouse_x - d.off);
}
fn motion(s: *Surf, x: f32, y: f32) void {
    if (drag == null) return aim(s);
    const d = &drag.?;
    if (d.s != s) return;
    if (!d.on and @abs(x - d.from) < 7) return;
    // Icons of programs move one by one, so the one that is held is shown.
    if (!d.on and d.id == @intFromEnum(Id.tray)) hold(d);
    d.on = true;
    defer s.redraw();
    if (held != null) moveHeld(s, x, y);
    into = false;
    if (d.id != task_id) for (s.hits.items) |h| if (h.id == @intFromEnum(Id.arrow)) {
        const ax: f32 = @floatFromInt(h.r.x);
        into = x >= ax and x < ax + @as(f32, @floatFromInt(h.r.w));
        // Short of it is still on the way there.
        if (into) return;
    };
    // The new order is not on the screen yet.
    if (d.stale) return;
    // It passes another when its edge is over the other's middle.
    const l_edge = x - d.off;
    const r_edge = l_edge + @as(f32, @floatFromInt(d.w));
    if (d.id == task_id) {
        if (d.arg >= tasks.buttons.len) return;
        const own = tasks.buttons[d.arg].task;
        // The furthest program whose middle was passed.
        var best: ?usize = null;
        for (0..tasks.list.len) |t| {
            if (t == own) continue;
            const q = span(s, t) orelse continue;
            const m = @as(f32, @floatFromInt(q[0] + q[1])) / 2;
            if (t < own and l_edge < m) {
                best = t;
                break;
            }
            if (t > own and r_edge > m) best = t;
        }
        const t = best orelse return;
        // Which of its windows is held, to find it again in the new order.
        const nth = d.arg - for (tasks.buttons, 0..) |b, i| {
            if (b.task == own) break i;
        } else 0;
        tasks.shift(own, t, t > own);
        var first: usize = 0;
        for (tasks.buttons) |b| {
            if (b.task == own) continue;
            if (b.task < t or (b.task == t and t > own)) first += 1;
        }
        d.arg = first + nth;
        d.stale = true;
        return;
    }
    const own = parts[partOf(d.id) orelse return][0];
    var after = false;
    for (parts) |q| {
        // The strip in the corner stays there.
        if (std.mem.eql(u8, q[0], "showdesktop") or std.mem.eql(u8, q[0], own) or !listed(look.cfg.s.panel_right, q[0])) continue;
        const id = std.meta.stringToEnum(Id, q[0]) orelse continue;
        var l: i32 = std.math.maxInt(i32);
        var r: i32 = 0;
        var mine: i32 = 0;
        for (s.hits.items) |h| {
            if (h.id == @intFromEnum(id)) {
                l = @min(l, h.r.x);
                r = @max(r, h.r.x + h.r.w);
            }
            if (h.id == d.id) mine = h.r.x;
        }
        if (r == 0) continue;
        const m = @as(f32, @floatFromInt(l + r)) / 2;
        after = l > mine;
        if (if (after) r_edge <= m else l_edge >= m) continue;
        look.cfg.s.panel_right = reordered(look.cfg.arena.allocator(), look.cfg.s.panel_right, own, q[0], after);
        d.stale = true;
        // One at a time: the next move of the mouse sees the new places.
        return;
    }
}
fn reordered(a: std.mem.Allocator, list: []const u8, own: []const u8, by: []const u8, after: bool) []const u8 {
    var o: std.ArrayList(u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, list, ' ');
    while (it.next()) |x| {
        if (std.mem.eql(u8, x, own)) continue;
        const here_ = std.mem.eql(u8, x, by);
        if (here_ and !after) o.print(a, " {s}", .{own}) catch {};
        o.print(a, " {s}", .{x}) catch {};
        if (here_ and after) o.print(a, " {s}", .{own}) catch {};
    }
    return std.mem.trimLeft(u8, o.items, " ");
}
/// From where to where a program's buttons go.
fn span(s: *Surf, t: usize) ?[2]i32 {
    var l: i32 = std.math.maxInt(i32);
    var r: i32 = 0;
    for (s.hits.items) |h| if (h.id == task_id and h.arg < tasks.buttons.len and tasks.buttons[h.arg].task == t) {
        l = @min(l, h.r.x);
        r = @max(r, h.r.x + h.r.w);
    };
    return if (r == 0) null else .{ l, r };
}
fn release(s: *Surf, b: u32, _: f32, _: f32) void {
    if (b != c.BTN_LEFT) return;
    const d = drag orelse return;
    dropHeld();
    defer into = false;
    if (!d.on) return if (d.s == s) click(s, d.id, d.arg, b);
    if (d.id == task_id) {
        tasks.keepOrder();
        main.save("panel.pins", look.cfg.s.panel_pins);
    } else if (into) send(d, .hidden) else main.save("panel.right", look.cfg.s.panel_right);
    s.redraw();
}
fn leave(s: *Surf) void {
    hideTip();
    if (drag) |d| if (d.s == s) {
        dropHeld();
        into = false;
        s.redraw();
    };
}

// A word about the button under the mouse

var tip: ?*Surf = null;
var tip_text: []const u8 = "";
var tip_of: ?wl.Hit = null;
var tip_s: ?*Surf = null;
const tip_do: wl.Do = .{ .draw = drawTip, .closed = tipGone };
fn tipGone(_: *Surf) void {
    tip = null;
}
fn hideTip() void {
    run.cancel(showTip, 0);
    if (tip) |t| t.close();
    tip = null;
    tip_of = null;
}
fn aim(s: *Surf) void {
    const h = s.hot orelse return hideTip();
    if (tip_of) |o| if (o.id == h.id and o.arg == h.arg and tip_s == s) return;
    hideTip();
    tip_of = h;
    tip_s = s;
    run.after(500, showTip, 0);
}
fn showTip(_: usize) void {
    const h = tip_of orelse return;
    const s = tip_s orelse return;
    // Still there, and nothing else is open.
    const in_strip = pop.cur == s and s.o.do == &strip_do;
    if (!in_strip) {
        for (bars.items) |b| {
            if (b == s) break;
        } else return;
        if (pop.cur != null) return;
    }
    if (s.dead or drag != null) return;
    var tb: [120]u8 = undefined;
    const t: []const u8 = switch (@as(Id, @enumFromInt(h.id))) {
        .task => tasks.tip(h.arg),
        .tray => if (h.arg < tray.items.items.len) tray.nameOf(tray.items.items[h.arg]) else "",
        .menu => "Start menu",
        .arrow => "Show hidden icons",
        .sound => if (quick.muted) "Sound is off" else std.fmt.bufPrint(&tb, "Sound: {d:.0}%", .{quick.volume * 100}) catch "",
        .battery => if (sys.battery) |v| std.fmt.bufPrint(&tb, "Battery: {d}%{s}", .{ v.pct, if (v.charging) ", plugged in" else "" }) catch "" else "",
        .network => switch (quick.link) {
            .none => "Not connected",
            .wired => "Connected by cable",
            .wifi => "Connected to Wi-Fi",
        },
        .bell => if (notify.unseen > 0) std.fmt.bufPrint(&tb, "{d} new notifications", .{notify.unseen}) catch "" else "Notifications",
        .clock => main.longDate(tb[0..48]),
        .layout => "Keyboard layout: click for the next one",
        .remote => std.fmt.bufPrint(&tb, "{s} can use your {s}", .{ remote.firstName(), remote.firstUses() }) catch "Remote control is on",
        else => if (partOf(h.id)) |i| parts[i][1] else "",
    };
    if (t.len == 0) return;
    gpa.free(tip_text);
    tip_text = gpa.dupe(u8, t[0..@min(t.len, 300)]) catch "";
    const w = @min(420, common.text.width(tip_text, look.font() - 1, false) + 20);
    const th = look.font() + 13;
    const z = desk.sizeOf(s.o.out.?);
    const mid = if (in_strip) s.o.margin[3] + wl.times(h.r.x + @divTrunc(h.r.w, 2), s.o.zoom) else h.r.x + @divTrunc(h.r.w, 2);
    const x = std.math.clamp(mid - @divTrunc(w, 2), 4, @max(4, z[0] - w - 4));
    const y = if (in_strip) s.o.margin[0] + (if (top()) wl.times(s.h, s.o.zoom) + 4 else -th - 4) else if (top()) height() + 6 else z[1] - height() - th - 6;
    tip = Surf.layered(.{ .name = "den-room-tip", .do = &tip_do, .layer = c.ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, .anchor = c.ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT, .zone = -1, .ghost = true, .still = true, .w = w, .h = th, .out = s.o.out, .margin = .{ y, 0, 0, x } });
}
fn drawTip(s: *Surf, p: *Paint) void {
    p.round(.{ .w = s.w, .h = s.h }, 5, look.th.line);
    p.round((gfx.Rect{ .w = s.w, .h = s.h }).inset(1), 4, look.th.surface);
    _ = p.text(.{ .x = 10, .w = s.w - 16, .h = s.h }, tip_text, look.font() - 1, look.th.text, .{});
}
fn wheel(s: *Surf, d: f32) void {
    const h = s.hot orelse return;
    if (h.id == @intFromEnum(Id.sound)) quick.volumeAct(if (d < 0) "up" else "down");
    if (h.id == @intFromEnum(Id.desk)) room.send("do desktop {s}", .{if (d < 0) "previous" else "next"});
}

/// The panel on the screen in use.
pub fn barHere() ?*Surf {
    const o = outHere() orelse return null;
    for (bars.items) |b| if (b.o.out == o) return b;
    return null;
}
pub fn partNo(name: []const u8) ?usize {
    for (parts, 0..) |x, i| if (std.mem.eql(u8, x[0], name)) return i;
    return null;
}
pub fn openSettings(page: usize) void {
    main.settings(switch (page) {
        1 => "panel",
        2 => "look",
        3 => "desktop",
        4 => "screens",
        5 => "ai",
        6 => "power",
        7 => "programs",
        8 => "about",
        9 => "input",
        10 => "remote",
        else => "",
    });
}
pub fn flip(_: usize) void {
    main.save("panel.side", if (top()) "bottom" else "top");
}
pub fn restart(_: usize) void {
    room.send("do restart-shell", .{});
}

pub fn unpin(gone_: []const u8) void {
    var o: std.ArrayList(u8) = .empty;
    defer o.deinit(gpa);
    var it = std.mem.tokenizeScalar(u8, look.cfg.s.panel_pins, ' ');
    while (it.next()) |id| if (!std.mem.eql(u8, id, gone_)) o.print(gpa, "{s}{s}", .{ if (o.items.len > 0) " " else "", id }) catch {};
    main.save("panel.pins", o.items);
}
pub fn pin(id: []const u8) void {
    var it = std.mem.tokenizeScalar(u8, look.cfg.s.panel_pins, ' ');
    while (it.next()) |x| if (std.mem.eql(u8, x, id)) return;
    // A name with a space in it can't be listed.
    if (std.mem.indexOfScalar(u8, id, ' ') != null) return;
    const v = std.fmt.allocPrint(gpa, "{s} {s}", .{ look.cfg.s.panel_pins, id }) catch return;
    defer gpa.free(v);
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    // A program that is open keeps its place.
    main.save("panel.pins", tasks.sorted(ar.allocator(), v));
}

// Something dragged by a program, over the panel

const Rest = struct { s: *Surf, id: u32, arg: usize, x: i32 };
var rest: ?Rest = null;
/// The list that opened for it, and the button it belongs to.
var rest_list: ?*Surf = null;
var rest_from: usize = 0;
/// Told by the window manager: over which surface it is, or nothing when it
/// left or was let go.
pub fn carry(name: ?[]const u8, xs: ?[]const u8, ys: ?[]const u8) void {
    if (rest_list != pop.cur) rest_list = null;
    const n = name orelse return endRest();
    const x = std.fmt.parseFloat(f32, xs orelse return) catch return;
    var y = std.fmt.parseFloat(f32, ys orelse return) catch return;
    const out = outHere() orelse return;
    // The sheet behind an open list also covers the panel.
    const sheet = rest_list != null and std.mem.eql(u8, n, "den-room-sheet");
    if (sheet) {
        const from: f32 = @floatFromInt(if (top()) 0 else desk.sizeOf(out)[1] - height());
        y -= from;
        if (y < 0 or y >= @as(f32, @floatFromInt(height()))) {
            // Off the list again: it must not stand in the way of the drop.
            // The gap between it and the panel is still on the way there.
            const l = rest_list.?;
            const box: gfx.Rect = .{ .x = l.o.margin[3], .y = l.o.margin[0], .w = wl.times(l.w, l.o.zoom), .h = wl.times(l.h, l.o.zoom) };
            if (box.inset(-24).has(@intFromFloat(x), @intFromFloat(y + from))) return forget();
            return endRest();
        }
    }
    const want = if (sheet) "den-room-panel" else n;
    const s = for (wl.surfs.items) |s| {
        if (!s.dead and std.mem.eql(u8, s.o.name, want) and (s.o.out == null or s.o.out == out)) break s;
    } else return forget();
    const h = s.at(x / s.o.zoom, y / s.o.zoom) orelse return forget();
    if (rest_list != s) {
        if (h.id != task_id) return forget();
        if (rest_list != null) {
            if (h.arg == rest_from) return forget();
            endRest();
        }
    }
    if (rest) |r| if (r.s == s and r.id == h.id and r.arg == h.arg) return;
    forget();
    rest = .{ .s = s, .id = h.id, .arg = h.arg, .x = @intFromFloat(x) };
    run.after(350, rested, 0);
}
fn endRest() void {
    forget();
    if (rest_list != null) pop.close();
    rest_list = null;
}
fn forget() void {
    rest = null;
    run.cancel(rested, 0);
}
fn rested(_: usize) void {
    const r = rest orelse return;
    rest = null;
    for (wl.surfs.items) |s| {
        if (s == r.s and !s.dead) break;
    } else return;
    if (rest_list == r.s) {
        rest_list = null;
        return pop.pickAt(r.s, r.arg);
    }
    pop.close();
    tasks.rest(r.s, r.arg, r.x);
    rest_list = pop.cur;
    rest_from = r.arg;
}
