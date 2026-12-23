//! The overview (all desktops as one wall of screens) and the Alt+Tab
//! switcher. Both show small live copies of the windows.
const std = @import("std");
const C = @import("c.zig");
const c = C.c;
const S = @import("server.zig");
const view = @import("view.zig");
const View = view.View;
const Pixels = @import("pixels.zig").Pixels;
const gfx = @import("common").gfx;
const text = @import("common").text;
const corners = @import("common").corners;
const gpa = S.gpa;

const Mode = enum { off, wall, switcher };
var mode: Mode = .off;
var root: ?*c.wlr_scene_tree = null;
/// Things that can be clicked; later ones are on top.
const Target = struct { r: gfx.Rect, view: ?*View = null, desk: usize = 0, tree: ?*c.wlr_scene_tree = null };
var targets: std.ArrayList(Target) = .empty;
var order: std.ArrayList(*View) = .empty;
var chosen: usize = 0;
var picked: ?usize = null;
var pick_x: f64 = 0;
var pick_y: f64 = 0;
var pick_far = false;
var pending: ?*c.wl_event_source = null;

pub fn active() bool {
    return mode != .off;
}
pub fn close() void {
    mode = .off;
    picked = null;
    clear();
    order.clearRetainingCapacity();
    @import("input.zig").refreshPointer();
}
fn clear() void {
    if (root) |r| c.wlr_scene_node_destroy(&r.node);
    root = null;
    targets.clearRetainingCapacity();
}
pub fn toggle() void {
    if (mode == .wall) return close();
    if (mode == .switcher) close();
    mode = .wall;
    chosen = S.desk;
    build();
    c.wlr_seat_pointer_notify_clear_focus(S.seat);
}
/// Next or previous window in the order they were used.
pub fn cycle(back: bool) void {
    if (mode == .wall) close();
    if (mode == .off) {
        order.clearRetainingCapacity();
        for (S.views.items) |v| if (v.mapped and v.desk == S.desk) order.append(gpa, v) catch return;
        if (order.items.len == 0) return;
        // Minimized windows come last.
        std.mem.sort(*View, order.items, {}, struct {
            fn lt(_: void, a: *View, b: *View) bool {
                return !a.minimized and b.minimized;
            }
        }.lt);
        mode = .switcher;
        chosen = if (S.focused == null and !back) order.items.len - 1 else 0;
    }
    const n = order.items.len;
    chosen = if (back) (chosen + n - 1) % n else (chosen + 1) % n;
    build();
}
/// Alt was let go: the chosen window comes forward.
pub fn modifiers(m: u32) void {
    if (mode != .switcher or m & (c.WLR_MODIFIER_ALT | c.WLR_MODIFIER_LOGO | c.WLR_MODIFIER_CTRL) != 0) return;
    const v = if (chosen < order.items.len) order.items[chosen] else null;
    close();
    if (v) |x| view.focus(x, true);
}
pub fn key(sym: u32) bool {
    if (sym == c.XKB_KEY_Escape) {
        close();
        return true;
    }
    if (mode == .switcher) {
        switch (sym) {
            c.XKB_KEY_Left, c.XKB_KEY_Up => cycle(true),
            c.XKB_KEY_Right, c.XKB_KEY_Down => cycle(false),
            else => return false,
        }
        return true;
    }
    const n = S.desks();
    const cols = columns(n);
    switch (sym) {
        c.XKB_KEY_Left => chosen = if (chosen > 0) chosen - 1 else n - 1,
        c.XKB_KEY_Right => chosen = (chosen + 1) % n,
        c.XKB_KEY_Up => if (chosen >= cols) {
            chosen -= cols;
        },
        c.XKB_KEY_Down => if (chosen + cols < n) {
            chosen += cols;
        },
        c.XKB_KEY_Return, c.XKB_KEY_KP_Enter, c.XKB_KEY_space => {
            close();
            view.showDesk(chosen);
            return true;
        },
        '1'...'9' => {
            if (sym - '1' >= n) return true;
            close();
            view.showDesk(sym - '1');
            return true;
        },
        else => return false,
    }
    build();
    return true;
}

pub fn forget(v: *View) void {
    if (mode == .off) return;
    for (order.items, 0..) |x, i| if (x == v) {
        _ = order.orderedRemove(i);
        if (chosen > i) chosen -= 1;
        break;
    };
    picked = null;
    for (targets.items) |*t| if (t.view == v) {
        t.view = null;
        t.r = .{};
    };
    stale();
}
/// Something changed: draw again soon.
pub fn stale() void {
    if (mode == .off or pending != null) return;
    pending = c.wl_event_loop_add_idle(S.loop, again, null);
}
fn again(_: ?*anyopaque) callconv(.c) void {
    pending = null;
    if (mode == .off) return;
    if (mode == .switcher) {
        if (order.items.len == 0) return close();
        chosen = @min(chosen, order.items.len - 1);
    }
    chosen = if (mode == .wall) @min(chosen, S.desks() - 1) else chosen;
    build();
}

