//! The power button, the sleep button and the lid. While the desktop runs it
//! asks the system (logind) to leave these to it. If the desktop is gone, so is
//! that, and the system's own rules count again.
const std = @import("std");
const C = @import("c.zig");
const c = C.c;
const S = @import("server.zig");
const common = @import("common");
const conf = common.conf;
const dbus = common.dbus;
const output = @import("output.zig");
const lock = @import("lock.zig");
const ipc = @import("ipc.zig");
const leave = @import("leave.zig");
const machine = @import("machine.zig");

var bus: ?dbus.Bus = null;
var source: ?*c.wl_event_source = null;
/// Held open, this keeps the system from acting too.
var ours: i32 = -1;
/// There is no logind to ask, so nobody else acts either.
var alone = false;
fn mine() bool {
    return alone or ours >= 0;
}

pub fn init() void {
    timer = c.wl_event_loop_add_timer(S.loop, tick, null);
    alone = machine.alone();
    if (alone) return std.log.info("no logind here: the power button and the lid are up to Room", .{});
    claim() catch |e| std.log.warn("the power button and the lid stay with the system: {s}", .{@errorName(e)});
}
fn claim() !void {
    bus = try dbus.Bus.systemFds();
    var b: [400]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&b);
    var w: dbus.Writer = .{ .a = fixed.allocator() };
    try w.b.ensureTotalCapacity(w.a, 300);
    w.str("handle-power-key:handle-suspend-key:handle-lid-switch");
    w.str("Den Penthouse Room");
    w.str("Settings, Power says what they do");
    w.str("block");
    _ = try bus.?.send(.{ .kind = 1, .dest = "org.freedesktop.login1", .path = "/org/freedesktop/login1", .iface = "org.freedesktop.login1.Manager", .member = "Inhibit", .sig = "ssss" }, w.b.items);
    source = c.wl_event_loop_add_fd(S.loop, bus.?.fd, c.WL_EVENT_READABLE, onBus, null);
}
fn onBus(_: c_int, _: u32, _: ?*anyopaque) callconv(.c) c_int {
    const b = &bus.?;
    if (b.fillFd() catch return drop("the system bus went away")) |fd| {
        ours = fd;
        if (closed) lidAct();
        return drop(null);
    }
    while (b.next() catch return drop("the system bus made no sense")) |m| {
        defer m.deinit();
        if (m.kind == 3) return drop("logind refused");
    }
    return 0;
}
fn drop(why: ?[]const u8) c_int {
    if (why) |t| std.log.warn("the power button and the lid stay with the system: {s}", .{t});
    _ = c.wl_event_source_remove(source);
    source = null;
    std.posix.close(bus.?.fd);
    bus.?.in.deinit(S.gpa);
    bus = null;
    return 0;
}

const Press = conf.Press;
/// Either button. True when the key was one of them.
pub fn key(sym: u32) bool {
    const power = sym == c.XKB_KEY_XF86PowerOff;
    if (!power and sym != c.XKB_KEY_XF86Sleep) return false;
    // The press that woke the computer is not meant to do anything else.
    if (!mine() or now() - woke < 2000) return true;
    const s = &S.cfg.s;
    const ac = common.supply.read().ac;
    do(if (power) (if (ac) s.power_button_ac else s.power_button_battery) else (if (ac) s.power_sleep_ac else s.power_sleep_battery));
    return true;
}
fn do(p: Press) void {
    switch (p) {
        .nothing => {},
        .@"screen-off" => output.sleep(true),
        .lock => lock.ask(),
        .sleep => machine.do(.sleep),
        .hibernate => machine.do(.hibernate),
        .restart => leave.ask(.restart),
        .@"shut-down" => leave.ask(.@"shut-down"),
        // Behind the lock nobody would see the question.
        .ask => if (!S.locked) ipc.tell("do power"),
    }
}

// The lid

var closed = false;
/// What closing it did.
var done: Press = .nothing;
var timer: ?*c.wl_event_source = null;

/// The lid is shut and there is no other screen to look at.
pub fn inTheDark() bool {
    return closed and !output.another();
}
pub fn lid(shut: bool) void {
    if (shut == closed) return;
    closed = shut;
    if (!mine()) return;
    if (!shut) {
        _ = c.wl_event_source_timer_update(timer, 0);
        output.panels(true);
        return;
    }
    done = .nothing;
    lidAct();
}
fn lidAct() void {
    const s = &S.cfg.s;
    var want = if (common.supply.read().ac) s.power_lid_ac else s.power_lid_battery;
    // In use with another screen: only the laptop's own goes dark.
    if (want != .nothing and output.another()) want = .@"screen-off";
    const again = want == .sleep or want == .hibernate;
    if (again or want != done) {
        done = want;
        output.panels(want == .nothing or again);
        if (want == .lock) lock.ask();
        if (want != .@"screen-off" and want != .lock) do(want);
    }
    // Looked at again while it is shut: the plug may be pulled, and a computer
    // that wakes up in a bag has to go back to sleep.
    _ = c.wl_event_source_timer_update(timer, 30_000);
}
fn tick(_: ?*anyopaque) callconv(.c) c_int {
    if (closed) lidAct();
    return 0;
}

// Sleep, noticed by the clock that goes on during it

var slept: i64 = 0;
var woke: i64 = -10_000;
fn clock(id: std.posix.clockid_t) i64 {
    const t = std.posix.clock_gettime(id) catch return 0;
    return t.sec * 1000 + @divTrunc(t.nsec, 1_000_000);
}
fn now() i64 {
    return clock(.MONOTONIC);
}
/// Called for every key and mouse movement.
pub fn alive() void {
    const gap = clock(.BOOTTIME) - now();
    if (gap - slept > 1000) woke = now();
    slept = gap;
}
