//! Things that open over the desktop and close when you click elsewhere:
//! the start menu, lists of choices, quick controls.
const std = @import("std");
const wl = @import("wl.zig");
const c = wl.c;
const look = @import("look.zig");
const gfx = @import("common").gfx;
const run = @import("run.zig");
const panel = @import("panel.zig");
const Surf = wl.Surf;
const Paint = wl.Paint;
const gpa = wl.gpa;

/// Every small window of the desktop that the user can size: its surface's
/// name after "den-room-", and what the settings call it.
pub const names = [_][2][]const u8{
    .{ "menu", "Right-click menus" }, .{ "quick", "Sound, network, power" }, .{ "month", "Calendar" },
    .{ "notes", "Notification list" }, .{ "note", "Notifications" },          .{ "clip", "Clipboard" },
    .{ "level", "Volume bar" },       .{ "power", "Leave window" },          .{ "password", "Password window" },
    .{ "hidden", "Hidden icons" },     .{ "save", "Save a screenshot" },
    .{ "name", "New name window" },  .{ "ask", "Question before deleting" },
    .{ "question", "Other questions" },
};
pub var cur: ?*Surf = null;
var catcher: ?*Surf = null;
var closed_at: i64 = 0;
var closed_do: ?*const wl.Do = null;

const catch_do: wl.Do = .{ .draw = drawNothing, .press = onOutside, .closed = catcherGone };
fn drawNothing(_: *Surf, _: *Paint) void {}
fn onOutside(s: *Surf, b: u32, x: f32, y: f32) void {
    const out = s.o.out;
    close();
    // From one right-click menu of the panel straight to the next.
    if (b == c.BTN_RIGHT) if (out) |o| panel.through(o, x, y);
}
fn catcherGone(_: *Surf) void {
    catcher = null;
}

pub fn close() void {
    if (cur) |s| {
        closed_do = s.o.do;
        s.close();
    }
    cur = null;
    if (catcher) |k| k.close();
    catcher = null;
    closed_at = std.time.milliTimestamp();
}
pub fn isOpen(do: *const wl.Do) bool {
    return if (cur) |s| s.o.do == do else false;
}
/// Opens at x,y on a screen, moved so all of it shows. Null when the same
/// thing was open: then this closed it, as a second click should.
pub fn open(o0: wl.Options, x: i32, y: i32) ?*Surf {
    if (cur) |s| {
        const same = s.o.do == o0.do and !s.dead;
        close();
        if (same and o0.do != &menu_do) return null;
    }
    var o = o0;
    const out = o.out orelse panel.outHere() orelse return null;
    o.out = out;
    const area = panel.area(out);
    o.layer = c.ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY;
    o.anchor = c.ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT;
    o.zone = -1;
    o.keys = c.ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_EXCLUSIVE;
    // Never bigger than the screen; those with long lists just show less.
    const z = @min(wl.zoom(o.name), @as(f32, @floatFromInt(area.w)) / @as(f32, @floatFromInt(@max(1, o.w))));
    o.zoom = z;
    o.h = @min(o.h, @as(i32, @intFromFloat(@as(f32, @floatFromInt(area.h)) / z)));
    const rw = wl.times(o.w, z);
    const rh = wl.times(o.h, z);
    const px = std.math.clamp(x, area.x, @max(area.x, area.x + area.w - rw));
    const py = std.math.clamp(y, area.y, @max(area.y, area.y + area.h - rh));
    o.margin = .{ py, 0, 0, px };
    // A see-through sheet over everything, so any click outside closes.
    catcher = Surf.layered(.{ .name = "den-room-sheet", .do = &catch_do, .layer = c.ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, .anchor = 15, .zone = -1, .out = out, .still = true, .tiny = true });
    cur = Surf.layered(o);
    return cur;
}

// Lists of choices (right-click menus)

pub const Item = struct {
    label: []const u8,
    sign: ?look.Sign = null,
    /// Called with `arg`; null for a heading that can't be chosen.
    go: ?*const fn (usize) void = null,
    arg: usize = 0,
    ticked: ?bool = null,
    line: bool = false,
    danger: bool = false,
    more: bool = false,
};
var arena: std.heap.ArenaAllocator = .init(gpa);
var items: std.ArrayList(Item) = .empty;
var chosen: ?usize = null;

