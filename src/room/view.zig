//! Windows: Wayland and X11 ones alike, with our title bars.
const std = @import("std");
const C = @import("c.zig");
const c = C.c;
const hook = C.hook;
const S = @import("server.zig");
const Output = @import("output.zig").Output;
const Pixels = @import("pixels.zig").Pixels;
const gfx = @import("common").gfx;
const text = @import("common").text;
const corners = @import("common").corners;
const input = @import("input.zig");
const ipc = @import("ipc.zig");
const capture = @import("capture.zig");
const gpa = S.gpa;
const Box = S.Box;

pub const Place = enum { free, max, left, right, top_left, top_right, bottom_left, bottom_right };
pub const Button = enum { none, minimize, maximize, close };

/// How far outside a window its edge can be grabbed.
const grab = 7;
const min_w = 120;
const min_h = 60;

pub const View = struct {
    kind: union(enum) { xdg: *c.wlr_xdg_toplevel, x11: *c.wlr_xwayland_surface },
    id: u32,
    owner: S.Owner = undefined,
    /// Sits at the content's top left; the frame hangs around it.
    tree: *c.wlr_scene_tree,
    content: ?*c.wlr_scene_tree = null,
    bar: *c.wlr_scene_buffer,
    edge: *c.wlr_scene_rect,
    lines: [4]*c.wlr_scene_rect,
    box: Box = .{ .x = 0, .y = 0, .width = 0, .height = 0 },
    /// Its size before a smaller screen, and the one it got there.
    shrunk: [2]S.Box = std.mem.zeroes([2]S.Box),
    /// Where to go back to from snapped, maximized or fullscreen.
    saved: Box = .{ .x = 0, .y = 0, .width = 0, .height = 0 },
    place: Place = .free,
    full: bool = false,
    minimized: bool = false,
    mapped: bool = false,
    urgent: bool = false,
    /// Stays over other windows, by the user's choice.
    above: bool = false,
    desk: usize = 0,
    hover: Button = .none,
    drawn: struct { w: i32 = 0, scale: f32 = 0, active: bool = false, hover: Button = .none, title: u64 = 0 } = .{},
    /// While a left or top edge is dragged, the opposite edge stays here.
    pin_right: ?i32 = null,
    pin_bottom: ?i32 = null,
    deco: ?*c.wlr_xdg_toplevel_decoration_v1 = null,
    /// What programs that take pictures of single windows know it by.
    handle: ?*c.wlr_ext_foreign_toplevel_handle_v1 = null,
    /// An X11 program was told that it is minimized.
    told_min: bool = false,

    l_commit: c.wl_listener = zero,
    l_map: c.wl_listener = zero,
    l_unmap: c.wl_listener = zero,
    l_destroy: c.wl_listener = zero,
    l_popup: c.wl_listener = zero,
    l_max: c.wl_listener = zero,
    l_full: c.wl_listener = zero,
    l_min: c.wl_listener = zero,
    l_move: c.wl_listener = zero,
    l_resize: c.wl_listener = zero,
    l_title: c.wl_listener = zero,
    l_app: c.wl_listener = zero,
    l_deco_mode: c.wl_listener = zero,
    l_ping: c.wl_listener = zero,
    l_deco_gone: c.wl_listener = zero,
    // X11 only
    l_assoc: c.wl_listener = zero,
    l_dissoc: c.wl_listener = zero,
    l_conf: c.wl_listener = zero,
    l_geom: c.wl_listener = zero,
    l_active: c.wl_listener = zero,
    l_hints: c.wl_listener = zero,
    l_decor: c.wl_listener = zero,

    const zero = std.mem.zeroes(c.wl_listener);

    fn create(kind: @FieldType(View, "kind")) ?*View {
        const v = gpa.create(View) catch return null;
        const t: *c.wlr_scene_tree = c.wlr_scene_tree_create(S.tree.windows) orelse return null;
        const none = [4]f32{ 0, 0, 0, 0 };
        v.* = .{
            .kind = kind,
            .id = S.next_id,
            .tree = t,
            .edge = c.wlr_scene_rect_create(t, 1, 1, &none),
            .bar = c.wlr_scene_buffer_create(t, null),
            .lines = undefined,
        };
        for (&v.lines) |*r| r.* = c.wlr_scene_rect_create(t, 1, 1, &none);
        S.next_id += 1;
        v.owner = .{ .view = v };
        t.node.data = &v.owner;
        c.wlr_scene_node_set_enabled(&t.node, false);
        return v;
    }

    pub fn surface(v: *View) ?*c.wlr_surface {
        return switch (v.kind) {
            .xdg => |x| x.base.*.surface,
            .x11 => |x| @ptrCast(x.surface),
        };
    }
    pub fn title(v: *View) []const u8 {
        return switch (v.kind) {
            .xdg => |x| C.str(x.title),
            .x11 => |x| C.str(x.title),
        };
    }
    pub fn appId(v: *View) []const u8 {
        return switch (v.kind) {
            .xdg => |x| C.str(x.app_id),
            .x11 => |x| C.str(x.class),
        };
    }
    /// Menus, tooltips and the like, which position themselves.
    pub fn loose(v: *View) bool {
        return v.kind == .x11 and v.kind.x11.override_redirect;
    }
    /// Splash screens and the like, which want no button on the panel.
    pub fn unlisted(v: *View) bool {
        return v.loose() or (v.kind == .x11 and v.kind.x11.skip_taskbar);
    }
    fn parent(v: *View) ?*View {
        switch (v.kind) {
            .xdg => |x| {
                const p: *c.wlr_xdg_toplevel = @ptrCast(x.parent orelse return null);
                for (S.views.items) |o| if (o.kind == .xdg and o.kind.xdg == p) return o;
            },
            .x11 => |x| {
                const p: *c.wlr_xwayland_surface = @ptrCast(x.parent orelse return null);
                for (S.views.items) |o| if (o.kind == .x11 and o.kind.x11 == p) return o;
            },
        }
        return null;
    }
    pub fn framed(v: *View) bool {
        if (v.full or v.loose()) return false;
        return switch (v.kind) {
            .xdg => |x| v.deco != null or oldStyleFrame(x.base.*.surface),
            .x11 => |x| x.decorations == c.WLR_XWAYLAND_SURFACE_DECORATIONS_ALL,
        };
    }
    /// Height of our title bar on this window; 0 without one.
    pub fn barH(v: *View) i32 {
        return if (v.framed()) S.cfg.s.window_titlebar else 0;
    }
    /// Width of the line around this window.
    pub fn border(v: *View) i32 {
        return if (!v.framed() or v.place == .max) 0 else S.cfg.s.window_border;
    }
    /// Whether this is part of the frame's line.
    pub fn isLine(v: *View, n: *c.wlr_scene_node) bool {
        for (v.lines) |r| if (&r.node == n) return true;
        return false;
    }
    pub fn output(v: *View) ?*Output {
        return S.outputAt(@floatFromInt(v.box.x + @divTrunc(v.box.width, 2)), @floatFromInt(v.box.y + @divTrunc(v.box.height, 2)));
    }
    pub fn visible(v: *View) bool {
        return v.mapped and !v.minimized and (v.desk == S.desk or v.loose());
    }

    // Size and place

    /// Moves the window and asks it for a size. Content coordinates.
    pub fn setBox(v: *View, b: Box) void {
        const w = @max(b.width, 1);
        const h = @max(b.height, 1);
        v.box.x = b.x;
        v.box.y = b.y;
        if (!input.resizing(v)) {
            v.pin_right = null;
            v.pin_bottom = null;
        }
        switch (v.kind) {
            .xdg => |x| if (x.base.*.initialized) {
                if (x.scheduled.width != w or x.scheduled.height != h or v.box.width != w or v.box.height != h) _ = c.wlr_xdg_toplevel_set_size(x, w, h);
                if (v.box.width == 0) {
                    v.box.width = w;
                    v.box.height = h;
                }
            },
            .x11 => |x| {
                v.box.width = w;
                v.box.height = h;
                c.wlr_xwayland_surface_configure(x, clamp16(b.x), clamp16(b.y), @intCast(@min(w, 32000)), @intCast(@min(h, 32000)));
            },
        }
        v.layoutFrame();
    }
    /// The content box for a snapped or maximized window.
    fn target(v: *View, o: *Output) Box {
        const wk = o.work;
        const hw = @divTrunc(wk.width, 2);
        const hh = @divTrunc(wk.height, 2);
        var b = wk;
        switch (v.place) {
            .left, .top_left, .bottom_left => b.width = hw,
            .right, .top_right, .bottom_right => {
                b.x += hw;
                b.width -= hw;
            },
            else => {},
        }
        switch (v.place) {
            .top_left, .top_right => b.height = hh,
            .bottom_left, .bottom_right => {
                b.y += hh;
                b.height -= hh;
            },
            else => {},
        }
        const t = v.barH();
        b.y += t;
        b.height -= t;
        // A real border stays inside the space the window was given.
        const e = v.border();
        if (e > 1) {
            b.x += e;
            b.y += e;
            b.width -= 2 * e;
            b.height -= 2 * e;
        }
        return b;
    }
    pub fn applyPlace(v: *View) void {
        const o = v.output() orelse return;
        if (v.full) return v.setBox(o.full);
        if (v.place != .free) v.setBox(v.target(o));
    }
    fn tellState(v: *View) void {
        const tiled = v.place != .free;
        switch (v.kind) {
            .xdg => |x| if (x.base.*.initialized) {
                _ = c.wlr_xdg_toplevel_set_maximized(x, v.place == .max);
                _ = c.wlr_xdg_toplevel_set_tiled(x, if (tiled) c.WLR_EDGE_LEFT | c.WLR_EDGE_RIGHT | c.WLR_EDGE_TOP | c.WLR_EDGE_BOTTOM else 0);
                _ = c.wlr_xdg_toplevel_set_fullscreen(x, v.full);
            },
            .x11 => |x| {
                c.wlr_xwayland_surface_set_maximized(x, v.place == .max, v.place == .max);
                c.wlr_xwayland_surface_set_fullscreen(x, v.full);
            },
        }
    }
    pub fn setPlace(v: *View, p: Place) void {
        if (v.full) v.setFull(false);
        if (p == v.place) return;
        if (v.place == .free) v.saved = v.box;
        v.place = p;
        v.tellState();
        if (p == .free) {
            v.saved = v.smaller(v.saved);
            v.setBox(v.saved);
        } else v.applyPlace();
        v.redraw();
        ipc.changed();
    }
    /// Whether a framed window that can change size is as big as the screen.
    fn fills(v: *View) bool {
        const o = v.output() orelse return false;
        return v.framed() and v.tooBig(v.box, o);
    }
    fn tooBig(v: *View, b: Box, o: *Output) bool {
        const lim = resizeLimits(v);
        if (lim.w >= lim.mw or lim.h >= lim.mh) return false;
        const wk = o.work;
        return b.width * 20 >= wk.width * 19 and b.height * 20 >= (wk.height - v.barH()) * 19;
    }
    /// A size to go back to. One that fills the screen would leave no edge to
    /// take hold of, so it becomes a smaller one in the middle.
    pub fn smaller(v: *View, b: Box) Box {
        const o = v.output() orelse return b;
        if (!v.framed() or !v.tooBig(b, o)) return b;
        const lim = resizeLimits(v);
        const wk = o.work;
        const t = v.barH();
        const w = std.math.clamp(@divTrunc(wk.width * 2, 3), lim.w, lim.mw);
        const h = std.math.clamp(@divTrunc(wk.height * 2, 3), lim.h, lim.mh);
        return .{ .x = wk.x + @divTrunc(wk.width - w, 2), .y = wk.y + t + @divTrunc(wk.height - t - h, 2), .width = w, .height = h };
    }
    pub fn toggleMax(v: *View) void {
        v.setPlace(if (v.place == .max) .free else .max);
    }
    pub fn setFull(v: *View, on: bool) void {
        if (v.full == on) return;
        if (on and v.place == .free) v.saved = v.box;
        v.full = on;
        v.tellState();
        if (!on and v.place == .free) v.setBox(v.saved) else v.applyPlace();
        restack(v);
        v.redraw();
        ipc.changed();
    }
    pub fn setMinimized(v: *View, on: bool) void {
        if (v.minimized == on or !v.mapped) return;
        v.minimized = on;
        v.refresh();
        if (on and S.focused == v) focusTop();
        ipc.changed();
    }
    pub fn moveToDesk(v: *View, n: usize) void {
        if (n >= S.desks() or v.desk == n) return;
        v.desk = n;
        v.refresh();
        if (S.focused == v and n != S.desk) focusTop();
        ipc.changed();
    }
    /// Asks whether the program is still listening. If no answer comes the
    /// shell asks the user what to do.
    pub fn ping(v: *View) void {
        if (!v.mapped or v.loose()) return;
        switch (v.kind) {
            .xdg => |x| c.wlr_xdg_surface_ping(x.base),
            .x11 => |x| if (answers(x)) c.wlr_xwayland_surface_ping(x),
        }
    }
    fn onHung(v: *View, _: ?*anyopaque) void {
        if (!v.mapped) return;
        var b: [40]u8 = undefined;
        ipc.tell(std.fmt.bufPrint(&b, "do hung {d}", .{v.id}) catch return);
    }
    pub fn close(v: *View) void {
        v.ping();
        switch (v.kind) {
            .xdg => |x| c.wlr_xdg_toplevel_send_close(x),
            .x11 => |x| c.wlr_xwayland_surface_close(x),
        }
    }
    pub fn refresh(v: *View) void {
        c.wlr_scene_node_set_enabled(&v.tree.node, v.visible());
        if (!v.mapped) return;
        // One that is shown elsewhere, as in a headset, must go on drawing.
        const shown = capture.on(v);
        switch (v.kind) {
            .xdg => |x| _ = c.wlr_xdg_toplevel_set_suspended(x, !v.visible() and !shown),
            .x11 => |x| {
                const min = v.minimized and !shown;
                if (min != v.told_min) c.wlr_xwayland_surface_set_minimized(x, min);
                v.told_min = min;
            },
        }
    }

    // The frame

    pub fn layoutFrame(v: *View) void {
        c.wlr_scene_node_set_position(&v.tree.node, v.box.x, v.box.y);
        ipc.moved();
        const t = v.barH();
        const on = t > 0;
        const w = v.box.width;
        const h = v.box.height;
        c.wlr_scene_node_set_enabled(&v.bar.node, on);
        c.wlr_scene_node_set_enabled(&v.edge.node, on and v.place != .max);
        const b = v.border();
        for (v.lines) |r| c.wlr_scene_node_set_enabled(&r.node, on and b > 0);
        if (!on) return;
        c.wlr_scene_node_set_position(&v.bar.node, 0, -t);
        c.wlr_scene_node_set_position(&v.edge.node, -grab - b, -t - grab - b);
        c.wlr_scene_rect_set_size(v.edge, w + 2 * (grab + b), h + t + 2 * (grab + b));
        // A thin line leaves the title bar's round corners free; a real border
        // goes all the way round.
        const at = if (b <= 1)
            [4][4]i32{ .{ -1, 0, 1, h }, .{ w, 0, 1, h }, .{ -1, h, w + 2, 1 }, .{ 0, 0, 0, 0 } }
        else
            [4][4]i32{ .{ -b, -t, b, h + t }, .{ w, -t, b, h + t }, .{ -b, h, w + 2 * b, b }, .{ -b, -t - b, w + 2 * b, b } };
        for (v.lines, at) |r, p| {
            c.wlr_scene_node_set_position(&r.node, p[0], p[1]);
            c.wlr_scene_rect_set_size(r, p[2], p[3]);
        }
        v.redraw();
    }
    /// Button places inside the title bar, from its right end.
    fn button(b: Button, w: i32, h: i32) gfx.Rect {
        const s = h - 10;
        const nth: i32 = switch (b) {
            .close => 1,
            .maximize => 2,
            else => 3,
        };
        return .{ .x = w - 4 - nth * (s + 8), .y = 5, .w = s + 6, .h = s };
    }
    /// Which button is at this spot of the title bar.
    pub fn buttonAt(v: *View, x: f64, y: f64) Button {
        for ([_]Button{ .minimize, .maximize, .close }) |b| {
            var r = button(b, v.box.width, v.barH());
            // The corner itself counts as the button.
            r.y = 0;
            r.h = v.barH();
            if (b == .close) r.w = v.box.width - r.x;
            if (r.has(@intFromFloat(x), @intFromFloat(y))) return b;
        }
        return .none;
    }
    pub fn redraw(v: *View) void {
        const h = v.barH();
        const w = v.box.width;
        if (h == 0 or w <= 0 or !v.mapped) return;
        const scale: f32 = if (v.output()) |o| o.out.scale else 1;
        const active = S.focused == v;
        const ti = v.title();
        const hash = std.hash.Wyhash.hash(@intFromEnum(v.place), ti);
        const d: @TypeOf(v.drawn) = .{ .w = w, .scale = scale, .active = active, .hover = v.hover, .title = hash };
        if (std.meta.eql(d, v.drawn)) return;
        v.drawn = d;
        const th = &S.th;
        const line = S.rgba(if (active) th.title else th.line, 1);
        for (v.lines) |r| c.wlr_scene_rect_set_color(r, &line);

        const px = struct {
            fn f(n: i32, s: f32) i32 {
                return @intFromFloat(@round(@as(f32, @floatFromInt(n)) * s));
            }
        }.f;
        const pw = px(w, scale);
        const ph = px(h, scale);
        const p = Pixels.create(pw, ph) orelse return;
        var cv = gfx.Canvas.init(p.px, pw, ph);
        if (active) {
            var x: i32 = 0;
            while (x < pw) : (x += 1) cv.fill(.{ .x = x, .y = 0, .w = 1, .h = ph }, gfx.mix(th.title, th.title_end, @intCast(@divTrunc(x * 256, pw))));
            cv.fill(.{ .x = 0, .y = 0, .w = pw, .h = @max(1, px(2, scale)) }, th.accent);
        } else cv.fill(.{ .x = 0, .y = 0, .w = pw, .h = ph }, th.title_idle);
        const col = if (active) th.title_text else th.title_idle_text;
        const mb = button(.minimize, w, h);
        const size = px(if (S.cfg.s.window_title_size > 0) @min(S.cfg.s.window_title_size, h - 4) else @min(S.cfg.s.font_size, h - 8), scale);
        _ = text.draw(&cv, px(12, scale), 0, ph, ti, size, col, active, px(mb.x - 20, scale));
        for ([_]Button{ .minimize, .maximize, .close }) |b| {
            const u = button(b, w, h);
            const r: gfx.Rect = .{ .x = px(u.x, scale), .y = px(u.y, scale), .w = px(u.w, scale), .h = px(u.h, scale) };
            const hot = v.hover == b;
            const rad = px(4, scale);
            if (b == .close and (active or hot)) {
                metal(&cv, r, rad, if (hot) th.alert_shine else th.alert, th.alert_shine, if (active) th.title_end else th.title_idle);
            } else if (hot) cv.round(r, rad, gfx.mix(if (active) th.title_end else th.title_idle, col, 60));
            const s = px(u.h - 8, scale);
            const ix = r.x + @divTrunc(r.w - s, 2);
            const iy = r.y + @divTrunc(r.h - s, 2);
            if (b == .close) {
                gfx.icon(&cv, .close, ix, iy, s, if (active or hot) th.accent_text else col);
            } else if (b == .maximize) {
                // One square, or two behind each other to go back.
                const t = @max(1.2, 1.5 * scale);
                const x0: f32 = @floatFromInt(ix + @divTrunc(s, 6));
                const y0: f32 = @floatFromInt(iy + @divTrunc(s, 6));
                const z: f32 = @floatFromInt(s - 2 * @divTrunc(s, 6));
                const k: f32 = if (v.place == .max) @round(z / 4) else 0;
                const top = y0 + k;
                const e = x0 + z - k;
                cv.line(x0, top, e, top, t, col);
                cv.line(e, top, e, y0 + z, t, col);
                cv.line(e, y0 + z, x0, y0 + z, t, col);
                cv.line(x0, y0 + z, x0, top, t, col);
                if (k > 0) {
                    cv.line(x0 + k, y0, x0 + z, y0, t, col);
                    cv.line(x0 + z, y0, x0 + z, y0 + z - k, t, col);
                }
            } else {
                const y: f32 = @floatFromInt(iy + @divTrunc(s * 3, 4));
                cv.line(@floatFromInt(ix + @divTrunc(s, 5)), y, @floatFromInt(ix + s - @divTrunc(s, 5)), y, @max(1.4, 1.7 * scale), col);
            }
        }
        corners.round(p.px, pw, ph, if (v.place == .free and v.border() <= 1) px(8, scale) else 0, .{ .bottom = false });
        p.show(v.bar);
        c.wlr_scene_buffer_set_dest_size(v.bar, w, h);
    }

    // Wayland events

    fn onCommit(v: *View, _: ?*anyopaque) void {
        const x = v.kind.xdg;
        if (x.base.*.initial_commit) {
            _ = c.wlr_xdg_toplevel_set_wm_capabilities(x, c.WLR_XDG_TOPLEVEL_WM_CAPABILITIES_MAXIMIZE | c.WLR_XDG_TOPLEVEL_WM_CAPABILITIES_FULLSCREEN | c.WLR_XDG_TOPLEVEL_WM_CAPABILITIES_MINIMIZE);
            if (v.deco) |d| _ = c.wlr_xdg_toplevel_decoration_v1_set_mode(d, c.WLR_XDG_TOPLEVEL_DECORATION_V1_MODE_SERVER_SIDE);
            if (S.cursorOutput()) |o| _ = c.wlr_xdg_toplevel_set_bounds(x, o.work.width, o.work.height - S.cfg.s.window_titlebar);
            _ = c.wlr_xdg_toplevel_set_size(x, 0, 0);
            return;
        }
        if (!v.mapped) return;
        const g = x.base.*.geometry;
        if (g.width == v.box.width and g.height == v.box.height) return;
        v.box.width = g.width;
        v.box.height = g.height;
        if (v.pin_right) |r| v.box.x = r - g.width;
        if (v.pin_bottom) |b| v.box.y = b - g.height;
        v.layoutFrame();
    }
    fn onMap(v: *View, _: ?*anyopaque) void {
        v.mapped = true;
        v.minimized = false;
        v.told_min = false;
        v.desk = S.desk;
        const o = S.cursorOutput();
        switch (v.kind) {
            .xdg => |x| {
                v.box.width = x.base.*.geometry.width;
                v.box.height = x.base.*.geometry.height;
            },
            .x11 => |x| {
                const t = if (v.loose()) S.tree.loose else S.tree.windows;
                c.wlr_scene_node_reparent(&v.tree.node, t);
                const ct: *c.wlr_scene_tree = c.wlr_scene_subsurface_tree_create(v.tree, x.surface) orelse return;
                v.content = ct;
                v.box = .{ .x = x.x, .y = x.y, .width = x.width, .height = x.height };
            },
        }
        if (v.loose()) {
            v.layoutFrame();
            v.refresh();
            c.wlr_scene_node_raise_to_top(&v.tree.node);
            // The picture that follows the mouse while something is dragged
            // must not hide from the drop what lies under it.
            if (c.wlr_xwayland_surface_has_window_type(v.kind.x11, c.WLR_XWAYLAND_NET_WM_WINDOW_TYPE_DND)) c.wlr_scene_node_for_each_buffer(&v.tree.node, unseen, null);
            if (c.wlr_xwayland_surface_override_redirect_wants_focus(v.kind.x11)) input.keyboardTo(v.surface());
            input.refreshPointer();
            return;
        }
        S.views.insert(gpa, 0, v) catch return;
        capture.tell(v);
        if (v.parent()) |p| {
            v.desk = p.desk;
            v.box.x = p.box.x + @divTrunc(p.box.width - v.box.width, 2);
            v.box.y = p.box.y + @divTrunc(p.box.height - v.box.height, 2);
        } else if (o) |out| v.firstPlace(out);
        v.keepOnScreen();
        v.saved = v.box;
        v.setBox(v.box);
        v.shrink();
        // Programs that remember a size also remember a full one. That is a
        // maximized window, with a smaller size to go back to.
        const full_size = v.fills();
        v.saved = v.smaller(v.saved);
        const want_max = full_size or switch (v.kind) {
            .xdg => |x| x.requested.maximized,
            .x11 => |x| x.maximized_vert and x.maximized_horz,
        };
        const want_full = switch (v.kind) {
            .xdg => |x| x.requested.fullscreen,
            .x11 => |x| x.fullscreen,
        };
        if (want_max) v.setPlace(.max);
        if (want_full) v.setFull(true);
        v.refresh();
        if (v.desk == S.desk) focus(v, true) else v.urgent = true;
        input.refreshPointer();
        ipc.changed();
    }
    /// Its place, with the size it was last asked to have. Programs follow
    /// later, and not always to the pixel.
    fn asked(v: *View) Box {
        var b = v.box;
        if (v.kind == .xdg and v.kind.xdg.scheduled.width > 0) {
            b.width = v.kind.xdg.scheduled.width;
            b.height = v.kind.xdg.scheduled.height;
        }
        return b;
    }
    /// Still where a smaller screen put it.
    fn untouched(v: *View) bool {
        return v.shrunk[1].width > 0 and std.meta.eql(v.shrunk[1], v.asked());
    }
    /// A screen that became smaller must not leave a window's far side, and
    /// the buttons on it, out of reach.
    fn shrink(v: *View) void {
        if (!v.mapped or v.loose()) return;
        const t = v.barH();
        // Not touched since: it goes back when there is room again, also to
        // a screen that was gone.
        const again = v.untouched();
        const from = if (again) v.shrunk[0] else v.asked();
        const back = if (again) screenOf(from) else null;
        const o = back orelse v.output() orelse return;
        var to = from;
        to.width = @min(from.width, o.work.width);
        to.height = @min(from.height, o.work.height - t);
        if (to.width < 100 or to.height < 60) return;
        if (to.width != from.width or to.height != from.height or (again and back == null)) {
            to.x = std.math.clamp(from.x, o.work.x, o.work.x + o.work.width - to.width);
            to.y = std.math.clamp(from.y, o.work.y + t, o.work.y + o.work.height - to.height);
        }
        if (std.meta.eql(to, v.asked())) return;
        v.setBox(to);
        v.shrunk = if (std.meta.eql(to, from)) std.mem.zeroes([2]S.Box) else .{ from, v.asked() };
    }
    /// New windows open in the middle, stepping down and right when that
    /// spot is taken. X11 programs that remember a place get it.
    fn firstPlace(v: *View, o: *Output) void {
        const t = v.barH();
        const wk = o.work;
        if (v.framed()) {
            v.box.width = @min(v.box.width, wk.width);
            v.box.height = @min(v.box.height, wk.height - t);
        }
        if (v.kind == .x11) {
            const x = v.kind.x11;
            const h: ?*c.xcb_size_hints_t = @ptrCast(x.size_hints);
            if (h) |s| if (s.flags & (c.XCB_ICCCM_SIZE_HINT_US_POSITION | c.XCB_ICCCM_SIZE_HINT_P_POSITION) != 0 and (x.x != 0 or x.y != 0)) return;
        }
        v.box.width = @min(v.box.width, wk.width);
        v.box.height = @min(v.box.height, wk.height - t);
        v.box.x = wk.x + @divTrunc(wk.width - v.box.width, 2);
        v.box.y = wk.y + t + @divTrunc(wk.height - t - v.box.height, 2);
        var tries: usize = 0;
        again: while (tries < 12) : (tries += 1) {
            for (S.views.items) |q| {
                if (q == v or !q.visible() or q.place != .free) continue;
                if (@abs(q.box.x - v.box.x) < 16 and @abs(q.box.y - v.box.y) < 16) {
                    v.box.x += 32;
                    v.box.y += 32;
                    continue :again;
                }
            }
            break;
        }
    }
    /// The title bar can always be reached.
    pub fn keepOnScreen(v: *View) void {
        const o = v.output() orelse return;
        const t = v.barH();
        const wk = o.work;
        v.box.x = std.math.clamp(v.box.x, wk.x + @min(0, wk.width - v.box.width), wk.x + @max(0, wk.width - v.box.width));
        v.box.y = @max(wk.y + t, @min(v.box.y, wk.y + wk.height - v.box.height));
    }
    fn onUnmap(v: *View, _: ?*anyopaque) void {
        v.mapped = false;
        v.drawn = .{};
        capture.gone(v);
        v.refresh();
        input.viewGone(v);
        if (v.kind == .x11) {
            if (v.content) |ct| c.wlr_scene_node_destroy(&ct.node);
            v.content = null;
        }
        for (S.views.items, 0..) |x, i| if (x == v) {
            _ = S.views.orderedRemove(i);
            break;
        };
        v.full = false;
        v.place = .free;
        if (S.focused == v) {
            S.focused = null;
            focusTop();
        } else if (v.loose()) if (S.focused) |f| input.keyboardTo(f.surface());
        input.refreshPointer();
        ipc.changed();
    }
    fn onDestroy(v: *View, _: ?*anyopaque) void {
        if (v.mapped) v.onUnmap(null);
        C.unhookAll(v);
        v.tree.node.data = null;
        c.wlr_scene_node_destroy(&v.tree.node);
        gpa.destroy(v);
    }
    fn onPopup(v: *View, d: ?*anyopaque) void {
        newPopup(@ptrCast(@alignCast(d)), v.content.?, null);
    }
    fn onMax(v: *View, _: ?*anyopaque) void {
        const on = switch (v.kind) {
            .xdg => |x| x.requested.maximized,
            .x11 => |x| x.maximized_vert and x.maximized_horz,
        };
        if (v.mapped) v.setPlace(if (on) .max else .free);
        if (v.kind == .xdg and v.kind.xdg.base.*.initialized) _ = c.wlr_xdg_surface_schedule_configure(v.kind.xdg.base);
    }
    fn onFull(v: *View, _: ?*anyopaque) void {
        const on = switch (v.kind) {
            .xdg => |x| x.requested.fullscreen,
            .x11 => |x| x.fullscreen,
        };
        if (v.mapped) v.setFull(on);
        if (v.kind == .xdg and v.kind.xdg.base.*.initialized) _ = c.wlr_xdg_surface_schedule_configure(v.kind.xdg.base);
    }
    fn onMin(v: *View, d: ?*anyopaque) void {
        switch (v.kind) {
            .xdg => |x| v.setMinimized(x.requested.minimized),
            .x11 => v.setMinimized(@as(*c.wlr_xwayland_minimize_event, @ptrCast(@alignCast(d))).minimize),
        }
    }
    fn onMove(v: *View, _: ?*anyopaque) void {
        input.startMove(v);
    }
    fn onResize(v: *View, d: ?*anyopaque) void {
        const e = switch (v.kind) {
            .xdg => @as(*c.wlr_xdg_toplevel_resize_event, @ptrCast(@alignCast(d))).edges,
            .x11 => @as(*c.wlr_xwayland_resize_event, @ptrCast(@alignCast(d))).edges,
        };
        input.startResize(v, e);
    }
    fn onTitle(v: *View, _: ?*anyopaque) void {
        v.redraw();
        if (!v.mapped) return;
        capture.tell(v);
        ipc.changed();
    }

    fn setDeco(v: *View, d: *c.wlr_xdg_toplevel_decoration_v1) void {
        v.deco = d;
        hook(v, "l_deco_mode", &d.events.request_mode, View.onDecoMode);
        hook(v, "l_deco_gone", &d.events.destroy, View.onDecoGone);
        v.onDecoMode(null);
    }
    fn onDecoMode(v: *View, _: ?*anyopaque) void {
        const d = v.deco orelse return;
        if (d.toplevel.*.base.*.initialized) _ = c.wlr_xdg_toplevel_decoration_v1_set_mode(d, c.WLR_XDG_TOPLEVEL_DECORATION_V1_MODE_SERVER_SIDE);
    }
    fn onDecoGone(v: *View, _: ?*anyopaque) void {
        C.unhook(&v.l_deco_mode);
        C.unhook(&v.l_deco_gone);
        v.deco = null;
        if (v.mapped) v.layoutFrame();
    }

    // X11 events

    fn onAssoc(v: *View, _: ?*anyopaque) void {
        const x = v.kind.x11;
        hook(v, "l_map", &x.surface.*.events.map, View.onMap);
        hook(v, "l_unmap", &x.surface.*.events.unmap, View.onUnmap);
    }
    fn onDissoc(v: *View, _: ?*anyopaque) void {
        if (v.mapped) v.onUnmap(null);
        C.unhook(&v.l_map);
        C.unhook(&v.l_unmap);
    }
    fn onConf(v: *View, d: ?*anyopaque) void {
        const e: *c.wlr_xwayland_surface_configure_event = @ptrCast(@alignCast(d));
        const b: Box = .{ .x = e.x, .y = e.y, .width = e.width, .height = e.height };
        if (!v.mapped or v.loose()) {
            c.wlr_xwayland_surface_configure(v.kind.x11, e.x, e.y, e.width, e.height);
            if (v.mapped) {
                v.box = b;
                v.layoutFrame();
            }
            return;
        }
        // Snapped windows keep their place; tell the program where it is.
        if (v.full or v.place != .free or input.dragging(v)) return v.setBox(v.box);
        v.box = b;
        v.keepOnScreen();
        v.setBox(v.box);
    }
    fn onGeom(v: *View, _: ?*anyopaque) void {
        if (!v.mapped or !v.loose()) return;
        const x = v.kind.x11;
        v.box = .{ .x = x.x, .y = x.y, .width = x.width, .height = x.height };
        v.layoutFrame();
    }
    fn onActive(v: *View, _: ?*anyopaque) void {
        if (v.loose() or !v.mapped) return;
        attention(v);
    }
    fn onHints(v: *View, _: ?*anyopaque) void {
        const h: *c.xcb_icccm_wm_hints_t = @ptrCast(v.kind.x11.hints orelse return);
        const on = c.xcb_icccm_wm_hints_get_urgency(h) != 0 and S.focused != v;
        if (on == v.urgent) return;
        v.urgent = on;
        ipc.changed();
    }
    fn onDecor(v: *View, _: ?*anyopaque) void {
        if (v.mapped) v.layoutFrame();
    }
};

