//! Den Penthouse Room: the window manager. It owns the screens, the windows
//! and the shortcuts. Everything drawn around them is den-room-shell, a
//! separate program, so the shell can crash or restart without touching a
//! single window.
const std = @import("std");
const C = @import("c.zig");
const c = C.c;
const hook = C.hook;
const S = @import("server.zig");
const conf = @import("common").conf;
const theme = @import("common").theme;
const text = @import("common").text;
const output = @import("output.zig");
const layer = @import("layer.zig");
const view = @import("view.zig");
const input = @import("input.zig");
const ipc = @import("ipc.zig");
const lock = @import("lock.zig");
const capture = @import("capture.zig");
const gpa = S.gpa;

extern fn setenv(name: [*:0]const u8, value: [*:0]const u8, over: c_int) c_int;

pub const std_options: std.Options = .{ .log_level = .info };

const help =
    \\Den Penthouse Room, a desktop by Wolf Tech
    \\
    \\  den-room                start the desktop (den-room-session does this for you)
    \\  den-room --safe         start it with built-in settings and no graphics card
    \\  den-room do ACTION      do what a shortcut does, for example: den-room do desktop 3
    \\  den-room state          list screens, desktops and windows
    \\  den-room check          check your settings, shortcuts and theme for mistakes
    \\  den-room shortcuts      print the built-in shortcuts and every action
    \\  den-room --version
    \\
;

pub fn main() !u8 {
    const args = try std.process.argsAlloc(gpa);
    const out = std.fs.File.stdout();
    if (args.len > 1) {
        const a = args[1];
        if (std.mem.eql(u8, a, "do") or std.mem.eql(u8, a, "state")) return ipc.ask(try std.mem.join(gpa, " ", args[1..]));
        if (std.mem.eql(u8, a, "shortcuts")) {
            try out.writeAll(@import("keys.zig").defaults);
            return 0;
        }
        if (std.mem.eql(u8, a, "check")) return check();
        if (std.mem.eql(u8, a, "kernel") and args.len == 3) return @import("machine.zig").kernel(args[2]);
        if (std.mem.eql(u8, a, "--version")) {
            try out.writeAll("den-room " ++ @import("options").version ++ "\n");
            return 0;
        }
        if (std.mem.eql(u8, a, "--safe")) {
            conf.safe_mode = true;
            _ = setenv("WLR_RENDERER", "pixman", 1);
        } else {
            try out.writeAll(help);
            return if (std.mem.eql(u8, a, "--help")) 0 else 1;
        }
    }
    try start();
    return 0;
}

fn check() !u8 {
    var bad = false;
    const out = std.fs.File.stdout();
    loadConfig();
    input.binds = @import("keys.zig").load();
    for (problems()) |list| for (list) |p| {
        bad = true;
        try out.writeAll(p);
        try out.writeAll("\n");
    };
    if (!bad) try out.writeAll("Settings, shortcuts and theme are fine.\n");
    return @intFromBool(bad);
}

var theme_why: std.ArrayList(u8) = .empty;
var theme_list: [1][]const u8 = undefined;
/// Mistakes in the user's files, for the shell to show.
pub fn problems() [3][]const []const u8 {
    theme_list[0] = theme_why.items;
    return .{ S.cfg.problems.items, input.binds.problems.items, theme_list[0..@intFromBool(theme_why.items.len > 0)] };
}
fn loadConfig() void {
    S.cfg = conf.load();
    theme_why.clearRetainingCapacity();
    S.th = theme.load(S.cfg.s.theme, &theme_why);
}

const zl = std.mem.zeroes(c.wl_listener);
var links = struct { lost: c.wl_listener = zl }{};

fn onLog(level: c.enum_wlr_log_importance, fmt: [*c]const u8, args: @typeInfo(@typeInfo(@typeInfo(c.wlr_log_func_t).optional.child).pointer.child).@"fn".params[2].type.?) callconv(.c) void {
    if (level > c.WLR_ERROR) return;
    var b: [600]u8 = undefined;
    const n = c.vsnprintf(&b, b.len, fmt, args);
    if (n > 0) std.log.warn("{s}", .{b[0..@min(b.len - 1, @as(usize, @intCast(n)))]});
}

