//! What is there on this computer.
const std = @import("std");

pub fn file(p: []const u8) bool {
    std.fs.cwd().access(p, .{}) catch return false;
    return true;
}
/// Whether the first word of a command is a program that can be started.
pub fn program(cmd: []const u8) bool {
    const n = cmd[0 .. std.mem.indexOfAny(u8, cmd, " \t") orelse cmd.len];
    if (n.len == 0) return false;
    if (std.mem.indexOfScalar(u8, n, '/') != null) return runs(n);
    var it = std.mem.tokenizeScalar(u8, std.posix.getenv("PATH") orelse "/usr/local/bin:/usr/bin:/bin", ':');
    var b: [std.fs.max_path_bytes]u8 = undefined;
    while (it.next()) |d| if (runs(std.fmt.bufPrint(&b, "{s}/{s}", .{ d, n }) catch continue)) return true;
    return false;
}
fn runs(p: []const u8) bool {
    std.posix.access(p, std.posix.X_OK) catch return false;
    const st = std.fs.cwd().statFile(p) catch return false;
    return st.kind == .file;
}
test "programs are found by name and by path" {
    try std.testing.expect(program("sh -c true"));
    try std.testing.expect(program("/bin/sh"));
    try std.testing.expect(!program("no-such-program-here"));
    try std.testing.expect(!program("/bin"));
    try std.testing.expect(!program(""));
}