fn unseen(b: [*c]c.wlr_scene_buffer, _: c_int, _: c_int, _: ?*anyopaque) callconv(.c) void {
    b.*.point_accepts_input = noInput;
}
fn noInput(_: [*c]c.wlr_scene_buffer, _: [*c]f64, _: [*c]f64) callconv(.c) bool {
    return false;
}
fn clamp16(v: i32) i16 {
    return @intCast(std.math.clamp(v, -32000, 32000));
}

// Focus and order

/// Fullscreen windows cover the panel, but only while they are in use.
fn restack(v: *View) void {
    const t = if (v.full and S.focused == v) S.tree.full else S.tree.windows;
    if (v.tree.node.parent != t) c.wlr_scene_node_reparent(&v.tree.node, t);
}

pub fn focus(v: *View, raise: bool) void {
    if (v.loose() or !v.mapped) return;
    if (v.desk != S.desk) showDesk(v.desk);
    if (v.minimized) {
        v.minimized = false;
        v.refresh();
    }
    const old = S.focused;
    S.focused = v;
    v.urgent = false;
    if (old) |o| if (o != v) {
        activate(o, false);
        restack(o);
        o.redraw();
    };
    if (raise) {
        for (S.views.items, 0..) |x, i| if (x == v) {
            _ = S.views.orderedRemove(i);
            S.views.insertAssumeCapacity(0, v);
            break;
        };
        restack(v);
        c.wlr_scene_node_raise_to_top(&v.tree.node);
        if (v.kind == .x11) c.wlr_xwayland_surface_restack(v.kind.x11, null, c.XCB_STACK_MODE_ABOVE);
        // Dialogs stay above the window they belong to.
        var i = S.views.items.len;
        while (i > 0) {
            i -= 1;
            const d = S.views.items[i];
            if (d != v and d.parent() == v) c.wlr_scene_node_raise_to_top(&d.tree.node);
        }
        raiseAbove();
    }
    activate(v, true);
    v.redraw();
    if (!input.layerHasKeyboard()) input.keyboardTo(v.surface());
    ipc.changed();
}
/// Windows that stay on top go back over the others, in the order they had.
fn raiseAbove() void {
    var i = S.views.items.len;
    while (i > 0) {
        i -= 1;
        const v = S.views.items[i];
        const p = v.parent();
        if (v.loose() or !(v.above or (p != null and p.?.above))) continue;
        c.wlr_scene_node_raise_to_top(&v.tree.node);
        if (v.kind == .x11) c.wlr_xwayland_surface_restack(v.kind.x11, null, c.XCB_STACK_MODE_ABOVE);
    }
}
/// The process that has this window; null when it can't be told for sure.
pub fn pidOf(v: *View) ?i32 {
    var pid: c.pid_t = 0;
    switch (v.kind) {
        .x11 => |x| pid = x.pid,
        .xdg => |x| {
            var u: c.uid_t = 0;
            var g: c.gid_t = 0;
            c.wl_client_get_credentials(c.wl_resource_get_client(x.base.*.resource), &pid, &u, &g);
        },
    }
    return if (pid > 1 and pid != std.c.getpid()) pid else null;
}
fn activate(v: *View, on: bool) void {
    switch (v.kind) {
        .xdg => |x| if (x.base.*.initialized) {
            _ = c.wlr_xdg_toplevel_set_activated(x, on);
        },
        .x11 => |x| c.wlr_xwayland_surface_activate(x, on),
    }
}
pub fn focusTop() void {
    for (S.views.items) |v| if (v.visible()) return focus(v, true);
    if (S.focused) |o| {
        S.focused = null;
        if (o.mapped) activate(o, false);
        o.redraw();
        restack(o);
    }
    if (!input.layerHasKeyboard()) input.keyboardTo(null);
    ipc.changed();
}
/// A window asks to be looked at: shown when it is here, marked when not.
pub fn attention(v: *View) void {
    if (v.desk == S.desk and !v.minimized) return focus(v, true);
    if (S.focused == v) return;
    v.urgent = true;
    ipc.changed();
}
pub fn showDesk(n: usize) void {
    if (n >= S.desks() or n == S.desk) return;
    S.desk = n;
    for (S.views.items) |v| v.refresh();
    focusTop();
    input.refreshPointer();
    ipc.changed();
}
pub fn byId(id: u32) ?*View {
    for (S.views.items) |v| if (v.id == id) return v;
    return null;
}