fn graphics() !void {
    const r = c.wlr_renderer_autocreate(S.backend) orelse return error.NoRenderer;
    S.allocator = c.wlr_allocator_autocreate(S.backend, r) orelse {
        c.wlr_renderer_destroy(r);
        return error.NoAllocator;
    };
    S.renderer = r;
}

fn start() !void {
    const t0 = std.time.milliTimestamp();
    c.wlr_log_init(c.WLR_ERROR, onLog);
    std.posix.sigaction(std.posix.SIG.PIPE, &.{ .handler = .{ .handler = std.posix.SIG.IGN }, .mask = std.posix.sigemptyset(), .flags = 0 }, null);
    if (std.posix.getrlimit(.NOFILE)) |lim| {
        S.old_nofile = lim;
        std.posix.setrlimit(.NOFILE, .{ .cur = lim.max, .max = lim.max }) catch {};
    } else |_| {}

    loadConfig();
    text.init(S.cfg.s.font) catch return fail("No font was found. Install fonts-noto-core or fonts-dejavu-core.");
    S.display = c.wl_display_create() orelse return error.NoDisplay;
    S.loop = c.wl_display_get_event_loop(S.display).?;
    S.backend = c.wlr_backend_autocreate(S.loop, @ptrCast(&S.session)) orelse return fail("The screen could not be opened. Start this from the login screen.");
    graphics() catch |e| {
        // Old cards: draw without them, but with the user's settings. A choice
        // made from outside is not overruled.
        if (std.c.getenv("WLR_RENDERER") != null) return fail(if (e == error.NoRenderer) "The graphics driver did not start." else "The graphics driver has no memory for us.");
        std.log.warn("the graphics driver did not start; drawing without it", .{});
        _ = setenv("WLR_RENDERER", "pixman", 1);
        const again = graphics();
        // Only meant for us, not for programs started from here.
        _ = c.unsetenv("WLR_RENDERER");
        again catch return fail("The screen can't be drawn, not even without the graphics driver.");
    };
    hook(&links, "lost", &S.renderer.events.lost, onLost);

    _ = c.wlr_renderer_init_wl_shm(S.renderer, S.display);
    var dmabuf: ?*c.wlr_linux_dmabuf_v1 = null;
    if (c.wlr_renderer_get_texture_formats(S.renderer, c.WLR_BUFFER_CAP_DMABUF) != null) {
        dmabuf = c.wlr_linux_dmabuf_v1_create_with_renderer(S.display, 4, S.renderer);
    }
    // Lets NVIDIA cards draw without flicker.
    const drm = c.wlr_renderer_get_drm_fd(S.renderer);
    if (drm >= 0 and S.renderer.features.timeline and S.backend.features.timeline) _ = c.wlr_linux_drm_syncobj_manager_v1_create(S.display, 1, drm);

    const comp = c.wlr_compositor_create(S.display, 6, S.renderer) orelse return error.NoCompositor;
    _ = c.wlr_subcompositor_create(S.display);
    _ = c.wlr_data_device_manager_create(S.display);
    _ = c.wlr_primary_selection_v1_device_manager_create(S.display);
    _ = c.wlr_data_control_manager_v1_create(S.display);
    _ = c.wlr_ext_data_control_manager_v1_create(S.display, 1);
    _ = c.wlr_viewporter_create(S.display);
    _ = c.wlr_fractional_scale_manager_v1_create(S.display, 1);
    _ = c.wlr_single_pixel_buffer_manager_v1_create(S.display);
    _ = c.wlr_alpha_modifier_v1_create(S.display);
    _ = c.wlr_content_type_manager_v1_create(S.display, 1);
    _ = c.wlr_presentation_create(S.display, S.backend, 2);
    _ = c.wlr_screencopy_manager_v1_create(S.display);
    _ = c.wlr_export_dmabuf_manager_v1_create(S.display);
    _ = c.wlr_ext_image_copy_capture_manager_v1_create(S.display, 1);
    _ = c.wlr_ext_output_image_capture_source_manager_v1_create(S.display, 1);

    // File dialogs from the portal stay on top of the program that asked.
    const foreign = c.wlr_xdg_foreign_registry_create(S.display);
    _ = c.wlr_xdg_foreign_v1_create(S.display, foreign);
    _ = c.wlr_xdg_foreign_v2_create(S.display, foreign);

    S.layout = c.wlr_output_layout_create(S.display);
    _ = c.wlr_xdg_output_manager_v1_create(S.display, S.layout);
    S.scene = c.wlr_scene_create();
    if (dmabuf) |d| c.wlr_scene_set_linux_dmabuf_v1(S.scene, d);
    c.wlr_scene_set_gamma_control_manager_v1(S.scene, c.wlr_gamma_control_manager_v1_create(S.display));
    S.scene_layout = c.wlr_scene_attach_output_layout(S.scene, S.layout).?;
    const top = &S.scene.tree;
    const t = &S.tree;
    // Bottom to top.
    t.layers[0] = c.wlr_scene_tree_create(top);
    t.layers[1] = c.wlr_scene_tree_create(top);
    t.windows = c.wlr_scene_tree_create(top);
    t.layers[2] = c.wlr_scene_tree_create(top);
    t.full = c.wlr_scene_tree_create(top);
    t.loose = c.wlr_scene_tree_create(top);
    t.popups = c.wlr_scene_tree_create(top);
    t.overview = c.wlr_scene_tree_create(top);
    t.layers[3] = c.wlr_scene_tree_create(top);
    t.drag = c.wlr_scene_tree_create(top);
    t.lock = c.wlr_scene_tree_create(top);
    c.wlr_scene_node_set_enabled(&t.lock.node, false);

    S.seat = c.wlr_seat_create(S.display, "seat0");
    S.cursor = c.wlr_cursor_create();
    c.wlr_cursor_attach_output_layout(S.cursor, S.layout);
    S.xcursor = pointerTheme();
    c.wlr_cursor_set_xcursor(S.cursor, S.xcursor, "default");

    output.init();
    layer.init();
    view.init();
    lock.init();
    capture.init();
    input.init();
    @import("gesture.zig").init();

    const sock = c.wl_display_add_socket_auto(S.display) orelse return fail("XDG_RUNTIME_DIR is not usable.");
    if (S.cfg.s.apps_xwayland) {
        // Started when the first X11 program connects, not before.
        S.xwayland = c.wlr_xwayland_create(S.display, comp, true);
        if (S.xwayland) |x| {
            _ = setenv("DISPLAY", x.display_name, 1);
            view.initX11(x);
        } else _ = c.unsetenv("DISPLAY");
    } else _ = c.unsetenv("DISPLAY");
    if (!c.wlr_backend_start(S.backend)) return fail("The screen could not be started.");

    _ = setenv("WAYLAND_DISPLAY", sock, 1);
    _ = setenv("XDG_CURRENT_DESKTOP", "DenRoom:wlroots", 1);
    _ = setenv("XDG_SESSION_TYPE", "wayland", 1);
    try ipc.init(C.str(sock));
    _ = setenv("DEN_ROOM_SOCKET", ipc.path, 1);

    _ = c.wl_event_loop_add_signal(S.loop, c.SIGCHLD, onChild, null);
    _ = c.wl_event_loop_add_signal(S.loop, c.SIGTERM, onQuit, null);
    _ = c.wl_event_loop_add_signal(S.loop, c.SIGINT, onQuit, null);
    _ = c.wl_event_loop_add_signal(S.loop, c.SIGHUP, onHup, null);
    shell_timer = c.wl_event_loop_add_timer(S.loop, onShellTimer, null).?;
    reload_timer = c.wl_event_loop_add_timer(S.loop, onReload, null).?;
    startShell();
    watchConfig();
    @import("power.zig").init();
    @import("sleep.zig").init();
    // So that programs started by D-Bus open here. Starts nothing.
    S.spawn("command -v dbus-update-activation-environment >/dev/null && dbus-update-activation-environment --systemd WAYLAND_DISPLAY DISPLAY XDG_CURRENT_DESKTOP XDG_SESSION_TYPE DEN_ROOM_SOCKET 2>/dev/null");
    if (!conf.safe_mode) for (S.cfg.start.items) |cmd| S.spawnOwn(cmd);
    std.log.info("ready on {s} in {d} ms", .{ C.str(sock), std.time.milliTimestamp() - t0 });

    c.wl_display_run(S.display);

    S.quitting = true;
    if (shell_pid > 0) std.posix.kill(shell_pid, std.posix.SIG.TERM) catch {};
    ipc.deinit();
    c.wl_display_destroy_clients(S.display);
    @import("view.zig").letGo();
    if (S.xwayland) |x| {
        S.xwayland = null;
        c.wlr_xwayland_destroy(x);
    }
    @import("input.zig").letGo();
    @import("output.zig").letGo();
    c.wlr_backend_destroy(S.backend);
    if (lost) std.process.exit(3);
    std.process.exit(0);
}
fn fail(why: []const u8) error{CannotStart} {
    std.log.err("{s}", .{why});
    return error.CannotStart;
}

