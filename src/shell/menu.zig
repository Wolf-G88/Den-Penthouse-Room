//! The start menu: places on the left, programs on the right, search on top.
const std = @import("std");
const wl = @import("wl.zig");
const c = wl.c;
const look = @import("look.zig");
const apps = @import("apps.zig");
const pop = @import("pop.zig");
const panel = @import("panel.zig");
const desk = @import("desk.zig");
const run = @import("run.zig");
const main = @import("main.zig");
const gfx = @import("common").gfx;
const Surf = wl.Surf;
const Paint = wl.Paint;
const gpa = std.heap.c_allocator;

pub const W = 560;
pub const H = 500;
fn LW() i32 {
    return 104 + look.cfg.s.menu_icon_size + 4 * look.cfg.s.menu_font_size;
}
fn RH() i32 {
    return @max(look.cfg.s.menu_icon_size + 12, look.cfg.s.menu_font_size + 18);
}
/// Height of one place in the left column.
fn PH() i32 {
    return RH() - 2;
}
fn f0() i32 {
    return look.cfg.s.menu_font_size;
}
const do: wl.Do = .{ .draw = draw, .act = act, .key = key, .wheel = wheel, .closed = pop.gone, .resized = fits, .stretch = &.{ .sides = sides, .limits = limits, .done = pulled } };
fn sides(_: *Surf) wl.Sides {
    // The corner at the menu button stays where it is.
    return if (panel.top()) .{ .r = true, .b = true } else .{ .r = true, .t = true };
}
fn limits(s: *Surf) [4]i32 {
    const a = panel.area(s.o.out.?);
    return .{ 400, 300, a.w, a.h };
}
fn pulled(_: *Surf, r: gfx.Rect) void {
    desk.keepSize("menu", r.w, r.h);
}
fn fits(s: *Surf) void {
    scroll = @min(scroll, found.items.len -| rows(s));
}
var query: std.ArrayList(u8) = .empty;
var found: std.ArrayList(usize) = .empty;
var at: usize = 0;
var scroll: usize = 0;

pub fn isOpen() bool {
    return pop.isOpen(&do);
}
pub fn toggle() void {
    if (isOpen()) return pop.close();
    const o = panel.outHere() orelse return;
    query.clearRetainingCapacity();
    // Read again each time, so a program installed a minute ago is there.
    apps.reload();
    filter();
    const z = desk.sizeOf(o);
    const kept = desk.keptSize("menu") orelse .{ W, H };
    _ = pop.open(.{ .name = "den-room-start", .do = &do, .w = @max(400, kept[0]), .h = @max(300, kept[1]), .out = o }, 6, if (panel.top()) 0 else z[1]);
}
fn filter() void {
    found.clearRetainingCapacity();
    at = 0;
    scroll = 0;
    for (apps.list.items, 0..) |*x, i| if (apps.score(x, query.items) > 0) found.append(gpa, i) catch {};
    if (query.items.len > 0) {
        std.mem.sort(usize, found.items, {}, struct {
            fn lt(_: void, x: usize, y: usize) bool {
                return apps.score(&apps.list.items[x], query.items) > apps.score(&apps.list.items[y], query.items);
            }
        }.lt);
        return;
    }
    // The few used most come first, the rest stay in order.
    for (0..5) |n| {
        var best: ?usize = null;
        for (found.items[@min(n, found.items.len)..], n..) |x, i| {
            const u = apps.list.items[x].uses;
            if (u > 0 and (best == null or u > apps.list.items[found.items[best.?]].uses)) best = i;
        }
        const b = best orelse break;
        const v = found.orderedRemove(b);
        found.insert(gpa, n, v) catch {};
    }
}
fn rows(s: *const Surf) usize {
    return @intCast(@max(1, @divTrunc(s.h - 78, RH())));
}
const Place = struct { label: []const u8, icon: ?gfx.Icon = null, sign: ?look.Sign = null };
const places = [_]Place{
    .{ .label = "Home", .icon = .home },          .{ .label = "Desktop", .icon = .desktop },
    .{ .label = "Documents", .icon = .document }, .{ .label = "Downloads", .icon = .download },
    .{ .label = "Music", .icon = .music },        .{ .label = "Pictures", .icon = .picture },
    .{ .label = "Videos", .icon = .video },       .{ .label = "Trash", .icon = .trash },
};
const system = [_]Place{ .{ .label = "System", .sign = .screen }, .{ .label = "Settings", .sign = .gear }, .{ .label = "Power", .sign = .power } };

