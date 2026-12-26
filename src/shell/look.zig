//! The room's style: dark glass cards with cut corners, a blue edge and
//! crimson marks. Every colour comes from the theme.
const std = @import("std");
const common = @import("common");
const gfx = common.gfx;
const conf = common.conf;
const theme = common.theme;
const Paint = @import("wl.zig").Paint;
const gpa = std.heap.c_allocator;

pub var th: theme.Theme = .{};
pub var cfg: conf.Config = undefined;
pub var why: std.ArrayList(u8) = .empty;

pub fn load() void {
    cfg = conf.load();
    why.clearRetainingCapacity();
    th = theme.load(cfg.s.theme, &why);
}
pub fn font() i32 {
    return cfg.s.font_size;
}

/// A dark glass card. `strong` ones hold text over windows, so less shows through.
pub fn card(p: *Paint, r: gfx.Rect, strong: bool) void {
    const cut: i32 = 12;
    const a: u32 = if (strong) 256 else 216;
    // Rows, so the cut corners are part of the shape.
    const q = p.r(r);
    const k = p.n(cut);
    var y: i32 = 0;
    while (y < q.h) : (y += 1) {
        // Only top left and bottom right are cut.
        const l = @max(0, k - y);
        const rr = @max(0, k - (q.h - 1 - y));
        p.cv.shade(.{ .x = q.x + l, .y = q.y + y, .w = q.w - l - rr, .h = 1 }, gfx.mix(th.surface, th.accent_deep, @intCast(std.math.clamp(24 - @divTrunc(y * 24, @max(1, q.h)), 0, 24))), a);
    }
    outline(p, r, cut, th.line, 1.3);
    // Crimson marks at the cuts.
    const x0: f32 = @floatFromInt(r.x);
    const y0: f32 = @floatFromInt(r.y);
    const x1: f32 = @floatFromInt(r.x + r.w);
    const y1: f32 = @floatFromInt(r.y + r.h);
    const f: f32 = @floatFromInt(cut);
    p.line(x0 + 1, y0 + f, x0 + f, y0 + 1, 2.2, th.alert_shine);
    p.line(x1 - f, y1 - 1, x1 - 1, y1 - f, 2.2, th.alert_shine);
    p.line(x0 + f, y0 + 1, x0 + f + 34, y0 + 1, 2, th.accent);
    p.line(x1 - f - 34, y1 - 1, x1 - f, y1 - 1, 2, th.accent);
}
fn outline(p: *Paint, r: gfx.Rect, cut: i32, col: u32, w: f32) void {
    const x0 = @as(f32, @floatFromInt(r.x)) + 1;
    const y0 = @as(f32, @floatFromInt(r.y)) + 1;
    const x1 = @as(f32, @floatFromInt(r.x + r.w)) - 1;
    const y1 = @as(f32, @floatFromInt(r.y + r.h)) - 1;
    const f: f32 = @floatFromInt(cut - 1);
    p.line(x0 + f, y0, x1, y0, w, col);
    p.line(x1, y0, x1, y1 - f, w, col);
    p.line(x1, y1 - f, x1 - f, y1, w, col);
    p.line(x1 - f, y1, x0, y1, w, col);
    p.line(x0, y1, x0, y0 + f, w, col);
    p.line(x0, y0 + f, x0 + f, y0, w, col);
}
/// A row or button that the mouse is on, or that is chosen.
pub fn lit(p: *Paint, r: gfx.Rect, on: bool) void {
    const q = p.r(r);
    const rad = p.n(6);
    if (on) {
        p.cv.round(q, rad, th.accent);
        p.cv.round(q.inset(p.n(1)), rad - 1, th.accent_deep);
    } else {
        p.cv.round(q, rad, gfx.mix(th.raised, th.accent, 70));
        p.cv.round(q.inset(p.n(1)), rad - 1, th.raised);
    }
}
pub fn button(p: *Paint, r: gfx.Rect, label: []const u8, kind: enum { plain, main, danger }, hot: bool) void {
    const q = p.r(r);
    const rad = p.n(6);
    const col = switch (kind) {
        .plain => th.raised,
        .main => th.accent_deep,
        .danger => th.alert,
    };
    p.cv.round(q, rad, if (hot) th.accent else gfx.mix(col, th.accent, 60));
    p.cv.round(q.inset(p.n(1)), rad - 1, if (hot) gfx.mix(col, th.accent, 50) else col);
    _ = p.text(r, label, font(), if (kind == .plain) th.text else th.accent_text, .{ .center = true, .bold = kind != .plain });
}
/// A level bar: metallic fill on a dark trough. `v` from 0 to 1.
pub fn bar(p: *Paint, r: gfx.Rect, v0: f32, col: u32) void {
    const v = if (std.math.isFinite(v0)) std.math.clamp(v0, 0, 1) else 0;
    const q = p.r(r);
    p.cv.fill(q, gfx.mix(th.surface, th.raised, 200));
    const w: i32 = @intFromFloat(@as(f32, @floatFromInt(q.w)) * v);
    var y: i32 = 0;
    while (y < q.h) : (y += 1) {
        const t: u32 = @intCast(@divTrunc(y * 256, q.h));
        const c = if (t < 100) gfx.mix(gfx.mix(col, 0xffffff, 90), col, t * 256 / 100) else gfx.mix(col, 0, (t - 100) * 110 / 156);
        p.cv.fill(.{ .x = q.x, .y = q.y + y, .w = w, .h = 1 }, c);
    }
}
/// A round meter around cx,cy, `d` across.
pub fn dial(p: *Paint, cx: i32, cy: i32, d: i32, v0: f32, col: u32) void {
    const v = if (std.math.isFinite(v0)) std.math.clamp(v0, 0, 1) else 0;
    const x = @as(f32, @floatFromInt(cx)) * p.s;
    const y = @as(f32, @floatFromInt(cy)) * p.s;
    const D = @as(f32, @floatFromInt(d)) * p.s;
    const w = D * 0.11;
    const rad = (D - w) / 2;
    p.cv.ring(x, y, rad, w, gfx.mix(th.surface, th.raised, 200));
    p.cv.arc(x, y, rad, w, v, gfx.mix(col, 0, 60));
    // The light along the middle makes it metal, like the bars.
    p.cv.arc(x, y, rad, w * 0.55, v, col);
    p.cv.arc(x, y, rad + w * 0.12, w * 0.16, v, gfx.mix(col, 0xffffff, 90));
}
/// A switch, 52 by 26.
pub fn knob(p: *Paint, r: gfx.Rect, on: bool, hot: bool) void {
    p.round(r, 13, if (hot) th.accent else th.line);
    p.round(r.inset(1), 12, if (on) th.accent_deep else th.raised);
    p.round(.{ .x = if (on) r.x + 29 else r.x + 4, .y = r.y + 4, .w = 18, .h = 18 }, 9, if (on) th.accent_text else th.dim);
}
/// A sound level: what is over 100% is in the alert colour.
pub fn soundBar(p: *Paint, r: gfx.Rect, v: f32, top: f32, col: u32) void {
    if (top <= 1) return bar(p, r, v, col);
    bar(p, r, v / top, if (v > 1) th.alert_shine else col);
    const full: i32 = @intFromFloat(@as(f32, @floatFromInt(r.w)) / top);
    if (v > 1) bar(p, .{ .x = r.x, .y = r.y, .w = full, .h = r.h }, 1, col);
    p.fill(.{ .x = r.x + full, .y = r.y - 3, .w = 1, .h = r.h + 6 }, th.dim);
}
/// The same bar standing up, for one processor core each.
pub fn column(p: *Paint, r: gfx.Rect, v0: f32, col: u32) void {
    const v = if (std.math.isFinite(v0)) std.math.clamp(v0, 0, 1) else 0;
    const q = p.r(r);
    p.cv.fill(q, gfx.mix(th.surface, th.raised, 200));
    const h: i32 = @intFromFloat(@ceil(@as(f32, @floatFromInt(q.h)) * v));
    var x: i32 = 0;
    while (x < q.w) : (x += 1) {
        const t: u32 = @intCast(@divTrunc(x * 256, @max(1, q.w)));
        const c = if (t < 100) gfx.mix(gfx.mix(col, 0xffffff, 90), col, t * 256 / 100) else gfx.mix(col, 0, (t - 100) * 90 / 156);
        p.cv.fill(.{ .x = q.x + x, .y = q.y + q.h - h, .w = 1, .h = h }, c);
    }
}
/// Blue while there is room, crimson when nearly full.
pub fn level(v: f32) u32 {
    return if (v > 0.85) th.alert_shine else th.accent;
}