/// The graphics card was reset. The session script starts us again.
var lost = false;
fn onLost(_: *@TypeOf(links), _: ?*anyopaque) void {
    std.log.err("the graphics card was reset", .{});
    lost = true;
    c.wl_display_terminate(S.display);
}
pub fn quit() void {
    c.wl_display_terminate(S.display);
}
fn onQuit(_: c_int, _: ?*anyopaque) callconv(.c) c_int {
    quit();
    return 0;
}
fn onHup(_: c_int, _: ?*anyopaque) callconv(.c) c_int {
    reload();
    return 0;
}

// The shell: panel, menu, wallpaper, notifications. It is started again
// whenever it stops, and in safe mode if it keeps stopping.

pub var shell_pid: i32 = 0;
var shell_since: i64 = 0;
var quick_deaths: u32 = 0;
pub var shell_restarts: u32 = 0;
var shell_timer: *c.wl_event_source = undefined;

fn startShell() void {
    const cmd = std.posix.getenv("DEN_ROOM_SHELL") orelse "den-room-shell";
    var b: [600]u8 = undefined;
    shell_since = std.time.milliTimestamp();
    shell_pid = S.spawnPid(std.fmt.bufPrint(&b, "exec {s}{s}", .{ cmd, if (conf.safe_mode or quick_deaths >= 3) " --safe" else "" }) catch return, false);
}
pub fn restartShell() void {
    quick_deaths = 0;
    if (shell_pid > 0) std.posix.kill(shell_pid, std.posix.SIG.KILL) catch {} else startShell();
}
fn onChild(_: c_int, _: ?*anyopaque) callconv(.c) c_int {
    // Only the shell is our child for long. Xwayland is waited for by wlroots.
    if (shell_pid <= 0) return 0;
    var st: c_int = 0;
    if (std.c.waitpid(shell_pid, &st, std.posix.W.NOHANG) != shell_pid) return 0;
    shell_pid = 0;
    if (S.quitting) return 0;
    shell_restarts += 1;
    const lived = std.time.milliTimestamp() - shell_since;
    quick_deaths = if (lived < 5000) quick_deaths + 1 else 0;
    std.log.warn("the shell stopped after {d} ms (status {d}), starting it again", .{ lived, st });
    // Straight away at first, then with longer and longer pauses.
    _ = c.wl_event_source_timer_update(shell_timer, if (quick_deaths < 3) 20 else @intCast(@min(30_000, quick_deaths * 1000)));
    return 0;
}
fn onShellTimer(_: ?*anyopaque) callconv(.c) c_int {
    if (shell_pid <= 0) startShell();
    return 0;
}

