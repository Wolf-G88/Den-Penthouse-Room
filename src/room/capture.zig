//! Live pictures of single windows, for programs that show each window on its
//! own, such as one for a VR headset. Programs find the windows through
//! ext-foreign-toplevel-list and ask for one through ext-image-capture-source;
//! ext-image-copy-capture hands out the frames.
//!
//! A picture shows the inside of a window, without our frame, and the menus
//! that are open on it. It is drawn from the window itself and not from the
//! screen, so it doesn't matter what covers the window or where it is.
const std = @import("std");
const C = @import("c.zig");
const c = C.c;
const S = @import("server.zig");
const conf = @import("common").conf;
const View = @import("view.zig").View;
const view = @import("view.zig");
const ipc = @import("ipc.zig");
const gpa = S.gpa;
const eql = std.mem.eql;

/// How often windows are looked at for something new, in milliseconds.
const pace = 8;
/// The same while no picture is being taken, only to clear up.
const rest = 500;

/// One window, for one program that asked for it.
const Source = struct {
    base: c.wlr_ext_image_capture_source_v1,
    view: *View,
    who: Program,
    /// Pictures being taken of it.
    running: usize = 0,
    allowed: bool = false,
    /// To be cleared away once nothing is using it any more.
    dead: bool = false,
    chain: ?*c.wlr_swapchain = null,
    /// The newest picture, and whether it still has to be drawn.
    buf: ?*c.wlr_buffer = null,
    stale: bool = true,
    /// What the window looked like when it was last passed on.
    seen: u64 = 0,
    /// A program waits for a picture, changed or not.
    wanted: bool = true,

    fn of(b: [*c]c.wlr_ext_image_capture_source_v1) *Source {
        return @alignCast(@fieldParentPtr("base", @as(*c.wlr_ext_image_capture_source_v1, @ptrCast(b))));
    }
    fn live(s: *const Source) bool {
        return s.running > 0 and s.allowed and !s.dead;
    }
    fn scale(s: *Source) f32 {
        return if (s.view.output()) |o| o.out.scale else 1;
    }
    /// Gives the picture the window's size, in real pixels.
    fn fit(s: *Source) bool {
        const k = s.scale();
        const w = @max(1, px(s.view.box.width, k));
        const h = @max(1, px(s.view.box.height, k));
        if (s.chain) |x| if (x.width == w and x.height == h) return true;
        const all: *const c.wlr_drm_format_set = S.renderer.WLR_PRIVATE.impl.*.get_render_formats.?(S.renderer) orelse return false;
        const f = c.wlr_drm_format_set_get(all, c.DRM_FORMAT_ARGB8888) orelse return false;
        const new = c.wlr_swapchain_create(S.allocator, w, h, f) orelse return false;
        s.letGo();
        s.chain = new;
        s.seen = 0;
        return c.wlr_ext_image_capture_source_v1_set_constraints_from_swapchain(&s.base, new, S.renderer);
    }
    fn letGo(s: *Source) void {
        if (s.buf) |b| c.wlr_buffer_unlock(b);
        s.buf = null;
        if (s.chain) |x| c.wlr_swapchain_destroy(x);
        s.chain = null;
    }
    fn draw(s: *Source) bool {
        if (s.buf) |b| c.wlr_buffer_unlock(b);
        s.buf = c.wlr_swapchain_acquire(s.chain orelse return false);
        const b = s.buf orelse return false;
        const pass = c.wlr_renderer_begin_buffer_pass(S.renderer, b, null) orelse return false;
        const box: S.Box = .{ .x = 0, .y = 0, .width = b.*.width, .height = b.*.height };
        c.wlr_render_pass_add_rect(pass, &.{ .box = box, .color = .{ .r = 0, .g = 0, .b = 0, .a = 0 }, .blend_mode = c.WLR_RENDER_BLEND_MODE_NONE });
        var p: Paint = .{ .pass = pass, .k = s.scale() };
        eachPart(s.view, &p, Paint.one);
        return c.wlr_render_pass_submit(pass);
    }
    /// Passes a change on. Only a program that waits for it makes us draw.
    fn offer(s: *Source) void {
        if (!s.fit()) {
            s.dead = true;
            return;
        }
        var look: Look = .{};
        eachPart(s.view, &look, Look.one);
        const now = look.h.final();
        if (now == s.seen and !s.wanted) return;
        s.seen = now;
        s.wanted = false;
        s.stale = true;
        var all: c.pixman_region32_t = undefined;
        c.pixman_region32_init_rect(&all, 0, 0, s.base.width, s.base.height);
        defer c.pixman_region32_fini(&all);
        var e: c.wlr_ext_image_capture_source_v1_frame_event = .{ .damage = &all };
        c.wl_signal_emit_mutable(&s.base.events.frame, &e);
    }
    fn end(s: *Source) void {
        for (all_sources.items, 0..) |x, i| if (x == s) {
            _ = all_sources.swapRemove(i);
            break;
        };
        // Tells the programs that it has stopped.
        c.wlr_ext_image_capture_source_v1_finish(&s.base);
        s.letGo();
        gpa.destroy(s);
    }
};
var all_sources: std.ArrayList(*Source) = .empty;