pub const Sign = enum { speaker, mute, wifi, wired, nonet, bluetooth, clipboard, bell, battery, power, moon, gear, terminal, globe, camera, paw, lock, restart, logout, sleep, mic, screen, pulse, pointer };
/// Signs the file manager has no icon for, on the same 24 by 24 grid.
pub fn sign(p: *Paint, s: Sign, x: i32, y: i32, size: i32, col: u32) void {
    const k = @as(f32, @floatFromInt(size)) / 24;
    const ox: f32 = @floatFromInt(x);
    const oy: f32 = @floatFromInt(y);
    const L = struct {
        fn go(q: *Paint, a: f32, b: f32, kk: f32, list: []const [4]f32, c: u32) void {
            for (list) |l| q.line(a + l[0] * kk, b + l[1] * kk, a + l[2] * kk, b + l[3] * kk, @max(1.3, 1.8 * kk), c);
        }
    };
    const w = @max(1.3, 1.8 * k) * p.s;
    const ring = struct {
        fn f(q: *Paint, cx: f32, cy: f32, rad: f32, ww: f32, c: u32) void {
            q.cv.ring(cx * q.s, cy * q.s, rad * q.s, ww, c);
        }
    }.f;
    const disc = struct {
        fn f(q: *Paint, cx: f32, cy: f32, rad: f32, c: u32) void {
            q.cv.disc(cx * q.s, cy * q.s, rad * q.s, c);
        }
    }.f;
    // Arcs as short lines; angles in degrees, clockwise from the right.
    const arc = struct {
        fn f(q: *Paint, cx: f32, cy: f32, rad: f32, from: f32, to: f32, ww: f32, c: u32) void {
            const n = 12;
            var i: usize = 0;
            while (i < n) : (i += 1) {
                const a0 = (from + (to - from) * @as(f32, @floatFromInt(i)) / n) * std.math.pi / 180;
                const a1 = (from + (to - from) * @as(f32, @floatFromInt(i + 1)) / n) * std.math.pi / 180;
                q.line(cx + @cos(a0) * rad, cy + @sin(a0) * rad, cx + @cos(a1) * rad, cy + @sin(a1) * rad, ww, c);
            }
        }
    }.f;
    const lw = w / p.s;
    switch (s) {
        .speaker, .mute => {
            L.go(p, ox, oy, k, &.{ .{ 3, 9, 7, 9 }, .{ 3, 9, 3, 15 }, .{ 3, 15, 7, 15 }, .{ 7, 9, 12, 5 }, .{ 7, 15, 12, 19 }, .{ 12, 5, 12, 19 } }, col);
            if (s == .mute) {
                L.go(p, ox, oy, k, &.{ .{ 16, 9, 21, 15 }, .{ 21, 9, 16, 15 } }, th.alert_shine);
            } else {
                arc(p, ox + 12 * k, oy + 12 * k, 4.5 * k, -40, 40, lw, col);
                arc(p, ox + 12 * k, oy + 12 * k, 8.5 * k, -42, 42, lw, col);
            }
        },
        .wifi, .nonet => {
            const c = if (s == .nonet) gfx.mix(col, th.panel, 150) else col;
            disc(p, ox + 12 * k, oy + 18.5 * k, 1.9 * k, c);
            arc(p, ox + 12 * k, oy + 19 * k, 6 * k, -135, -45, lw, c);
            arc(p, ox + 12 * k, oy + 19 * k, 10 * k, -135, -45, lw, c);
            arc(p, ox + 12 * k, oy + 19 * k, 14 * k, -135, -45, lw, c);
            if (s == .nonet) L.go(p, ox, oy, k, &.{.{ 4, 4, 20, 20 }}, th.alert_shine);
        },
        .wired => gfx.icon(&p.cv, .net, p.n(x), p.n(y), p.n(size), col),
        .bluetooth => L.go(p, ox, oy, k, &.{ .{ 12, 2.5, 12, 21.5 }, .{ 12, 2.5, 17, 7.5 }, .{ 17, 7.5, 7, 16.5 }, .{ 12, 21.5, 17, 16.5 }, .{ 17, 16.5, 7, 7.5 } }, col),
        .clipboard => L.go(p, ox, oy, k, &.{ .{ 5, 5, 19, 5 }, .{ 19, 5, 19, 21 }, .{ 19, 21, 5, 21 }, .{ 5, 21, 5, 5 }, .{ 9, 3, 15, 3 }, .{ 9, 3, 9, 6.5 }, .{ 15, 3, 15, 6.5 }, .{ 9, 6.5, 15, 6.5 }, .{ 8.5, 11, 15.5, 11 }, .{ 8.5, 14.5, 15.5, 14.5 }, .{ 8.5, 18, 13, 18 } }, col),
        .bell => L.go(p, ox, oy, k, &.{ .{ 6, 17, 6, 11 }, .{ 6, 11, 8, 6.5 }, .{ 8, 6.5, 12, 5 }, .{ 12, 5, 16, 6.5 }, .{ 16, 6.5, 18, 11 }, .{ 18, 11, 18, 17 }, .{ 4, 17, 20, 17 }, .{ 12, 3, 12, 5 }, .{ 10.5, 20.5, 13.5, 20.5 } }, col),
        .battery => L.go(p, ox, oy, k, &.{ .{ 2, 7, 19, 7 }, .{ 19, 7, 19, 17 }, .{ 19, 17, 2, 17 }, .{ 2, 17, 2, 7 }, .{ 22, 10.5, 22, 13.5 } }, col),
        .power => {
            arc(p, ox + 12 * k, oy + 13 * k, 8 * k, -55, 235, lw * 1.2, col);
            L.go(p, ox, oy, k, &.{.{ 12, 3, 12, 12 }}, col);
        },
        .moon, .sleep => {
            arc(p, ox + 12 * k, oy + 12 * k, 8.5 * k, 20, 290, lw, col);
            arc(p, ox + 16.5 * k, oy + 8.5 * k, 7 * k, 75, 240, lw, col);
        },
        .gear => {
            ring(p, ox + 12 * k, oy + 12 * k, 6 * k, 3 * k * p.s, col);
            var i: f32 = 0;
            while (i < 8) : (i += 1) {
                const a = i * std.math.pi / 4;
                p.line(ox + (12 + @cos(a) * 7) * k, oy + (12 + @sin(a) * 7) * k, ox + (12 + @cos(a) * 9.4) * k, oy + (12 + @sin(a) * 9.4) * k, 3 * k, col);
            }
        },
        .terminal => L.go(p, ox, oy, k, &.{ .{ 3, 4, 21, 4 }, .{ 21, 4, 21, 20 }, .{ 21, 20, 3, 20 }, .{ 3, 20, 3, 4 }, .{ 7, 9, 10, 12 }, .{ 10, 12, 7, 15 }, .{ 12.5, 15.5, 17, 15.5 } }, col),
        .globe => {
            ring(p, ox + 12 * k, oy + 12 * k, 9 * k, w, col);
            L.go(p, ox, oy, k, &.{ .{ 3, 12, 21, 12 }, .{ 12, 3, 12, 21 } }, col);
            arc(p, ox + 20 * k, oy + 12 * k, 12 * k, 132, 228, lw, col);
            arc(p, ox + 4 * k, oy + 12 * k, 12 * k, -48, 48, lw, col);
        },
        .camera => {
            L.go(p, ox, oy, k, &.{ .{ 3, 7, 21, 7 }, .{ 21, 7, 21, 19 }, .{ 21, 19, 3, 19 }, .{ 3, 19, 3, 7 }, .{ 8, 7, 9.5, 4 }, .{ 9.5, 4, 14.5, 4 }, .{ 14.5, 4, 16, 7 } }, col);
            ring(p, ox + 12 * k, oy + 13 * k, 3.4 * k, w, col);
        },
        .paw => {
            disc(p, ox + 12 * k, oy + 16 * k, 4.6 * k, col);
            disc(p, ox + 9 * k, oy + 18 * k, 2.8 * k, col);
            disc(p, ox + 15 * k, oy + 18 * k, 2.8 * k, col);
            for ([_][2]f32{ .{ 4.4, 11.2 }, .{ 9, 6.4 }, .{ 15, 6.4 }, .{ 19.6, 11.2 } }) |t| p.line(ox + t[0] * k, oy + (t[1] - 1) * k, ox + t[0] * k, oy + (t[1] + 1) * k, 4.2 * k, col);
        },
        .pulse => L.go(p, ox, oy, k, &.{ .{ 2.5, 12, 7, 12 }, .{ 7, 12, 10, 4.5 }, .{ 10, 4.5, 14, 19.5 }, .{ 14, 19.5, 17, 12 }, .{ 17, 12, 21.5, 12 } }, col),
        .lock => {
            L.go(p, ox, oy, k, &.{ .{ 5, 11, 19, 11 }, .{ 19, 11, 19, 21 }, .{ 19, 21, 5, 21 }, .{ 5, 21, 5, 11 }, .{ 12, 15, 12, 17.5 }, .{ 7.5, 11, 7.5, 8 }, .{ 16.5, 11, 16.5, 8 } }, col);
            arc(p, ox + 12 * k, oy + 8 * k, 4.5 * k, 180, 360, lw, col);
        },
        .restart => {
            arc(p, ox + 12 * k, oy + 12 * k, 8 * k, -30, 270, lw, col);
            L.go(p, ox, oy, k, &.{ .{ 19, 8, 19.3, 3 }, .{ 19, 8, 14, 7.5 } }, col);
        },
        .logout => L.go(p, ox, oy, k, &.{ .{ 13, 4, 4, 4 }, .{ 4, 4, 4, 20 }, .{ 4, 20, 13, 20 }, .{ 9, 12, 20, 12 }, .{ 20, 12, 16, 8 }, .{ 20, 12, 16, 16 } }, col),
        .mic => {
            L.go(p, ox, oy, k, &.{ .{ 9, 6, 9, 11 }, .{ 15, 6, 15, 11 }, .{ 12, 18, 12, 21 }, .{ 8, 21, 16, 21 } }, col);
            arc(p, ox + 12 * k, oy + 6 * k, 3 * k, 180, 360, lw, col);
            arc(p, ox + 12 * k, oy + 11 * k, 3 * k, 0, 180, lw, col);
            arc(p, ox + 12 * k, oy + 11 * k, 7 * k, 0, 180, lw, col);
        },
        .pointer => L.go(p, ox, oy, k, &.{ .{ 6, 3, 6, 18.5 }, .{ 6, 3, 17.5, 14 }, .{ 17.5, 14, 11, 14.5 }, .{ 11, 14.5, 6, 18.5 }, .{ 11, 14.5, 14.2, 21 } }, col),
        .screen => gfx.icon(&p.cv, .desktop, p.n(x), p.n(y), p.n(size), col),
    }
}