/// Puts windows back in place after screens or panels changed.
pub fn rearrange() void {
    for (S.views.items) |v| {
        if (v.full or v.place != .free) v.applyPlace() else v.shrink();
        v.redraw();
    }
}
/// The screen the title of a window at `b` is on.
fn screenOf(b: S.Box) ?*Output {
    const o: *c.wlr_output = c.wlr_output_layout_output_at(S.layout, @floatFromInt(b.x + @divTrunc(b.width, 2)), @floatFromInt(b.y + 1)) orelse return null;
    return @ptrCast(@alignCast(o.data));
}
/// Brings windows back from a screen that is gone or a desktop that no
/// longer exists.
pub fn rescue() void {
    if (S.outputs.items.len == 0) return;
    for (S.views.items) |v| {
        if (v.desk >= S.desks()) {
            v.desk = S.desks() - 1;
            v.refresh();
        }
        if (screenOf(v.box) != null) continue;
        const was = if (v.untouched()) v.shrunk[0] else v.box;
        const o = S.outputs.items[0];
        v.box.x = o.work.x + 40;
        v.box.y = o.work.y + 60;
        v.saved.x = v.box.x;
        v.saved.y = v.box.y;
        v.keepOnScreen();
        if (v.full or v.place != .free) v.applyPlace() else {
            v.setBox(v.box);
            v.shrunk = .{ was, v.asked() };
        }
    }
    if (S.desk >= S.desks()) showDesk(S.desks() - 1);
}
/// The theme, font or title height changed.
pub fn restyle() void {
    for (S.views.items) |v| {
        v.drawn = .{};
        if (v.full or v.place != .free) v.applyPlace() else v.layoutFrame();
        v.redraw();
    }
}