fn px(n: i32, k: f32) i32 {
    return @intFromFloat(@round(@as(f32, @floatFromInt(n)) * k));
}

// What a window is made of

const Part = struct {
    v: *View,
    x: i32 = 0,
    y: i32 = 0,
    d: *anyopaque,
    f: *const fn (*anyopaque, *c.wlr_scene_buffer, i32, i32) void,
    fn cb(b: [*c]c.wlr_scene_buffer, sx: c_int, sy: c_int, data: ?*anyopaque) callconv(.c) void {
        const p: *Part = @ptrCast(@alignCast(data));
        if (b.*.buffer != null) p.f(p.d, b, sx + p.x, sy + p.y);
    }
};
/// Calls `f` for every picture in a window, from the back to the front, with
/// its place in the window. Menus are among them.
fn eachPart(v: *View, d: anytype, comptime f: fn (@TypeOf(d), *c.wlr_scene_buffer, i32, i32) void) void {
    var p: Part = .{ .v = v, .d = d, .f = struct {
        fn g(o: *anyopaque, b: *c.wlr_scene_buffer, x: i32, y: i32) void {
            f(@ptrCast(@alignCast(o)), b, x, y);
        }
    }.g };
    if (v.content) |t| c.wlr_scene_node_for_each_buffer(&t.node, Part.cb, &p);
    if (v.kind != .x11) return;
    // The menus of X11 programs are windows of their own.
    var it: ?*c.wl_list = S.tree.loose.children.next;
    while (it) |l| : (it = l.next) {
        if (l == &S.tree.loose.children) break;
        const n: *c.wlr_scene_node = @fieldParentPtr("link", l);
        const o: *S.Owner = @ptrCast(@alignCast(n.data orelse continue));
        const m = if (o.* == .view) o.view else continue;
        if (!m.mapped or m.kind != .x11 or belongs(m) != v) continue;
        p.x = m.box.x - v.box.x;
        p.y = m.box.y - v.box.y;
        if (m.content) |t| c.wlr_scene_node_for_each_buffer(&t.node, Part.cb, &p);
    }
}
/// The window a menu was opened from.
fn belongs(m: *View) ?*View {
    var x: ?*c.wlr_xwayland_surface = @ptrCast(m.kind.x11.parent);
    var deep: usize = 0;
    while (x) |p| : (x = @ptrCast(p.parent)) {
        for (S.views.items) |v| if (v.kind == .x11 and v.kind.x11 == p) return v;
        deep += 1;
        if (deep > 16) break;
    }
    // Not every program says so. Then it is the one used last.
    for (S.views.items) |v| if (v.kind == .x11 and v.kind.x11.pid == m.kind.x11.pid and m.kind.x11.pid > 0) return v;
    return null;
}

