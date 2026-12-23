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
const main = @import("main.zig");
const common = @import("common");
const gfx = common.gfx;
const Surf = wl.Surf;
const Paint = wl.Paint;
const gpa = wl.gpa;

var bars: std.ArrayList(*Surf) = .empty;
/// The screen the last shortcut was used on.
pub var here: []const u8 = "";

const do: wl.Do = .{ .draw = draw, .act = act, .wheel = wheel, .closed = gone, .stretch = &.{ .sides = sides, .limits = limits, .done = pulled, .grip = 4 } };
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
    return .{ x - @divTrunc(w, 2), if (top()) height() + 6 else z[1] };
}

const Id = enum(u32) { menu = 1, desk, pin, window, tray, sound, network, battery, clipboard, bell, clock, meter, _ };
var spots: [16]struct { id: u32 = 0, x: i32 = 0 } = @splat(.{});

pub fn draw(s: *Surf, p: *Paint) void {
    const th = &look.th;
    const h = s.h;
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
    var rx = s.w - 6;
    var it = std.mem.splitBackwardsScalar(u8, look.cfg.s.panel_right, ' ');
    while (it.next()) |name| rx -= piece(s, p, name, rx, h, true, 0);
    var x: i32 = 4;
    var jt = std.mem.tokenizeScalar(u8, look.cfg.s.panel_left, ' ');
    while (jt.next()) |name| x += piece(s, p, name, x, h, false, rx - 8);
}

