//! Reads picture files. JPEG, PNG, GIF and BMP are read here. Other kinds
//! (WebP, AVIF, HEIC, JPEG XL, TIFF, SVG...) are first turned into a PNG by
//! whichever picture program is installed, once, into ~/.cache/den-room. The
//! file itself is never changed.
const std = @import("std");
const posix = std.posix;
const run = @import("run.zig");
const gpa = std.heap.c_allocator;
extern fn ph_image(d: [*]const u8, n: c_int, w: *c_int, h: *c_int) ?[*]u8;
extern fn ph_free(p: ?*anyopaque) void;

pub const Picture = struct {
    w: i32,
    h: i32,
    /// Four bytes a pixel: red, green, blue and how solid it is.
    px: [*]u8,
    pub fn free(p: Picture) void {
        ph_free(p.px);
    }
};
/// Small copies are for the rows of pictures in Settings.
pub const Size = enum {
    small,
    whole,
    fn px(s: Size) u32 {
        return if (s == .small) 480 else 3840;
    }
};

pub fn load(name: []const u8, size: Size) ?Picture {
    if (name.len == 0) return null;
    if (decode(name)) |p| return p;
    var b: [std.fs.max_path_bytes]u8 = undefined;
    return decode(copyOf(&b, name, size) orelse return null);
}
fn decode(path: []const u8) ?Picture {
    const f = std.fs.cwd().openFile(path, .{ .mode = .read_only }) catch return null;
    defer f.close();
    if ((f.stat() catch return null).kind != .file) return null;
    var first: [4]u8 = undefined;
    if ((f.preadAll(&first, 0) catch 0) < 4 or !ours(&first)) return null;
    const t = f.readToEndAlloc(gpa, 256 << 20) catch return null;
    defer gpa.free(t);
    var w: c_int = 0;
    var h: c_int = 0;
    const px = ph_image(t.ptr, @intCast(t.len), &w, &h) orelse return null;
    return turned(.{ .w = w, .h = h, .px = px }, turn(t));
}
/// By its first bytes, since names are often wrong.
fn ours(d: *const [4]u8) bool {
    return std.mem.startsWith(u8, d, "\xff\xd8") or std.mem.eql(u8, d, "\x89PNG") or std.mem.eql(u8, d, "GIF8") or std.mem.startsWith(u8, d, "BM");
}

// Copies of the other kinds

/// Where the copy of this file is kept. A changed file gets a new one.
fn copyOf(b: []u8, name: []const u8, size: Size) ?[]const u8 {
    const st = std.fs.cwd().statFile(name) catch return null;
    if (st.kind != .file) return null;
    var h = std.hash.Wyhash.init(1);
    h.update(name);
    h.update(std.mem.asBytes(&st.mtime));
    h.update(std.mem.asBytes(&st.size));
    var d: [std.fs.max_path_bytes]u8 = undefined;
    return std.fmt.bufPrint(b, "{s}/{s}-{x:0>16}.png", .{ folder(&d) orelse return null, @tagName(size), h.final() }) catch null;
}
fn folder(b: []u8) ?[]const u8 {
    if (posix.getenv("XDG_CACHE_HOME")) |d| if (d.len > 0) return std.fmt.bufPrint(b, "{s}/den-room/pictures", .{d}) catch null;
    return std.fmt.bufPrint(b, "{s}/.cache/den-room/pictures", .{posix.getenv("HOME") orelse return null}) catch null;
}

/// ImageMagick gets the file on stdin, since it reads more into names than
/// there is. The newest copy for the desktop replaces the ones before it.
const script =
    \\umask 077; mkdir -p "$(dirname "$out")" || exit
    \\t="$out.$$.png"
    \\try() {{ rm -f "$t"; timeout 60 "$@" >/dev/null 2>&1 <"$in"; [ -s "$t" ]; }}
    \\try gdk-pixbuf-thumbnailer -s {0d} "$in" "$t" ||
    \\try magick '-[0]' -auto-orient -resize '{0d}x{0d}>' "$t" ||
    \\try convert '-[0]' -auto-orient -resize '{0d}x{0d}>' "$t" ||
    \\try ffmpeg -v error -y -i "file:$in" -frames:v 1 -vf 'scale=min({0d}\,iw):min({0d}\,ih):force_original_aspect_ratio=decrease' "$t" ||
    \\{{ rm -f "$t"; exit; }}
    \\case "$out" in */whole-*) rm -f "$(dirname "$out")"/whole-????????????????.png;; esac
    \\mv -f "$t" "$out" && echo ok
;
pub const Done = *const fn (bool, usize) void;
const Job = struct { done: Done, ctx: usize };

/// For a file that `load` gave nothing for: makes a copy it can read and
/// then calls `done`. Returns false when there is no use in waiting.
pub fn convert(name: []const u8, size: Size, done: Done, ctx: usize) bool {
    var b: [std.fs.max_path_bytes]u8 = undefined;
    const out = copyOf(&b, name, size) orelse return false;
    if (std.fs.cwd().access(out, .{})) |_| return false else |_| {}
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    const cmd = std.fmt.allocPrint(a, "in={1s}; out={2s}\n" ++ script, .{ size.px(), run.quote(a, name), run.quote(a, out) }) catch return false;
    const j = gpa.create(Job) catch return false;
    j.* = .{ .done = done, .ctx = ctx };
    run.ask(cmd, "", @intFromPtr(j), onCopy);
    return true;
}
fn onCopy(t: []const u8, p: usize) void {
    const j: *Job = @ptrFromInt(p);
    defer gpa.destroy(j);
    j.done(std.mem.startsWith(u8, t, "ok"), j.ctx);
}