const Look = struct {
    h: std.hash.Wyhash = .init(0),
    fn one(l: *Look, b: *c.wlr_scene_buffer, x: i32, y: i32) void {
        const su: ?*c.wlr_scene_surface = c.wlr_scene_surface_try_from_buffer(b);
        const n: u32 = if (su) |s| s.surface.*.current.seq else 0;
        l.h.update(std.mem.asBytes(&[_]u64{ @intFromPtr(b), @intFromPtr(b.buffer), n, @bitCast([2]i32{ x, y }), @bitCast([2]i32{ b.dst_width, b.dst_height }) }));
    }
};
const Paint = struct {
    pass: *c.wlr_render_pass,
    k: f32,
    fn one(p: *Paint, b: *c.wlr_scene_buffer, x: i32, y: i32) void {
        const cb: ?*c.wlr_client_buffer = c.wlr_client_buffer_get(b.buffer);
        const own = cb == null;
        const t: *c.wlr_texture = (if (cb) |u| u.texture else c.wlr_texture_from_buffer(S.renderer, b.buffer)) orelse return;
        defer if (own) c.wlr_texture_destroy(t);
        // Both ends are rounded, so that parts which touch leave no gap.
        const x0 = px(x, p.k);
        const y0 = px(y, p.k);
        c.wlr_render_pass_add_texture(p.pass, &.{
            .texture = t,
            .src_box = b.src_box,
            .dst_box = .{ .x = x0, .y = y0, .width = px(x + b.dst_width, p.k) - x0, .height = px(y + b.dst_height, p.k) - y0 },
            .transform = c.wlr_output_transform_invert(b.transform),
            .alpha = &b.opacity,
            .filter_mode = b.filter_mode,
            .blend_mode = c.WLR_RENDER_BLEND_MODE_PREMULTIPLIED,
            // NVIDIA cards have to be told to wait for the program's drawing.
            .wait_timeline = b.WLR_PRIVATE.wait_timeline,
            .wait_point = b.WLR_PRIVATE.wait_point,
        });
    }
};
/// Programs draw when they are told that the last picture was shown. The
/// screen does that for what can be seen on it, and this for the rest.
const Nudge = struct {
    now: c.struct_timespec,
    hidden: bool,
    fn one(g: *Nudge, b: *c.wlr_scene_buffer, _: i32, _: i32) void {
        const su: *c.wlr_scene_surface = c.wlr_scene_surface_try_from_buffer(b) orelse return;
        const out: ?*c.wlr_scene_output = b.primary_output;
        if (!g.hidden) if (out) |o| if (o.output.*.enabled) return;
        c.wlr_surface_send_frame_done(su.surface, &g.now);
    }
};

// Keeping up

var timer: *c.wl_event_source = undefined;
var armed = false;
var beat: u32 = 0;

fn arm(ms: c_int) void {
    armed = true;
    _ = c.wl_event_source_timer_update(timer, ms);
}
fn onTick(_: ?*anyopaque) callconv(.c) c_int {
    armed = false;
    sweep();
    if (all_sources.items.len == 0) return 0;
    beat +%= 1;
    var busy = false;
    var fast = false;
    for (S.outputs.items) |o| fast = fast or o.out.refresh > 100_000;
    for (all_sources.items, 0..) |s, i| {
        if (!s.live()) continue;
        busy = true;
        // Nothing of a window may be seen past a locked screen.
        if (S.locked) continue;
        s.offer();
        if (!fast and beat % 2 == 1) continue;
        for (all_sources.items[0..i]) |x| {
            if (x.view == s.view and x.live()) break;
        } else {
            var g: Nudge = .{ .now = undefined, .hidden = !s.view.visible() };
            _ = c.clock_gettime(c.CLOCK_MONOTONIC, &g.now);
            eachPart(s.view, &g, Nudge.one);
        }
    }
    arm(if (busy) pace else rest);
    return 0;
}
/// Clears away what no program holds on to.
fn sweep() void {
    var i = all_sources.items.len;
    var some = false;
    while (i > 0) {
        i -= 1;
        const s = all_sources.items[i];
        if (!s.dead and (s.running > 0 or c.wl_list_empty(&s.base.resources) == 0)) continue;
        some = true;
        s.end();
    }
    if (some) question();
}
/// Whether a picture of this window is being taken. It is then treated as if
/// it could be seen, so that its program goes on drawing.
pub fn on(v: *View) bool {
    for (all_sources.items) |s| if (s.view == v and s.live()) return true;
    return false;
}

