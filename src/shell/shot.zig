//! Screenshots: the screen, a window, or an area drawn with the mouse.
//! Saved as PNG in Pictures/Screenshots and copied, ready to paste.
const std = @import("std");
const wl = @import("wl.zig");
const c = wl.c;
const look = @import("look.zig");
const desk = @import("desk.zig");
const panel = @import("panel.zig");
const pop = @import("pop.zig");
const run = @import("run.zig");
const main = @import("main.zig");
const notify = @import("notify.zig");
const clip = @import("clip.zig");
const gfx = @import("common").gfx;
const posix = std.posix;
const gpa = std.heap.c_allocator;
extern fn ph_encode(rgba: [*]const u8, w: c_int, h: c_int, alpha: c_int, n: *c_int) ?[*]u8;
extern fn ph_free(p: ?*anyopaque) void;

const Shot = struct { px: []align(std.heap.page_size_min) u8 = &.{}, w: u32 = 0, h: u32 = 0, stride: u32 = 0, fmt: u32 = 0, buf: ?*c.wl_buffer = null, flip: bool = false };
const listener: c.zwlr_screencopy_frame_v1_listener = .{ .buffer = onBuffer, .flags = onFlags, .ready = onReady, .failed = onFailed, .damage = onDamage, .linux_dmabuf = onDma, .buffer_done = onDone };

