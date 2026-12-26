//! Our side of Wayland: surfaces, their pictures, mouse and keyboard.
const std = @import("std");
const common = @import("common");
const gfx = common.gfx;
const posix = std.posix;
pub const gpa = std.heap.c_allocator;

pub const c = @cImport({
    @cDefine("_GNU_SOURCE", "1");
    @cInclude("time.h");
    @cInclude("locale.h");
    @cInclude("stdlib.h");
    @cInclude("wayland-client.h");
    // This header has an argument called "namespace", fine in C.
    @cInclude("wlr-layer-shell-unstable-v1-client-protocol.h");
    @cInclude("xdg-shell-client-protocol.h");
    @cInclude("xdg-decoration-unstable-v1-client-protocol.h");
    @cInclude("viewporter-client-protocol.h");
    @cInclude("fractional-scale-v1-client-protocol.h");
    @cInclude("cursor-shape-v1-client-protocol.h");
    @cInclude("wlr-screencopy-unstable-v1-client-protocol.h");
    @cInclude("wlr-data-control-unstable-v1-client-protocol.h");
    @cInclude("wlr-virtual-pointer-unstable-v1-client-protocol.h");
    @cInclude("virtual-keyboard-unstable-v1-client-protocol.h");
    @cInclude("xkbcommon/xkbcommon.h");
    @cInclude("xkbcommon/xkbcommon-keysyms.h");
    @cInclude("linux/input-event-codes.h");
});

pub var display: *c.wl_display = undefined;
pub var compositor: *c.wl_compositor = undefined;
pub var shm: *c.wl_shm = undefined;
pub var layer_shell: ?*c.zwlr_layer_shell_v1 = null;
pub var wm: ?*c.xdg_wm_base = null;
var deco: ?*c.zxdg_decoration_manager_v1 = null;
var viewporter: *c.wp_viewporter = undefined;
var fractional: ?*c.wp_fractional_scale_manager_v1 = null;
var shapes: ?*c.wp_cursor_shape_manager_v1 = null;
var shape_dev: ?*c.wp_cursor_shape_device_v1 = null;
pub var screencopy: ?*c.zwlr_screencopy_manager_v1 = null;
pub var data_control: ?*c.zwlr_data_control_manager_v1 = null;
pub var hand_mouse: ?*c.zwlr_virtual_pointer_manager_v1 = null;
pub var hand_keys: ?*c.zwp_virtual_keyboard_manager_v1 = null;
pub var seat: ?*c.wl_seat = null;
var pointer: ?*c.wl_pointer = null;
var keyboard: ?*c.wl_keyboard = null;

pub const Out = struct {
    wl: *c.wl_output,
    global: u32,
    name: []const u8 = "",
    w: i32 = 0,
    h: i32 = 0,
    ready: bool = false,
};
pub var outs: std.ArrayList(*Out) = .empty;
pub var surfs: std.ArrayList(*Surf) = .empty;
/// Called when a screen is ready or gone.
pub var on_screens: *const fn () void = undefined;

pub const Mods = struct { shift: bool = false, ctrl: bool = false, alt: bool = false };
pub const Key = struct { sym: u32, text: []const u8, mods: Mods };

/// What a surface does. Coordinates are logical pixels.
pub const Do = struct {
    draw: *const fn (*Surf, *Paint) void,
    /// Something added with `hit` was pressed: its id, argument and the button.
    act: ?*const fn (*Surf, u32, usize, u32) void = null,
    /// A slider was dragged, 0 to 1.
    slide: ?*const fn (*Surf, u32, usize, f32) void = null,
    motion: ?*const fn (*Surf, f32, f32) void = null,
    leave: ?*const fn (*Surf) void = null,
    press: ?*const fn (*Surf, u32, f32, f32) void = null,
    release: ?*const fn (*Surf, u32, f32, f32) void = null,
    wheel: ?*const fn (*Surf, f32) void = null,
    key: ?*const fn (*Surf, Key) void = null,
    /// The window manager closed it; the surface is freed right after.
    closed: ?*const fn (*Surf) void = null,
    resized: ?*const fn (*Surf) void = null,
    /// Its edges can be dragged to make it bigger or smaller.
    stretch: ?*const Stretch = null,
};
pub const Sides = struct {
    l: bool = false,
    r: bool = false,
    t: bool = false,
    b: bool = false,
    fn any(s: Sides) bool {
        return s.l or s.r or s.t or s.b;
    }
};
pub const Stretch = struct {
    sides: *const fn (*Surf) Sides,
    /// Smallest width and height, then largest.
    limits: *const fn (*Surf) [4]i32,
    /// The mouse button was let go: where it is now and how big.
    done: *const fn (*Surf, gfx.Rect) void,
    /// How far in from the edge it can be taken hold of.
    grip: f32 = 7,
};

pub const Options = struct {
    name: [:0]const u8,
    do: *const Do,
    layer: u32 = 2,
    w: i32 = 0,
    h: i32 = 0,
    anchor: u32 = 0,
    zone: i32 = 0,
    margin: [4]i32 = .{ 0, 0, 0, 0 },
    keys: u32 = 0,
    out: ?*Out = null,
    /// Has see-through parts.
    clear: bool = true,
    /// Clicks pass through.
    ghost: bool = false,
    /// Drawn rarely: its memory is given back once the screen has it.
    still: bool = false,
    /// One pixel stretched over the whole size.
    tiny: bool = false,
    ctx: ?*anyopaque = null,
    /// Shown this much bigger than it is drawn; 0 for what the user chose.
    /// Drawing and mouse positions never notice.
    zoom: f32 = 0,
};
/// What the user chose for surfaces of this name.
pub var zoom: *const fn ([]const u8) f32 = noZoom;
fn noZoom(_: []const u8) f32 {
    return 1;
}
pub fn times(v: i32, z: f32) i32 {
    return @intFromFloat(@round(@as(f32, @floatFromInt(v)) * z));
}
/// The user changed a size: whatever is open follows.
pub fn rezoom() void {
    for (surfs.items) |s| {
        if (s.dead or (s.layer == null and s.top == null)) continue;
        const z = zoom(s.o.name);
        if (z == s.o.zoom) continue;
        s.o.zoom = z;
        s.ask();
        // A window keeps its size; what is in it grows.
        if (s.top != null and s.ready) s.configured(s.rw, s.rh);
    }
}

pub const Hit = struct { r: gfx.Rect, id: u32, arg: usize = 0, slide: bool = false };

