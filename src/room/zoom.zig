//! The magnifier: the picture of the screen the mouse is on, enlarged around
//! the mouse. It is drawn normally first, then a part of it over the whole.
const std = @import("std");
const C = @import("c.zig");
const c = C.c;
const S = @import("server.zig");
const Output = @import("output.zig").Output;
const conf = @import("common").conf;

/// 1 for off.
var now: f64 = 1;
var on: ?*Output = null;

/// `in`, `out`, `off`, or nothing to switch between off and the size chosen.
pub fn step(arg: []const u8) void {
    const eql = std.mem.eql;
    const want: f64 = @as(f64, @floatFromInt(S.cfg.s.zoom_size)) / 100;
    if (eql(u8, arg, "in")) {
        now = @min(10, now * 1.25);
    } else if (eql(u8, arg, "out")) {
        now = if (now <= 1.26) 1 else now / 1.25;
    } else now = if (now > 1 or eql(u8, arg, "off")) 1 else want;
    follow();
    if (on) |o| again(o);
}
pub fn active() bool {
    return now > 1;
}
fn again(o: *Output) void {
    c.wlr_damage_ring_add_whole(&o.so.damage_ring);
    // What is drawn, and what the screen is told has changed, are kept apart.
    const told = &o.so.WLR_PRIVATE.pending_commit_damage;
    _ = c.pixman_region32_union_rect(told, told, 0, 0, @intCast(o.out.width), @intCast(o.out.height));
    c.wlr_output_update_needs_frame(o.out);
}
/// The mouse moved, or the size changed.
pub fn follow() void {
    const o = if (now > 1) S.cursorOutput() else null;
    if (o != on) {
        if (on) |x| {
            c.wlr_output_lock_software_cursors(x.out, false);
            again(x);
        }
        on = o;
        // The pointer has to grow with the rest, so it is part of the picture.
        if (o) |x| c.wlr_output_lock_software_cursors(x.out, true);
    }
    if (o) |x| again(x);
}
pub fn gone(o: *Output) void {
    if (on == o) on = null;
}
/// Draws and shows a frame. False when this screen is not enlarged.
pub fn frame(o: *Output) bool {
    if (on != o or now <= 1) return false;
    var st: c.wlr_output_state = undefined;
    c.wlr_output_state_init(&st);
    defer c.wlr_output_state_finish(&st);
    c.wlr_damage_ring_add_whole(&o.so.damage_ring);
    if (!c.wlr_scene_output_build_state(o.so, &st, null)) return true;
    if (st.buffer != null) enlarge(o, &st);
    _ = c.wlr_output_commit_state(o.out, &st);
    return true;
}
fn enlarge(o: *Output, st: *c.wlr_output_state) void {
    const buf = st.buffer;
    const w: f64 = @floatFromInt(buf.*.width);
    const h: f64 = @floatFromInt(buf.*.height);
    const sw: c_int = @intFromFloat(@max(8, w / now));
    const sh: c_int = @intFromFloat(@max(8, h / now));
    // Where the mouse is on the screen, 0 to 1. The part shown moves with it,
    // so the edges can be reached.
    var fx = (S.cursor.x - @as(f64, @floatFromInt(o.full.x))) / @as(f64, @floatFromInt(@max(1, o.full.width)));
    var fy = (S.cursor.y - @as(f64, @floatFromInt(o.full.y))) / @as(f64, @floatFromInt(@max(1, o.full.height)));
    // Turned screens keep their picture turned.
    const p = [2]f64{ std.math.clamp(fx, 0, 1), std.math.clamp(fy, 0, 1) };
    switch (o.out.transform) {
        1 => {
            fx = p[1];
            fy = 1 - p[0];
        },
        2 => {
            fx = 1 - p[0];
            fy = 1 - p[1];
        },
        3 => {
            fx = 1 - p[1];
            fy = p[0];
        },
        else => {
            fx = p[0];
            fy = p[1];
        },
    }
    const x = fx * (w - @as(f64, @floatFromInt(sw)));
    const y = fy * (h - @as(f64, @floatFromInt(sh)));

    const chain = o.out.swapchain orelse return;
    const tmp = c.wlr_allocator_create_buffer(S.allocator, sw, sh, &chain.*.format) orelse return;
    defer c.wlr_buffer_drop(tmp);
    const priv = &o.so.WLR_PRIVATE;
    const line = priv.in_timeline;
    {
        const whole = c.wlr_texture_from_buffer(S.renderer, buf) orelse return;
        defer c.wlr_texture_destroy(whole);
        var how = std.mem.zeroes(c.wlr_buffer_pass_options);
        if (line != null) {
            how.signal_timeline = line;
            how.signal_point = priv.in_point + 1;
        }
        const pass = c.wlr_renderer_begin_buffer_pass(S.renderer, tmp, &how) orelse return;
        var t = std.mem.zeroes(c.wlr_render_texture_options);
        t.texture = whole;
        t.src_box = .{ .x = @floor(x), .y = @floor(y), .width = @floatFromInt(sw), .height = @floatFromInt(sh) };
        t.dst_box = .{ .x = 0, .y = 0, .width = sw, .height = sh };
        t.blend_mode = c.WLR_RENDER_BLEND_MODE_NONE;
        if (line != null) {
            t.wait_timeline = line;
            t.wait_point = priv.in_point;
        }
        c.wlr_render_pass_add_texture(pass, &t);
        if (!c.wlr_render_pass_submit(pass)) return;
        if (line != null) priv.in_point += 1;
    }
    const part = c.wlr_texture_from_buffer(S.renderer, tmp) orelse return;
    defer c.wlr_texture_destroy(part);
    var how = std.mem.zeroes(c.wlr_buffer_pass_options);
    if (line != null) {
        how.signal_timeline = line;
        how.signal_point = priv.in_point + 1;
    }
    const pass = c.wlr_renderer_begin_buffer_pass(S.renderer, buf, &how) orelse return;
    var t = std.mem.zeroes(c.wlr_render_texture_options);
    t.texture = part;
    t.dst_box = .{ .x = 0, .y = 0, .width = buf.*.width, .height = buf.*.height };
    t.filter_mode = c.WLR_SCALE_FILTER_BILINEAR;
    t.blend_mode = c.WLR_RENDER_BLEND_MODE_NONE;
    if (line != null) {
        t.wait_timeline = line;
        t.wait_point = priv.in_point;
    }
    c.wlr_render_pass_add_texture(pass, &t);
    _ = c.wlr_render_pass_submit(pass);
    if (line != null) {
        priv.in_point += 1;
        c.wlr_output_state_set_wait_timeline(st, line, priv.in_point);
    }
    var all: c.pixman_region32_t = undefined;
    c.pixman_region32_init_rect(&all, 0, 0, @intCast(buf.*.width), @intCast(buf.*.height));
    defer c.pixman_region32_fini(&all);
    c.wlr_output_state_set_damage(st, &all);
}