// What wlroots asks of a source

const impl: c.wlr_ext_image_capture_source_v1_interface = .{ .start = start, .stop = stop, .schedule_frame = want, .copy_frame = copy, .get_pointer_cursor = null };

fn start(b: [*c]c.wlr_ext_image_capture_source_v1, _: bool) callconv(.c) void {
    const s = Source.of(b);
    s.running += 1;
    s.wanted = true;
    if (!s.allowed) switch (s.who.standing()) {
        .yes => s.allowed = true,
        .no => s.dead = true,
        .unknown => question(),
    };
    s.view.refresh();
    arm(1);
}
fn stop(b: [*c]c.wlr_ext_image_capture_source_v1) callconv(.c) void {
    const s = Source.of(b);
    s.running -= 1;
    if (s.running > 0) return;
    if (s.view.mapped) s.view.refresh();
    arm(1);
}
fn want(b: [*c]c.wlr_ext_image_capture_source_v1) callconv(.c) void {
    Source.of(b).wanted = true;
}
fn copy(b: [*c]c.wlr_ext_image_capture_source_v1, frame: [*c]c.wlr_ext_image_copy_capture_frame_v1, _: [*c]c.wlr_ext_image_capture_source_v1_frame_event) callconv(.c) void {
    const s = Source.of(b);
    if (s.stale and !s.draw()) return c.wlr_ext_image_copy_capture_frame_v1_fail(frame, c.EXT_IMAGE_COPY_CAPTURE_FRAME_V1_FAILURE_REASON_UNKNOWN);
    s.stale = false;
    if (!c.wlr_ext_image_copy_capture_frame_v1_copy_buffer(frame, s.buf.?, S.renderer)) return;
    var now: c.struct_timespec = undefined;
    _ = c.clock_gettime(c.CLOCK_MONOTONIC, &now);
    c.wlr_ext_image_copy_capture_frame_v1_ready(frame, c.WL_OUTPUT_TRANSFORM_NORMAL, &now);
}

// The way in for programs

var list: *c.wlr_ext_foreign_toplevel_list_v1 = undefined;

pub fn init() void {
    list = c.wlr_ext_foreign_toplevel_list_v1_create(S.display, 1) orelse return;
    timer = c.wl_event_loop_add_timer(S.loop, onTick, null) orelse return;
    _ = c.wl_global_create(S.display, &c.ext_foreign_toplevel_image_capture_source_manager_v1_interface, 1, null, onBind);
}
const manager: c.struct_ext_foreign_toplevel_image_capture_source_manager_v1_interface = .{ .create_source = create, .destroy = destroy };
fn onBind(client: ?*c.wl_client, _: ?*anyopaque, version: u32, id: u32) callconv(.c) void {
    const r = c.wl_resource_create(client, &c.ext_foreign_toplevel_image_capture_source_manager_v1_interface, @intCast(version), id) orelse return c.wl_client_post_no_memory(client);
    c.wl_resource_set_implementation(r, &manager, null, null);
}
fn destroy(_: ?*c.wl_client, r: ?*c.wl_resource) callconv(.c) void {
    c.wl_resource_destroy(r);
}
fn create(client: ?*c.wl_client, _: ?*c.wl_resource, id: u32, handle: ?*c.wl_resource) callconv(.c) void {
    const s = make(client, handle) orelse {
        // A window that is gone, or a program that was refused: it hears so.
        _ = c.wlr_ext_image_capture_source_v1_create_resource(null, client, id);
        return;
    };
    if (!c.wlr_ext_image_capture_source_v1_create_resource(&s.base, client, id)) s.dead = true;
    arm(1);
}
fn make(client: ?*c.wl_client, handle: ?*c.wl_resource) ?*Source {
    const h: *c.wlr_ext_foreign_toplevel_handle_v1 = c.wlr_ext_foreign_toplevel_handle_v1_from_resource(handle) orelse return null;
    const who = Program.of(client);
    const say = who.standing();
    if (say == .no) return null;
    const s = gpa.create(Source) catch return null;
    s.* = .{ .base = undefined, .view = @ptrCast(@alignCast(h.data)), .who = who, .allowed = say == .yes };
    c.wlr_ext_image_capture_source_v1_init(&s.base, &impl);
    all_sources.append(gpa, s) catch return null;
    if (!s.fit()) {
        s.end();
        return null;
    }
    return s;
}

