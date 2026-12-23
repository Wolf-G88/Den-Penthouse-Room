//! The buttons on the panel for programs: pinned ones and open windows.
//! Windows of one program share a button with its pin, and the user can drag
//! buttons into any order.
const std = @import("std");
const wl = @import("wl.zig");
const c = wl.c;
const look = @import("look.zig");
const room = @import("room.zig");
const apps = @import("apps.zig");
const pop = @import("pop.zig");
const run = @import("run.zig");
const panel = @import("panel.zig");
const common = @import("common");
const conf = common.conf;
const gfx = common.gfx;
const Surf = wl.Surf;
const Paint = wl.Paint;
const gpa = wl.gpa;

/// A program: its pin, its windows, or both.
pub const Task = struct { key: []const u8, pinned: bool, wins: std.ArrayList(u32) = .empty };
/// One button. `win` is set when every window has its own.
pub const Button = struct { task: usize, win: ?u32 = null, w: i32 = 0 };

var arena: std.heap.ArenaAllocator = .init(gpa);
pub var list: []Task = &.{};
pub var buttons: []Button = &.{};
/// Keys from left to right, kept while the program has a pin or a window.
var order: std.ArrayList([]const u8) = .empty;
var order_read = false;

/// The program behind the browser pin, found once when starting.
var browser_name: []const u8 = "";
pub fn init() void {
    run.ask("d=$(xdg-settings get default-web-browser 2>/dev/null); [ -n \"$d\" ] && echo \"${d%.desktop}\" && exit; b=$(readlink -f \"$(command -v x-www-browser)\") && basename \"$b\" && exit; for b in firefox firefox-esr google-chrome chromium brave-browser falkon; do command -v $b >/dev/null && echo $b && exit; done", "", 0, onBrowser);
}
fn onBrowser(s: []const u8, _: usize) void {
    browser_name = gpa.dupe(u8, std.mem.trim(u8, s, " \n")) catch "";
    panel.redraw();
}

fn program(cmd: []const u8) []const u8 {
    return std.fs.path.basename(cmd[0 .. std.mem.indexOfScalar(u8, cmd, ' ') orelse cmd.len]);
}
/// Whether a pin such as "terminal" stands for the program of a window.
fn stands(pin: []const u8, app: []const u8, id: []const u8) bool {
    const eq = std.ascii.eqlIgnoreCase;
    const eql = std.mem.eql;
    const short = app[if (std.mem.lastIndexOfScalar(u8, app, '.')) |d| d + 1 else 0..];
    if (eql(u8, pin, "settings")) return eql(u8, app, "den-room-settings");
    if (eql(u8, pin, "files")) {
        const f = program(look.cfg.s.apps_files);
        return eq(id, f) or eq(short, f) or eq(short, "den-penthouse");
    }
    if (eql(u8, pin, "terminal")) {
        const own = program(look.cfg.s.apps_terminal);
        if (own.len > 0) return eq(short, own) or eq(id, own);
        for ([_][]const u8{ "foot", "konsole", "kitty", "alacritty", "terminal", "gnome-terminal", "gnome-terminal-server", "ptyxis", "xfce4-terminal", "xterm" }) |t| if (eq(short, t)) return true;
        return false;
    }
    if (eql(u8, pin, "browser")) {
        const own = program(look.cfg.s.apps_browser);
        const b = if (own.len > 0) own else browser_name;
        if (b.len < 3 or app.len < 3) return false;
        // firefox and firefox-esr, google-chrome and google-chrome-stable.
        return eq(id, b) or std.ascii.startsWithIgnoreCase(app, b) or std.ascii.startsWithIgnoreCase(b, app);
    }
    return false;
}
fn keyOf(a: std.mem.Allocator, w: room.Window, pins: []const Task) []const u8 {
    const app = apps.ofWindow(w.app);
    const id = if (app) |x| x.id else w.app;
    if (id.len == 0) return std.fmt.allocPrint(a, "#{d}", .{w.id}) catch "";
    for (pins) |t| if (std.ascii.eqlIgnoreCase(t.key, id)) return t.key;
    for (pins) |t| if (stands(t.key, w.app, id)) return t.key;
    return id;
}
fn find(ts: []Task, key: []const u8) ?usize {
    for (ts, 0..) |t, i| if (std.mem.eql(u8, t.key, key)) return i;
    return null;
}
fn placeOf(key: []const u8) ?usize {
    for (order.items, 0..) |k, i| if (std.mem.eql(u8, k, key)) return i;
    return null;
}
fn put(at: usize, key: []const u8) void {
    const k = gpa.dupe(u8, key) catch return;
    order.insert(gpa, @min(at, order.items.len), k) catch gpa.free(k);
}

