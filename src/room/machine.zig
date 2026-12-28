//! Restart, shut down and sleep. The command from the settings counts first,
//! then systemd, then elogind. Without any of them Room asks the kernel
//! itself, which only root may do.
const std = @import("std");
const linux = std.os.linux;
const S = @import("server.zig");
const c = @import("c.zig").c;
const common = @import("common");
const ipc = @import("ipc.zig");
const lock = @import("lock.zig");

pub const What = enum { restart, @"shut-down", sleep, hibernate };

/// Nothing like logind is there: buttons, the lid and locking before sleep
/// are up to us alone. Its folders say nothing: a system without it may make
/// them for other programs, as ZigOS does. Looked up once.
pub fn alone() bool {
    if (known == null) known = !common.have.file("/run/systemd/system") and !common.have.program("loginctl") and !answers();
    return known.?;
}
var known: ?bool = null;
fn answers() bool {
    var bus = common.dbus.Bus.system() catch return false;
    defer {
        std.posix.close(bus.fd);
        bus.in.deinit(S.gpa);
    }
    return bus.hasOwner("org.freedesktop.login1");
}

const Way = union(enum) { own: []const u8, tool: []const u8, kernel, none };
fn way(set: []const u8, systemd: bool, elogind: bool, root: bool) Way {
    if (set.len > 0) return .{ .own = set };
    if (systemd) return .{ .tool = "systemctl" };
    if (elogind) return .{ .tool = "loginctl" };
    return if (root) .kernel else .none;
}

pub fn do(w: What) void {
    const s = &S.cfg.s;
    const how = way(switch (w) {
        .restart => s.system_restart,
        .@"shut-down" => s.system_shut_down,
        .sleep => s.system_sleep,
        .hibernate => s.system_hibernate,
    }, common.have.program("systemctl"), common.have.program("loginctl"), linux.geteuid() == 0);
    if (how == .none) return ipc.tell("do notice The computer was not switched|Room found no way to do that here. The commands for it can be set in room.conf: system.restart, system.shut_down and system.sleep.");
    // Elsewhere logind tells us in time, see sleep.zig.
    if ((w == .sleep or w == .hibernate) and alone() and s.lock_sleep and !S.locked and lock.ready()) {
        waiting = w;
        lock.on_locked = covered;
        lock.ask();
        if (timer == null) timer = c.wl_event_loop_add_timer(S.loop, onTimer, null);
        // Should the lock fail, it goes to sleep all the same.
        _ = c.wl_event_source_timer_update(timer, 4000);
        return;
    }
    carryOut(w, how);
}
var waiting: ?What = null;
var timer: ?*c.wl_event_source = null;
fn covered() void {
    // One more moment for the lock to be drawn.
    if (waiting != null) _ = c.wl_event_source_timer_update(timer, 250);
}
fn onTimer(_: ?*anyopaque) callconv(.c) c_int {
    const w = waiting orelse return 0;
    waiting = null;
    lock.on_locked = null;
    const s = &S.cfg.s;
    carryOut(w, way(if (w == .sleep) s.system_sleep else s.system_hibernate, common.have.program("systemctl"), common.have.program("loginctl"), linux.geteuid() == 0));
    return 0;
}
fn carryOut(w: What, how: Way) void {
    var b: [1200]u8 = undefined;
    // Levels are kept before the sound system goes.
    const first = if (w == .restart or w == .@"shut-down") "den-room-levels save; " else "";
    const cmd = switch (how) {
        .own => |t| std.fmt.bufPrint(&b, "{s}{s}", .{ first, t }),
        .tool => |t| std.fmt.bufPrint(&b, "{s}{s} {s}", .{ first, t, switch (w) {
            .restart => "reboot",
            .@"shut-down" => "poweroff",
            .sleep => "suspend",
            .hibernate => if (std.mem.eql(u8, t, "systemctl")) "hibernate || systemctl suspend" else "hibernate || loginctl suspend",
        } }),
        .kernel => std.fmt.bufPrint(&b, "{s}exec den-room kernel {s}", .{ first, @tagName(w) }),
        .none => return,
    } catch return;
    S.spawn(cmd);
}

/// `den-room kernel ...`: in a process of its own, since sleeping lasts.
pub fn kernel(word: []const u8) u8 {
    const w = std.meta.stringToEnum(What, word) orelse return 1;
    switch (w) {
        .sleep, .hibernate => {
            linux.sync();
            write("/sys/power/state", if (w == .sleep) "mem" else "disk") catch write("/sys/power/state", "freeze") catch |e| return failed(e);
        },
        .restart, .@"shut-down" => {
            linux.sync();
            // Puts every disk into a clean state, as unmounting would.
            write("/proc/sysrq-trigger", "u") catch {};
            std.Thread.sleep(500 * std.time.ns_per_ms);
            linux.sync();
            const r = linux.reboot(.MAGIC1, .MAGIC2, if (w == .restart) .RESTART else .POWER_OFF, null);
            if (linux.E.init(r) != .SUCCESS) return failed(error.Refused);
        },
    }
    return 0;
}
fn write(p: []const u8, t: []const u8) !void {
    const f = try std.fs.cwd().openFile(p, .{ .mode = .write_only });
    defer f.close();
    try f.writeAll(t);
}
fn failed(e: anyerror) u8 {
    std.log.err("the kernel did not do it: {s}", .{@errorName(e)});
    return 1;
}

test "the way to switch off" {
    const eq = std.testing.expectEqualStrings;
    try eq("off now", way("off now", true, true, true).own);
    try eq("systemctl", way("", true, true, true).tool);
    try eq("loginctl", way("", false, true, true).tool);
    try std.testing.expect(way("", false, false, true) == .kernel);
    try std.testing.expect(way("", false, false, false) == .none);
}
