//! The words under the ring of the lock screen. swaylock can't write any of
//! its own, so they are a small picture it puts in the middle of the screen.
//! Run on its own by the window manager: den-room-shell lock-words FILE SCALE
const std = @import("std");
const common = @import("common");
const look = @import("look.zig");
const wl = @import("wl.zig");
const gpa = std.heap.c_allocator;

extern fn ph_picture(rgba: [*]const u8, w: c_int, h: c_int, kind: c_int, n: *c_int) ?[*]u8;
extern fn ph_free(p: [*]u8) void;

const W = 640;
const H = 320;
/// The same as in the default of apps.lock.
const back = 0x1a2230;

pub fn write(file: []const u8, scale: i32) !void {
    const w = W * scale;
    const h = H * scale;
    const px = try gpa.alloc(u32, @intCast(w * h));
    defer gpa.free(px);
    var p: wl.Paint = .{ .cv = common.gfx.Canvas.init(px, w, h), .s = @floatFromInt(scale), .w = W, .h = H };
    @memset(px, back);
    // The ring reaches 60 dots down from the middle.
    const size = std.math.clamp(look.font() + 3, 16, 30);
    _ = p.text(.{ .y = H / 2 + 84, .w = W, .h = size * 2 }, "Enter your password, then press Enter", size, 0xe6edf5, .{ .center = true });
    const rgba = try gpa.alloc(u8, px.len * 4);
    defer gpa.free(rgba);
    for (px, 0..) |v, i| rgba[i * 4 ..][0..4].* = .{ @truncate(v >> 16), @truncate(v >> 8), @truncate(v), 255 };
    var n: c_int = 0;
    const png = ph_picture(rgba.ptr, w, h, 0, &n) orelse return error.Encode;
    defer ph_free(png);
    try std.fs.cwd().writeFile(.{ .sub_path = file, .data = png[0..@intCast(n)], .flags = .{ .mode = 0o600 } });
}