// Popups (menus of Wayland programs)

const Popup = struct {
    p: *c.wlr_xdg_popup,
    tree: *c.wlr_scene_tree,
    on: ?*Output,
    l_commit: c.wl_listener = std.mem.zeroes(c.wl_listener),
    l_destroy: c.wl_listener = std.mem.zeroes(c.wl_listener),
    l_popup: c.wl_listener = std.mem.zeroes(c.wl_listener),
    l_repos: c.wl_listener = std.mem.zeroes(c.wl_listener),

    fn fit(u: *Popup) void {
        // Keep it on the screen, measured from the window's surface.
        var x: c_int = 0;
        var y: c_int = 0;
        const own = S.ownerOf(&u.tree.node) orelse return;
        var o = u.on;
        switch (own.*) {
            .view => |v| {
                o = o orelse v.output();
                x = v.box.x;
                y = v.box.y;
                if (v.kind == .xdg) {
                    x -= v.kind.xdg.base.*.geometry.x;
                    y -= v.kind.xdg.base.*.geometry.y;
                }
            },
            .layer => |y_| _ = c.wlr_scene_node_coords(&y_.scene.tree.*.node, &x, &y),
        }
        var b = (o orelse return).full;
        b.x -= x;
        b.y -= y;
        c.wlr_xdg_popup_unconstrain_from_box(u.p, &b);
    }
    fn onCommit(u: *Popup, _: ?*anyopaque) void {
        if (u.p.base.*.initial_commit) u.fit();
    }
    fn onRepos(u: *Popup, _: ?*anyopaque) void {
        u.fit();
    }
    fn onPopup(u: *Popup, d: ?*anyopaque) void {
        newPopup(@ptrCast(@alignCast(d)), u.tree, u.on);
    }
    fn onDestroy(u: *Popup, _: ?*anyopaque) void {
        C.unhookAll(u);
        gpa.destroy(u);
        input.refreshPointer();
    }
};
pub fn newPopup(p: *c.wlr_xdg_popup, parent: *c.wlr_scene_tree, on: ?*Output) void {
    const u = gpa.create(Popup) catch return;
    u.* = .{ .p = p, .on = on, .tree = c.wlr_scene_xdg_surface_create(parent, p.base) orelse return };
    hook(u, "l_commit", &p.base.*.surface.*.events.commit, Popup.onCommit);
    hook(u, "l_destroy", &p.events.destroy, Popup.onDestroy);
    hook(u, "l_popup", &p.base.*.events.new_popup, Popup.onPopup);
    hook(u, "l_repos", &p.events.reposition, Popup.onRepos);
}