// The windows programs can choose from

/// A window opened or has another title.
pub fn tell(v: *View) void {
    if (!v.mapped or v.unlisted()) return;
    const t = gpa.dupeZ(u8, v.title()) catch return;
    defer gpa.free(t);
    const a = gpa.dupeZ(u8, v.appId()) catch return;
    defer gpa.free(a);
    const st: c.wlr_ext_foreign_toplevel_handle_v1_state = .{ .title = t, .app_id = a };
    if (v.handle) |h| return c.wlr_ext_foreign_toplevel_handle_v1_update_state(h, &st);
    v.handle = c.wlr_ext_foreign_toplevel_handle_v1_create(list, &st);
    if (v.handle) |h| h.*.data = v;
}
pub fn gone(v: *View) void {
    if (v.handle) |h| c.wlr_ext_foreign_toplevel_handle_v1_destroy(h);
    v.handle = null;
    var i = all_sources.items.len;
    var any = false;
    while (i > 0) {
        i -= 1;
        const s = all_sources.items[i];
        if (s.view != v) continue;
        any = true;
        s.end();
    }
    if (any) question();
}
/// The name by which programs know a window here; "-" when it is not on offer.
pub fn nameOf(v: *View) []const u8 {
    return if (v.handle) |h| C.str(h.identifier) else "-";
}

// Permission. The programs that needn't ask again are in windows.conf: where
// the program is, and its name.

pub const file = "windows.conf";
const Standing = enum { yes, no, unknown };

const Program = struct {
    pid: i32,
    /// When it started, so that a later one with the same number is another.
    since: u64,

    fn of(client: ?*c.wl_client) Program {
        var pid: c.pid_t = 0;
        var u: c.uid_t = 0;
        var g: c.gid_t = 0;
        c.wl_client_get_credentials(client, &pid, &u, &g);
        return .{ .pid = pid, .since = started(pid) };
    }
    fn same(a: Program, b: Program) bool {
        return a.pid == b.pid and a.since == b.since;
    }
    fn standing(p: Program) Standing {
        for (answers.items) |a| if (a.who.same(p)) return if (a.yes) .yes else .no;
        var ar: std.heap.ArenaAllocator = .init(gpa);
        defer ar.deinit();
        return if (kept(place(ar.allocator(), p.pid) orelse return .unknown)) .yes else .unknown;
    }
};
/// Answers that count until the program ends.
var answers: std.ArrayList(struct { who: Program, yes: bool }) = .empty;