/// Works out which programs have a button, in the user's order.
fn gather(with_pins: bool, with_windows: bool) void {
    _ = arena.reset(.retain_capacity);
    const a = arena.allocator();
    var ts: std.ArrayList(Task) = .empty;
    if (!order_read) {
        order_read = true;
        if (conf.read(gpa, "layout.conf")) |t| {
            defer gpa.free(t);
            var it = std.mem.splitScalar(u8, t, '\n');
            while (it.next()) |raw| if (conf.split(raw)) |l| if (std.mem.eql(u8, l.key, "tasks")) {
                var kt = std.mem.tokenizeScalar(u8, l.value, ';');
                while (kt.next()) |k| if (placeOf(k) == null) put(order.items.len, k);
            };
        }
    }
    if (with_pins) {
        var it = std.mem.tokenizeScalar(u8, look.cfg.s.panel_pins, ' ');
        while (it.next()) |id| if (find(ts.items, id) == null) ts.append(a, .{ .key = a.dupe(u8, id) catch continue, .pinned = true }) catch {};
    }
    const np = ts.items.len;
    if (with_windows) for (room.st.windows.items) |w| {
        const key = keyOf(a, w, ts.items[0..np]);
        const i = find(ts.items, key) orelse blk: {
            ts.append(a, .{ .key = a.dupe(u8, key) catch return, .pinned = false }) catch return;
            break :blk ts.items.len - 1;
        };
        // Those on other desktops only hold their place.
        if (w.desk == room.st.desk or w.urgent) ts.items[i].wins.append(a, w.id) catch {};
    };
    var i: usize = 0;
    while (i < order.items.len) {
        if (find(ts.items, order.items[i]) == null) gpa.free(order.orderedRemove(i)) else i += 1;
    }
    for (ts.items, 0..) |t, k| if (placeOf(t.key) == null) {
        const after = if (t.pinned and k > 0) placeOf(ts.items[k - 1].key).? + 1 else if (t.pinned) 0 else order.items.len;
        put(after, t.key);
    };
    // The pins go by the settings file, in the places pins have.
    var out: std.ArrayList(Task) = .empty;
    var next: usize = 0;
    for (order.items) |*k| {
        var t = ts.items[find(ts.items, k.*).?];
        if (t.pinned) {
            t = ts.items[next];
            next += 1;
        }
        if (t.pinned or t.wins.items.len > 0) out.append(a, t) catch {};
        if (!std.mem.eql(u8, k.*, t.key)) {
            const own = gpa.dupe(u8, t.key) catch continue;
            gpa.free(k.*);
            k.* = own;
        }
    }
    list = out.items;
}