// Programs that ask for a frame the way older GTK does

const OldDeco = struct {
    d: *c.wlr_server_decoration,
    l_mode: c.wl_listener = std.mem.zeroes(c.wl_listener),
    l_destroy: c.wl_listener = std.mem.zeroes(c.wl_listener),
    fn onMode(u: *OldDeco, _: ?*anyopaque) void {
        for (S.views.items) |v| if (v.surface() == @as(?*c.wlr_surface, @ptrCast(u.d.surface))) v.layoutFrame();
    }
    fn onDestroy(u: *OldDeco, _: ?*anyopaque) void {
        C.unhookAll(u);
        for (old_decos.items, 0..) |x, i| if (x == u) {
            _ = old_decos.swapRemove(i);
            break;
        };
        gpa.destroy(u);
    }
};
var old_decos: std.ArrayList(*OldDeco) = .empty;
fn oldStyleFrame(s: *c.wlr_surface) bool {
    for (old_decos.items) |u| if (@as(?*c.wlr_surface, @ptrCast(u.d.surface)) == s) return u.d.mode == c.WLR_SERVER_DECORATION_MANAGER_MODE_SERVER;
    return false;
}

const zl = std.mem.zeroes(c.wl_listener);
/// wlroots insists that nobody listens any more when it is taken down.
pub fn letGo() void {
    C.unhookAll(&links);
}
var links = struct { top: c.wl_listener = zl, deco: c.wl_listener = zl, old: c.wl_listener = zl, x11: c.wl_listener = zl, ready: c.wl_listener = zl, activate: c.wl_listener = zl }{};