// Phones save photos lying down, with a note on how to hold them.

/// 1 to 8, as the note in a JPEG has it.
pub fn turn(d: []const u8) u8 {
    if (!std.mem.startsWith(u8, d, "\xff\xd8")) return 1;
    var i: usize = 2;
    while (i + 4 <= d.len and d[i] == 0xff and d[i + 1] != 0xda) {
        const n = std.mem.readInt(u16, d[i + 2 ..][0..2], .big);
        if (n < 2 or i + 2 + n > d.len) return 1;
        const s = d[i + 4 .. i + 2 + n];
        if (d[i + 1] == 0xe1 and std.mem.startsWith(u8, s, "Exif\x00\x00")) return note(s[6..]);
        i += 2 + @as(usize, n);
    }
    return 1;
}
fn note(t: []const u8) u8 {
    if (t.len < 8) return 1;
    const e: std.builtin.Endian = if (t[0] == 'I') .little else .big;
    const at = std.mem.readInt(u32, t[4..8], e);
    if (at > t.len - 2) return 1;
    const n = std.mem.readInt(u16, t[at..][0..2], e);
    for (0..n) |k| {
        const o = at + 2 + k * 12;
        if (o + 12 > t.len) return 1;
        if (std.mem.readInt(u16, t[o..][0..2], e) != 0x112) continue;
        const v = std.mem.readInt(u16, t[o + 8 ..][0..2], e);
        return if (v >= 1 and v <= 8) @intCast(v) else 1;
    }
    return 1;
}
fn turned(p: Picture, how: u8) Picture {
    if (how < 2) return p;
    const w: usize = @intCast(p.w);
    const h: usize = @intCast(p.h);
    const from = @as([*]align(1) const u32, @ptrCast(p.px))[0 .. w * h];
    const mem = std.c.malloc(w * h * 4) orelse return p;
    const to = @as([*]align(1) u32, @ptrCast(mem))[0 .. w * h];
    const nw = if (how >= 5) h else w;
    for (0..h) |y| for (0..w) |x| {
        const q: [2]usize = switch (how) {
            2 => .{ w - 1 - x, y },
            3 => .{ w - 1 - x, h - 1 - y },
            4 => .{ x, h - 1 - y },
            5 => .{ y, x },
            6 => .{ h - 1 - y, x },
            7 => .{ h - 1 - y, w - 1 - x },
            else => .{ y, w - 1 - x },
        };
        to[q[1] * nw + q[0]] = from[y * w + x];
    };
    p.free();
    return .{ .w = @intCast(nw), .h = @intCast(if (how >= 5) w else h), .px = @ptrCast(mem) };
}

/// What somebody typed or a program handed over, as a plain path: quotes
/// taken off, ~ and file:// understood.
pub fn plain(a: std.mem.Allocator, typed: []const u8) []const u8 {
    var s = std.mem.trim(u8, typed, " \t\r\n");
    if (s.len > 1 and (s[0] == '"' or s[0] == '\'') and s[s.len - 1] == s[0]) s = s[1 .. s.len - 1];
    if (std.mem.startsWith(u8, s, "file://")) {
        const rest = s[7..];
        const at = std.mem.indexOfScalar(u8, rest, '/') orelse return s;
        return std.Uri.percentDecodeInPlace(a.dupe(u8, rest[at..]) catch return s);
    }
    if (std.mem.eql(u8, s, "~") or std.mem.startsWith(u8, s, "~/")) return std.mem.concat(a, u8, &.{ posix.getenv("HOME") orelse "", s[1..] }) catch s;
    return s;
}

test plain {
    var ar = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const eq = std.testing.expectEqualStrings;
    try eq("/a b/c#1.png", plain(a, " file:///a%20b/c%231.png\n"));
    try eq("/a/it's.png", plain(a, "'/a/it's.png'"));
    try eq("/x.png", plain(a, "file://host/x.png"));
    try eq("", plain(a, "  "));
    try std.testing.expect(std.mem.endsWith(u8, plain(a, "~/p.jpg"), "/p.jpg"));
}
test turned {
    // 1 2 3
    // 4 5 6  held the way note 6 says is a quarter turn to the right.
    const mem: [*]u8 = @ptrCast(std.c.malloc(24).?);
    for (0..6) |i| std.mem.writeInt(u32, mem[i * 4 ..][0..4], @intCast(i + 1), .little);
    const p = turned(.{ .w = 3, .h = 2, .px = mem }, 6);
    defer p.free();
    try std.testing.expectEqual(@as(i32, 2), p.w);
    for ([_]u32{ 4, 1, 5, 2, 6, 3 }, 0..) |v, i| try std.testing.expectEqual(v, std.mem.readInt(u32, p.px[i * 4 ..][0..4], .little));
}
test turn {
    const d = "\xff\xd8\xff\xe1\x00\x22Exif\x00\x00II*\x00\x08\x00\x00\x00\x01\x00\x12\x01\x03\x00\x01\x00\x00\x00\x06\x00\x00\x00\x00\x00\x00\x00";
    try std.testing.expectEqual(@as(u8, 6), turn(d));
    for (0..d.len) |n| _ = turn(d[0..n]);
}
