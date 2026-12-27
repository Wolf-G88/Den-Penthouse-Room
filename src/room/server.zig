//! Everything the window manager shares, in one place.
const std = @import("std");
const C = @import("c.zig");
const c = C.c;
const conf = @import("common").conf;
const theme = @import("common").theme;
const View = @import("view.zig").View;
const Output = @import("output.zig").Output;
const Layer = @import("layer.zig").Layer;
pub const gpa = std.heap.c_allocator;
pub const log = std.log;

pub const Box = c.wlr_box;

/// What a scene node belongs to. Kept in `node.data`.
pub const Owner = union(enum) { view: *View, layer: *Layer };

pub const Trees = struct {
    /// zwlr layers: background, bottom, top, overlay
    layers: [4]*c.wlr_scene_tree = undefined,
    windows: *c.wlr_scene_tree = undefined,
    full: *c.wlr_scene_tree = undefined,
    /// X11 menus and tooltips, which place themselves
    loose: *c.wlr_scene_tree = undefined,
    popups: *c.wlr_scene_tree = undefined,
    overview: *c.wlr_scene_tree = undefined,
    drag: *c.wlr_scene_tree = undefined,
    lock: *c.wlr_scene_tree = undefined,
};

pub var display: *c.wl_display = undefined;
pub var loop: *c.wl_event_loop = undefined;
pub var backend: *c.wlr_backend = undefined;
pub var session: ?*c.wlr_session = null;
pub var renderer: *c.wlr_renderer = undefined;
pub var allocator: *c.wlr_allocator = undefined;
pub var scene: *c.wlr_scene = undefined;
pub var scene_layout: *c.wlr_scene_output_layout = undefined;
pub var layout: *c.wlr_output_layout = undefined;
pub var seat: *c.wlr_seat = undefined;
pub var cursor: *c.wlr_cursor = undefined;
pub var xcursor: *c.wlr_xcursor_manager = undefined;
pub var xwayland: ?*c.wlr_xwayland = null;
pub var tree: Trees = .{};

pub var cfg: conf.Config = undefined;
pub var th: theme.Theme = .{};

pub var outputs: std.ArrayList(*Output) = .empty;
/// Most recently used first.
pub var views: std.ArrayList(*View) = .empty;
pub var layers: std.ArrayList(*Layer) = .empty;
pub var focused: ?*View = null;
pub var desk: usize = 0;
pub var next_id: u32 = 1;
pub var locked = false;
pub var quitting = false;

pub fn desks() usize {
    return @intCast(cfg.s.desktops);
}

pub fn outputAt(x: f64, y: f64) ?*Output {
    const o = c.wlr_output_layout_output_at(layout, x, y) orelse return if (outputs.items.len > 0) outputs.items[0] else null;
    for (outputs.items) |out| if (out.out == @as(*c.wlr_output, @ptrCast(o))) return out;
    return null;
}
pub fn cursorOutput() ?*Output {
    return outputAt(cursor.x, cursor.y);
}

pub fn ownerOf(node: *c.wlr_scene_node) ?*Owner {
    var n: ?*c.wlr_scene_node = node;
    while (n) |x| {
        if (x.data) |d| return @ptrCast(@alignCast(d));
        const p: ?*c.wlr_scene_tree = @ptrCast(x.parent);
        n = if (p) |t| &t.node else null;
    }
    return null;
}

pub fn rgba(col: u32, a: f32) [4]f32 {
    const f = struct {
        fn f(v: u32) f32 {
            return @as(f32, @floatFromInt(v & 255)) / 255;
        }
    }.f;
    return .{ f(col >> 16) * a, f(col >> 8) * a, f(col) * a, a };
}

/// Runs a shell command on its own, so it outlives us and leaves no zombie.
pub fn spawn(cmd: []const u8) void {
    _ = spawnPid(cmd, true);
}
/// A command from the settings. With two graphics cards the shell looks up
/// whether that program asks for the stronger one.
pub fn spawnOwn(cmd: []const u8) void {
    var b: [200]u8 = undefined;
    if (@import("common").gpu.words(&b).len == 0) return spawn(cmd);
    const q = std.mem.replaceOwned(u8, gpa, cmd, "'", "'\\''") catch return spawn(cmd);
    defer gpa.free(q);
    const z = std.fmt.allocPrint(gpa, "exec {s} start '{s}'", .{ std.posix.getenv("DEN_ROOM_SHELL") orelse "den-room-shell", q }) catch return spawn(cmd);
    defer gpa.free(z);
    spawn(z);
}
pub fn spawnPid(cmd: []const u8, detach: bool) i32 {
    const z = gpa.dupeZ(u8, cmd) catch return -1;
    defer gpa.free(z);
    const pid = std.c.fork();
    if (pid != 0) {
        if (pid > 0 and detach) _ = std.c.waitpid(pid, null, 0);
        return pid;
    }
    if (detach) {
        _ = std.c.setsid();
        if (std.c.fork() != 0) std.c._exit(0);
    }
    var none = std.posix.sigemptyset();
    std.posix.sigprocmask(std.posix.SIG.SETMASK, &none, null);
    // Give programs the normal limit back.
    if (old_nofile.max != 0) std.posix.setrlimit(.NOFILE, old_nofile) catch {};
    const argv = [_:null]?[*:0]const u8{ "/bin/sh", "-c", z };
    _ = std.c.execve("/bin/sh", &argv, std.c.environ);
    std.c._exit(127);
}
pub var old_nofile: std.posix.rlimit = .{ .cur = 0, .max = 0 };