pub fn init() void {
    const sh: *c.wlr_xdg_shell = c.wlr_xdg_shell_create(S.display, 6);
    hook(&links, "top", &sh.events.new_toplevel, onTop);
    const dm: *c.wlr_xdg_decoration_manager_v1 = c.wlr_xdg_decoration_manager_v1_create(S.display);
    hook(&links, "deco", &dm.events.new_toplevel_decoration, onDeco);
    const om: *c.wlr_server_decoration_manager = c.wlr_server_decoration_manager_create(S.display);
    c.wlr_server_decoration_manager_set_default_mode(om, c.WLR_SERVER_DECORATION_MANAGER_MODE_SERVER);
    hook(&links, "old", &om.events.new_decoration, onOld);
    const act: *c.wlr_xdg_activation_v1 = c.wlr_xdg_activation_v1_create(S.display);
    hook(&links, "activate", &act.events.request_activate, onActivate);
}
fn onTop(_: *@TypeOf(links), d: ?*anyopaque) void {
    const x: *c.wlr_xdg_toplevel = @ptrCast(@alignCast(d));
    const v = View.create(.{ .xdg = x }) orelse return;
    v.content = c.wlr_scene_xdg_surface_create(v.tree, x.base);
    x.base.*.data = v;
    const sf: *c.wlr_surface = x.base.*.surface;
    hook(v, "l_commit", &sf.events.commit, View.onCommit);
    hook(v, "l_map", &sf.events.map, View.onMap);
    hook(v, "l_unmap", &sf.events.unmap, View.onUnmap);
    hook(v, "l_destroy", &x.events.destroy, View.onDestroy);
    hook(v, "l_popup", &x.base.*.events.new_popup, View.onPopup);
    hook(v, "l_max", &x.events.request_maximize, View.onMax);
    hook(v, "l_full", &x.events.request_fullscreen, View.onFull);
    hook(v, "l_min", &x.events.request_minimize, View.onMin);
    hook(v, "l_ping", &x.base.*.events.ping_timeout, View.onHung);
    hook(v, "l_move", &x.events.request_move, View.onMove);
    hook(v, "l_resize", &x.events.request_resize, View.onResize);
    hook(v, "l_title", &x.events.set_title, View.onTitle);
    hook(v, "l_app", &x.events.set_app_id, View.onTitle);
}
fn onDeco(_: *@TypeOf(links), d: ?*anyopaque) void {
    const e: *c.wlr_xdg_toplevel_decoration_v1 = @ptrCast(@alignCast(d));
    const v: *View = @ptrCast(@alignCast(e.toplevel.*.base.*.data orelse return));
    v.setDeco(e);
}
fn onOld(_: *@TypeOf(links), d: ?*anyopaque) void {
    const e: *c.wlr_server_decoration = @ptrCast(@alignCast(d));
    const u = gpa.create(OldDeco) catch return;
    u.* = .{ .d = e };
    old_decos.append(gpa, u) catch return;
    hook(u, "l_mode", &e.events.mode, OldDeco.onMode);
    hook(u, "l_destroy", &e.events.destroy, OldDeco.onDestroy);
}
fn onActivate(_: *@TypeOf(links), d: ?*anyopaque) void {
    const e: *c.wlr_xdg_activation_v1_request_activate_event = @ptrCast(@alignCast(d));
    for (S.views.items) |v| if (v.surface() == @as(?*c.wlr_surface, @ptrCast(e.surface))) return attention(v);
}