fn columns(n: usize) usize {
    var k: usize = 1;
    while (k * k < n) k += 1;
    return k;
}
fn build() void {
    clear();
    const o = S.cursorOutput() orelse return;
    root = c.wlr_scene_tree_create(S.tree.overview);
    const r = root orelse return;
    c.wlr_scene_node_set_position(&r.node, o.full.x, o.full.y);
    const dark = S.rgba(gfx.mix(S.th.scene_bottom, 0, 80), if (mode == .wall) 0.96 else 0.35);
    _ = c.wlr_scene_rect_create(r, o.full.width, o.full.height, &dark);
    if (mode == .wall) wall(o, r) else switcher(o, r);
}

fn label(parent: *c.wlr_scene_tree, x: i32, y: i32, w: i32, s: []const u8, strong: bool, scale: f32) void {
    const h: i32 = S.cfg.s.font_size + 12;
    const pw: i32 = @intFromFloat(@as(f32, @floatFromInt(w)) * scale);
    const ph: i32 = @intFromFloat(@as(f32, @floatFromInt(h)) * scale);
    if (pw <= 0) return;
    const p = Pixels.create(pw, ph) orelse return;
    var cv = gfx.Canvas.init(p.px, pw, ph);
    const back = if (strong) S.th.accent_deep else S.th.surface;
    cv.fill(cv.clip, back);
    const size: i32 = @intFromFloat(@as(f32, @floatFromInt(S.cfg.s.font_size)) * scale);
    const tw = @min(text.width(s, size, strong), pw - 16);
    _ = text.draw(&cv, @divTrunc(pw - tw, 2), 0, ph, s, size, if (strong) S.th.accent_text else S.th.text, strong, pw - 16);
    corners.round(p.px, pw, ph, @divTrunc(ph, 4), .{});
    const n = c.wlr_scene_buffer_create(parent, null) orelse return;
    p.show(n);
    c.wlr_scene_buffer_set_dest_size(n, w, h);
    c.wlr_scene_node_set_position(&n.*.node, x, y);
}

fn wall(o: anytype, r: *c.wlr_scene_tree) void {
    const n = S.desks();
    const cols = columns(n);
    const rows = (n + cols - 1) / cols;
    var all: S.Box = undefined;
    c.wlr_output_layout_get_box(S.layout, null, &all);
    if (all.width <= 0 or all.height <= 0) return;
    const gap = 28;
    const lab = S.cfg.s.font_size + 20;
    const fw = @divTrunc(o.full.width - gap * (@as(i32, @intCast(cols)) + 1), @as(i32, @intCast(cols)));
    const fh = @divTrunc(o.full.height - (gap + lab) * @as(i32, @intCast(rows)) - gap, @as(i32, @intCast(rows)));
    const k = @min(f(fw) / f(all.width), f(fh) / f(all.height));
    const cw = int(f(all.width) * k);
    const ch = int(f(all.height) * k);
    const left = @divTrunc(o.full.width - @as(i32, @intCast(cols)) * (cw + gap) + gap, 2);
    const top = @divTrunc(o.full.height - @as(i32, @intCast(rows)) * (ch + gap + lab) + gap, 2);
    for (0..n) |i| {
        const x = left + @as(i32, @intCast(i % cols)) * (cw + gap);
        const y = top + @as(i32, @intCast(i / cols)) * (ch + gap + lab);
        const cell: gfx.Rect = .{ .x = x, .y = y, .w = cw, .h = ch };
        const ring = S.rgba(if (i == chosen) S.th.accent else S.th.line, 1);
        const b: i32 = if (i == chosen) 4 else 1;
        const fr = c.wlr_scene_rect_create(r, cw + 2 * b, ch + 2 * b, &ring);
        c.wlr_scene_node_set_position(&fr.*.node, x - b, y - b);
        const bg = S.rgba(S.th.scene_middle, 1);
        const br = c.wlr_scene_rect_create(r, cw, ch, &bg);
        c.wlr_scene_node_set_position(&br.*.node, x, y);
        copy(r, &S.tree.layers[0].node, 0, 0, all, k, cell);
        targets.append(gpa, .{ .r = cell, .desk = i }) catch {};
        var j = S.views.items.len;
        while (j > 0) {
            j -= 1;
            const v = S.views.items[j];
            if (v.desk != i or !v.mapped or v.minimized) continue;
            const t = c.wlr_scene_tree_create(r) orelse continue;
            thumb(t, v, all, k, cell);
            const bh = v.barH();
            const vr = (gfx.Rect{ .x = x + int(f(v.box.x - all.x) * k), .y = y + int(f(v.box.y - bh - all.y) * k), .w = int(f(v.box.width) * k), .h = int(f(v.box.height + bh) * k) }).cut(cell);
            targets.append(gpa, .{ .r = vr, .desk = i, .view = v, .tree = t }) catch {};
        }
        var nb: [32]u8 = undefined;
        label(r, x, y + ch + 8, cw, std.fmt.bufPrint(&nb, "Desktop {d}", .{i + 1}) catch "", i == S.desk, o.out.scale);
    }
}
fn thumb(t: *c.wlr_scene_tree, v: *View, all: S.Box, k: f32, cell: gfx.Rect) void {
    if (v.content) |ct| copy(t, &ct.node, v.box.x, v.box.y, all, k, cell);
    if (v.barH() > 0) copy(t, &v.bar.node, v.box.x, v.box.y, all, k, cell);
}