const Buf = struct {
    wl: *c.wl_buffer,
    px: []align(std.heap.page_size_min) u32,
    w: i32,
    h: i32,
    busy: bool = false,
    owner: ?*Surf,

    fn make(s: ?*Surf, w: i32, h: i32) ?*Buf {
        const size: usize = @intCast(w * h * 4);
        const fd = posix.memfd_create("den-room", std.os.linux.MFD.CLOEXEC) catch return null;
        defer posix.close(fd);
        posix.ftruncate(fd, size) catch return null;
        const m = posix.mmap(null, size, posix.PROT.READ | posix.PROT.WRITE, .{ .TYPE = .SHARED }, fd, 0) catch return null;
        const pool = c.wl_shm_create_pool(shm, fd, @intCast(size));
        defer c.wl_shm_pool_destroy(pool);
        const b = gpa.create(Buf) catch return null;
        b.* = .{ .wl = c.wl_shm_pool_create_buffer(pool, 0, w, h, w * 4, c.WL_SHM_FORMAT_ARGB8888) orelse return null, .px = @alignCast(std.mem.bytesAsSlice(u32, m)), .w = w, .h = h, .owner = s };
        _ = c.wl_buffer_add_listener(b.wl, &buf_listener, b);
        return b;
    }
    fn free(b: *Buf) void {
        c.wl_buffer_destroy(b.wl);
        posix.munmap(@alignCast(std.mem.sliceAsBytes(b.px)));
        gpa.destroy(b);
    }
    fn onRelease(d: ?*anyopaque, _: ?*c.wl_buffer) callconv(.c) void {
        const b: *Buf = @ptrCast(@alignCast(d));
        b.busy = false;
        const s = b.owner orelse return b.free();
        if (s.o.still or b.w != s.pw() or b.h != s.ph()) {
            for (&s.bufs) |*x| if (x.* == b) {
                x.* = null;
            };
            b.free();
        }
        if (s.dirty) s.paint();
    }
};
const buf_listener: c.wl_buffer_listener = .{ .release = Buf.onRelease };