/// The scene shown when no wallpaper is chosen: a night sky over the horizon.
pub fn scene(cv: *gfx.Canvas) void {
    const w: usize = @intCast(cv.w);
    const h: f32 = @floatFromInt(cv.h);
    const seam = h * 0.72;
    var y: i32 = 0;
    while (y < cv.h) : (y += 1) {
        const f: f32 = @floatFromInt(y);
        const a, const b, const t = if (f < seam) .{ th.scene_top, th.scene_middle, f / seam } else .{ gfx.mix(th.scene_bottom, th.scene_middle, 60), th.scene_bottom, (f - seam) / (h - seam) };
        const d = @abs(f - seam) / h;
        const glow = @exp(-d * 34) * 0.62 + (if (d < 0.0012) @as(f32, 0.3) else 0);
        const row = cv.px[@as(usize, @intCast(y)) * w ..][0..w];
        // Dither, or a slow change of colour shows as stripes.
        for (row, 0..) |*p, x| {
            const n = @as(f32, @floatFromInt((x *% 7919 +% @as(usize, @intCast(y)) *% 104729) % 97)) / 97 - 0.5;
            const fx = @as(f32, @floatFromInt(x)) / @as(f32, @floatFromInt(w)) * 2 - 1;
            const g = glow * (1 - fx * fx * 0.75);
            var v: u32 = 0;
            inline for (.{ 16, 8, 0 }) |s| {
                const ca: f32 = @floatFromInt(a >> s & 255);
                const cb: f32 = @floatFromInt(b >> s & 255);
                const cl: f32 = @floatFromInt(th.scene_line >> s & 255);
                const m = ca + (cb - ca) * t;
                v |= @as(u32, @intFromFloat(std.math.clamp(m + (cl - m) * g + n * 1.6, 0, 255))) << s;
            }
            p.* = v;
        }
    }
}
