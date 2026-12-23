//! Processor, memory, network, disk and battery, straight from the kernel.
const std = @import("std");
const gpa = std.heap.c_allocator;

pub const max_cores = 256;
pub var cores: usize = 0;
pub var core: [max_cores]f32 = @splat(0);
pub var total: f32 = 0;
var last: [max_cores + 1][2]u64 = @splat(.{ 0, 0 });
pub var mem_used: u64 = 0;
pub var mem_all: u64 = 1;
pub var swap_used: u64 = 0;
pub var swap_all: u64 = 0;
pub var down: f64 = 0;
pub var up: f64 = 0;
var net_last: [2]u64 = .{ 0, 0 };
var net_time: i64 = 0;
pub const hist_len = 60;
pub var hist: [hist_len][2]f32 = @splat(.{ 0, 0 });
pub var disk_used: u64 = 0;
pub var disk_all: u64 = 1;
pub var disk_free: u64 = 0;
pub var battery: ?struct { pct: u32, charging: bool } = null;
pub var uptime: u64 = 0;

fn file(path: []const u8, b: []u8) []const u8 {
    const f = std.fs.cwd().openFile(path, .{}) catch return "";
    defer f.close();
    const n = f.readAll(b) catch return "";
    return std.mem.trimRight(u8, b[0..n], "\n ");
}
pub fn sample() void {
    var big: [32768]u8 = undefined;
    cpu(file("/proc/stat", &big));
    memory(file("/proc/meminfo", &big));
    network(file("/proc/net/dev", &big));
    const u = file("/proc/uptime", &big);
    uptime = std.fmt.parseInt(u64, u[0 .. std.mem.indexOfScalar(u8, u, '.') orelse 0], 10) catch 0;
}
fn cpu(t: []const u8) void {
    var it = std.mem.splitScalar(u8, t, '\n');
    var n: usize = 0;
    while (it.next()) |l| {
        if (!std.mem.startsWith(u8, l, "cpu")) break;
        var f = std.mem.tokenizeScalar(u8, l, ' ');
        const name = f.next().?;
        const slot = if (name.len == 3) max_cores else n;
        if (slot > max_cores or (name.len > 3 and n >= max_cores)) break;
        var all: u64 = 0;
        var idle: u64 = 0;
        var i: usize = 0;
        while (f.next()) |v| : (i += 1) {
            if (i >= 8) break;
            const x = std.fmt.parseInt(u64, v, 10) catch 0;
            all += x;
            if (i == 3 or i == 4) idle += x;
        }
        const da = all -| last[slot][0];
        const di = idle -| last[slot][1];
        const use: f32 = if (da == 0 or last[slot][0] == 0) 0 else 1 - @as(f32, @floatFromInt(@min(di, da))) / @as(f32, @floatFromInt(da));
        last[slot] = .{ all, idle };
        if (slot == max_cores) total = use else {
            core[slot] = use;
            n += 1;
        }
    }
    cores = n;
}
fn memory(t: []const u8) void {
    var avail: u64 = 0;
    var sfree: u64 = 0;
    var it = std.mem.splitScalar(u8, t, '\n');
    while (it.next()) |l| {
        var f = std.mem.tokenizeAny(u8, l, " :");
        const k = f.next() orelse continue;
        const v = (std.fmt.parseInt(u64, f.next() orelse "0", 10) catch 0) * 1024;
        if (std.mem.eql(u8, k, "MemTotal")) mem_all = @max(v, 1);
        if (std.mem.eql(u8, k, "MemAvailable")) avail = v;
        if (std.mem.eql(u8, k, "SwapTotal")) swap_all = v;
        if (std.mem.eql(u8, k, "SwapFree")) sfree = v;
    }
    mem_used = mem_all -| avail;
    swap_used = swap_all -| sfree;
}
fn network(t: []const u8) void {
    var rx: u64 = 0;
    var tx: u64 = 0;
    var it = std.mem.splitScalar(u8, t, '\n');
    while (it.next()) |l| {
        const col = std.mem.indexOfScalar(u8, l, ':') orelse continue;
        const n = std.mem.trim(u8, l[0..col], " ");
        // Real links only: traffic through virtual ones would count twice.
        if (n.len == 0 or !(n[0] == 'e' or n[0] == 'w' or std.mem.startsWith(u8, n, "usb") or std.mem.startsWith(u8, n, "ppp"))) continue;
        var f = std.mem.tokenizeScalar(u8, l[col + 1 ..], ' ');
        var i: usize = 0;
        while (f.next()) |v| : (i += 1) {
            if (i == 0) rx += std.fmt.parseInt(u64, v, 10) catch 0;
            if (i == 8) tx += std.fmt.parseInt(u64, v, 10) catch 0;
        }
    }
    const now = std.time.milliTimestamp();
    const dt = @as(f64, @floatFromInt(@max(1, now - net_time))) / 1000;
    if (net_time != 0) {
        down = @as(f64, @floatFromInt(rx -| net_last[0])) / dt;
        up = @as(f64, @floatFromInt(tx -| net_last[1])) / dt;
        std.mem.copyForwards([2]f32, hist[0 .. hist_len - 1], hist[1..]);
        hist[hist_len - 1] = .{ @floatCast(down), @floatCast(up) };
    }
    net_last = .{ rx, tx };
    net_time = now;
}