pub const Surf = struct {
    o: Options,
    wl: *c.wl_surface,
    view: *c.wp_viewport,
    frac: ?*c.wp_fractional_scale_v1 = null,
    layer: ?*c.zwlr_layer_surface_v1 = null,
    xdg: ?*c.xdg_surface = null,
    top: ?*c.xdg_toplevel = null,
    bar: ?*c.zxdg_toplevel_decoration_v1 = null,
    w: i32,
    h: i32,
    /// The size on screen, which is w and h unless it is zoomed.
    rw: i32 = 0,
    rh: i32 = 0,
    /// In 120ths, as Wayland counts.
    scale: u32 = 120,
    bufs: [2]?*Buf = .{ null, null },
    ready: bool = false,
    dirty: bool = true,
    waiting: bool = false,
    dead: bool = false,
    /// What can be pressed, added while drawing.
    hits: std.ArrayList(Hit) = .empty,
    hot: ?Hit = null,
    sliding: ?Hit = null,
    /// Goes with the next picture, so place and size change together.
    next_margin: ?[4]i32 = null,

    pub fn hit(s: *Surf, r: gfx.Rect, id: u32, arg: usize) bool {
        s.hits.append(gpa, .{ .r = r, .id = id, .arg = arg }) catch {};
        return s.isHot(id, arg);
    }
    pub fn slider(s: *Surf, r: gfx.Rect, id: u32, arg: usize) void {
        s.hits.append(gpa, .{ .r = r, .id = id, .arg = arg, .slide = true }) catch {};
    }
    pub fn isHot(s: *Surf, id: u32, arg: usize) bool {
        const h = s.hot orelse return false;
        return h.id == id and h.arg == arg;
    }
    pub fn at(s: *Surf, x: f32, y: f32) ?Hit {
        var i = s.hits.items.len;
        while (i > 0) {
            i -= 1;
            if (s.hits.items[i].r.has(@intFromFloat(x), @intFromFloat(y))) return s.hits.items[i];
        }
        return null;
    }
    fn setHot(s: *Surf, h: ?Hit) void {
        const same = if (h) |a| (if (s.hot) |b| a.id == b.id and a.arg == b.arg else false) else s.hot == null;
        s.hot = h;
        if (!same) s.redraw();
    }
    fn slid(s: *Surf, h: Hit, x: f32) void {
        const f = s.o.do.slide orelse return;
        f(s, h.id, h.arg, std.math.clamp((x - @as(f32, @floatFromInt(h.r.x))) / @as(f32, @floatFromInt(@max(1, h.r.w))), 0, 1));
        s.redraw();
    }
    fn moved(s: *Surf, x: f32, y: f32) void {
        if (s.sliding) |h| return s.slid(h, x);
        if (pull) |*q| if (q.s == s) return q.motion(x, y);
        if (s.stretchy() != null and held == null) shape(shapeOf(sidesAt(s, x, y)));
        if (s.o.do.act != null) s.setHot(s.at(x, y));
        if (s.o.do.motion) |f| f(s, x, y);
    }
    fn pressed(s: *Surf, b: u32, x: f32, y: f32) void {
        if (b == c.BTN_LEFT and s.stretchy() != null) {
            const e = sidesAt(s, x, y);
            if (e.any()) return Pull.begin(s, e, x, y);
        }
        if (s.o.do.act) |f| if (s.at(x, y)) |h| {
            if (h.slide) {
                s.sliding = h;
                return s.slid(h, x);
            }
            return f(s, h.id, h.arg, b);
        };
        if (s.o.do.press) |f| f(s, b, x, y);
    }
    fn let(s: *Surf, b: u32, x: f32, y: f32) void {
        if (s.sliding != null) {
            s.sliding = null;
            return;
        }
        if (pull) |*q| if (q.s == s) return q.end();
        if (s.o.do.release) |f| f(s, b, x, y);
    }

    /// How its edges can be dragged, if at all. Pop-ups that open at a spot
    /// grow as a whole.
    fn stretchy(s: *Surf) ?*const Stretch {
        if (s.o.do.stretch) |x| return x;
        const corner = c.ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT;
        return if (s.layer != null and s.o.anchor == corner and zooms(s.o.name)) &whole else null;
    }
    pub fn create(o0: Options) ?*Surf {
        var o = o0;
        if (o.zoom == 0) o.zoom = zoom(o.name);
        const s = gpa.create(Surf) catch return null;
        const wl_s = c.wl_compositor_create_surface(compositor) orelse return null;
        s.* = .{ .o = o, .wl = wl_s, .view = c.wp_viewporter_get_viewport(viewporter, wl_s) orelse return null, .w = o.w, .h = o.h };
        c.wl_surface_set_user_data(wl_s, s);
        if (fractional) |f| {
            s.frac = c.wp_fractional_scale_manager_v1_get_fractional_scale(f, wl_s);
            if (s.frac) |x| _ = c.wp_fractional_scale_v1_add_listener(x, &frac_listener, s);
        }
        if (o.ghost) {
            const r = c.wl_compositor_create_region(compositor);
            c.wl_surface_set_input_region(wl_s, r);
            c.wl_region_destroy(r);
        }
        surfs.append(gpa, s) catch return null;
        return s;
    }
    pub fn layered(o0: Options) ?*Surf {
        const s = create(o0) orelse return null;
        const o = s.o;
        const l = c.zwlr_layer_shell_v1_get_layer_surface(layer_shell.?, s.wl, if (o.out) |x| x.wl else null, o.layer, o.name) orelse return null;
        s.layer = l;
        _ = c.zwlr_layer_surface_v1_add_listener(l, &layer_listener, s);
        c.zwlr_layer_surface_v1_set_size(l, @intCast(times(o.w, o.zoom)), @intCast(times(o.h, o.zoom)));
        c.zwlr_layer_surface_v1_set_anchor(l, o.anchor);
        c.zwlr_layer_surface_v1_set_exclusive_zone(l, o.zone);
        c.zwlr_layer_surface_v1_set_margin(l, o.margin[0], o.margin[1], o.margin[2], o.margin[3]);
        c.zwlr_layer_surface_v1_set_keyboard_interactivity(l, o.keys);
        c.wl_surface_commit(s.wl);
        return s;
    }
    pub fn window(o: Options, title: [:0]const u8, app: [:0]const u8) ?*Surf {
        const s = create(o) orelse return null;
        const x = c.xdg_wm_base_get_xdg_surface(wm orelse return null, s.wl) orelse return null;
        s.xdg = x;
        _ = c.xdg_surface_add_listener(x, &xdg_listener, s);
        const t = c.xdg_surface_get_toplevel(x) orelse return null;
        s.top = t;
        _ = c.xdg_toplevel_add_listener(t, &top_listener, s);
        c.xdg_toplevel_set_title(t, title);
        c.xdg_toplevel_set_app_id(t, app);
        c.xdg_toplevel_set_min_size(t, 480, 320);
        if (deco) |d| {
            const e = c.zxdg_decoration_manager_v1_get_toplevel_decoration(d, t);
            s.bar = e;
            c.zxdg_toplevel_decoration_v1_set_mode(e, c.ZXDG_TOPLEVEL_DECORATION_V1_MODE_SERVER_SIDE);
        }
        c.wl_surface_commit(s.wl);
        return s;
    }
    pub fn ctx(s: *Surf, comptime T: type) *T {
        return @ptrCast(@alignCast(s.o.ctx.?));
    }
    /// Closes it. The memory goes at the end of the round of events, so this
    /// is safe from inside the surface's own handlers.
    pub fn close(s: *Surf) void {
        if (s.dead) return;
        s.dead = true;
        any_dead = true;
        if (hover == s) hover = null;
        if (held == s) held = null;
        if (focus == s) focus = null;
        if (pull) |q| if (q.s == s) {
            pull = null;
        };
    }
    fn destroy(s: *Surf) void {
        for (s.bufs) |x| if (x) |b| {
            b.owner = null;
            if (!b.busy) b.free();
        };
        if (s.frac) |f| c.wp_fractional_scale_v1_destroy(f);
        c.wp_viewport_destroy(s.view);
        if (s.layer) |l| c.zwlr_layer_surface_v1_destroy(l);
        // Before the window it belongs to, or we are thrown out.
        if (s.bar) |e| c.zxdg_toplevel_decoration_v1_destroy(e);
        if (s.top) |t| c.xdg_toplevel_destroy(t);
        if (s.xdg) |x| c.xdg_surface_destroy(x);
        c.wl_surface_destroy(s.wl);
        s.hits.deinit(gpa);
        gpa.destroy(s);
    }
    pub fn resize(s: *Surf, w: i32, h: i32) void {
        if (s.o.w == w and s.o.h == h) return;
        s.o.w = w;
        s.o.h = h;
        s.ask();
    }
    fn ask(s: *Surf) void {
        if (s.layer) |l| {
            c.zwlr_layer_surface_v1_set_size(l, @intCast(times(s.o.w, s.o.zoom)), @intCast(times(s.o.h, s.o.zoom)));
            c.wl_surface_commit(s.wl);
        }
    }
    pub fn move(s: *Surf, margin: [4]i32) void {
        s.o.margin = margin;
        if (s.layer) |l| {
            c.zwlr_layer_surface_v1_set_margin(l, margin[0], margin[1], margin[2], margin[3]);
            c.wl_surface_commit(s.wl);
        }
    }
    fn px(s: *Surf, v: i32) i32 {
        return @intCast(@divTrunc(@as(i64, v) * s.scale + 60, 120));
    }
    fn pw(s: *Surf) i32 {
        return if (s.o.tiny) 1 else @max(1, s.px(s.rw));
    }
    fn ph(s: *Surf) i32 {
        return if (s.o.tiny) 1 else @max(1, s.px(s.rh));
    }
    pub fn redraw(s: *Surf) void {
        s.dirty = true;
        if (s.ready and !s.waiting and !s.dead) s.paint();
    }
    fn paint(s: *Surf) void {
        if (!s.ready or s.dead or s.w <= 0 or s.h <= 0 or s.waiting) return;
        const w = s.pw();
        const h = s.ph();
        const slot = for (&s.bufs) |*b| {
            if (b.*) |x| {
                if (x.busy) continue;
                if (x.w == w and x.h == h) break b;
                x.free();
                b.* = null;
            }
        } else for (&s.bufs) |*b| {
            if (b.* == null) break b;
        } else return; // Both in use: drawn when one comes back.
        if (slot.* == null) slot.* = Buf.make(s, w, h);
        const b = slot.* orelse return;
        s.dirty = false;
        var p: Paint = .{ .cv = gfx.Canvas.init(b.px, w, h), .s = @as(f32, @floatFromInt(s.scale)) / 120 * s.o.zoom, .w = s.w, .h = s.h };
        if (s.o.clear) {
            // Drawn on black and on white: the difference is how much shows
            // through, so every drawing call can be used on clear surfaces.
            @memset(b.px, 0);
            s.hits.clearRetainingCapacity();
            s.o.do.draw(s, &p);
            const white = gpa.alloc(u32, b.px.len) catch return;
            defer gpa.free(white);
            @memset(white, 0xffffff);
            p.cv = gfx.Canvas.init(white, w, h);
            s.hits.clearRetainingCapacity();
            s.o.do.draw(s, &p);
            for (b.px, white) |*d, l| {
                const g = (l >> 8 & 255) -| (d.* >> 8 & 255);
                const a = 255 - g;
                // Rounding must never leave a colour brighter than its cover.
                const r = @min(d.* >> 16 & 255, a);
                const gr = @min(d.* >> 8 & 255, a);
                const bl = @min(d.* & 255, a);
                d.* = a << 24 | r << 16 | gr << 8 | bl;
            }
        } else {
            s.hits.clearRetainingCapacity();
            s.o.do.draw(s, &p);
            for (b.px) |*d| d.* |= 0xff000000;
        }
        b.busy = true;
        c.wp_viewport_set_destination(s.view, s.rw, s.rh);
        c.wl_surface_attach(s.wl, b.wl, 0, 0);
        c.wl_surface_damage_buffer(s.wl, 0, 0, w, h);
        if (!s.o.still) {
            s.waiting = true;
            const cb = c.wl_surface_frame(s.wl);
            _ = c.wl_callback_add_listener(cb, &frame_listener, s.wl);
        }
        c.wl_surface_commit(s.wl);
    }
    fn configured(s: *Surf, w: i32, h: i32) void {
        const rw = if (w > 0) w else times(s.o.w, s.o.zoom);
        const rh = if (h > 0) h else times(s.o.h, s.o.zoom);
        const nw = times(rw, 1 / s.o.zoom);
        const nh = times(rh, 1 / s.o.zoom);
        const changed = nw != s.w or nh != s.h or rw != s.rw or rh != s.rh;
        s.rw = rw;
        s.rh = rh;
        s.w = nw;
        s.h = nh;
        const first = !s.ready;
        s.ready = true;
        if (s.next_margin) |m| {
            s.o.margin = m;
            if (s.layer) |l| c.zwlr_layer_surface_v1_set_margin(l, m[0], m[1], m[2], m[3]);
            s.next_margin = null;
        }
        if (changed or first) if (s.o.do.resized) |f| f(s);
        // A hidden surface gets no frame signal; a new size must draw anyway.
        if (changed) s.waiting = false;
        if (changed or first or s.dirty) {
            s.dirty = true;
            s.paint();
        } else c.wl_surface_commit(s.wl);
        if (pull) |*q| if (q.s == s and q.flying) q.sync();
    }
};