pub fn initX11(xw: *c.wlr_xwayland) void {
    hook(&links, "x11", &xw.events.new_surface, onX11);
    hook(&links, "ready", &xw.events.ready, onReady);
}
fn onReady(_: *@TypeOf(links), _: ?*anyopaque) void {
    c.wlr_xwayland_set_seat(S.xwayland.?, S.seat);
    input.x11Cursor();
}
fn onX11(_: *@TypeOf(links), d: ?*anyopaque) void {
    const x: *c.wlr_xwayland_surface = @ptrCast(@alignCast(d));
    const v = View.create(.{ .x11 = x }) orelse return;
    hook(v, "l_ping", &x.events.ping_timeout, View.onHung);
    hook(v, "l_assoc", &x.events.associate, View.onAssoc);
    hook(v, "l_dissoc", &x.events.dissociate, View.onDissoc);
    hook(v, "l_destroy", &x.events.destroy, View.onDestroy);
    hook(v, "l_conf", &x.events.request_configure, View.onConf);
    hook(v, "l_geom", &x.events.set_geometry, View.onGeom);
    hook(v, "l_max", &x.events.request_maximize, View.onMax);
    hook(v, "l_full", &x.events.request_fullscreen, View.onFull);
    hook(v, "l_min", &x.events.request_minimize, View.onMin);
    hook(v, "l_move", &x.events.request_move, View.onMove);
    hook(v, "l_resize", &x.events.request_resize, View.onResize);
    hook(v, "l_title", &x.events.set_title, View.onTitle);
    hook(v, "l_app", &x.events.set_class, View.onTitle);
    hook(v, "l_active", &x.events.request_activate, View.onActive);
    hook(v, "l_hints", &x.events.set_hints, View.onHints);
    hook(v, "l_decor", &x.events.set_decorations, View.onDecor);
}