fn switcher(o: anytype, r: *c.wlr_scene_tree) void {
    const n: i32 = @intCast(order.items.len);
    const gap = 16;
    const tw: i32 = @min(@divTrunc(240 * S.cfg.s.switcher_size, 100), @divTrunc(o.full.width - 80, 3));
    const th: i32 = @divTrunc(tw * 5, 8);
    const lab = S.cfg.s.font_size + 12;
    const cols = @min(n, @max(1, @divTrunc(o.full.width - 120, tw + gap)));
    const rows = @divTrunc(n + cols - 1, cols);
    const w = cols * (tw + gap) + gap;
    const h = rows * (th + lab + gap + 6) + gap;
    const x0 = @divTrunc(o.full.width - w, 2);
    const y0 = @divTrunc(o.full.height - h, 2);
    const bg = S.rgba(S.th.surface, 1);
    const line = S.rgba(S.th.line, 1);
    const ed = c.wlr_scene_rect_create(r, w + 2, h + 2, &line);
    c.wlr_scene_node_set_position(&ed.*.node, x0 - 1, y0 - 1);
    const back = c.wlr_scene_rect_create(r, w, h, &bg);
    c.wlr_scene_node_set_position(&back.*.node, x0, y0);
    for (order.items, 0..) |v, idx| {
        const i: i32 = @intCast(idx);
        const x = x0 + gap + @mod(i, cols) * (tw + gap);
        const y = y0 + gap + @divTrunc(i, cols) * (th + lab + gap + 6);
        const cell: gfx.Rect = .{ .x = x, .y = y, .w = tw, .h = th };
        if (idx == chosen) {
            const col = S.rgba(S.th.accent, 1);
            const ring = c.wlr_scene_rect_create(r, tw + 8, th + 8, &col);
            c.wlr_scene_node_set_position(&ring.*.node, x - 4, y - 4);
        }
        const cb = S.rgba(S.th.raised, 1);
        const box = c.wlr_scene_rect_create(r, tw, th, &cb);
        c.wlr_scene_node_set_position(&box.*.node, x, y);
        const bh = v.barH();
        const all: S.Box = .{ .x = v.box.x, .y = v.box.y - bh, .width = @max(1, v.box.width), .height = @max(1, v.box.height + bh) };
        const k = @min(f(tw) / f(all.width), f(th) / f(all.height));
        const in: gfx.Rect = .{ .x = x + int((f(tw) - f(all.width) * k) / 2), .y = y + int((f(th) - f(all.height) * k) / 2), .w = int(f(all.width) * k), .h = int(f(all.height) * k) };
        thumb(r, v, all, k, in);
        label(r, x, y + th + 6, tw, if (v.title().len > 0) v.title() else v.appId(), idx == chosen, o.out.scale);
        targets.append(gpa, .{ .r = cell, .view = v, .desk = v.desk }) catch {};
    }
}