// Dragging edges

/// A screen's size in logical pixels.
pub var screen: *const fn (*Out) [2]i32 = undefined;
/// Whether the user can size surfaces of this name as a whole.
pub var zooms: *const fn ([]const u8) bool = never;
fn never(_: []const u8) bool {
    return false;
}
/// Told the new size in percent.
pub var zoomed: *const fn (*Surf) void = undefined;
const whole: Stretch = .{ .sides = allSides, .limits = noLimits, .done = wholeDone };
fn allSides(_: *Surf) Sides {
    return .{ .l = true, .r = true, .t = true, .b = true };
}
fn noLimits(_: *Surf) [4]i32 {
    return .{ 1, 1, 9999, 9999 };
}
fn wholeDone(s: *Surf, _: gfx.Rect) void {
    zoomed(s);
}

var pull: ?Pull = null;
/// One edge or corner being dragged. The next size is only asked for once the
/// last one is on screen: until then mouse positions count from the old place.
const Pull = struct {
    s: *Surf,
    e: Sides,
    from: [2]f32,
    first: gfx.Rect,
    cur: gfx.Rect,
    want: gfx.Rect,
    base: [2]i32,
    flying: bool = false,
    ending: bool = false,
    zoom: f32 = 0,

    fn begin(s: *Surf, e: Sides, x: f32, y: f32) void {
        const at_: gfx.Rect = if (s.o.anchor & c.ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM != 0)
            // Its bottom stays put; the distance from there is all that counts.
            .{ .x = 0, .y = -s.rh, .w = s.rw, .h = s.rh }
        else
            .{ .x = s.o.margin[3], .y = s.o.margin[0], .w = s.rw, .h = s.rh };
        pull = .{ .s = s, .e = e, .from = .{ x * s.o.zoom + f(at_.x), y * s.o.zoom + f(at_.y) }, .base = .{ s.w, s.h }, .first = at_, .cur = at_, .want = at_ };
    }
    fn f(v: i32) f32 {
        return @floatFromInt(v);
    }
    fn motion(q: *Pull, x: f32, y: f32) void {
        const dx: i32 = @intFromFloat(@round(x * q.s.o.zoom + f(q.cur.x) - q.from[0]));
        const dy: i32 = @intFromFloat(@round(y * q.s.o.zoom + f(q.cur.y) - q.from[1]));
        const st = q.s.stretchy() orelse return;
        const lim = st.limits(q.s);
        var r = q.first;
        if (q.e.l) r.w -= dx else if (q.e.r) r.w += dx;
        if (q.e.t) r.h -= dy else if (q.e.b) r.h += dy;
        if (q.e.l or q.e.r) r.w = std.math.clamp(r.w, lim[0], @max(lim[0], lim[2]));
        if (q.e.t or q.e.b) r.h = std.math.clamp(r.h, lim[1], @max(lim[1], lim[3]));
        if (q.e.l) r.x = @max(0, q.first.x + q.first.w - r.w);
        if (q.e.t) r.y = q.first.y + q.first.h - r.h;
        if (st == &whole) r = q.scaled(r);
        q.want = r;
        q.go();
    }
    /// The same shape, as big as the edge that was pulled furthest asks for.
    fn scaled(q: *Pull, r: gfx.Rect) gfx.Rect {
        const o = q.first;
        const kw = f(r.w) / f(q.base[0]);
        const kh = f(r.h) / f(q.base[1]);
        const k0 = f(o.w) / f(q.base[0]);
        var k = if (@abs(kw - k0) > @abs(kh - k0)) kw else kh;
        var sw: i32 = 9999;
        var sh: i32 = 9999;
        if (q.s.o.out) |out| {
            const z = screen(out);
            sw = z[0];
            sh = z[1];
            k = @min(k, @min(f(z[0] - 12) / f(q.base[0]), f(z[1] - 12) / f(q.base[1])));
        }
        k = std.math.clamp(@round(k * 50) / 50, 0.5, 3);
        var n: gfx.Rect = .{ .x = o.x, .y = o.y, .w = times(q.base[0], k), .h = times(q.base[1], k) };
        // Away from the edge that is pulled; without one, from the nearer
        // side of the screen.
        if (q.e.l or (!q.e.r and o.x + @divTrunc(o.w, 2) > @divTrunc(sw, 2))) n.x = o.x + o.w - n.w;
        if (q.e.t or (!q.e.b and o.y + @divTrunc(o.h, 2) > @divTrunc(sh, 2))) n.y = o.y + o.h - n.h;
        n.x = std.math.clamp(n.x, 0, @max(0, sw - n.w));
        n.y = std.math.clamp(n.y, 0, @max(0, sh - n.h));
        q.zoom = k;
        return n;
    }
    fn go(q: *Pull) void {
        if (q.flying or std.meta.eql(q.want, q.cur)) return;
        q.cur = q.want;
        q.flying = true;
        if (q.s.o.anchor & c.ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM == 0) q.s.next_margin = .{ q.cur.y, 0, 0, q.cur.x };
        if (q.zoom > 0) {
            q.s.o.zoom = q.zoom;
            return q.s.ask();
        }
        // A bar across the whole screen has no width of its own.
        q.s.resize(if (q.s.o.w == 0) 0 else q.cur.w, q.cur.h);
    }
    fn sync(q: *Pull) void {
        const cb = c.wl_display_sync(display);
        _ = c.wl_callback_add_listener(cb, &pull_listener, q.s.wl);
    }
    fn end(q: *Pull) void {
        q.ending = true;
        if (!q.flying) q.finish();
    }
    fn finish(q: *Pull) void {
        const s = q.s;
        const r = q.cur;
        pull = null;
        if (s.stretchy()) |x| x.done(s, r);
    }
};
const pull_listener: c.wl_callback_listener = .{ .done = onPulled };
fn onPulled(d: ?*anyopaque, cb: ?*c.wl_callback, _: u32) callconv(.c) void {
    c.wl_callback_destroy(cb);
    const q = if (pull) |*x| x else return;
    if (@as(?*anyopaque, q.s.wl) != d) return;
    q.flying = false;
    if (!std.meta.eql(q.want, q.cur)) q.go() else if (q.ending) q.finish();
}
fn sidesAt(s: *Surf, x: f32, y: f32) Sides {
    const st = s.stretchy() orelse return .{};
    const can = st.sides(s);
    const w: f32 = @floatFromInt(s.w);
    const h: f32 = @floatFromInt(s.h);
    const g = st.grip;
    var e: Sides = .{ .l = can.l and x < g, .r = can.r and x >= w - g, .t = can.t and y < g, .b = can.b and y >= h - g };
    // Near a corner, one edge takes the other along.
    const k = 2.5 * g;
    if (e.t or e.b) {
        e.l = e.l or (can.l and x < k);
        e.r = !e.l and (e.r or (can.r and x >= w - k));
    } else if (e.l or e.r) {
        e.t = can.t and y < k;
        e.b = !e.t and can.b and y >= h - k;
    }
    return e;
}
fn shapeOf(e: Sides) u32 {
    if ((e.l and e.t) or (e.r and e.b)) return c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_NWSE_RESIZE;
    if ((e.r and e.t) or (e.l and e.b)) return c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_NESW_RESIZE;
    if (e.l or e.r) return c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_EW_RESIZE;
    if (e.t or e.b) return c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_NS_RESIZE;
    return c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT;
}
var any_dead = false;
/// Frees closed surfaces. Called once per round of events.
pub fn sweep() void {
    if (!any_dead) return;
    any_dead = false;
    var i = surfs.items.len;
    while (i > 0) {
        i -= 1;
        const s = surfs.items[i];
        if (!s.dead) continue;
        _ = surfs.orderedRemove(i);
        s.destroy();
    }
}
fn find(p: ?*c.wl_surface) ?*Surf {
    if (p == null) return null;
    for (surfs.items) |s| if (s.wl == p and !s.dead) return s;
    return null;
}