const menu_do: wl.Do = .{ .draw = drawMenu, .act = actMenu, .key = keyMenu, .closed = gone };
pub fn gone(_: *Surf) void {
    cur = null;
    if (catcher) |k| k.close();
    catcher = null;
}
fn rowH() i32 {
    return look.font() + 16;
}
/// Memory for a menu's labels, valid until the next menu opens.
pub fn fresh() std.mem.Allocator {
    _ = arena.reset(.retain_capacity);
    items = .empty;
    return arena.allocator();
}
/// The same memory, without starting over.
pub fn keep() std.mem.Allocator {
    return arena.allocator();
}
pub fn add(i: Item) void {
    items.append(arena.allocator(), i) catch {};
}
/// Shows the items added since `fresh`. `above` puts it over that spot.
pub fn show(x: i32, y: i32, above: bool) void {
    var w: i32 = 160;
    var h: i32 = 16;
    for (items.items) |i| {
        w = @max(w, @import("common").text.width(i.label, look.font(), false) + 74);
        h += if (i.line) 9 else rowH();
    }
    w = @min(w, 420);
    chosen = null;
    _ = open(.{ .name = "den-room-menu", .do = &menu_do, .w = w, .h = h }, x, if (above) y - wl.times(h, wl.zoom("den-room-menu")) else y);
}
fn drawMenu(s: *Surf, p: *Paint) void {
    look.card(p, .{ .w = s.w, .h = s.h }, true);
    var y: i32 = 8;
    for (items.items, 0..) |it, i| {
        if (it.line) {
            p.fill(.{ .x = 12, .y = y + 4, .w = s.w - 24, .h = 1 }, look.th.line);
            y += 9;
            continue;
        }
        const r: gfx.Rect = .{ .x = 6, .y = y, .w = s.w - 12, .h = rowH() };
        y += rowH();
        var col = if (it.go == null) look.th.dim else if (it.danger) look.th.alert_shine else look.th.text;
        if (it.go != null) {
            const hot = s.hit(r, 1, i) or chosen == i;
            if (hot) look.lit(p, r, true);
            if (hot) col = look.th.accent_text;
        }
        const ic = look.font() + 4;
        if (it.ticked) |t| {
            if (t) p.icon(.check, r.x + 8, r.y + @divTrunc(r.h - ic, 2), ic, col);
        } else if (it.sign) |g| look.sign(p, g, r.x + 8, r.y + @divTrunc(r.h - ic, 2), ic, col);
        const tx: i32 = if (it.sign == null and it.ticked == null and it.go == null) 12 else 36;
        _ = p.text(.{ .x = r.x + tx, .y = r.y, .w = r.w - tx - 20, .h = r.h }, it.label, look.font(), col, .{ .bold = it.go == null });
        if (it.more) p.icon(.chevron, r.x + r.w - 22, r.y + @divTrunc(r.h - 16, 2), 16, col);
    }
}
/// Something is dragged and rests on this line.
pub fn pickAt(s: *Surf, i: usize) void {
    if (cur == s and s.o.do == &menu_do and i < items.items.len) pick(i);
}
fn actMenu(_: *Surf, _: u32, i: usize, _: u32) void {
    pick(i);
}
fn pick(i: usize) void {
    const it = items.items[i];
    const f = it.go orelse return;
    close();
    f(it.arg);
}
fn keyMenu(s: *Surf, k: wl.Key) void {
    const n = items.items.len;
    if (n == 0) return close();
    switch (k.sym) {
        c.XKB_KEY_Escape => close(),
        c.XKB_KEY_Down, c.XKB_KEY_Up => {
            var i = chosen orelse if (k.sym == c.XKB_KEY_Down) n - 1 else 0;
            for (0..n) |_| {
                i = if (k.sym == c.XKB_KEY_Down) (i + 1) % n else (i + n - 1) % n;
                if (items.items[i].go != null) break;
            }
            chosen = i;
            s.redraw();
        },
        c.XKB_KEY_Return, c.XKB_KEY_KP_Enter => if (chosen) |i| pick(i),
        else => {},
    }
}

/// Splits text into lines no wider than `w`. Returns how many.
pub fn wrap(p: *const Paint, s: []const u8, size: i32, w: i32, out: [][]const u8) usize {
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, s, '\n');
    while (it.next()) |para| {
        var rest = std.mem.trim(u8, para, " \r\t");
        while (rest.len > 0 and n < out.len) {
            var end = rest.len;
            if (p.width(rest, size, false) > w and n + 1 < out.len) {
                end = 0;
                var i: usize = 0;
                var fit: usize = 0;
                while (i < rest.len) {
                    var j = i;
                    _ = @import("common").text.decode(rest, &j);
                    if (p.width(rest[0..j], size, false) > w) break;
                    fit = j;
                    if (rest[i] == ' ') end = i;
                    i = j;
                }
                if (end == 0) end = @max(fit, 1);
            }
            out[n] = rest[0..end];
            n += 1;
            rest = std.mem.trimLeft(u8, rest[end..], " ");
        }
    }
    return n;
}