/// "", "area", or "window SCREEN X Y W H".
pub fn take(how: []const u8) void {
    if (std.mem.startsWith(u8, how, "area")) {
        pop.close();
        return area();
    }
    if (std.mem.startsWith(u8, how, "window")) {
        var it = std.mem.tokenizeScalar(u8, how[6..], ' ');
        const n = it.next() orelse return;
        var v: [4]i32 = undefined;
        for (&v) |*x| x.* = std.fmt.parseInt(i32, it.next() orelse return, 10) catch return;
        for (wl.outs.items) |o| if (std.mem.eql(u8, o.name, n)) return grab(o, .{ .x = v[0], .y = v[1], .w = v[2], .h = v[3] });
        return;
    }
    grab(panel.outHere() orelse return, null);
}
fn grab(o: *wl.Out, r: ?gfx.Rect) void {
    const m = wl.screencopy orelse return;
    const s = gpa.create(Shot) catch return;
    s.* = .{};
    const f = if (r) |q0| blk: {
        const z = desk.sizeOf(o);
        const q = q0.cut(.{ .w = z[0], .h = z[1] });
        if (q.w < 1 or q.h < 1) return gpa.destroy(s);
        break :blk c.zwlr_screencopy_manager_v1_capture_output_region(m, 0, o.wl, q.x, q.y, q.w, q.h);
    } else c.zwlr_screencopy_manager_v1_capture_output(m, 0, o.wl);
    _ = c.zwlr_screencopy_frame_v1_add_listener(f, &listener, s);
}
fn onBuffer(d: ?*anyopaque, f: ?*c.zwlr_screencopy_frame_v1, fmt: u32, w: u32, h: u32, stride: u32) callconv(.c) void {
    const s: *Shot = @ptrCast(@alignCast(d));
    const size = @as(usize, stride) * h;
    const fd = posix.memfd_create("den-room-shot", std.os.linux.MFD.CLOEXEC) catch return onFailed(d, f);
    defer posix.close(fd);
    posix.ftruncate(fd, size) catch return onFailed(d, f);
    s.px = posix.mmap(null, size, posix.PROT.READ | posix.PROT.WRITE, .{ .TYPE = .SHARED }, fd, 0) catch return onFailed(d, f);
    const pool = c.wl_shm_create_pool(wl.shm, fd, @intCast(size));
    defer c.wl_shm_pool_destroy(pool);
    s.buf = c.wl_shm_pool_create_buffer(pool, 0, @intCast(w), @intCast(h), @intCast(stride), fmt);
    s.w = w;
    s.h = h;
    s.stride = stride;
    s.fmt = fmt;
    c.zwlr_screencopy_frame_v1_copy(f, s.buf);
}
fn onFlags(d: ?*anyopaque, _: ?*c.zwlr_screencopy_frame_v1, v: u32) callconv(.c) void {
    const s: *Shot = @ptrCast(@alignCast(d));
    s.flip = v & c.ZWLR_SCREENCOPY_FRAME_V1_FLAGS_Y_INVERT != 0;
}
fn onDamage(_: ?*anyopaque, _: ?*c.zwlr_screencopy_frame_v1, _: u32, _: u32, _: u32, _: u32) callconv(.c) void {}
fn onDma(_: ?*anyopaque, _: ?*c.zwlr_screencopy_frame_v1, _: u32, _: u32, _: u32) callconv(.c) void {}
fn onDone(_: ?*anyopaque, _: ?*c.zwlr_screencopy_frame_v1) callconv(.c) void {}
fn end(s: *Shot, f: ?*c.zwlr_screencopy_frame_v1) void {
    c.zwlr_screencopy_frame_v1_destroy(f);
    if (s.buf) |b| c.wl_buffer_destroy(b);
    if (s.px.len > 0) posix.munmap(s.px);
    gpa.destroy(s);
}
fn onFailed(d: ?*anyopaque, f: ?*c.zwlr_screencopy_frame_v1) callconv(.c) void {
    end(@ptrCast(@alignCast(d)), f);
    notify.say("camera-photo", "The screenshot failed", "The screen could not be read.", "");
}
fn onReady(d: ?*anyopaque, f: ?*c.zwlr_screencopy_frame_v1, _: u32, _: u32, _: u32) callconv(.c) void {
    const s: *Shot = @ptrCast(@alignCast(d));
    defer end(s, f);
    save(s) catch notify.say("camera-photo", "The screenshot was not saved", "Pictures/Screenshots could not be written.", "");
}
fn save(s: *Shot) !void {
    const o = try gpa.alloc(u8, @as(usize, s.w) * s.h * 4);
    defer gpa.free(o);
    // XRGB and ARGB are blue first in memory; the other two are red first.
    const red = s.fmt == 0x34324258 or s.fmt == 0x34324241;
    for (0..s.h) |y| {
        const row = s.px[(if (s.flip) s.h - 1 - y else y) * s.stride ..];
        const out = o[y * s.w * 4 ..];
        for (0..s.w) |x| {
            const q = row[x * 4 ..][0..4];
            out[x * 4 ..][0..4].* = if (red) .{ q[0], q[1], q[2], 255 } else .{ q[2], q[1], q[0], 255 };
        }
    }
    var n: c_int = 0;
    const png = ph_encode(o.ptr, @intCast(s.w), @intCast(s.h), 1, &n) orelse return error.Encode;
    defer ph_free(png);
    const data = png[0..@intCast(n)];
    clip.give(data, .picture);
    const dir = try std.fs.path.join(gpa, &.{ desk.userDir("PICTURES"), "Screenshots" });
    defer gpa.free(dir);
    try std.fs.cwd().makePath(dir);
    var tb: [64]u8 = undefined;
    const t = main.local(std.time.timestamp());
    const stamp = main.fmt(&tb, "Screenshot %Y-%m-%d %H.%M.%S", &t);
    var i: u32 = 1;
    while (i < 100) : (i += 1) {
        const name = if (i == 1) try std.fmt.allocPrint(gpa, "{s}/{s}.png", .{ dir, stamp }) else try std.fmt.allocPrint(gpa, "{s}/{s} {d}.png", .{ dir, stamp, i });
        defer gpa.free(name);
        const f = std.fs.cwd().createFile(name, .{ .exclusive = true }) catch |e| if (e == error.PathAlreadyExists) continue else return e;
        defer f.close();
        try f.writeAll(data);
        var ar = std.heap.ArenaAllocator.init(gpa);
        defer ar.deinit();
        const cmd = try std.fmt.allocPrint(ar.allocator(), "xdg-open {s}", .{run.quote(ar.allocator(), name)});
        return notify.say(name, "Screenshot saved", std.fs.path.basename(name), cmd);
    }
}