/// Draws in logical pixels, whatever the screen's scale.
pub const Paint = struct {
    cv: gfx.Canvas,
    s: f32,
    w: i32,
    h: i32,

    pub fn n(p: *const Paint, v: anytype) i32 {
        const f: f32 = switch (@typeInfo(@TypeOf(v))) {
            .float, .comptime_float => v,
            else => @floatFromInt(v),
        };
        return @intFromFloat(@round(f * p.s));
    }
    pub fn r(p: *const Paint, b: gfx.Rect) gfx.Rect {
        const x = p.n(b.x);
        const y = p.n(b.y);
        return .{ .x = x, .y = y, .w = p.n(b.x + b.w) - x, .h = p.n(b.y + b.h) - y };
    }
    pub fn fill(p: *Paint, b: gfx.Rect, col: u32) void {
        p.cv.fill(p.r(b), col);
    }
    pub fn shade(p: *Paint, b: gfx.Rect, col: u32, a: u32) void {
        p.cv.shade(p.r(b), col, a);
    }
    pub fn round(p: *Paint, b: gfx.Rect, rad: i32, col: u32) void {
        p.cv.round(p.r(b), p.n(rad), col);
    }
    pub fn icon(p: *Paint, i: gfx.Icon, x: i32, y: i32, size: i32, col: u32) void {
        gfx.icon(&p.cv, i, p.n(x), p.n(y), p.n(size), col);
    }
    pub fn line(p: *Paint, x0: f32, y0: f32, x1: f32, y1: f32, w: f32, col: u32) void {
        p.cv.line(x0 * p.s, y0 * p.s, x1 * p.s, y1 * p.s, w * p.s, col);
    }
    /// Text in a box, vertically centered. Returns its width.
    pub fn text(p: *Paint, b: gfx.Rect, s: []const u8, size: i32, col: u32, how: struct { bold: bool = false, center: bool = false, right: bool = false }) i32 {
        const q = p.r(b);
        const sz = p.n(size);
        var x = q.x;
        if (how.center or how.right) {
            const w = @min(common.text.width(s, sz, how.bold), q.w);
            x += if (how.center) @divTrunc(q.w - w, 2) else q.w - w;
        }
        const used = common.text.draw(&p.cv, x, q.y, q.h, s, sz, col, how.bold, q.x + q.w - x);
        return @intFromFloat(@as(f32, @floatFromInt(used)) / p.s);
    }
    pub fn width(p: *const Paint, s: []const u8, size: i32, bold: bool) i32 {
        return @intFromFloat(@ceil(@as(f32, @floatFromInt(common.text.width(s, p.n(size), bold))) / p.s));
    }
};

