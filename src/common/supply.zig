//! Where the power comes from, straight from the kernel.
const std = @import("std");

pub const Supply = struct {
    /// Plugged in, or a computer without a battery.
    ac: bool = true,
    battery: bool = false,
};
pub fn read() Supply {
    return from("/sys/class/power_supply");
}
fn from(dir: []const u8) Supply {
    var d = std.fs.cwd().openDir(dir, .{ .iterate = true }) catch return .{};
    defer d.close();
    var plugged = false;
    var drained = false;
    var battery = false;
    var it = d.iterate();
    while (it.next() catch null) |e| {
        var b: [3][32]u8 = undefined;
        // Those of a mouse or a headset say Device here.
        if (std.mem.eql(u8, value(d, e.name, "scope", &b[0]), "Device")) continue;
        if (std.mem.eql(u8, value(d, e.name, "type", &b[1]), "Battery")) {
            battery = true;
            drained = drained or std.mem.eql(u8, value(d, e.name, "status", &b[2]), "Discharging");
        } else plugged = plugged or std.mem.eql(u8, value(d, e.name, "online", &b[2]), "1");
    }
    return .{ .ac = plugged or !battery or !drained, .battery = battery };
}
fn value(d: std.fs.Dir, name: []const u8, key: []const u8, b: []u8) []const u8 {
    var p: [300]u8 = undefined;
    const t = d.readFile(std.fmt.bufPrint(&p, "{s}/{s}", .{ name, key }) catch return "", b) catch return "";
    return std.mem.trim(u8, t, " \n");
}

test "plugged in or not" {
    const t = std.testing;
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var b: [std.fs.max_path_bytes]u8 = undefined;
    const p = try tmp.dir.realpath(".", &b);
    try t.expectEqual(Supply{ .ac = true, .battery = false }, from(p));
    const put = struct {
        fn f(d: std.fs.Dir, n: []const u8, v: []const u8) !void {
            try d.makePath(std.fs.path.dirname(n).?);
            try d.writeFile(.{ .sub_path = n, .data = v });
        }
    }.f;
    try put(tmp.dir, "hid/type", "Battery\n");
    try put(tmp.dir, "hid/scope", "Device\n");
    try put(tmp.dir, "hid/status", "Discharging\n");
    try t.expectEqual(Supply{ .ac = true, .battery = false }, from(p));
    try put(tmp.dir, "BAT0/type", "Battery\n");
    try put(tmp.dir, "BAT0/status", "Discharging\n");
    try put(tmp.dir, "AC/type", "Mains\n");
    try put(tmp.dir, "AC/online", "0\n");
    try t.expectEqual(Supply{ .ac = false, .battery = true }, from(p));
    try put(tmp.dir, "AC/online", "1\n");
    try t.expectEqual(Supply{ .ac = true, .battery = true }, from(p));
    try put(tmp.dir, "AC/online", "0\n");
    try put(tmp.dir, "BAT0/status", "Full\n");
    try t.expectEqual(Supply{ .ac = true, .battery = true }, from(p));
}
