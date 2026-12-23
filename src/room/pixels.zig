//! A picture we draw ourselves, handed to wlroots as a buffer.
const std = @import("std");
const c = @import("c.zig").c;
const gpa = std.heap.c_allocator;

pub const Pixels = struct {
    base: c.wlr_buffer,
    px: []u32,

    const impl: c.wlr_buffer_impl = .{ .destroy = destroy, .begin_data_ptr_access = begin, .end_data_ptr_access = end };

    pub fn create(w: i32, h: i32) ?*Pixels {
        const p = gpa.create(Pixels) catch return null;
        p.* = .{ .base = std.mem.zeroes(c.wlr_buffer), .px = gpa.alloc(u32, @intCast(w * h)) catch {
            gpa.destroy(p);
            return null;
        } };
        c.wlr_buffer_init(&p.base, &impl, w, h);
        return p;
    }
    /// Shows the picture on a node; the node keeps it alive from then on.
    pub fn show(p: *Pixels, node: *c.wlr_scene_buffer) void {
        c.wlr_scene_buffer_set_buffer(node, &p.base);
        c.wlr_buffer_drop(&p.base);
    }
    fn destroy(b: [*c]c.wlr_buffer) callconv(.c) void {
        const p: *Pixels = @alignCast(@fieldParentPtr("base", @as(*c.wlr_buffer, @ptrCast(b))));
        c.wlr_buffer_finish(b);
        gpa.free(p.px);
        gpa.destroy(p);
    }
    fn begin(b: [*c]c.wlr_buffer, flags: u32, data: [*c]?*anyopaque, format: [*c]u32, stride: [*c]usize) callconv(.c) bool {
        if (flags & c.WLR_BUFFER_DATA_PTR_ACCESS_WRITE != 0) return false;
        const p: *Pixels = @alignCast(@fieldParentPtr("base", @as(*c.wlr_buffer, @ptrCast(b))));
        data.* = p.px.ptr;
        format.* = c.DRM_FORMAT_ARGB8888;
        stride.* = @intCast(p.base.width * 4);
        return true;
    }
    fn end(_: [*c]c.wlr_buffer) callconv(.c) void {}
};