/// Draws the buttons between x and limit. Returns how much of it was used.
pub fn draw(s: *Surf, p: *Paint, x: i32, h: i32, limit: i32, with_pins: bool, with_windows: bool) i32 {
    const th = &look.th;
    gather(with_pins, with_windows);
    const a = arena.allocator();
    const isz = panel.iconSize(h);
    const cell = isz + panel.part(h, 18);
    const how = look.cfg.s.panel_buttons;
    var bs: std.ArrayList(Button) = .empty;
    var names: i32 = 0;
    for (list, 0..) |t, i| {
        if (t.wins.items.len == 0 or how == .icons) {
            bs.append(a, .{ .task = i, .w = cell }) catch {};
        } else if (how == .names) {
            names += 1;
            bs.append(a, .{ .task = i, .w = 0 }) catch {};
        } else for (t.wins.items) |id| {
            names += 1;
            bs.append(a, .{ .task = i, .win = id, .w = 0 }) catch {};
        }
    }
    buttons = bs.items;
    const n: i32 = @intCast(buttons.len);
    const space = @max(0, limit - x);
    if (n == 0) return 0;
    const wide = if (names > 0) std.math.clamp(@divTrunc(space - (n - names) * cell, names), cell, @max(cell, 200)) else 0;
    var total: i32 = 0;
    for (buttons) |*b| {
        if (b.w == 0) b.w = wide;
        total += b.w;
    }
    if (total > space) {
        // Too many even as icons: they all get smaller.
        total = 0;
        for (buttons) |*b| {
            b.w = @divTrunc(space, n);
            total += b.w;
        }
    }
    const x0 = if (look.cfg.s.panel_align == .center) @max(x, @min(@divTrunc(s.w - total, 2), limit - total)) else x;
    var bx = x0;
    var late: ?struct { usize, i32 } = null;
    for (buttons, 0..) |b, i| {
        if (panel.heldX(s, i)) |hx| {
            late = .{ i, std.math.clamp(hx, x0, @max(x0, x0 + total - b.w)) };
            // Its own place, for working out where it goes.
            _ = s.hit(.{ .x = bx, .y = 0, .w = b.w, .h = h }, panel.task_id, i);
        } else one(s, p, i, bx, h, isz);
        bx += b.w;
    }
    if (late) |l| {
        p.round(.{ .x = l[1] + 1, .y = 3, .w = buttons[l[0]].w - 2, .h = h - 6 }, 6, th.raised);
        face(s, p, buttons[l[0]], .{ .x = l[1], .y = 0, .w = buttons[l[0]].w, .h = h }, isz, true);
    }
    return x0 + total - x;
}
fn one(s: *Surf, p: *Paint, i: usize, x: i32, h: i32, isz: i32) void {
    const r: gfx.Rect = .{ .x = x, .y = 0, .w = buttons[i].w, .h = h };
    const hot = s.hit(r, panel.task_id, i);
    face(s, p, buttons[i], r, isz, hot);
}
fn face(_: *Surf, p: *Paint, b: Button, full: gfx.Rect, isz: i32, hot: bool) void {
    const th = &look.th;
    const h = full.h;
    const t = list[b.task];
    const r: gfx.Rect = .{ .x = full.x + 2, .y = 4, .w = full.w - 4, .h = h - 8 };
    const one_: [1]u32 = .{b.win orelse 0};
    const wins: []const u32 = if (b.win != null) &one_ else t.wins.items;
    var focused = false;
    var urgent = false;
    var away = true;
    for (wins) |id| if (room.window(id)) |w| {
        focused = focused or w.focused;
        urgent = urgent or w.urgent;
        away = away and w.minimized;
    };
    if (focused or urgent or hot) p.round(r, 5, if (urgent) th.alert else if (focused) gfx.mix(th.panel, th.accent_deep, 120) else th.raised);
    const names = look.cfg.s.panel_buttons != .icons and wins.len > 0;
    const z = @min(isz, full.w - 2);
    const labelled = names and full.w > z + 48;
    const ix = if (labelled) r.x + 8 else full.x + @divTrunc(full.w - z, 2);
    if (z >= 8) icon(p, t, ix, @divTrunc(h - z, 2) - 1, z);
    if (wins.len == 0) return;
    // A line for each window, up to four; the one in use is brighter.
    const k: i32 = @intCast(@min(wins.len, 4));
    const line = if (focused) th.accent else gfx.mix(th.panel, th.accent, 130);
    if (labelled) {
        const fs = panel.textSize(h);
        var lw = r.w - z - 22;
        if (wins.len > 1) {
            var nb: [8]u8 = undefined;
            const ns = std.fmt.bufPrint(&nb, "{d}", .{wins.len}) catch "";
            const nw = @max(18, p.width(ns, fs - 2, true) + 10);
            const nr: gfx.Rect = .{ .x = r.x + r.w - nw - 6, .y = @divTrunc(h - 18, 2), .w = nw, .h = 18 };
            p.round(nr, 9, gfx.mix(th.panel, th.line, 200));
            _ = p.text(nr, ns, fs - 2, th.panel_text, .{ .center = true, .bold = true });
            lw -= nw + 6;
        }
        _ = p.text(.{ .x = r.x + z + 15, .y = r.y, .w = lw, .h = r.h }, if (wins.len == 1) titleOf(wins[0]) else name(t), fs - 1, if (away) th.dim else th.panel_text, .{});
        p.fill(.{ .x = r.x + 8, .y = r.y + r.h - 2, .w = r.w - 16, .h = 2 }, line);
        return;
    }
    const seg = if (k == 1) @divTrunc(z, 2) + 2 else @divTrunc(z + 4, k) - 2;
    const tw = k * (seg + 2) - 2;
    var i: i32 = 0;
    while (i < k) : (i += 1) p.fill(.{ .x = full.x + @divTrunc(full.w - tw, 2) + i * (seg + 2), .y = r.y + r.h - 2, .w = seg, .h = 2 }, line);
}
fn icon(p: *Paint, t: Task, x: i32, y: i32, z: i32) void {
    if (t.pinned) return panel.pinIcon(p, t.key, x, y, z);
    const w = room.window(if (t.wins.items.len > 0) t.wins.items[0] else return) orelse return;
    const app = apps.ofWindow(w.app);
    if (std.mem.eql(u8, w.app, "den-room-screenshot")) return look.sign(p, .camera, x, y, z, look.th.accent);
    if (std.mem.eql(u8, w.app, "den-room-settings")) return look.sign(p, .gear, x, y, z, look.th.accent);
    apps.drawIcon(p, if (app) |v| v.icon else w.app, if (app) |v| v.name else w.title, x, y, z);
}
fn titleOf(id: u32) []const u8 {
    const w = room.window(id) orelse return "";
    return if (w.title.len > 0) w.title else w.app;
}
pub fn name(t: Task) []const u8 {
    const eql = std.mem.eql;
    // Several terminals can share that pin.
    if (t.pinned and eql(u8, t.key, "terminal")) return "Terminal";
    if (t.wins.items.len > 0) if (room.window(t.wins.items[0])) |w| if (apps.ofWindow(w.app)) |x| return x.name;
    if (t.pinned) {
        if (eql(u8, t.key, "files")) return "Den Penthouse";
        if (eql(u8, t.key, "browser")) return "Browser";
        if (eql(u8, t.key, "settings")) return "Settings";
        if (panel.byId(t.key)) |x| return x.name;
    }
    return if (t.wins.items.len > 0) titleOf(t.wins.items[0]) else t.key;
}
/// What a button says when the mouse rests on it.
pub fn tip(i: usize) []const u8 {
    if (i >= buttons.len) return "";
    const b = buttons[i];
    const t = list[b.task];
    if (b.win) |w| return titleOf(w);
    if (t.wins.items.len == 1) return titleOf(t.wins.items[0]);
    if (t.wins.items.len > 1) return std.fmt.allocPrint(arena.allocator(), "{s}: {d} windows", .{ name(t), t.wins.items.len }) catch "";
    return name(t);
}