var ping_atom: c.xcb_atom_t = 0;
/// Whether an X11 program says it answers when asked if it still works.
fn answers(x: *c.wlr_xwayland_surface) bool {
    if (ping_atom == 0) {
        const con = c.wlr_xwayland_get_xwm_connection(S.xwayland orelse return false) orelse return false;
        const name = "_NET_WM_PING";
        const r = c.xcb_intern_atom_reply(con, c.xcb_intern_atom(con, 1, name.len, name), null) orelse return false;
        defer std.c.free(r);
        ping_atom = r.*.atom;
        if (ping_atom == 0) return false;
    }
    if (x.protocols == null) return false;
    for (x.protocols[0..x.protocols_len]) |a| if (a == ping_atom) return true;
    return false;
}

/// A button face like brushed, painted metal: light from above, a bright
/// line near the top, darker below.
pub fn metal(cv: *gfx.Canvas, r: gfx.Rect, rad: i32, col: u32, shine: u32, behind: u32) void {
    _ = behind;
    const old = cv.clip;
    defer cv.clip = old;
    var y: i32 = 0;
    while (y < r.h) : (y += 1) {
        const t = @divTrunc(y * 256, @max(1, r.h));
        const tone = if (t < 110) gfx.mix(shine, col, @intCast(@min(256, @divTrunc(t * 5, 2)))) else gfx.mix(col, 0, @intCast(@divTrunc((t - 110) * 2, 5)));
        cv.clip = old.cut(.{ .x = r.x, .y = r.y + y, .w = r.w, .h = 1 });
        cv.round(r, rad, tone);
    }
}

pub fn resizeLimits(v: *View) struct { w: i32, h: i32, mw: i32, mh: i32 } {
    var w: i32 = min_w;
    var h: i32 = min_h;
    var mw: i32 = 1 << 15;
    var mh: i32 = 1 << 15;
    switch (v.kind) {
        .xdg => |x| {
            w = @max(w, x.current.min_width);
            h = @max(h, x.current.min_height);
            if (x.current.max_width > 0) mw = x.current.max_width;
            if (x.current.max_height > 0) mh = x.current.max_height;
        },
        .x11 => |x| if (@as(?*c.xcb_size_hints_t, @ptrCast(x.size_hints))) |s| {
            if (s.flags & c.XCB_ICCCM_SIZE_HINT_P_MIN_SIZE != 0) {
                w = @max(w, s.min_width);
                h = @max(h, s.min_height);
            }
            if (s.flags & c.XCB_ICCCM_SIZE_HINT_P_MAX_SIZE != 0) {
                if (s.max_width > 0) mw = s.max_width;
                if (s.max_height > 0) mh = s.max_height;
            }
        },
    }
    return .{ .w = w, .h = h, .mw = @max(mw, w), .mh = @max(mh, h) };
}