fn draw(s: *Surf, p: *Paint) void {
    const th = &look.th;
    look.card(p, .{ .w = s.w, .h = s.h }, true);
    look.sign(p, .paw, 18, 16, 28, th.alert_shine);
    _ = p.text(.{ .x = 54, .y = 12, .w = LW() - 60, .h = 20 }, "DEN PENTHOUSE", f0() - 2, th.text, .{ .bold = true });
    _ = p.text(.{ .x = 54, .y = 30, .w = LW() - 60, .h = 18 }, "ROOM", f0() - 3, th.accent, .{ .bold = true });
    var y: i32 = 62;
    for (places, 0..) |q, i| {
        // A small menu keeps the lower ones, which nothing else opens.
        if (y + PH() > s.h - 12 - 3 * PH() - 7) break;
        place(s, p, y, q, 1, i);
        y += PH();
    }
    y = s.h - 12 - 3 * PH();
    p.fill(.{ .x = 18, .y = y - 7, .w = LW() - 32, .h = 1 }, th.line);
    for (system, 0..) |q, i| {
        place(s, p, y, q, 2, i);
        y += PH();
    }
    p.fill(.{ .x = LW(), .y = 18, .w = 1, .h = s.h - 36 }, th.line);

    const f: gfx.Rect = .{ .x = LW() + 14, .y = 16, .w = s.w - LW() - 30, .h = 38 };
    p.round(f, 7, th.accent);
    p.round(f.inset(1), 6, gfx.mix(th.surface, 0, 60));
    p.icon(.search, f.x + 10, f.y + 9, 20, th.accent);
    const tw = p.text(.{ .x = f.x + 40, .y = f.y, .w = f.w - 50, .h = f.h }, if (query.items.len > 0) query.items else "Type to search", f0() + 1, if (query.items.len > 0) th.text else th.dim, .{});
    p.fill(.{ .x = f.x + 41 + (if (query.items.len > 0) tw else -3), .y = f.y + 9, .w = 2, .h = 20 }, th.accent);

    const n = rows(s);
    y = 66;
    if (found.items.len == 0) {
        var b: [200]u8 = undefined;
        const r: gfx.Rect = .{ .x = LW() + 10, .y = y, .w = s.w - LW() - 22, .h = RH() };
        look.lit(p, r, true);
        look.sign(p, .terminal, r.x + 9, r.y + 9, 24, th.accent_text);
        _ = p.text(.{ .x = r.x + 46, .y = r.y, .w = r.w - 50, .h = r.h }, std.fmt.bufPrint(&b, "Run \"{s}\"", .{query.items[0..@min(150, query.items.len)]}) catch "Run it", f0() + 1, th.accent_text, .{});
        _ = s.hit(r, 4, 0);
        return;
    }
    for (found.items[@min(scroll, found.items.len)..], scroll..) |ai, i| {
        if (i >= scroll + n) break;
        const a = &apps.list.items[ai];
        const r: gfx.Rect = .{ .x = LW() + 10, .y = y, .w = s.w - LW() - 30, .h = RH() - 2 };
        const hot = s.hit(r, 3, i);
        if (i == at or hot) look.lit(p, r, i == at);
        const col = if (i == at) th.accent_text else th.text;
        const z = look.cfg.s.menu_icon_size;
        apps.drawIcon(p, a.icon, a.name, r.x + 8, r.y + @divTrunc(r.h - z, 2), z);
        const w = p.text(.{ .x = r.x + z + 18, .y = r.y, .w = r.w - z - 28, .h = r.h }, a.name, f0() + 1, col, .{});
        if (r.w - z - 48 - w > 60 and a.generic.len > 0 and !std.mem.eql(u8, a.generic, a.name)) _ = p.text(.{ .x = r.x + z + 34 + w, .y = r.y, .w = r.w - z - 44 - w, .h = r.h }, a.generic, f0() - 2, if (i == at) col else th.dim, .{});
        y += RH();
    }
    if (found.items.len > n) {
        const full: f32 = @floatFromInt(s.h - 90);
        const k = full / @as(f32, @floatFromInt(found.items.len));
        p.fill(.{ .x = s.w - 14, .y = 66 + @as(i32, @intFromFloat(k * @as(f32, @floatFromInt(scroll)))), .w = 4, .h = @intFromFloat(k * @as(f32, @floatFromInt(n))) }, th.accent_deep);
    }
}
fn place(s: *Surf, p: *Paint, y: i32, q: Place, id: u32, i: usize) void {
    const r: gfx.Rect = .{ .x = 10, .y = y, .w = LW() - 18, .h = PH() - 2 };
    const hot = s.hit(r, id, i);
    if (hot) look.lit(p, r, false);
    const col = if (id == 2 and i == 2) look.th.alert_shine else look.th.accent;
    const z = @divTrunc(look.cfg.s.menu_icon_size * 7, 8);
    const zy = r.y + @divTrunc(r.h - z, 2);
    if (q.icon) |g| p.icon(g, r.x + 9, zy, z, col) else look.sign(p, q.sign.?, r.x + 9, zy, z, col);
    _ = p.text(.{ .x = r.x + z + 20, .y = r.y, .w = r.w - z - 24, .h = r.h }, q.label, f0() + 1, look.th.text, .{});
}
fn act(s: *Surf, id: u32, i: usize, b: u32) void {
    switch (id) {
        1 => {
            pop.close();
            const home = std.posix.getenv("HOME") orelse "/";
            desk.openDir(switch (i) {
                0 => home,
                1 => desk.userDir("DESKTOP"),
                2 => desk.userDir("DOCUMENTS"),
                3 => desk.userDir("DOWNLOAD"),
                4 => desk.userDir("MUSIC"),
                5 => desk.userDir("PICTURES"),
                6 => desk.userDir("VIDEOS"),
                else => "trash:",
            });
        },
        2 => {
            pop.close();
            if (i == 2) @import("power.zig").open() else main.settings(if (i == 0) "about" else "");
        },
        3 => if (b == c.BTN_RIGHT) appMenu(s, i) else start(i),
        4 => runIt(),
        else => {},
    }
}
fn start(i: usize) void {
    if (i >= found.items.len) return;
    const a = &apps.list.items[found.items[i]];
    pop.close();
    apps.open(a);
}
fn runIt() void {
    if (query.items.len == 0) return;
    pop.close();
    run.spawn(query.items);
}
var menu_app: usize = 0;
fn appMenu(s: *Surf, i: usize) void {
    if (i >= found.items.len) return;
    menu_app = found.items[i];
    const x = s.o.margin[3] + @as(i32, @intFromFloat(wl.mouse_x));
    const y = s.o.margin[0] + @as(i32, @intFromFloat(wl.mouse_y));
    _ = pop.fresh();
    pop.add(.{ .label = "Open", .go = openApp });
    pop.add(.{ .label = "Pin to the panel", .go = pinApp });
    pop.add(.{ .label = "Put on the desktop", .go = toDesktop });
    pop.show(x, y, false);
}
fn openApp(_: usize) void {
    if (menu_app < apps.list.items.len) apps.open(&apps.list.items[menu_app]);
}
fn pinApp(_: usize) void {
    if (menu_app < apps.list.items.len) panel.pin(apps.list.items[menu_app].id);
}
fn toDesktop(_: usize) void {
    if (menu_app >= apps.list.items.len) return;
    const a = &apps.list.items[menu_app];
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const al = ar.allocator();
    const p = std.fmt.allocPrint(al, "{s}/{s}.desktop", .{ desk.userDir("DESKTOP"), a.id }) catch return;
    const t = std.fmt.allocPrint(al, "[Desktop Entry]\nType=Application\nName={s}\nExec={s}\nIcon={s}\nTerminal={s}\n", .{ a.name, a.exec, a.icon, if (a.term) "true" else "false" }) catch return;
    std.fs.cwd().makePath(desk.userDir("DESKTOP")) catch {};
    const f = std.fs.cwd().createFile(p, .{ .exclusive = true, .mode = 0o755 }) catch return;
    defer f.close();
    f.writeAll(t) catch {};
}
fn wheel(s: *Surf, d: f32) void {
    const max = found.items.len -| rows(s);
    if (d < 0) scroll -|= 2 else scroll = @min(scroll + 2, max);
    s.redraw();
}
fn key(s: *Surf, k: wl.Key) void {
    const n = found.items.len;
    switch (k.sym) {
        c.XKB_KEY_Escape => {
            if (query.items.len == 0) return pop.close();
            query.clearRetainingCapacity();
            filter();
        },
        c.XKB_KEY_Return, c.XKB_KEY_KP_Enter => return if (n > 0) start(at) else runIt(),
        c.XKB_KEY_Down => if (at + 1 < n) {
            at += 1;
        },
        c.XKB_KEY_Up => at -|= 1,
        c.XKB_KEY_Next => at = @min(at + rows(s), n -| 1),
        c.XKB_KEY_Prior => at -|= rows(s),
        c.XKB_KEY_BackSpace => {
            while (query.pop()) |ch| if (ch & 0xc0 != 0x80) break;
            filter();
        },
        else => {
            if (k.mods.ctrl or k.mods.alt or k.text.len == 0) return;
            query.appendSlice(gpa, k.text) catch {};
            filter();
        },
    }
    if (at < scroll) scroll = at;
    if (at >= scroll + rows(s)) scroll = at + 1 - rows(s);
    s.redraw();
}