// Pressing

pub fn press(s: *Surf, i: usize, b: u32, mx: i32) void {
    if (i >= buttons.len) return;
    const t = list[buttons[i].task];
    const only: ?u32 = buttons[i].win orelse if (t.wins.items.len == 1) t.wins.items[0] else null;
    if (b == c.BTN_RIGHT) return menu(s, t, only, mx);
    if (b == c.BTN_MIDDLE) {
        if (only) |w| room.send("close {d}", .{w}) else if (t.wins.items.len == 0) panel.openPin(t.key);
        return;
    }
    if (only) |w| return room.send("toggle {d}", .{w});
    if (t.wins.items.len == 0) return panel.openPin(t.key);
    // Several windows: a list to pick from.
    const a = pop.fresh();
    pop.add(.{ .label = a.dupe(u8, name(t)) catch "" });
    for (t.wins.items) |w| pop.add(.{ .label = a.dupe(u8, titleOf(w)) catch "", .ticked = if (room.window(w)) |v| v.focused else false, .go = go("focus"), .arg = w });
    const at = panel.nextTo(s, mx, 260);
    pop.show(at[0], at[1], !panel.top());
}
/// A file is dragged and rests on a button: its window comes to the front, or
/// the list of its windows opens.
pub fn rest(s: *Surf, i: usize, mx: i32) void {
    if (i >= buttons.len) return;
    const t = list[buttons[i].task];
    const only: ?u32 = buttons[i].win orelse if (t.wins.items.len == 1) t.wins.items[0] else null;
    if (only) |w| return room.send("focus {d}", .{w});
    if (t.wins.items.len > 1) press(s, i, c.BTN_LEFT, mx);
}
fn go(comptime cmd: []const u8) *const fn (usize) void {
    return struct {
        fn f(i: usize) void {
            room.send(cmd ++ " {d}", .{i});
        }
    }.f;
}
var chosen: [256]u8 = undefined;
var chosen_len: usize = 0;
fn menu(s: *Surf, t: Task, only: ?u32, mx: i32) void {
    const at = panel.nextTo(s, mx, 200);
    if (only) |w| return panel.windowMenu(w, at[0], at[1]);
    if (t.key.len > chosen.len) return;
    @memcpy(chosen[0..t.key.len], t.key);
    chosen_len = t.key.len;
    const a = pop.fresh();
    pop.add(.{ .label = a.dupe(u8, name(t)) catch "" });
    pop.add(.{ .label = if (t.wins.items.len > 0) "Open another" else "Open", .go = openIt });
    pop.add(if (t.pinned) .{ .label = "Remove from panel", .go = unpinIt } else .{ .label = "Pin to panel", .go = pinIt });
    if (t.wins.items.len > 1) {
        pop.add(.{ .label = "", .line = true });
        pop.add(.{ .label = "Minimize all", .go = allOf("minimize") });
        pop.add(.{ .label = std.fmt.allocPrint(a, "Close all {d}", .{t.wins.items.len}) catch "Close all", .danger = true, .go = allOf("close") });
    }
    pop.show(at[0], at[1], !panel.top());
}
fn openIt(_: usize) void {
    panel.openPin(chosen[0..chosen_len]);
}
fn unpinIt(_: usize) void {
    panel.unpin(chosen[0..chosen_len]);
}
fn pinIt(_: usize) void {
    panel.pin(chosen[0..chosen_len]);
}
fn allOf(comptime cmd: []const u8) *const fn (usize) void {
    return struct {
        fn f(_: usize) void {
            const i = find(list, chosen[0..chosen_len]) orelse return;
            for (list[i].wins.items) |w| room.send(cmd ++ " {d}", .{w});
        }
    }.f;
}
/// The pin a window belongs to, if any.
pub fn pinOf(id: u32) ?[]const u8 {
    for (list) |t| if (t.pinned) for (t.wins.items) |w| if (w == id) return t.key;
    return null;
}