var from: ?[2]f32 = null;
var to: [2]f32 = .{ 0, 0 };
var pending: ?struct { o: *wl.Out, r: gfx.Rect } = null;
const do: wl.Do = .{ .draw = draw, .press = press, .motion = motion, .release = release, .key = key };
fn area() void {
    from = null;
    const o = panel.outHere() orelse return;
    const s = wl.Surf.layered(.{ .name = "den-room-area", .do = &do, .layer = c.ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, .anchor = 15, .zone = -1, .keys = c.ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_EXCLUSIVE, .out = o });
    _ = s;
}
fn rect() gfx.Rect {
    const a = from orelse return .{};
    const x: i32 = @intFromFloat(@min(a[0], to[0]));
    const y: i32 = @intFromFloat(@min(a[1], to[1]));
    return .{ .x = x, .y = y, .w = @as(i32, @intFromFloat(@max(a[0], to[0]))) - x, .h = @as(i32, @intFromFloat(@max(a[1], to[1]))) - y };
}
fn draw(s: *wl.Surf, p: *wl.Paint) void {
    const r = rect();
    const th = &look.th;
    const all: gfx.Rect = .{ .w = s.w, .h = s.h };
    if (r.w == 0 and r.h == 0) {
        p.shade(all, 0, 90);
        _ = p.text(.{ .y = 40, .w = s.w, .h = 40 }, "Drag over the part to keep. Esc cancels.", look.font() + 4, 0xffffff, .{ .center = true, .bold = true });
        return;
    }
    p.shade(.{ .w = s.w, .h = r.y }, 0, 90);
    p.shade(.{ .y = r.y + r.h, .w = s.w, .h = s.h - r.y - r.h }, 0, 90);
    p.shade(.{ .y = r.y, .w = r.x, .h = r.h }, 0, 90);
    p.shade(.{ .x = r.x + r.w, .y = r.y, .w = s.w - r.x - r.w, .h = r.h }, 0, 90);
    for ([_]gfx.Rect{ .{ .x = r.x - 1, .y = r.y - 1, .w = r.w + 2, .h = 1 }, .{ .x = r.x - 1, .y = r.y + r.h, .w = r.w + 2, .h = 1 }, .{ .x = r.x - 1, .y = r.y, .w = 1, .h = r.h }, .{ .x = r.x + r.w, .y = r.y, .w = 1, .h = r.h } }) |e| p.fill(e, th.accent);
    var b: [32]u8 = undefined;
    _ = p.text(.{ .x = r.x, .y = r.y - 24, .w = 200, .h = 22 }, std.fmt.bufPrint(&b, "{d} x {d}", .{ r.w, r.h }) catch "", look.font(), 0xffffff, .{ .bold = true });
}
fn press(s: *wl.Surf, b: u32, x: f32, y: f32) void {
    if (b != c.BTN_LEFT) return s.close();
    from = .{ x, y };
    to = .{ x, y };
}
fn motion(s: *wl.Surf, x: f32, y: f32) void {
    if (from == null) return;
    to = .{ x, y };
    s.redraw();
}
fn release(s: *wl.Surf, _: u32, _: f32, _: f32) void {
    const r = rect();
    from = null;
    s.close();
    if (r.w < 3 or r.h < 3) return;
    pending = .{ .o = s.o.out.?, .r = r };
    // Once the sheet is off the screen.
    run.after(80, later, 0);
}
fn later(_: usize) void {
    const q = pending orelse return;
    pending = null;
    for (wl.outs.items) |o| if (o == q.o) return grab(o, q.r);
}
fn key(s: *wl.Surf, k: wl.Key) void {
    if (k.sym == c.XKB_KEY_Escape) s.close();
}
