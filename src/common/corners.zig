//! Turns an opaque drawing into one with smooth round corners.
const std = @import("std");

pub const Which = struct { top: bool = true, bottom: bool = true };

/// Sets alpha to full, then fades the corners. Pixels become premultiplied.
pub fn round(px: []u32, w: i32, h: i32, rad: i32, which: Which) void {
    for (px) |*p| p.* |= 0xff000000;
    const r: f32 = @floatFromInt(rad);
    var j: i32 = 0;
    while (j < rad and j < h) : (j += 1) {
        var i: i32 = 0;
        while (i < rad and i < w) : (i += 1) {
            const dx = r - @as(f32, @floatFromInt(i)) - 0.5;
            const dy = r - @as(f32, @floatFromInt(j)) - 0.5;
            const cov = std.math.clamp(r + 0.5 - @sqrt(dx * dx + dy * dy), 0, 1);
            if (cov >= 1) continue;
            if (which.top) for ([2]i32{ i, w - 1 - i }) |x| fade(&px[@intCast(j * w + x)], cov);
            if (which.bottom) for ([2]i32{ i, w - 1 - i }) |x| fade(&px[@intCast((h - 1 - j) * w + x)], cov);
        }
    }
}
fn fade(p: *u32, cov: f32) void {
    const a: u32 = @intFromFloat(cov * 256);
    p.* = (((p.* >> 24) * a >> 8) << 24) | (((p.* & 0xff00ff) * a >> 8) & 0xff00ff) | (((p.* & 0xff00) * a >> 8) & 0xff00);
}
