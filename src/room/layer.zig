//! Panels, menus, wallpaper and notifications: surfaces that stick to a screen.
const std = @import("std");
const C = @import("c.zig");
const c = C.c;
const hook = C.hook;
const S = @import("server.zig");
const Output = @import("output.zig").Output;
const output = @import("output.zig");
const input = @import("input.zig");
const view = @import("view.zig");
const gpa = S.gpa;

pub const Layer = struct {
    ls: *c.wlr_layer_surface_v1,
    scene: *c.wlr_scene_layer_surface_v1,
    late: bool = false,
    owner: S.Owner = undefined,
    l_commit: c.wl_listener = std.mem.zeroes(c.wl_listener),
    l_map: c.wl_listener = std.mem.zeroes(c.wl_listener),
    l_unmap: c.wl_listener = std.mem.zeroes(c.wl_listener),
    l_destroy: c.wl_listener = std.mem.zeroes(c.wl_listener),
    l_popup: c.wl_listener = std.mem.zeroes(c.wl_listener),

    fn onCommit(y: *Layer, _: ?*anyopaque) void {
        const o = y.out() orelse return;
        if (y.ls.initial_commit or y.ls.current.committed != 0) {
            const t = S.tree.layers[@intCast(y.ls.current.layer)];
            if (y.scene.tree.*.node.parent != t) c.wlr_scene_node_reparent(&y.scene.tree.*.node, t);
            const before = o.work;
            arrange(o);
            if (!std.meta.eql(before, o.work)) view.rearrange();
            // An icon that moved under a held button is told where the mouse
            // is on it now, or a quick drag ends in the wrong place.
            if (S.seat.pointer_state.button_count > 0 and S.seat.pointer_state.focused_surface == y.ls.surface and
                std.mem.eql(u8, C.str(y.ls.namespace), "den-room-icon")) input.refreshPointer();
            if (y.ls.surface.*.mapped) input.layerFocus(y);
        } else if (y.late) arrange(o);
    }
    fn onMap(y: *Layer, _: ?*anyopaque) void {
        // Only now does the room it reserves count.
        if (y.ls.current.exclusive_zone > 0) if (y.out()) |o| {
            arrange(o);
            view.rearrange();
        };
        input.layerFocus(y);
        input.refreshPointer();
    }
    fn onUnmap(y: *Layer, _: ?*anyopaque) void {
        input.layerGone(y);
        if (y.out()) |o| {
            arrange(o);
            view.rearrange();
        }
    }
    fn onDestroy(y: *Layer, _: ?*anyopaque) void {
        C.unhookAll(y);
        for (S.layers.items, 0..) |x, i| if (x == y) {
            _ = S.layers.swapRemove(i);
            break;
        };
        input.layerGone(y);
        input.layerFreed(y);
        gpa.destroy(y);
    }
    fn onPopup(y: *Layer, d: ?*anyopaque) void {
        // Popups of panels sit in the overlay so nothing covers them.
        view.newPopup(@ptrCast(@alignCast(d)), y.scene.tree, y.out());
    }
    pub fn out(y: *Layer) ?*Output {
        const o: ?*c.wlr_output = y.ls.output;
        return @ptrCast(@alignCast((o orelse return null).data));
    }
};

var links = struct { new: c.wl_listener = std.mem.zeroes(c.wl_listener) }{};

pub fn init() void {
    const sh: *c.wlr_layer_shell_v1 = c.wlr_layer_shell_v1_create(S.display, 4);
    hook(&links, "new", &sh.events.new_surface, onNew);
}

fn onNew(_: *@TypeOf(links), d: ?*anyopaque) void {
    const ls: *c.wlr_layer_surface_v1 = @ptrCast(@alignCast(d));
    if (ls.output == null) ls.output = (S.cursorOutput() orelse {
        c.wlr_layer_surface_v1_destroy(ls);
        return;
    }).out;
    const y = gpa.create(Layer) catch return;
    y.* = .{ .ls = ls, .scene = c.wlr_scene_layer_surface_v1_create(S.tree.layers[@intCast(ls.pending.layer)], ls) };
    y.owner = .{ .layer = y };
    y.scene.tree.*.node.data = &y.owner;
    ls.data = y;
    S.layers.append(gpa, y) catch return;
    hook(y, "l_commit", &ls.surface.*.events.commit, Layer.onCommit);
    hook(y, "l_map", &ls.surface.*.events.map, Layer.onMap);
    hook(y, "l_unmap", &ls.surface.*.events.unmap, Layer.onUnmap);
    hook(y, "l_destroy", &ls.events.destroy, Layer.onDestroy);
    hook(y, "l_popup", &ls.events.new_popup, Layer.onPopup);
}

pub fn arrange(o: *Output) void {
    var full: S.Box = .{ .x = 0, .y = 0, .width = 0, .height = 0 };
    c.wlr_output_effective_resolution(o.out, &full.width, &full.height);
    full.x = o.full.x;
    full.y = o.full.y;
    var work = full;
    // Those that reserve space go first, from the top layer down.
    for ([_]bool{ true, false }) |reserves| {
        var n: usize = 4;
        while (n > 0) {
            n -= 1;
            for (S.layers.items) |y| {
                if (y.out() != o or y.ls.current.layer != n or !y.ls.initialized) continue;
                if ((y.ls.current.exclusive_zone > 0) != reserves) continue;
                c.wlr_scene_layer_surface_v1_configure(y.scene, &full, &work);
                // Until its new height is drawn, it stands on the edge it
                // belongs to with the old one.
                const st = y.ls.current;
                const e = c.ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM;
                const now = y.ls.surface.*.current.height;
                y.late = st.anchor & e == c.ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM and st.desired_height > 0 and now > 0 and now != @as(i32, @intCast(st.desired_height));
                if (y.late) {
                    const n_ = &y.scene.tree.*.node;
                    c.wlr_scene_node_set_position(n_, n_.x, n_.y + @as(i32, @intCast(st.desired_height)) - now);
                }
            }
        }
    }
    o.work = work;
}

pub fn outputGone(o: *Output) void {
    var i = S.layers.items.len;
    while (i > 0) {
        i -= 1;
        if (i >= S.layers.items.len) continue;
        const y = S.layers.items[i];
        if (y.out() == o) c.wlr_layer_surface_v1_destroy(y.ls);
    }
}