fn started(pid: i32) u64 {
    var pb: [40]u8 = undefined;
    var b: [1024]u8 = undefined;
    const t = std.fs.cwd().readFile(std.fmt.bufPrint(&pb, "/proc/{d}/stat", .{pid}) catch return 0, &b) catch return 0;
    return startOf(t);
}
fn startOf(stat: []const u8) u64 {
    // The name comes second and can hold anything, so count after its end.
    var it = std.mem.tokenizeScalar(u8, stat[(std.mem.lastIndexOfScalar(u8, stat, ')') orelse return 0) + 1 ..], ' ');
    for (0..19) |_| _ = it.next();
    return std.fmt.parseInt(u64, it.next() orelse "", 10) catch 0;
}
fn kept(key: []const u8) bool {
    const t = conf.read(gpa, file) orelse return false;
    defer gpa.free(t);
    var it = std.mem.splitScalar(u8, t, '\n');
    while (it.next()) |l| if (conf.split(l)) |x| if (eql(u8, x.key, key)) return true;
    return false;
}

fn procFile(a: std.mem.Allocator, pid: i32, name: []const u8) []const u8 {
    const p = std.fmt.allocPrint(a, "/proc/{d}/{s}", .{ pid, name }) catch return "";
    return std.fs.cwd().readFileAlloc(a, p, 1 << 20) catch "";
}
fn procLink(a: std.mem.Allocator, pid: i32, name: []const u8) ?[]const u8 {
    const p = std.fmt.allocPrint(a, "/proc/{d}/{s}", .{ pid, name }) catch return null;
    const b = a.alloc(u8, std.fs.max_path_bytes) catch return null;
    const l = std.posix.readlink(p, b) catch return null;
    // It was updated while it was running.
    return if (std.mem.endsWith(u8, l, " (deleted)")) l[0 .. l.len - 10] else l;
}
/// Programs that only run others, which are the ones that matter.
fn runsOthers(exe: []const u8) bool {
    const n = std.fs.path.basename(exe);
    for ([_][]const u8{ "python", "node", "perl", "ruby", "java", "electron", "wine", "bash", "dash", "sh" }) |x| if (std.mem.startsWith(u8, n, x)) {
        // python3.13 and wine64-preloader, but not shotcut.
        if (n.len == x.len or !std.ascii.isAlphabetic(n[x.len])) return true;
    };
    return false;
}
/// What a program is remembered by: where it is. Null when that says nothing
/// about it for certain; then it has to ask each time.
fn place(a: std.mem.Allocator, pid: i32) ?[]const u8 {
    const p = whole(a, pid) orelse return null;
    // Kept as the name in a `name = value` line.
    var o: std.ArrayList(u8) = .empty;
    for (p, 0..) |ch, i| if (ch == '=' or ch == '%' or ch < 32 or (ch == ' ' and i + 1 == p.len)) o.print(a, "%{X:0>2}", .{ch}) catch return null else o.append(a, ch) catch return null;
    return o.items;
}
fn whole(a: std.mem.Allocator, pid: i32) ?[]const u8 {
    // Inside a flatpak the path means nothing outside.
    var it = std.mem.splitScalar(u8, procFile(a, pid, "root/.flatpak-info"), '\n');
    while (it.next()) |l| if (std.mem.startsWith(u8, l, "name=")) return std.fmt.allocPrint(a, "flatpak:{s}", .{l[5..]}) catch null;
    const exe = procLink(a, pid, "exe") orelse return null;
    // An AppImage runs from a folder with a new name each time.
    if (std.mem.startsWith(u8, exe, "/tmp/.mount_")) {
        var env = std.mem.splitScalar(u8, procFile(a, pid, "environ"), 0);
        while (env.next()) |e| if (std.mem.startsWith(u8, e, "APPIMAGE=")) return e[9..];
        return null;
    }
    if (!runsOthers(exe)) return exe;
    var args = std.mem.tokenizeScalar(u8, procFile(a, pid, "cmdline"), 0);
    _ = args.next();
    while (args.next()) |x| {
        if (eql(u8, x, "-c") or eql(u8, x, "-m") or eql(u8, x, "-e")) return null;
        if (x[0] == '-') continue;
        const full = std.fs.path.resolve(a, &.{ procLink(a, pid, "cwd") orelse return null, x }) catch return null;
        std.fs.cwd().access(full, .{}) catch return null;
        return std.fmt.allocPrint(a, "{s} {s}", .{ exe, full }) catch null;
    }
    return null;
}
fn shortName(a: std.mem.Allocator, pid: i32) []const u8 {
    const p = whole(a, pid) orelse return std.mem.trim(u8, procFile(a, pid, "comm"), " \n");
    return if (std.mem.startsWith(u8, p, "flatpak:")) p[8..] else std.fs.path.basename(p);
}

