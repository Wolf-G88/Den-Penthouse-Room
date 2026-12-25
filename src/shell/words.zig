//! What the lock screen shows besides its ring: the words below it, and a
//! picture, whole, with the ring beside it. swaylock can't write
//! words of its own, so it gets one picture for each screen. Run on its own
//! by the window manager:
//! den-room-shell lock-words FILE WIDTH HEIGHT SCALE RING-X RING-Y
const std = @import("std");
const common = @import("common");
const look = @import("look.zig");
const wl = @import("wl.zig");
const gfx = common.gfx;
const gpa = std.heap.c_allocator;

extern fn ph_quick() void;
extern fn ph_picture(rgba: [*]const u8, w: c_int, h: c_int, kind: c_int, n: *c_int) ?[*]u8;
extern fn ph_image_info(d: [*]const u8, n: c_int, w: *c_int, h: *c_int) c_int;
extern fn ph_free(p: ?*anyopaque) void;

const say = "Enter your password, then press Enter";

pub fn write(file: []const u8, a: [5]i32) !void {
    const W, const H, const scale, const x, const y = a;
    const w = W * scale;
    const h = H * scale;
    const px = try gpa.alloc(u32, @intCast(w * h));
    defer gpa.free(px);
    var p: wl.Paint = .{ .cv = gfx.Canvas.init(px, w, h), .s = @floatFromInt(scale), .w = W, .h = H };
    const pic = look.cfg.s.lockPicture(gpa);
    // As dark as the logo's own edges, or the color in the default of apps.lock.
    @memset(px, if (pic != null) 0x000308 else 0x1a2230);
    const size = std.math.clamp(look.font() + 3, 16, 30);
    const half = @divTrunc(common.text.width(say, size, false), 2) + 10;
    if (pic) |f| picture(&p, f, W - (x + half + 20) * @as(i32, if (look.cfg.s.apps_lock_place == .right) 1 else 2), H) catch {};
    // The ring reaches 60 dots down from its middle.
    _ = p.text(.{ .x = x - half, .y = y + 84, .w = half * 2, .h = size * 2 }, say, size, 0xe6edf5, .{ .center = true });
    const rgba = try gpa.alloc(u8, px.len * 4);
    defer gpa.free(rgba);
    for (px, 0..) |v, i| rgba[i * 4 ..][0..4].* = .{ @truncate(v >> 16), @truncate(v >> 8), @truncate(v), 255 };
    var n: c_int = 0;
    ph_quick();
    const png = ph_picture(rgba.ptr, w, h, 0, &n) orelse return error.Encode;
    defer ph_free(png);
    var at = try std.fs.cwd().atomicFile(file, .{ .mode = 0o600, .write_buffer = &.{} });
    defer at.deinit();
    try at.file_writer.file.writeAll(png[0..@intCast(n)]);
    try at.renameIntoPlace();
}
/// In the middle or at the right edge, as big as fits, nothing cut off or stretched.
fn picture(p: *wl.Paint, file: []const u8, max_w: i32, max_h: i32) !void {
    var iw: c_int = 0;
    var ih: c_int = 0;
    {
        const d = try std.fs.cwd().readFileAlloc(gpa, file, 64 << 20);
        defer gpa.free(d);
        if (ph_image_info(d.ptr, @intCast(d.len), &iw, &ih) == 0 or iw < 1 or ih < 1) return;
        if (@import("pict.zig").turn(d) >= 5) std.mem.swap(c_int, &iw, &ih);
    }
    if (max_w < 100) return;
    const k = @min(p.s * @as(f32, @floatFromInt(max_w)) / @as(f32, @floatFromInt(iw)), p.s * @as(f32, @floatFromInt(max_h)) / @as(f32, @floatFromInt(ih)));
    const w: i32 = @intFromFloat(@round(@as(f32, @floatFromInt(iw)) * k));
    const h: i32 = @intFromFloat(@round(@as(f32, @floatFromInt(ih)) * k));
    if (w < 1 or h < 1) return;
    const px = try gpa.alloc(u32, @intCast(w * h));
    defer gpa.free(px);
    var cv = gfx.Canvas.init(px, w, h);
    if (!@import("desk.zig").wallpaper(&cv, file, .fill, .whole)) return;
    for (px) |*v| v.* |= 0xff000000;
    p.cv.image(if (look.cfg.s.apps_lock_place == .right) p.cv.w - w else @divTrunc(p.cv.w - w, 2), @divTrunc(p.cv.h - h, 2), w, h, px);
}