const layer_listener: c.zwlr_layer_surface_v1_listener = .{ .configure = onLayerConfigure, .closed = onLayerClosed };
fn onLayerConfigure(d: ?*anyopaque, l: ?*c.zwlr_layer_surface_v1, serial: u32, w: u32, h: u32) callconv(.c) void {
    const s: *Surf = @ptrCast(@alignCast(d));
    c.zwlr_layer_surface_v1_ack_configure(l, serial);
    s.configured(@intCast(w), @intCast(h));
}
fn onLayerClosed(d: ?*anyopaque, _: ?*c.zwlr_layer_surface_v1) callconv(.c) void {
    const s: *Surf = @ptrCast(@alignCast(d));
    if (s.dead) return;
    if (s.o.do.closed) |f| f(s);
    s.close();
}
const xdg_listener: c.xdg_surface_listener = .{ .configure = onXdgConfigure };
var top_w: i32 = 0;
var top_h: i32 = 0;
fn onXdgConfigure(d: ?*anyopaque, x: ?*c.xdg_surface, serial: u32) callconv(.c) void {
    const s: *Surf = @ptrCast(@alignCast(d));
    c.xdg_surface_ack_configure(x, serial);
    s.configured(if (top_w > 0) top_w else s.rw, if (top_h > 0) top_h else s.rh);
}
const top_listener: c.xdg_toplevel_listener = .{ .configure = onTopConfigure, .close = onTopClose, .configure_bounds = onBounds, .wm_capabilities = onCaps };
fn onTopConfigure(_: ?*anyopaque, _: ?*c.xdg_toplevel, w: i32, h: i32, _: ?*c.wl_array) callconv(.c) void {
    top_w = w;
    top_h = h;
}
fn onTopClose(d: ?*anyopaque, _: ?*c.xdg_toplevel) callconv(.c) void {
    const s: *Surf = @ptrCast(@alignCast(d));
    if (s.o.do.closed) |f| f(s);
    s.close();
}
fn onBounds(_: ?*anyopaque, _: ?*c.xdg_toplevel, _: i32, _: i32) callconv(.c) void {}
fn onCaps(_: ?*anyopaque, _: ?*c.xdg_toplevel, _: ?*c.wl_array) callconv(.c) void {}
const wm_listener: c.xdg_wm_base_listener = .{ .ping = onPing };
fn onPing(_: ?*anyopaque, w: ?*c.xdg_wm_base, serial: u32) callconv(.c) void {
    c.xdg_wm_base_pong(w, serial);
}
const frac_listener: c.wp_fractional_scale_v1_listener = .{ .preferred_scale = onScale };
fn onScale(d: ?*anyopaque, _: ?*c.wp_fractional_scale_v1, v: u32) callconv(.c) void {
    const s: *Surf = @ptrCast(@alignCast(d));
    if (s.scale == v or v == 0) return;
    s.scale = v;
    s.waiting = false;
    s.redraw();
}
const frame_listener: c.wl_callback_listener = .{ .done = onFrame };
fn onFrame(d: ?*anyopaque, cb: ?*c.wl_callback, _: u32) callconv(.c) void {
    c.wl_callback_destroy(cb);
    const s = find(@ptrCast(d)) orelse return;
    s.waiting = false;
    if (s.dirty) s.paint();
}

// Mouse

pub var hover: ?*Surf = null;
/// Keeps getting the mouse while a button is down.
var held: ?*Surf = null;
pub var focus: ?*Surf = null;
pub var mouse_x: f32 = 0;
pub var mouse_y: f32 = 0;
var enter_serial: u32 = 0;
pub var last_serial: u32 = 0;
const ptr_listener: c.wl_pointer_listener = .{ .enter = onEnter, .leave = onLeave, .motion = onMotion, .button = onButton, .axis = onAxis, .frame = pFrame, .axis_source = pU, .axis_stop = pUU, .axis_discrete = pUI, .axis_value120 = pUI, .axis_relative_direction = pUU };
fn pFrame(_: ?*anyopaque, _: ?*c.wl_pointer) callconv(.c) void {}
fn pU(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32) callconv(.c) void {}
fn pUU(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32, _: u32) callconv(.c) void {}
fn pUI(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32, _: i32) callconv(.c) void {}
fn onEnter(_: ?*anyopaque, _: ?*c.wl_pointer, serial: u32, sf: ?*c.wl_surface, x: c.wl_fixed_t, y: c.wl_fixed_t) callconv(.c) void {
    enter_serial = serial;
    shaped = 0;
    shape(c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT);
    hover = find(sf);
    onMotion(null, null, 0, x, y);
}
var shaped: u32 = 0;
pub fn shape(v: u32) void {
    if (shaped == v) return;
    shaped = v;
    if (shape_dev) |d| c.wp_cursor_shape_device_v1_set_shape(d, enter_serial, v);
}
fn onLeave(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32, sf: ?*c.wl_surface) callconv(.c) void {
    const s = find(sf) orelse return;
    if (hover == s) hover = null;
    if (held == s) held = null;
    if (pull) |*q| if (q.s == s) q.end();
    s.setHot(null);
    if (s.o.do.leave) |f| f(s);
}
fn onMotion(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32, x: c.wl_fixed_t, y: c.wl_fixed_t) callconv(.c) void {
    const s = held orelse hover orelse return;
    mouse_x = @as(f32, @floatCast(c.wl_fixed_to_double(x))) / s.o.zoom;
    mouse_y = @as(f32, @floatCast(c.wl_fixed_to_double(y))) / s.o.zoom;
    s.moved(mouse_x, mouse_y);
}
var press_serial: u32 = 0;
fn onButton(_: ?*anyopaque, _: ?*c.wl_pointer, serial: u32, _: u32, b: u32, st: u32) callconv(.c) void {
    last_serial = serial;
    const s = held orelse hover orelse return;
    if (st == c.WL_POINTER_BUTTON_STATE_PRESSED) {
        held = s;
        press_serial = serial;
        s.pressed(b, mouse_x, mouse_y);
    } else {
        held = null;
        s.let(b, mouse_x, mouse_y);
    }
}
fn onAxis(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32, axis: u32, v: c.wl_fixed_t) callconv(.c) void {
    if (axis != c.WL_POINTER_AXIS_VERTICAL_SCROLL) return;
    const s = hover orelse return;
    if (s.o.do.wheel) |f| f(s, @floatCast(c.wl_fixed_to_double(v)));
}

// Dragging files out

