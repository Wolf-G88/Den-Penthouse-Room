//! The screensaver: a moving picture on every screen until a key or the mouse
//! is touched. The window manager says when it starts and when it ends.
const std = @import("std");
const common = @import("common");
const gfx = common.gfx;
const wl = @import("wl.zig");
const c = wl.c;
const look = @import("look.zig");
const run = @import("run.zig");
const main = @import("main.zig");
const pict = @import("pict.zig");
const desk = @import("desk.zig");
const gpa = wl.gpa;

var surfs: std.ArrayList(*wl.Surf) = .empty;
var began: i64 = 0;
const do: wl.Do = .{ .draw = draw, .closed = closed };

pub fn start() void {
    if (surfs.items.len > 0) return;
    began = std.time.milliTimestamp();
    seed();
    for (wl.outs.items) |o| if (o.ready) {
        const s = wl.Surf.layered(.{ .name = "den-room-saver", .do = &do, .layer = c.ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, .anchor = 15, .zone = -1, .out = o, .clear = false }) orelse continue;
        surfs.append(gpa, s) catch {};
    };
    if (surfs.items.len > 0) run.after(40, step, 0);
}
pub fn stop() void {
    run.cancel(step, 0);
    for (surfs.items) |s| s.close();
    surfs.clearRetainingCapacity();
    if (logo) |*l| {
        gpa.free(l.px);
        logo = null;
    }
}
fn closed(s: *wl.Surf) void {
    for (surfs.items, 0..) |x, i| if (x == s) {
        _ = surfs.swapRemove(i);
        return;
    };
}
fn step(_: usize) void {
    for (surfs.items) |s| s.redraw();
    // Slow pictures need few frames, which saves power.
    run.after(switch (look.cfg.s.saver_style) {
        .stars, .lines => 33,
        .logo => 50,
        .clock => 1000,
    }, step, 0);
}
fn seconds() f32 {
    return @as(f32, @floatFromInt(std.time.milliTimestamp() - began)) / 1000;
}
fn draw(s: *wl.Surf, p: *wl.Paint) void {
    // The logo's own edges are not quite black.
    p.fill(.{ .w = s.w, .h = s.h }, if (look.cfg.s.saver_style == .logo) 0x000308 else 0);
    const t = seconds();
    switch (look.cfg.s.saver_style) {
        .stars => stars(p, t),
        .lines => lines(p, t),
        .clock => clock(p, t),
        .logo => picture(p, t),
    }
}