// The question, which the shell shows

const Open = struct { id: u32, who: Program };
var open: ?Open = null;
var last_id: u32 = 0;

/// Sees to it that the question on the screen is one that still waits.
fn question() void {
    if (open) |q| {
        for (all_sources.items) |s| {
            if (!s.dead and !s.allowed and s.running > 0 and s.who.same(q.who)) return;
        }
        open = null;
        ipc.tellShell("do share-windows 0");
    }
    for (all_sources.items) |s| if (!s.dead and !s.allowed and s.running > 0) {
        last_id += 1;
        open = .{ .id = last_id, .who = s.who };
        return ask();
    };
}
/// Shows it, also to a shell that has just started.
pub fn ask() void {
    const q = open orelse return;
    var ar: std.heap.ArenaAllocator = .init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    const n = a.dupe(u8, shortName(a, q.who.pid)) catch return;
    for (n) |*ch| if (ch.* < 32) {
        ch.* = ' ';
    };
    ipc.tellShell(std.fmt.allocPrint(a, "do share-windows {d} {s} {s}", .{ q.id, if (place(a, q.who.pid) != null) "keep" else "once", if (n.len > 0) n else "A program" }) catch return);
}
/// The user's answer: `ID no`, `ID once` or `ID keep NAME`.
pub fn answer(line: []const u8) bool {
    var it = std.mem.tokenizeScalar(u8, line, ' ');
    const q = open orelse return false;
    if ((std.fmt.parseInt(u32, it.next() orelse "", 10) catch 0) != q.id) return false;
    const say = std.meta.stringToEnum(enum { no, once, keep }, it.next() orelse "") orelse return false;
    if (answers.items.len >= 64) _ = answers.orderedRemove(0);
    if (say == .keep) keep: {
        var ar: std.heap.ArenaAllocator = .init(gpa);
        defer ar.deinit();
        const key = place(ar.allocator(), q.who.pid) orelse break :keep;
        conf.set(file, key, it.rest()) catch break :keep;
    }
    if (say != .keep or q.who.standing() != .yes) answers.append(gpa, .{ .who = q.who, .yes = say != .no }) catch {};
    open = null;
    for (all_sources.items) |s| if (s.who.same(q.who)) {
        if (say == .no) s.dead = true else {
            s.allowed = true;
            s.wanted = true;
            s.view.refresh();
        }
    };
    arm(1);
    question();
    return true;
}
/// The list of allowed programs may have changed: who is off it stops now.
pub fn recheck() void {
    for (all_sources.items) |s| if (s.allowed and s.who.standing() != .yes) {
        s.dead = true;
        arm(1);
    };
}

test "the start time is found behind any name" {
    try std.testing.expectEqual(@as(u64, 777), startOf("12 (a) b (c) S 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 777 1 2"));
    try std.testing.expectEqual(@as(u64, 0), startOf("nonsense"));
}
test "only real script runners count as such" {
    for ([_][]const u8{ "/usr/bin/python3.13", "/bin/sh", "/usr/bin/node", "/opt/wine/wine64-preloader" }) |x| try std.testing.expect(runsOthers(x));
    for ([_][]const u8{ "/usr/bin/shotcut", "/usr/bin/parabellum-vr", "/usr/bin/nodeeditor" }) |x| try std.testing.expect(!runsOthers(x));
}
test "a program is known by where it is" {
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    const p = place(ar.allocator(), std.c.getpid()) orelse return error.Unknown;
    try std.testing.expect(p[0] == '/' and std.mem.indexOfScalar(u8, p, '=') == null);
    try std.testing.expect(started(std.c.getpid()) > 0);
}