var data_devices: ?*c.wl_data_device_manager = null;
var data_dev: ?*c.wl_data_device = null;
var carried: []const u8 = "";
const drag_forms = [_][:0]const u8{ "text/uri-list", "text/plain;charset=utf-8", "text/plain" };
const drag_l: c.wl_data_source_listener = .{ .target = onTarget, .send = onDragSend, .cancelled = onDragOver, .dnd_drop_performed = onDropped, .dnd_finished = onDragOver, .action = onDragAction };
fn onTarget(_: ?*anyopaque, _: ?*c.wl_data_source, _: [*c]const u8) callconv(.c) void {}
fn onDropped(_: ?*anyopaque, _: ?*c.wl_data_source) callconv(.c) void {}
fn onDragAction(_: ?*anyopaque, _: ?*c.wl_data_source, _: u32) callconv(.c) void {}
fn onDragOver(_: ?*anyopaque, s: ?*c.wl_data_source) callconv(.c) void {
    c.wl_data_source_destroy(s);
}
fn onDragSend(_: ?*anyopaque, _: ?*c.wl_data_source, _: [*c]const u8, fd: i32) callconv(.c) void {
    defer posix.close(fd);
    // A list of names fits a pipe, so this never waits for the reader.
    _ = posix.write(fd, carried[0..@min(carried.len, 60000)]) catch 0;
}
/// Lets go of the pressed surface and hands the list of files to whatever
/// the mouse is over from now on.
pub fn dragFiles(uris: []const u8) bool {
    const s = held orelse return false;
    const m = data_devices orelse return false;
    if (data_dev == null) data_dev = c.wl_data_device_manager_get_data_device(m, seat orelse return false);
    const src = c.wl_data_device_manager_create_data_source(m) orelse return false;
    if (carried.len > 0) gpa.free(carried);
    carried = gpa.dupe(u8, uris) catch "";
    _ = c.wl_data_source_add_listener(src, &drag_l, null);
    for (drag_forms) |f| c.wl_data_source_offer(src, f);
    if (c.wl_data_device_manager_get_version(m) >= 3) c.wl_data_source_set_actions(src, c.WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY | c.WL_DATA_DEVICE_MANAGER_DND_ACTION_MOVE);
    c.wl_data_device_start_drag(data_dev, src, s.wl, null, press_serial);
    held = null;
    return true;
}

// Keyboard

var xkb: ?*c.xkb_context = null;
/// The keys as the window manager has them, and how often they changed.
pub var keymaps: u32 = 0;
pub var keymap: ?*c.xkb_keymap = null;
var kstate: ?*c.xkb_state = null;
var rate: i32 = 30;
var delay: i32 = 350;
var rep_code: u32 = 0;
/// When the held key repeats next, in milliseconds; 0 for never.
pub var repeat_at: i64 = 0;
const kbd_listener: c.wl_keyboard_listener = .{ .keymap = onKeymap, .enter = onKeyEnter, .leave = onKeyLeave, .key = onKey, .modifiers = onMods, .repeat_info = onRepeat };
fn onKeymap(_: ?*anyopaque, _: ?*c.wl_keyboard, _: u32, fd: i32, size: u32) callconv(.c) void {
    defer posix.close(fd);
    const m = posix.mmap(null, size, posix.PROT.READ, .{ .TYPE = .PRIVATE }, fd, 0) catch return;
    defer posix.munmap(m);
    if (xkb == null) xkb = c.xkb_context_new(c.XKB_CONTEXT_NO_FLAGS);
    const k = c.xkb_keymap_new_from_buffer(xkb, m.ptr, size - 1, c.XKB_KEYMAP_FORMAT_TEXT_V1, c.XKB_KEYMAP_COMPILE_NO_FLAGS) orelse return;
    if (keymap) |o| c.xkb_keymap_unref(o);
    if (kstate) |o| c.xkb_state_unref(o);
    keymap = k;
    keymaps +%= 1;
    kstate = c.xkb_state_new(k);
}
fn onKeyEnter(_: ?*anyopaque, _: ?*c.wl_keyboard, serial: u32, sf: ?*c.wl_surface, _: ?*c.wl_array) callconv(.c) void {
    last_serial = serial;
    focus = find(sf);
}
fn onKeyLeave(_: ?*anyopaque, _: ?*c.wl_keyboard, _: u32, _: ?*c.wl_surface) callconv(.c) void {
    focus = null;
    repeat_at = 0;
}
fn onKey(_: ?*anyopaque, _: ?*c.wl_keyboard, serial: u32, _: u32, code: u32, st: u32) callconv(.c) void {
    last_serial = serial;
    if (st != c.WL_KEYBOARD_KEY_STATE_PRESSED) {
        if (code == rep_code) repeat_at = 0;
        return;
    }
    send(code);
    if (keymap != null and c.xkb_keymap_key_repeats(keymap, code + 8) != 0 and rate > 0) {
        rep_code = code;
        repeat_at = std.time.milliTimestamp() + delay;
    }
}
pub fn repeat() void {
    if (repeat_at == 0 or std.time.milliTimestamp() < repeat_at) return;
    repeat_at = std.time.milliTimestamp() + @max(1, @divTrunc(1000, @max(1, rate)));
    send(rep_code);
}
/// Which of these are held down, as far as we were told.
pub fn modsNow() Mods {
    const st = kstate orelse return .{};
    const on = struct {
        fn on(x: *c.xkb_state, name: [*:0]const u8) bool {
            return c.xkb_state_mod_name_is_active(x, name, c.XKB_STATE_MODS_EFFECTIVE) > 0;
        }
    }.on;
    return .{ .shift = on(st, c.XKB_MOD_NAME_SHIFT), .ctrl = on(st, c.XKB_MOD_NAME_CTRL), .alt = on(st, c.XKB_MOD_NAME_ALT) };
}
fn send(code: u32) void {
    const st = kstate orelse return;
    const s = focus orelse return;
    const f = s.o.do.key orelse return;
    var b: [16]u8 = undefined;
    const n = c.xkb_state_key_get_utf8(st, code + 8, &b, b.len);
    const mods = modsNow();
    var t: []const u8 = b[0..@intCast(std.math.clamp(n, 0, 15))];
    if (t.len > 0 and (t[0] < 32 or t[0] == 127)) t = "";
    f(s, .{ .sym = c.xkb_state_key_get_one_sym(st, code + 8), .text = t, .mods = mods });
}
fn onMods(_: ?*anyopaque, _: ?*c.wl_keyboard, _: u32, dep: u32, lat: u32, lock: u32, grp: u32) callconv(.c) void {
    if (kstate) |k| _ = c.xkb_state_update_mask(k, dep, lat, lock, 0, 0, grp);
}
fn onRepeat(_: ?*anyopaque, _: ?*c.wl_keyboard, r: i32, d: i32) callconv(.c) void {
    rate = r;
    delay = d;
}

const seat_listener: c.wl_seat_listener = .{ .capabilities = onCaps2, .name = onSeatName };
fn onSeatName(_: ?*anyopaque, _: ?*c.wl_seat, _: [*c]const u8) callconv(.c) void {}
fn onCaps2(_: ?*anyopaque, s: ?*c.wl_seat, caps: u32) callconv(.c) void {
    if (caps & c.WL_SEAT_CAPABILITY_POINTER != 0 and pointer == null) {
        pointer = c.wl_seat_get_pointer(s);
        _ = c.wl_pointer_add_listener(pointer, &ptr_listener, null);
        if (shapes) |m| shape_dev = c.wp_cursor_shape_manager_v1_get_pointer(m, pointer);
    }
    if (caps & c.WL_SEAT_CAPABILITY_KEYBOARD != 0 and keyboard == null) {
        keyboard = c.wl_seat_get_keyboard(s);
        _ = c.wl_keyboard_add_listener(keyboard, &kbd_listener, null);
    }
}