/// Draws one part at x and returns its width. For the right side x is where
/// it ends.
fn piece(s: *Surf, p: *Paint, name: []const u8, x: i32, h: i32, right: bool, limit: i32) i32 {
    const th = &look.th;
    const eql = std.mem.eql;
    // Everything on the panel grows and shrinks with it; made for 52.
    const isz = part(h, 28);
    const cell = part(h, 36);
    const small = part(h, 22);
    const slot = small + 12;
    const fs = std.math.clamp(@divTrunc(look.font() * h, 52), look.font() - 2, look.font() * 2);
    const Simple = struct { []const u8, Id, look.Sign };
    if (eql(u8, name, "menu")) {
        const w = h + 6;
        const r = place(x, w, h, right);
        const hot = s.hit(r, 1, 0) or menu.isOpen();
        if (hot) look.lit(p, r.inset(4), false);
        const z = cell;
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
    if (eql(u8, name, "pins")) {
        var w: i32 = 0;
        var it = std.mem.tokenizeScalar(u8, look.cfg.s.panel_pins, ' ');
        var i: usize = 0;
        while (it.next()) |_| w += h;
        const x0 = if (right) x - w else x;
        it.reset();
        while (it.next()) |id| : (i += 1) {
            const r: gfx.Rect = .{ .x = x0 + @as(i32, @intCast(i)) * h, .y = 0, .w = h, .h = h };
            if (s.hit(r, 3, i)) look.lit(p, r.inset(4), false);
            pinIcon(p, id, r.x + @divTrunc(h - isz, 2), @divTrunc(h - isz, 2), isz);
        }
        return w + sep(p, x0 + w, h, right);
    }
    if (eql(u8, name, "windows")) {
        var n: i32 = 0;
        for (room.st.windows.items) |w| {
            if (w.desk == room.st.desk or w.urgent) n += 1;
        }
        const room_w = limit - x;
        if (n == 0 or room_w < 40) return @max(0, room_w);
        const bw = @min(200, @divTrunc(room_w, n));
        var i: i32 = 0;
        for (room.st.windows.items) |w| {
            if (w.desk != room.st.desk and !w.urgent) continue;
            const r: gfx.Rect = .{ .x = x + i * bw + 2, .y = 5, .w = bw - 4, .h = h - 10 };
            i += 1;
            const hot = s.hit(r, 4, w.id);
            if (w.focused or hot or w.urgent) {
                p.round(r, 5, if (w.urgent) th.alert else if (w.focused) gfx.mix(th.panel, th.accent_deep, 120) else th.raised);
            }
            p.fill(.{ .x = r.x + 8, .y = r.y + r.h - 2, .w = r.w - 16, .h = 2 }, if (w.focused) th.accent else gfx.mix(th.panel, th.line, 200));
            const app = apps.ofWindow(w.app);
            const z = part(h, 24);
            if (r.w >= z + 4) apps.drawIcon(p, if (app) |a| a.icon else w.app, if (app) |a| a.name else w.title, r.x + 8, @divTrunc(h - z, 2), z);
            if (r.w > z + 40) _ = p.text(.{ .x = r.x + z + 15, .y = r.y, .w = r.w - z - 22, .h = r.h }, if (w.title.len > 0) w.title else w.app, fs - 1, if (w.minimized) th.dim else th.panel_text, .{});
        }
        return room_w;
    }
    if (eql(u8, name, "clock")) {
        var b1: [32]u8 = undefined;
        var b2: [48]u8 = undefined;
        const t1 = main.timeText(&b1, false);
        const t2 = main.dateText(&b2);
        // A thin panel has room for the time alone.
        const two = h >= 40;
        const w = @max(p.width(t1, fs + 1, true), if (two) p.width(t2, fs - 3, false) else 0) + 22;
        const r = place(x, w, h, right);
        if (s.hit(r, 11, 0)) look.lit(p, r.inset(3), false);
        const mid = @divTrunc(h, 2);
        const up = part(h, 20);
        _ = p.text(if (two) .{ .x = r.x, .y = mid - up + 1, .w = w, .h = up } else r, t1, fs + 1, th.panel_text, .{ .center = true, .bold = true });
        if (two) _ = p.text(.{ .x = r.x, .y = mid, .w = w, .h = part(h, 17) }, t2, fs - 3, th.dim, .{ .center = true });
        return w;
    }
    if (eql(u8, name, "tray")) {
        const w: i32 = @as(i32, @intCast(tray.items.items.len)) * slot;
        if (w == 0) return 0;
        const x0 = if (right) x - w else x;
        for (tray.items.items, 0..) |t, i| {
            const r: gfx.Rect = .{ .x = x0 + @as(i32, @intCast(i)) * slot, .y = 0, .w = slot, .h = h };
            if (s.hit(r, 5, i)) look.lit(p, .{ .x = r.x, .y = 6, .w = slot, .h = h - 12 }, false);
            tray.draw(p, t, r.x + 6, @divTrunc(h - small, 2), small);
        }
        return w;
    }
    if (eql(u8, name, "cpu") or eql(u8, name, "memory")) {
        // Small upright bars on the panel itself.
        const cpu = eql(u8, name, "cpu");
        const k: i32 = if (cpu) @intCast(@min(sys.cores, 32)) else 1;
        const cw: i32 = if (cpu) (if (k > 12) 4 else 6) else 12;
        const w = k * (cw + 1) + 12;
        const r = place(x, w, h, right);
        _ = s.hit(r, 12, 0);
        for (0..@intCast(k)) |i| {
            const v = if (cpu) sys.core[i] else @as(f32, @floatFromInt(sys.mem_used)) / @as(f32, @floatFromInt(sys.mem_all));
            look.column(p, .{ .x = r.x + 6 + @as(i32, @intCast(i)) * (cw + 1), .y = 10, .w = cw, .h = h - 20 }, v, look.level(v));
        }
        return w;
    }
    if (eql(u8, name, "speed")) {
        const w = 92;
        const r = place(x, w, h, right);
        var b: [32]u8 = undefined;
        var q: [40]u8 = undefined;
        const mid = @divTrunc(h, 2);
        _ = p.text(.{ .x = r.x, .y = mid - 17, .w = w - 6, .h = 17 }, std.fmt.bufPrint(&q, "↓ {s}/s", .{sys.size(&b, sys.down)}) catch "", look.font() - 3, th.accent, .{ .right = true });
        _ = p.text(.{ .x = r.x, .y = mid, .w = w - 6, .h = 17 }, std.fmt.bufPrint(&q, "↑ {s}/s", .{sys.size(&b, sys.up)}) catch "", look.font() - 3, th.alert_shine, .{ .right = true });
        return w;
    }
    if (eql(u8, name, "battery")) {
        const bt = sys.battery orelse return 0;
        const w = small + 6 + p.width("100%", fs - 2, false) + 6;
        const r = place(x, w, h, right);
        if (s.hit(r, 8, 0)) look.lit(p, .{ .x = r.x, .y = 6, .w = w, .h = h - 12 }, false);
        const y = @divTrunc(h - small, 2);
        const col = if (bt.pct <= 15 and !bt.charging) th.alert_shine else th.accent;
        p.fill(.{ .x = r.x + 3 + @divTrunc(small * 4, 22), .y = y + @divTrunc(small * 8, 22), .w = @divTrunc(@as(i32, @intCast(bt.pct)) * small * 13, 2200), .h = @divTrunc(small * 7, 22) }, col);
        look.sign(p, .battery, r.x + 3, y, small, th.panel_text);
        var b: [8]u8 = undefined;
        _ = p.text(.{ .x = r.x + small + 6, .y = 0, .w = w - small - 6, .h = h }, std.fmt.bufPrint(&b, "{d}%", .{bt.pct}) catch "", fs - 2, if (bt.charging) th.accent else th.panel_text, .{});
        return w;
    }
    inline for ([_]Simple{ .{ "sound", .sound, .speaker }, .{ "network", .network, .wifi }, .{ "clipboard", .clipboard, .clipboard }, .{ "bell", .bell, .bell } }) |q| if (eql(u8, name, q[0])) {
        const w = slot;
        const r = place(x, w, h, right);
        if (s.hit(r, @intFromEnum(q[1]), 0)) look.lit(p, .{ .x = r.x, .y = 6, .w = w, .h = h - 12 }, false);
        const g: look.Sign = switch (q[1]) {
            .sound => if (quick.muted or quick.volume == 0) .mute else .speaker,
            .network => switch (quick.link) {
                .none => .nonet,
                .wired => .wired,
                .wifi => .wifi,
            },
            else => q[2],
        };
        look.sign(p, g, r.x + 6, @divTrunc(h - small, 2), small, if (q[1] == .bell and notify.quiet) th.dim else th.panel_text);
        if (q[1] == .bell and notify.unseen > 0) p.round(.{ .x = r.x + small - 1, .y = @divTrunc(h - small, 2) - 1, .w = 9, .h = 9 }, 4, th.alert_shine);
        return w;
    };
    return 0;
}
/// A size that fits a panel of 52, for one of `h`.
fn part(h: i32, v: i32) i32 {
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

fn pinAt(i: usize) ?[]const u8 {
    var it = std.mem.tokenizeScalar(u8, look.cfg.s.panel_pins, ' ');
    var k: usize = 0;
    while (it.next()) |id| : (k += 1) if (k == i) return id;
    return null;
}
fn byId(id: []const u8) ?*apps.App {
    apps.load();
    for (apps.list.items) |*x| if (std.mem.eql(u8, x.id, id)) return x;
    return null;
}
fn pinIcon(p: *Paint, id: []const u8, x: i32, y: i32, z: i32) void {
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
    run.spawn(if (b.len > 0) b else "d=$(xdg-settings get default-web-browser 2>/dev/null); [ -n \"$d\" ] && command -v gtk-launch >/dev/null && exec gtk-launch \"${d%.desktop}\"; for b in x-www-browser firefox firefox-esr google-chrome chromium brave-browser falkon; do command -v $b >/dev/null && exec $b; done");
}

fn act(s: *Surf, id: u32, arg: usize, b: u32) void {
    here = s.o.out.?.name;
    const right = b == c.BTN_RIGHT;
    const mx: i32 = @intFromFloat(wl.mouse_x);
    if (right and id != 4 and id != 5 and id != 3) return ownMenu(s, mx);
    switch (@as(Id, @enumFromInt(id))) {
        .menu => menu.toggle(),
        .desk => room.send("do desktop {d}", .{arg + 1}),
        .pin => if (pinAt(arg)) |x| if (right) pinMenu(s, mx, arg) else openPin(x),
        .window => {
            if (b == c.BTN_MIDDLE) return room.send("close {d}", .{arg});
            if (right) return windowMenu(@intCast(arg), nextTo(s, mx, 200)[0], nextTo(s, mx, 200)[1]);
            room.send("toggle {d}", .{arg});
        },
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
        else => {},
    }
}
fn wheel(s: *Surf, d: f32) void {
    const h = s.hot orelse return;
    if (h.id == @intFromEnum(Id.sound)) quick.volumeAct(if (d < 0) "up" else "down");
    if (h.id == @intFromEnum(Id.desk)) room.send("do desktop {s}", .{if (d < 0) "previous" else "next"});
}

fn ownMenu(s: *Surf, x: i32) void {
    _ = pop.fresh();
    pop.add(.{ .label = "Panel settings", .sign = .gear, .go = openSettings, .arg = 1 });
    pop.add(.{ .label = if (top()) "Move panel to the bottom" else "Move panel to the top", .sign = .screen, .go = flip });
    pop.add(.{ .label = "", .line = true });
    pop.add(.{ .label = "Restart the shell (windows stay)", .sign = .restart, .go = restart });
    const at = nextTo(s, x, 240);
    pop.show(at[0], at[1], !top());
}
pub fn openSettings(page: usize) void {
    main.settings(switch (page) {
        1 => "panel",
        2 => "look",
        3 => "desktop",
        4 => "screens",
        else => "",
    });
}
fn flip(_: usize) void {
    main.save("panel.side", if (top()) "bottom" else "top");
}
pub fn restart(_: usize) void {
    room.send("do restart-shell", .{});
}

var pin_arg: usize = 0;
fn pinMenu(s: *Surf, x: i32, i: usize) void {
    _ = pop.fresh();
    pop.add(.{ .label = "Open", .go = pinOpen, .arg = i });
    pop.add(.{ .label = "Remove from panel", .go = unpin, .arg = i });
    const at = nextTo(s, x, 180);
    pop.show(at[0], at[1], !top());
}
fn pinOpen(i: usize) void {
    if (pinAt(i)) |x| openPin(x);
}
fn unpin(i: usize) void {
    var o: std.ArrayList(u8) = .empty;
    defer o.deinit(gpa);
    var it = std.mem.tokenizeScalar(u8, look.cfg.s.panel_pins, ' ');
    var k: usize = 0;
    while (it.next()) |id| : (k += 1) if (k != i) o.print(gpa, "{s}{s}", .{ if (o.items.len > 0) " " else "", id }) catch {};
    main.save("panel.pins", o.items);
}
pub fn pin(id: []const u8) void {
    var it = std.mem.tokenizeScalar(u8, look.cfg.s.panel_pins, ' ');
    while (it.next()) |x| if (std.mem.eql(u8, x, id)) return;
    // A name with a space in it can't be listed.
    if (std.mem.indexOfScalar(u8, id, ' ') != null) return;
    const v = std.fmt.allocPrint(gpa, "{s} {s}", .{ look.cfg.s.panel_pins, id }) catch return;
    defer gpa.free(v);
    main.save("panel.pins", std.mem.trim(u8, v, " "));
}

/// Choices for one window, from the panel or its title bar.
pub fn windowMenu(id: u32, x: i32, y: i32) void {
    const w = room.window(id) orelse return;
    const a = pop.fresh();
    const mk = struct {
        fn f(comptime cmd: []const u8) *const fn (usize) void {
            return struct {
                fn g(i: usize) void {
                    room.send(cmd ++ " {d}", .{i});
                }
            }.g;
        }
    }.f;
    pop.add(.{ .label = if (w.max) "Restore" else "Maximize", .go = mk("maximize"), .arg = id });
    pop.add(.{ .label = "Minimize", .go = mk("minimize"), .arg = id });
    pop.add(.{ .label = "Fullscreen", .go = mk("fullscreen"), .arg = id });
    pop.add(.{ .label = "", .line = true });
    for (1..room.st.desks + 1) |d| pop.add(.{ .label = std.fmt.allocPrint(a, "Desktop {d}", .{d}) catch "", .ticked = w.desk == d, .go = toDesk, .arg = @as(usize, id) * 100 + d });
    pop.add(.{ .label = "", .line = true });
    if (apps.ofWindow(w.app)) |x_| {
        win_app = x_.id;
        pop.add(.{ .label = "Pin to panel", .go = pinApp });
    }
    pop.add(.{ .label = "Close", .go = mk("close"), .arg = id, .danger = true });
    pop.show(x, y, y >= 600 and !top());
}
var win_app: []const u8 = "";
fn pinApp(_: usize) void {
    pin(win_app);
}
fn toDesk(v: usize) void {
    room.send("send {d} {d}", .{ v / 100, v % 100 });
}