// Dragging

/// Puts one button's program right before or after another's.
pub fn shift(from: usize, to: usize, after: bool) void {
    if (from >= list.len or to >= list.len) return;
    const own = placeOf(list[from].key) orelse return;
    const k = order.orderedRemove(own);
    const at = placeOf(list[to].key) orelse return;
    order.insert(gpa, if (after) at + 1 else at, k) catch return;
    look.cfg.s.panel_pins = sorted(look.cfg.arena.allocator(), look.cfg.s.panel_pins);
}
/// The pins in the order they have on the panel; any others last.
pub fn sorted(a: std.mem.Allocator, pins: []const u8) []const u8 {
    var o: std.ArrayList(u8) = .empty;
    for (order.items) |k| {
        var it = std.mem.tokenizeScalar(u8, pins, ' ');
        while (it.next()) |x| if (std.mem.eql(u8, x, k)) {
            o.print(a, " {s}", .{x}) catch {};
            break;
        };
    }
    var it = std.mem.tokenizeScalar(u8, pins, ' ');
    while (it.next()) |x| if (placeOf(x) == null) o.print(a, " {s}", .{x}) catch {};
    return std.mem.trimLeft(u8, o.items, " ");
}
pub fn keepOrder() void {
    var o: std.ArrayList(u8) = .empty;
    defer o.deinit(gpa);
    // A window without a program name means nothing the next time.
    for (order.items) |k| if (k[0] != '#') o.print(gpa, "{s}{s}", .{ if (o.items.len > 0) ";" else "", k }) catch {};
    conf.set("layout.conf", "tasks", o.items) catch {};
}
