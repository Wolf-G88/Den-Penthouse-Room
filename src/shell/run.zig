//! Helper programs, run in the background with their answer read as it comes.
const std = @import("std");
const posix = std.posix;
const gpa = std.heap.c_allocator;

pub const Job = struct { fd: i32, pid: i32, out: std.ArrayList(u8) = .empty, ctx: usize, done: *const fn ([]const u8, usize) void };
pub var jobs: std.ArrayList(*Job) = .empty;

/// Starts a program that lives on by itself.
pub fn spawn(cmd: []const u8) void {
    const z = gpa.dupeZ(u8, cmd) catch return;
    defer gpa.free(z);
    const pid = std.c.fork();
    if (pid != 0) {
        if (pid > 0) _ = std.c.waitpid(pid, null, 0);
        return;
    }
    _ = std.c.setsid();
    if (std.c.fork() != 0) std.c._exit(0);
    exec(z);
}
fn exec(z: [*:0]const u8) noreturn {
    const dfl: posix.Sigaction = .{ .handler = .{ .handler = posix.SIG.DFL }, .mask = posix.sigemptyset(), .flags = 0 };
    posix.sigaction(posix.SIG.PIPE, &dfl, null);
    const argv = [_:null]?[*:0]const u8{ "/bin/sh", "-c", z };
    _ = std.c.execve("/bin/sh", &argv, std.c.environ);
    std.c._exit(127);
}
/// Runs a command and hands over what it printed. `input` goes to it first,
/// so passwords never appear in a command line.
pub fn ask(cmd: []const u8, input: []const u8, ctx: usize, done: *const fn ([]const u8, usize) void) void {
    const z = gpa.dupeZ(u8, cmd) catch return;
    defer gpa.free(z);
    const p = posix.pipe2(.{ .CLOEXEC = true }) catch return;
    const q = posix.pipe2(.{ .CLOEXEC = true }) catch return;
    const pid = std.c.fork();
    if (pid == 0) {
        posix.dup2(p[1], 1) catch {};
        posix.dup2(q[0], 0) catch {};
        exec(z);
    }
    posix.close(p[1]);
    posix.close(q[0]);
    _ = posix.write(q[1], input) catch 0;
    posix.close(q[1]);
    if (pid < 0) return posix.close(p[0]);
    const j = gpa.create(Job) catch return;
    j.* = .{ .fd = p[0], .pid = pid, .ctx = ctx, .done = done };
    jobs.append(gpa, j) catch {};
}
/// The job's pipe has something, or has closed.
pub fn ready(j: *Job) void {
    var b: [8192]u8 = undefined;
    const n = posix.read(j.fd, &b) catch 0;
    if (n > 0 and j.out.items.len < 1 << 20) {
        j.out.appendSlice(gpa, b[0..n]) catch {};
        return;
    }
    posix.close(j.fd);
    _ = std.c.waitpid(j.pid, null, 0);
    for (jobs.items, 0..) |x, i| if (x == j) {
        _ = jobs.swapRemove(i);
        break;
    };
    j.done(j.out.items, j.ctx);
    j.out.deinit(gpa);
    gpa.destroy(j);
}
pub fn ignore(_: []const u8, _: usize) void {}

/// Puts text safely inside a shell command.
pub fn quote(a: std.mem.Allocator, s: []const u8) []const u8 {
    var o: std.ArrayList(u8) = .empty;
    o.append(a, '\'') catch return "''";
    for (s) |ch| if (ch == '\'') o.appendSlice(a, "'\\''") catch {} else if (ch != 0) o.append(a, ch) catch {};
    o.append(a, '\'') catch {};
    return o.items;
}
test "quoting" {
    var ar = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer ar.deinit();
    try std.testing.expectEqualStrings("'a'\\''b; rm $x'", quote(ar.allocator(), "a'b; rm $x"));
}

// Other things to wait for

const Watch = struct { fd: i32, f: *const fn (usize) void, ctx: usize };
pub var watches: std.ArrayList(Watch) = .empty;
/// Calls `f` whenever `fd` has something to read.
pub fn watch(fd: i32, f: *const fn (usize) void, ctx: usize) void {
    watches.append(gpa, .{ .fd = fd, .f = f, .ctx = ctx }) catch {};
}
pub fn unwatch(fd: i32) void {
    for (watches.items, 0..) |w, i| if (w.fd == fd) {
        _ = watches.swapRemove(i);
        return;
    };
}
const Timer = struct { at: i64, f: *const fn (usize) void, ctx: usize };
var timers: std.ArrayList(Timer) = .empty;
/// Calls `f` once, later. The same `f` and `ctx` again moves it.
pub fn after(ms: i64, f: *const fn (usize) void, ctx: usize) void {
    cancel(f, ctx);
    timers.append(gpa, .{ .at = std.time.milliTimestamp() + ms, .f = f, .ctx = ctx }) catch {};
}
pub fn cancel(f: *const fn (usize) void, ctx: usize) void {
    for (timers.items, 0..) |t, i| if (t.f == f and t.ctx == ctx) {
        _ = timers.swapRemove(i);
        return;
    };
}
/// Runs what is due and returns how long until the next one, or -1.
pub fn tick() i32 {
    while (true) {
        const now = std.time.milliTimestamp();
        var next: i64 = std.math.maxInt(i64);
        const due = for (timers.items, 0..) |t, i| {
            if (t.at <= now) break i;
            next = @min(next, t.at);
        } else return if (timers.items.len == 0) -1 else @intCast(@min(next - now, 60_000));
        const t = timers.swapRemove(due);
        t.f(t.ctx);
    }
}