const Star = struct { x: f32, y: f32, z: f32 };
var sky: [420]Star = undefined;
var corner: [2][4][4]f32 = undefined;
fn seed() void {
    var r = std.Random.DefaultPrng.init(@truncate(@as(u128, @bitCast(std.time.nanoTimestamp()))));
    const q = r.random();
    for (&sky) |*s| s.* = .{ .x = q.float(f32) * 2 - 1, .y = q.float(f32) * 2 - 1, .z = q.float(f32) };
    for (&corner) |*k| for (k) |*v| {
        v.* = .{ q.float(f32), q.float(f32), 0.04 + q.float(f32) * 0.09, 0.04 + q.float(f32) * 0.09 };
    };
}
fn mix(a: u32, b: u32, t: f32) u32 {
    return gfx.mix(a, b, @intFromFloat(std.math.clamp(t, 0, 1) * 256));
}
fn stars(p: *wl.Paint, t: f32) void {
    const w: f32 = @floatFromInt(p.w);
    const h: f32 = @floatFromInt(p.h);
    const wide = @max(w, h);
    for (sky, 0..) |s, i| {
        const z = 1 - @mod(s.z + t * 0.07, 1);
        const at = struct {
            fn f(v: f32, d: f32, half: f32, k: f32) f32 {
                return half + v * k * 0.35 / d;
            }
        }.f;
        const x = at(s.x, @max(0.02, z), w / 2, wide);
        const y = at(s.y, @max(0.02, z), h / 2, wide);
        if (x < 0 or y < 0 or x >= w or y >= h) continue;
        const x0 = at(s.x, @max(0.02, z) + 0.012, w / 2, wide);
        const y0 = at(s.y, @max(0.02, z) + 0.012, h / 2, wide);
        const near = 1 - z;
        const col = mix(0, if (i % 9 == 0) look.th.alert_shine else if (i % 3 == 0) look.th.accent else 0xffffff, @min(1, near * near * 2.4));
        thin(p, x0, y0, x, y, 1 + near * 2.4, col);
    }
}
/// Back and forth between 0 and 1.
fn bounce(v: f32) f32 {
    const m = @mod(v, 2);
    return if (m > 1) 2 - m else m;
}
fn lines(p: *wl.Paint, t: f32) void {
    const w: f32 = @floatFromInt(p.w);
    const h: f32 = @floatFromInt(p.h);
    const cols = [2]u32{ look.th.accent, look.th.alert_shine };
    const n = 9;
    for (corner, cols) |k, col| for (0..n) |i| {
        const old = @as(f32, @floatFromInt(n - 1 - i));
        const at = t - old * 0.22;
        const shade = mix(0, col, 1 - old / n);
        for (0..4) |a| {
            const q = k[a];
            const r = k[(a + 1) % 4];
            thin(p, bounce(q[0] + q[2] * at) * w, bounce(q[1] + q[3] * at) * h, bounce(r[0] + r[2] * at) * w, bounce(r[1] + r[3] * at) * h, 1.6, shade);
        }
    };
}
/// A box of this size, somewhere else every now and then or drifting slowly.
fn drift(p: *wl.Paint, bw: f32, bh: f32, t: f32, speed: f32) [2]f32 {
    const rw = @max(1, @as(f32, @floatFromInt(p.w)) - bw);
    const rh = @max(1, @as(f32, @floatFromInt(p.h)) - bh);
    return .{ bounce(0.3 + corner[0][0][0] + t * speed / rw) * rw, bounce(0.2 + corner[0][0][1] + t * speed * 0.73 / rh) * rh };
}
fn clock(p: *wl.Paint, t: f32) void {
    var b: [40]u8 = undefined;
    var d: [80]u8 = undefined;
    const size = @max(48, @divTrunc(p.h, 7));
    const now = main.timeText(&b, false);
    const w = p.width(now, size, true);
    const h = size + @divTrunc(size, 2);
    const box = @max(w, 260);
    // Never on the same dots for long.
    const at = drift(p, @floatFromInt(box), @floatFromInt(h + 40), t, 6);
    const x: i32 = @intFromFloat(at[0]);
    const y: i32 = @intFromFloat(at[1]);
    _ = p.text(.{ .x = x, .y = y, .w = box, .h = h }, now, size, mix(0, look.th.accent, 0.85), .{ .bold = true, .center = true });
    _ = p.text(.{ .x = x, .y = y + h, .w = box, .h = 36 }, main.longDate(&d), @max(16, @divTrunc(size, 4)), mix(0, 0xffffff, 0.55), .{ .center = true });
}
const Pic = struct { w: i32, h: i32, px: []u32 };
var logo: ?Pic = null;
/// The lock screen's picture, whole, floating from side to side.
fn picture(p: *wl.Paint, t: f32) void {
    const want: i32 = @divTrunc(p.cv.h * 2, 5);
    if (logo == null) logo = read(want);
    const l = logo orelse return clock(p, t);
    const at = drift(p, @as(f32, @floatFromInt(l.w)) / p.s, @as(f32, @floatFromInt(l.h)) / p.s, t, 28);
    p.cv.image(p.n(at[0]), p.n(at[1]), l.w, l.h, l.px);
}
fn read(h: i32) ?Pic {
    const f = look.cfg.s.lockPicture(gpa) orelse return null;
    defer gpa.free(f);
    const src = pict.load(f, .whole) orelse return null;
    const w = @max(1, @divTrunc(src.w * h, @max(1, src.h)));
    src.free();
    const px = gpa.alloc(u32, @intCast(w * h)) catch return null;
    var cv = gfx.Canvas.init(px, w, h);
    if (!desk.wallpaper(&cv, f, .fit, .whole)) {
        gpa.free(px);
        return null;
    }
    for (px) |*v| v.* |= 0xff000000;
    return .{ .w = w, .h = h, .px = px };
}
/// A thin line, only touching the dots along it: these are long and many.
fn thin(p: *wl.Paint, x0: f32, y0: f32, x1: f32, y1: f32, w: f32, col: u32) void {
    const cv = &p.cv;
    const ax = x0 * p.s;
    const ay = y0 * p.s;
    const dx = x1 * p.s - ax;
    const dy = y1 * p.s - ay;
    const flat = @abs(dx) >= @abs(dy);
    const n: usize = @intFromFloat(@ceil(@max(@abs(dx), @abs(dy))) + 1);
    const half = @max(0.5, w * p.s / 2);
    for (0..n) |i| {
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n));
        const x = ax + dx * t;
        const y = ay + dy * t;
        const mid = if (flat) y else x;
        var k = @floor(mid - half);
        while (k <= mid + half) : (k += 1) {
            const cover = std.math.clamp(half + 0.5 - @abs(k - mid), 0, 1);
            const px = if (flat) x else k;
            const py = if (flat) k else y;
            if (px < 0 or py < 0 or px >= @as(f32, @floatFromInt(cv.w)) or py >= @as(f32, @floatFromInt(cv.h))) continue;
            const d = &cv.px[@as(usize, @intFromFloat(py)) * @as(usize, @intCast(cv.w)) + @as(usize, @intFromFloat(px))];
            d.* = gfx.mix(d.*, col, @intFromFloat(cover * 256));
        }
    }
}
