//! Screen lock, through any lock program that speaks ext-session-lock.
//! If that program crashes the screen stays covered and it is started again,
//! so nobody gets in and nobody is stuck in front of a dead screen.
const std = @import("std");
const C = @import("c.zig");
const c = C.c;
const hook = C.hook;
const S = @import("server.zig");
const input = @import("input.zig");
const gpa = S.gpa;

const zl = std.mem.zeroes(c.wl_listener);
var links = struct { new: c.wl_listener = zl, surface: c.wl_listener = zl, unlock: c.wl_listener = zl, destroy: c.wl_listener = zl }{};
var cur: ?*c.wlr_session_lock_v1 = null;
var cover: ?*c.wlr_scene_rect = null;
var again: *c.wl_event_source = undefined;

const Surf = struct {
    s: *c.wlr_session_lock_surface_v1,
    l_map: c.wl_listener = zl,
    l_destroy: c.wl_listener = zl,
    fn onMap(u: *Surf, _: ?*anyopaque) void {
        input.keyboardForce(u.s.surface);
        input.refreshPointer();
    }
    fn onDestroy(u: *Surf, _: ?*anyopaque) void {
        C.unhookAll(u);
        gpa.destroy(u);
    }
};

pub fn init() void {
    const m: *c.wlr_session_lock_manager_v1 = c.wlr_session_lock_manager_v1_create(S.display);
    hook(&links, "new", &m.events.new_lock, onNew);
    again = c.wl_event_loop_add_timer(S.loop, retry, null).?;
}
pub fn ask() void {
    if (S.locked) return;
    const cmd = S.cfg.s.apps_lock;
    const first = cmd[0 .. std.mem.indexOfScalar(u8, cmd, ' ') orelse cmd.len];
    var b: [4000]u8 = undefined;
    var w: [3000]u8 = undefined;
    S.spawn(std.fmt.bufPrint(&b, "command -v {s} >/dev/null && {{ {s} }}; exec notify-send 'The screen was not locked' 'No lock program is installed. Install swaylock.'", .{ first, worded(&w) }) catch return);
}
/// The lock command. The one Room comes with also shows its ring all the time
/// and what to do below it. Without that picture it locks all the same.
fn worded(b: []u8) []const u8 {
    const cmd = S.cfg.s.apps_lock;
    var w = std.Io.Writer.fixed(b);
    if (std.mem.eql(u8, cmd, (@TypeOf(S.cfg.s){}).apps_lock)) put(&w) catch {
        w = .fixed(b);
    };
    w.print("exec {s}", .{cmd}) catch return cmd;
    if (w.end > cmd.len + 5) w.writeAll(" --indicator-idle-visible -s center $i") catch return cmd;
    w.writeAll(";") catch return cmd;
    return w.buffered();
}
fn put(w: *std.Io.Writer) !void {
    try w.writeAll("i=;");
    for (S.outputs.items) |o| {
        const n = std.mem.span(o.out.*.name);
        for (n) |x| if (!std.ascii.isAlphanumeric(x) and x != '-' and x != '_') return error.Name;
        const k: i32 = @intFromFloat(@ceil(o.out.*.scale));
        try w.print(" f=$XDG_RUNTIME_DIR/den-room-lock-{d}.png; timeout 1 {s} lock-words \"$f\" {d} && i=\"$i -i {s}:$f\";", .{ k, std.posix.getenv("DEN_ROOM_SHELL") orelse "den-room-shell", k, n });
    }
    try w.writeAll(" ");
}
fn retry(_: ?*anyopaque) callconv(.c) c_int {
    if (S.locked and cur == null) {
        var w: [3000]u8 = undefined;
        S.spawn(worded(&w));
        _ = c.wl_event_source_timer_update(again, 3000);
    }
    return 0;
}
fn onNew(_: *@TypeOf(links), d: ?*anyopaque) void {
    const k: *c.wlr_session_lock_v1 = @ptrCast(@alignCast(d));
    if (cur != null) return c.wlr_session_lock_v1_destroy(k);
    cur = k;
    hook(&links, "surface", &k.events.new_surface, onSurface);
    hook(&links, "unlock", &k.events.unlock, onUnlock);
    hook(&links, "destroy", &k.events.destroy, onDestroy);
    S.locked = true;
    if (cover == null) {
        const col = S.rgba(S.th.scene_bottom, 1);
        cover = c.wlr_scene_rect_create(S.tree.lock, 65535, 65535, &col);
        if (cover) |r| {
            c.wlr_scene_node_set_position(&r.node, -32768, -32768);
            c.wlr_scene_node_lower_to_bottom(&r.node);
        }
    }
    c.wlr_scene_node_set_enabled(&S.tree.lock.node, true);
    @import("overview.zig").close();
    c.wlr_seat_keyboard_notify_clear_focus(S.seat);
    c.wlr_seat_pointer_notify_clear_focus(S.seat);
    c.wlr_session_lock_v1_send_locked(k);
}
fn onSurface(_: *@TypeOf(links), d: ?*anyopaque) void {
    const s: *c.wlr_session_lock_surface_v1 = @ptrCast(@alignCast(d));
    const u = gpa.create(Surf) catch return;
    u.* = .{ .s = s };
    const t: *c.wlr_scene_tree = c.wlr_scene_subsurface_tree_create(S.tree.lock, s.surface) orelse return;
    for (S.outputs.items) |o| if (o.out == @as(*c.wlr_output, @ptrCast(s.output))) {
        c.wlr_scene_node_set_position(&t.node, o.full.x, o.full.y);
        _ = c.wlr_session_lock_surface_v1_configure(s, @intCast(o.full.width), @intCast(o.full.height));
    };
    hook(u, "l_map", &s.surface.*.events.map, Surf.onMap);
    hook(u, "l_destroy", &s.events.destroy, Surf.onDestroy);
}
fn drop() void {
    C.unhook(&links.surface);
    C.unhook(&links.unlock);
    C.unhook(&links.destroy);
    cur = null;
}
fn onUnlock(_: *@TypeOf(links), _: ?*anyopaque) void {
    drop();
    S.locked = false;
    c.wlr_scene_node_set_enabled(&S.tree.lock.node, false);
    c.wlr_seat_keyboard_notify_clear_focus(S.seat);
    if (S.focused) |f| input.keyboardTo(f.surface());
    input.refreshPointer();
}
fn onDestroy(_: *@TypeOf(links), _: ?*anyopaque) void {
    drop();
    // Gone without unlocking: it crashed.
    _ = c.wl_event_source_timer_update(again, 300);
}
