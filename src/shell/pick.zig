//! Asks for a file in the same window every other program gets: the desktop
//! portal, which opens Den Penthouse or whatever else is set up for it.
const std = @import("std");
const bus = @import("bus.zig");
const run = @import("run.zig");
const pict = @import("pict.zig");
const gpa = std.heap.c_allocator;

pub const kinds = [_][]const u8{ ".jpg", ".jpeg", ".png", ".webp", ".avif", ".heic", ".heif", ".jxl", ".tif", ".tiff", ".bmp", ".gif", ".svg" };

/// The path, or null with what went wrong. Both empty when nothing was chosen.
pub const Answer = *const fn (?[]const u8, []const u8) void;
const Request = "org.freedesktop.portal.Request";
var answer: ?Answer = null;
var token: [40]u8 = undefined;
var token_n: usize = 0;
var ready = false;
var count: u32 = 0;

pub fn picture(folder: []const u8, f: Answer) void {
    // A second click while the window is open does nothing.
    if (answer != null) return;
    answer = f;
    const l = &bus.session;
    if (!l.open(false)) return plain();
    if (!ready) {
        ready = true;
        l.takers.append(gpa, take) catch {};
    }
    var w: bus.Writer = .{ .a = gpa };
    defer w.b.deinit(gpa);
    w.str("type='signal',interface='" ++ Request ++ "',member='Response'");
    l.call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "AddMatch", "s", w.b.items, null, 0);
    w.b.clearRetainingCapacity();
    count += 1;
    token_n = (std.fmt.bufPrint(&token, "denroom{d}_{d}", .{ std.os.linux.getpid(), count }) catch return).len;
    body(&w, folder);
    l.call("org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop", "org.freedesktop.portal.FileChooser", "OpenFile", "ssa{sv}", w.b.items, opened, 0);
}
fn body(w: *bus.Writer, folder: []const u8) void {
    w.str("");
    w.str("Choose a background");
    const o = w.begin(8);
    w.entry("handle_token", "s");
    w.str(token[0..token_n]);
    w.entry("accept_label", "s");
    w.str("Use as background");
    w.entry("filters", "a(sa(us))");
    const fs = w.begin(8);
    for ([_][]const u8{ "Pictures", "All files" }, 0..) |n, i| {
        w.pad(8);
        w.str(n);
        const r = w.begin(8);
        if (i == 0) {
            w.pad(8);
            w.u32_(1);
            w.str("image/*");
        }
        for (if (i == 0) &kinds else &[_][]const u8{""}) |k| {
            w.pad(8);
            w.u32_(0);
            // Names from cameras are often in capitals.
            var b: [80]u8 = undefined;
            var n2: usize = 1;
            b[0] = '*';
            for (k) |ch| {
                const s = if (std.ascii.isAlphabetic(ch)) std.fmt.bufPrint(b[n2..], "[{c}{c}]", .{ ch, std.ascii.toUpper(ch) }) catch break else std.fmt.bufPrint(b[n2..], "{c}", .{ch}) catch break;
                n2 += s.len;
            }
            w.str(b[0..n2]);
        }
        w.end(r);
    }
    w.end(fs);
    if (folder.len > 0) {
        w.entry("current_folder", "ay");
        const a = w.begin(1);
        for (folder) |ch| w.byte(ch);
        w.byte(0);
        w.end(a);
    }
    w.end(o);
}
fn opened(m: ?*const bus.Msg, _: usize) void {
    if (m == null and answer != null) plain();
}
fn take(_: *bus.Line, m: *const bus.Msg) bool {
    if (m.kind != 4 or !std.mem.eql(u8, m.iface, Request) or !std.mem.eql(u8, m.member, "Response")) return false;
    if (token_n == 0 or !std.mem.endsWith(u8, m.path, token[0..token_n])) return false;
    const got = first(m) catch null;
    done(got, "");
    return true;
}
/// The first file in the answer.
fn first(m: *const bus.Msg) !?[]const u8 {
    var r: bus.Reader = .{ .d = m.body };
    if (try r.u32_() != 0) return null;
    const e = try r.array(8);
    while (r.i < e) {
        try r.pad(8);
        const k = try r.str();
        const s = try r.sig();
        if (std.mem.eql(u8, k, "uris") and std.mem.eql(u8, s, "as")) {
            const z = try r.array(4);
            return if (r.i < z) try r.str() else null;
        }
        _ = try r.skip(s, 0);
    }
    return null;
}
fn done(p: ?[]const u8, why: []const u8) void {
    const f = answer orelse return;
    answer = null;
    f(p, why);
}
/// Without a portal: the choosers that other desktops bring.
fn plain() void {
    run.ask("command -v kdialog >/dev/null && { kdialog --getopenfilename \"$HOME\"; echo; exit; }; command -v zenity >/dev/null && { zenity --file-selection; echo; exit; }; echo none", "", 0, onPlain);
}
fn onPlain(t: []const u8, _: usize) void {
    const s = std.mem.trim(u8, t, "\r\n");
    if (std.mem.eql(u8, s, "none")) return done(null, "No program for choosing files answered. Type the path instead.");
    done(if (s.len > 0) s else null, "");
}
test body {
    var w: bus.Writer = .{ .a = gpa };
    defer w.b.deinit(gpa);
    body(&w, "/tmp/a b");
    var r: bus.Reader = .{ .d = w.b.items };
    _ = try r.str();
    _ = try r.str();
    _ = try r.skip("a{sv}", 0);
    try std.testing.expectEqual(w.b.items.len, r.i);
}