const Copy = struct { to: *c.wlr_scene_tree, ox: i32, oy: i32, all: S.Box, k: f32, cell: gfx.Rect };
/// Repeats every picture under a node, smaller, cut to a cell.
fn copy(to: *c.wlr_scene_tree, from: *c.wlr_scene_node, ox: i32, oy: i32, all: S.Box, k: f32, cell: gfx.Rect) void {
    var d: Copy = .{ .to = to, .ox = ox, .oy = oy, .all = all, .k = k, .cell = cell };
    c.wlr_scene_node_for_each_buffer(from, one, &d);
}
fn one(bp: [*c]c.wlr_scene_buffer, sx: c_int, sy: c_int, data: ?*anyopaque) callconv(.c) void {
    const d: *Copy = @ptrCast(@alignCast(data));
    const b: *c.wlr_scene_buffer = bp;
    if (b.buffer == null) return;
    const bw: f64 = @floatFromInt(b.buffer.*.width);
    const bh: f64 = @floatFromInt(b.buffer.*.height);
    const turned = b.transform & 1 != 0;
    const w: f32 = f(if (b.dst_width > 0) b.dst_width else if (turned) b.buffer.*.height else b.buffer.*.width);
    const h: f32 = f(if (b.dst_height > 0) b.dst_height else if (turned) b.buffer.*.width else b.buffer.*.height);
    const full: gfx.Rect = blk: {
        const x0 = d.cell.x + int(f(sx + d.ox - d.all.x) * d.k);
        const y0 = d.cell.y + int(f(sy + d.oy - d.all.y) * d.k);
        break :blk .{ .x = x0, .y = y0, .w = d.cell.x + int((f(sx + d.ox - d.all.x) + w) * d.k) - x0, .h = d.cell.y + int((f(sy + d.oy - d.all.y) + h) * d.k) - y0 };
    };
    const cut = full.cut(d.cell);
    if (cut.w <= 0 or cut.h <= 0) return;
    const plain = b.transform == 0;
    if (!plain and !std.meta.eql(cut, full)) return;
    const n: *c.wlr_scene_buffer = c.wlr_scene_buffer_create(d.to, b.buffer) orelse return;
    var src = b.src_box;
    if (src.width <= 0 or src.height <= 0) src = .{ .x = 0, .y = 0, .width = bw, .height = bh };
    if (plain) {
        const kx = src.width / @as(f64, @floatFromInt(full.w));
        const ky = src.height / @as(f64, @floatFromInt(full.h));
        src.x += @as(f64, @floatFromInt(cut.x - full.x)) * kx;
        src.y += @as(f64, @floatFromInt(cut.y - full.y)) * ky;
        src.width = @as(f64, @floatFromInt(cut.w)) * kx;
        src.height = @as(f64, @floatFromInt(cut.h)) * ky;
        src.width = @min(src.width, bw - src.x);
        src.height = @min(src.height, bh - src.y);
    }
    c.wlr_scene_buffer_set_source_box(n, &src);
    c.wlr_scene_buffer_set_dest_size(n, cut.w, cut.h);
    c.wlr_scene_buffer_set_transform(n, b.transform);
    c.wlr_scene_buffer_set_filter_mode(n, c.WLR_SCALE_FILTER_BILINEAR);
    c.wlr_scene_node_set_position(&n.node, cut.x, cut.y);
}

fn find(x: f64, y: f64, desk_only: bool) ?usize {
    const o = S.cursorOutput() orelse return null;
    const px: i32 = @as(i32, @intFromFloat(x)) - o.full.x;
    const py: i32 = @as(i32, @intFromFloat(y)) - o.full.y;
    var i = targets.items.len;
    while (i > 0) {
        i -= 1;
        const t = targets.items[i];
        if (desk_only and t.view != null) continue;
        if (t.r.has(px, py)) return i;
    }
    return null;
}
pub fn press(x: f64, y: f64, middle: bool) void {
    picked = find(x, y, false);
    pick_x = x;
    pick_y = y;
    pick_far = false;
    const p = picked orelse return;
    if (middle) {
        picked = null;
        if (targets.items[p].view) |v| v.close();
    }
}
pub fn pointer(x: f64, y: f64) void {
    const p = picked orelse return;
    if (mode != .wall) return;
    if (!pick_far and @abs(x - pick_x) < 8 and @abs(y - pick_y) < 8) return;
    pick_far = true;
    if (targets.items[p].tree) |t| {
        c.wlr_scene_node_raise_to_top(&t.node);
        c.wlr_scene_node_set_position(&t.node, @intFromFloat(x - pick_x), @intFromFloat(y - pick_y));
    }
}
/// A click goes there; dragging a window onto another desktop sends it.
pub fn release() void {
    const p = picked orelse {
        // A click beside everything closes, but only a whole one.
        if (find(S.cursor.x, S.cursor.y, false) == null) close();
        return;
    };
    picked = null;
    const t = targets.items[p];
    if (t.view) |v| {
        if (pick_far) {
            if (find(S.cursor.x, S.cursor.y, true)) |d| v.moveToDesk(targets.items[d].desk);
            stale();
            return;
        }
        close();
        view.focus(v, true);
        return;
    }
    if (pick_far) return;
    close();
    view.showDesk(t.desk);
}

fn f(v: anytype) f32 {
    return @floatFromInt(v);
}
fn int(v: f32) i32 {
    return @intFromFloat(@round(v));
}