const Statfs = extern struct { type: c_long, bsize: c_long, blocks: c_ulong, bfree: c_ulong, bavail: c_ulong, rest: [12]c_ulong };
extern fn statfs(path: [*:0]const u8, out: *Statfs) c_int;
/// Things that change slowly.
pub fn slow() void {
    var s: Statfs = undefined;
    if (statfs("/", &s) == 0) {
        const b: u64 = @intCast(s.bsize);
        disk_all = @max(1, s.blocks * b);
        disk_used = (s.blocks - s.bfree) * b;
        disk_free = s.bavail * b;
    }
    battery = null;
    var d = std.fs.cwd().openDir("/sys/class/power_supply", .{ .iterate = true }) catch return;
    defer d.close();
    var it = d.iterate();
    while (it.next() catch null) |e| {
        if (!std.mem.startsWith(u8, e.name, "BAT")) continue;
        var pb: [200]u8 = undefined;
        var b: [64]u8 = undefined;
        const cap = file(std.fmt.bufPrint(&pb, "/sys/class/power_supply/{s}/capacity", .{e.name}) catch continue, &b);
        const pct = std.fmt.parseInt(u32, cap, 10) catch continue;
        const stat = file(std.fmt.bufPrint(&pb, "/sys/class/power_supply/{s}/status", .{e.name}) catch continue, &b);
        battery = .{ .pct = @min(pct, 100), .charging = !std.mem.eql(u8, stat, "Discharging") };
        return;
    }
}

/// "3.4 GB", "512 KB".
pub fn size(b: []u8, v: f64) []const u8 {
    const units = [_][]const u8{ "B", "KB", "MB", "GB", "TB" };
    var x = v;
    var i: usize = 0;
    while (x >= 1000 and i < units.len - 1) : (i += 1) x /= 1024;
    return (if (i == 0 or x >= 100) std.fmt.bufPrint(b, "{d:.0} {s}", .{ x, units[i] }) else std.fmt.bufPrint(b, "{d:.1} {s}", .{ x, units[i] })) catch "";
}
test "sizes" {
    var b: [32]u8 = undefined;
    try std.testing.expectEqualStrings("0 B", size(&b, 0));
    try std.testing.expectEqualStrings("1.5 KB", size(&b, 1536));
    try std.testing.expectEqualStrings("3.4 GB", size(&b, 3.4 * 1024 * 1024 * 1024));
}
test "a sample of this machine makes sense" {
    sample();
    sample();
    slow();
    try std.testing.expect(cores >= 1 and mem_used <= mem_all and total >= 0 and total <= 1 and disk_used <= disk_all);
}