const out_listener: c.wl_output_listener = .{ .geometry = oGeom, .mode = oMode, .done = oDone, .scale = oScale, .name = oName, .description = oDesc };
fn oGeom(_: ?*anyopaque, _: ?*c.wl_output, _: i32, _: i32, _: i32, _: i32, _: i32, _: [*c]const u8, _: [*c]const u8, _: i32) callconv(.c) void {}
fn oMode(d: ?*anyopaque, _: ?*c.wl_output, _: u32, w: i32, h: i32, _: i32) callconv(.c) void {
    const o: *Out = @ptrCast(@alignCast(d));
    o.w = w;
    o.h = h;
}
fn oDone(d: ?*anyopaque, _: ?*c.wl_output) callconv(.c) void {
    const o: *Out = @ptrCast(@alignCast(d));
    if (o.ready) return;
    o.ready = true;
    if (started) on_screens();
}
fn oScale(_: ?*anyopaque, _: ?*c.wl_output, _: i32) callconv(.c) void {}
fn oName(d: ?*anyopaque, _: ?*c.wl_output, n: [*c]const u8) callconv(.c) void {
    const o: *Out = @ptrCast(@alignCast(d));
    if (o.name.len == 0) o.name = gpa.dupe(u8, std.mem.span(n)) catch "";
}
fn oDesc(_: ?*anyopaque, _: ?*c.wl_output, _: [*c]const u8) callconv(.c) void {}

const reg_listener: c.wl_registry_listener = .{ .global = onGlobal, .global_remove = onGone };
fn onGlobal(_: ?*anyopaque, r: ?*c.wl_registry, id: u32, iface: [*c]const u8, ver: u32) callconv(.c) void {
    const n = std.mem.span(iface);
    const eq = std.mem.eql;
    const bind = struct {
        fn f(comptime T: type, rr: ?*c.wl_registry, i: u32, w: *const c.wl_interface, v: u32) *T {
            return @ptrCast(c.wl_registry_bind(rr, i, w, v).?);
        }
    }.f;
    if (eq(u8, n, "wl_compositor")) compositor = bind(c.wl_compositor, r, id, &c.wl_compositor_interface, @min(ver, 5)) else if (eq(u8, n, "wl_shm")) shm = bind(c.wl_shm, r, id, &c.wl_shm_interface, 1) else if (eq(u8, n, "zwlr_layer_shell_v1")) layer_shell = bind(c.zwlr_layer_shell_v1, r, id, &c.zwlr_layer_shell_v1_interface, @min(ver, 4)) else if (eq(u8, n, "xdg_wm_base")) {
        wm = bind(c.xdg_wm_base, r, id, &c.xdg_wm_base_interface, @min(ver, 5));
        _ = c.xdg_wm_base_add_listener(wm, &wm_listener, null);
    } else if (eq(u8, n, "zxdg_decoration_manager_v1")) deco = bind(c.zxdg_decoration_manager_v1, r, id, &c.zxdg_decoration_manager_v1_interface, 1) else if (eq(u8, n, "wp_viewporter")) viewporter = bind(c.wp_viewporter, r, id, &c.wp_viewporter_interface, 1) else if (eq(u8, n, "wp_fractional_scale_manager_v1")) fractional = bind(c.wp_fractional_scale_manager_v1, r, id, &c.wp_fractional_scale_manager_v1_interface, 1) else if (eq(u8, n, "wp_cursor_shape_manager_v1")) shapes = bind(c.wp_cursor_shape_manager_v1, r, id, &c.wp_cursor_shape_manager_v1_interface, 1) else if (eq(u8, n, "zwlr_screencopy_manager_v1")) screencopy = bind(c.zwlr_screencopy_manager_v1, r, id, &c.zwlr_screencopy_manager_v1_interface, @min(ver, 1)) else if (eq(u8, n, "zwlr_data_control_manager_v1")) data_control = bind(c.zwlr_data_control_manager_v1, r, id, &c.zwlr_data_control_manager_v1_interface, 1) else if (eq(u8, n, "zwlr_virtual_pointer_manager_v1")) hand_mouse = bind(c.zwlr_virtual_pointer_manager_v1, r, id, &c.zwlr_virtual_pointer_manager_v1_interface, 1) else if (eq(u8, n, "zwp_virtual_keyboard_manager_v1")) hand_keys = bind(c.zwp_virtual_keyboard_manager_v1, r, id, &c.zwp_virtual_keyboard_manager_v1_interface, 1) else if (eq(u8, n, "wl_data_device_manager")) data_devices = bind(c.wl_data_device_manager, r, id, &c.wl_data_device_manager_interface, @min(ver, 3)) else if (eq(u8, n, "wl_seat") and seat == null) {
        seat = bind(c.wl_seat, r, id, &c.wl_seat_interface, @min(ver, 7));
    } else if (eq(u8, n, "wl_output")) {
        const o = gpa.create(Out) catch return;
        o.* = .{ .wl = bind(c.wl_output, r, id, &c.wl_output_interface, @min(ver, 4)), .global = id };
        _ = c.wl_output_add_listener(o.wl, &out_listener, o);
        outs.append(gpa, o) catch {};
    }
}
fn onGone(_: ?*anyopaque, _: ?*c.wl_registry, id: u32) callconv(.c) void {
    for (outs.items, 0..) |o, i| if (o.global == id) {
        for (surfs.items) |s| if (s.o.out == o and !s.dead) {
            if (s.o.do.closed) |f| f(s);
            s.close();
        };
        sweep();
        _ = outs.orderedRemove(i);
        c.wl_output_destroy(o.wl);
        gpa.free(o.name);
        gpa.destroy(o);
        on_screens();
        return;
    };
}
var started = false;
pub fn connect(screens: *const fn () void) !void {
    on_screens = screens;
    display = c.wl_display_connect(null) orelse return error.NoDisplay;
    const r = c.wl_display_get_registry(display);
    _ = c.wl_registry_add_listener(r, &reg_listener, null);
    if (c.wl_display_roundtrip(display) < 0) return error.NoDisplay;
    if (seat) |s| _ = c.wl_seat_add_listener(s, &seat_listener, null);
    if (c.wl_display_roundtrip(display) < 0) return error.NoDisplay;
    started = true;
}