// Settings are used as soon as their file is saved.

var reload_timer: *c.wl_event_source = undefined;
var watch_fd: i32 = -1;
fn watchConfig() void {
    if (conf.safe_mode) return;
    const dir = conf.path(gpa, "");
    defer gpa.free(dir);
    std.fs.cwd().makePath(dir) catch return;
    watch_fd = std.posix.inotify_init1(std.os.linux.IN.CLOEXEC | std.os.linux.IN.NONBLOCK) catch return;
    const IN = std.os.linux.IN;
    const mask = IN.CLOSE_WRITE | IN.MOVED_TO | IN.DELETE;
    _ = std.posix.inotify_add_watch(watch_fd, dir, mask) catch return;
    const themes = conf.path(gpa, "themes");
    defer gpa.free(themes);
    std.fs.cwd().makePath(themes) catch {};
    _ = std.posix.inotify_add_watch(watch_fd, themes, mask) catch {};
    _ = c.wl_event_loop_add_fd(S.loop, watch_fd, c.WL_EVENT_READABLE, onWatch, null);
}
fn onWatch(_: c_int, _: u32, _: ?*anyopaque) callconv(.c) c_int {
    var b: [4096]u8 align(8) = undefined;
    var any = false;
    while (true) {
        const n = std.posix.read(watch_fd, &b) catch break;
        if (n == 0) break;
        any = any or conf.touched(b[0..n]);
        if (conf.named(b[0..n], capture.file)) capture.recheck();
    }
    // Editors write in several steps.
    if (any) _ = c.wl_event_source_timer_update(reload_timer, 80);
    return 0;
}
fn onReload(_: ?*anyopaque) callconv(.c) c_int {
    reload();
    return 0;
}
fn pointerTheme() *c.wlr_xcursor_manager {
    const cs = &S.cfg.s;
    var sz: [16]u8 = undefined;
    var name: [200]u8 = undefined;
    _ = setenv("XCURSOR_SIZE", std.fmt.bufPrintZ(&sz, "{d}", .{cs.cursor_size}) catch "24", 1);
    if (cs.cursor_theme.len > 0) _ = setenv("XCURSOR_THEME", std.fmt.bufPrintZ(&name, "{s}", .{cs.cursor_theme}) catch "default", 1);
    return c.wlr_xcursor_manager_create(std.c.getenv("XCURSOR_THEME") orelse null, @intCast(cs.cursor_size));
}
pub fn reload() void {
    const old = S.cfg;
    loadConfig();
    const a = &old.s;
    const b = &S.cfg.s;
    if (!std.mem.eql(u8, a.font, b.font)) text.reinit(b.font);
    if (!sameScreens(&old)) output.reconfigure();
    input.reload();
    if (a.desktops != b.desktops) view.rescue();
    if (a.cursor_size != b.cursor_size or !std.mem.eql(u8, a.cursor_theme, b.cursor_theme)) {
        const gone = S.xcursor;
        S.xcursor = pointerTheme();
        for (S.outputs.items) |o| _ = c.wlr_xcursor_manager_load(S.xcursor, o.out.scale);
        input.newCursor();
        c.wlr_xcursor_manager_destroy(gone);
    }
    view.restyle();
    output.updateNight();
    var o = old;
    o.deinit();
    ipc.changed();
}
fn sameScreens(old: *const conf.Config) bool {
    const x = old.screens.items;
    const y = S.cfg.screens.items;
    if (x.len != y.len) return false;
    for (x, y) |p, q| if (!std.mem.eql(u8, p[0], q[0]) or !std.mem.eql(u8, p[1], q[1])) return false;
    return true;
}

test {
    _ = output;
    _ = @import("keys.zig");
    _ = @import("actions.zig");
    _ = capture;
}
