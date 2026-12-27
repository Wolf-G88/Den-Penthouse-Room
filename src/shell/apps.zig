//! Installed programs and their icons.
const std = @import("std");
const common = @import("common");
const look = @import("look.zig");
const gpa = std.heap.c_allocator;

pub const App = struct { id: []const u8, name: []const u8, generic: []const u8, words: []const u8, exec: []const u8, icon: []const u8, term: bool, cats: []const u8, wm: []const u8, file: []const u8 = "", uses: u32 = 0,
    /// It asks for the stronger graphics card.
    strong: bool = false };
pub var list: std.ArrayList(App) = .empty;
var arena: std.heap.ArenaAllocator = .init(gpa);
var loaded = false;

fn dirs(a: std.mem.Allocator, sub: []const u8) []const []const u8 {
    var o: std.ArrayList([]const u8) = .empty;
    const home = std.posix.getenv("HOME") orelse "/";
    const dh = std.posix.getenv("XDG_DATA_HOME") orelse "";
    o.append(a, if (dh.len > 0) std.fs.path.join(a, &.{ dh, sub }) catch "" else std.fs.path.join(a, &.{ home, ".local/share", sub }) catch "") catch {};
    o.append(a, std.fs.path.join(a, &.{ home, ".local/share/flatpak/exports/share", sub }) catch "") catch {};
    const dd = std.posix.getenv("XDG_DATA_DIRS") orelse "";
    var it = std.mem.tokenizeScalar(u8, if (dd.len > 0) dd else "/usr/local/share:/usr/share", ':');
    while (it.next()) |d| o.append(a, std.fs.path.join(a, &.{ d, sub }) catch continue) catch {};
    const extra = std.fs.path.join(a, &.{ "/var/lib/flatpak/exports/share", sub }) catch "";
    for (o.items) |x| if (std.mem.eql(u8, x, extra)) return o.items;
    o.append(a, extra) catch {};
    return o.items;
}

/// Read once, the first time they are needed.
pub fn load() void {
    if (loaded) return;
    loaded = true;
    reload();
}
pub fn reload() void {
    _ = arena.reset(.retain_capacity);
    list = .empty;
    const a = arena.allocator();
    for (dirs(a, "applications")) |d| walk(a, d, "", 3);
    // How often each was opened, kept only in the user's own folder.
    if (common.conf.read(a, "used.conf")) |t| {
        var it = std.mem.splitScalar(u8, t, '\n');
        while (it.next()) |raw| {
            const l = common.conf.split(raw) orelse continue;
            for (list.items) |*x| if (std.mem.eql(u8, x.id, l.key)) {
                x.uses = std.fmt.parseInt(u32, l.value, 10) catch 0;
            };
        }
    }
    std.mem.sort(App, list.items, {}, struct {
        fn lt(_: void, x: App, y: App) bool {
            return std.ascii.lessThanIgnoreCase(x.name, y.name);
        }
    }.lt);
}
fn walk(a: std.mem.Allocator, dir: []const u8, prefix: []const u8, depth: u8) void {
    var d = std.fs.cwd().openDir(dir, .{ .iterate = true }) catch return;
    defer d.close();
    var it = d.iterate();
    while (it.next() catch null) |e| {
        if (e.kind == .directory) {
            if (depth == 0) continue;
            walk(a, std.fs.path.join(a, &.{ dir, e.name }) catch continue, std.fmt.allocPrint(a, "{s}{s}-", .{ prefix, e.name }) catch continue, depth - 1);
            continue;
        }
        if (!std.mem.endsWith(u8, e.name, ".desktop")) continue;
        const id = std.fmt.allocPrint(a, "{s}{s}", .{ prefix, e.name[0 .. e.name.len - 8] }) catch continue;
        const known = for (list.items) |x| {
            if (std.mem.eql(u8, x.id, id)) break true;
        } else false;
        if (known) continue;
        const t = d.readFileAlloc(a, e.name, 256 << 10) catch continue;
        var x = parse(a, id, t) orelse continue;
        x.file = std.fs.path.join(a, &.{ dir, e.name }) catch "";
        list.append(a, x) catch {};
    }
}
pub fn parse(a: std.mem.Allocator, id: []const u8, t: []const u8) ?App {
    var x: App = .{ .id = id, .name = "", .generic = "", .words = "", .exec = "", .icon = "", .term = false, .cats = "", .wm = "" };
    var in = false;
    var it = std.mem.splitScalar(u8, t, '\n');
    while (it.next()) |raw| {
        const l = std.mem.trim(u8, raw, " \r\t");
        if (l.len > 0 and l[0] == '[') {
            if (in) break;
            in = std.mem.eql(u8, l, "[Desktop Entry]");
            continue;
        }
        if (!in) continue;
        const kv = common.conf.split(l) orelse continue;
        const eql = std.mem.eql;
        if (eql(u8, kv.key, "Name")) x.name = kv.value;
        if (eql(u8, kv.key, "GenericName")) x.generic = kv.value;
        if (eql(u8, kv.key, "Keywords")) x.words = kv.value;
        if (eql(u8, kv.key, "Exec")) x.exec = clean(a, kv.value);
        if (eql(u8, kv.key, "Icon")) x.icon = kv.value;
        if (eql(u8, kv.key, "Categories")) x.cats = kv.value;
        if (eql(u8, kv.key, "StartupWMClass")) x.wm = kv.value;
        if ((eql(u8, kv.key, "PrefersNonDefaultGPU") or eql(u8, kv.key, "X-KDE-RunOnDiscreteGpu")) and eql(u8, kv.value, "true")) x.strong = true;
        if (eql(u8, kv.key, "Terminal")) x.term = eql(u8, kv.value, "true");
        if ((eql(u8, kv.key, "NoDisplay") or eql(u8, kv.key, "Hidden")) and eql(u8, kv.value, "true")) return null;
        if (eql(u8, kv.key, "Type") and !eql(u8, kv.value, "Application")) return null;
        if (eql(u8, kv.key, "OnlyShowIn") and std.mem.indexOf(u8, kv.value, "DenRoom") == null) return null;
    }
    return if (x.name.len == 0 or x.exec.len == 0) null else x;
}
/// Drops the %f, %U and so on.
pub fn clean(a: std.mem.Allocator, s: []const u8) []const u8 {
    var o: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] == '%' and i + 1 < s.len) {
            i += 1;
            if (s[i] == '%') o.append(a, '%') catch {};
        } else o.append(a, s[i]) catch {};
    }
    return std.mem.trim(u8, o.items, " ");
}
pub fn open(x: *App) void {
    x.uses += 1;
    var b: [16]u8 = undefined;
    common.conf.set("used.conf", x.id, std.fmt.bufPrint(&b, "{d}", .{x.uses}) catch "1") catch {};
    var cb: [4096]u8 = undefined;
    @import("run.zig").startOn(if (x.term) common.conf.inTerminal(&cb, look.cfg.s.apps_terminal, x.exec) else x.exec, x.name, x.strong);
}
/// Whether the program a command starts asks for the stronger graphics card.
/// An entry with exactly this command counts before one that has less.
pub fn strong(cmd: []const u8) bool {
    load();
    return asks(list.items, cmd);
}
fn asks(l: []const App, cmd: []const u8) bool {
    const bare = short(cmd);
    for ([_]bool{ true, false }) |same| {
        var any = false;
        for (l) |x| {
            const e = short(x.exec);
            if (e.len == 0 or !std.mem.startsWith(u8, bare, e)) continue;
            if (if (same) bare.len != e.len else bare.len == e.len or bare[e.len] != ' ') continue;
            if (!x.strong) return false;
            any = true;
        }
        if (any) return true;
    }
    return false;
}
fn short(cmd: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, cmd, "/usr/bin/")) cmd[9..] else cmd;
}
test asks {
    var ar = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const l = [_]App{
        parse(a, "steam", "[Desktop Entry]\nName=S\nExec=/usr/bin/steam %U\nPrefersNonDefaultGPU=true\n").?,
        parse(a, "old", "[Desktop Entry]\nName=O\nExec=old\nX-KDE-RunOnDiscreteGpu=true\n").?,
        parse(a, "game", "[Desktop Entry]\nName=G\nExec=steam steam://rungameid/1\n").?,
        parse(a, "no", "[Desktop Entry]\nName=N\nExec=edit\nPrefersNonDefaultGPU=false\n[Desktop Action x]\nPrefersNonDefaultGPU=true\n").?,
    };
    for ([_][]const u8{ "steam", "/usr/bin/steam", "steam -silent", "old" }) |x| try std.testing.expect(asks(&l, x));
    for ([_][]const u8{ "steam steam://rungameid/1", "steamer", "edit", "edit a", "" }) |x| try std.testing.expect(!asks(&l, x));
}
/// Finds the program a window belongs to.
pub fn ofWindow(app: []const u8) ?*App {
    load();
    if (app.len == 0) return null;
    const eq = std.ascii.eqlIgnoreCase;
    for (list.items) |*x| if (eq(x.id, app) or (x.wm.len > 0 and eq(x.wm, app))) return x;
    for (list.items) |*x| {
        const dot = std.mem.lastIndexOfScalar(u8, x.id, '.');
        if (eq(x.icon, app) or (dot != null and eq(x.id[dot.? + 1 ..], app)) or eq(std.fs.path.basename(first(x.exec)), app)) return x;
    }
    return null;
}
fn first(s: []const u8) []const u8 {
    return s[0 .. std.mem.indexOfScalar(u8, s, ' ') orelse s.len];
}
/// How well a program fits what was typed; 0 for not at all.
pub fn score(x: *const App, q: []const u8) u32 {
    const used: u32 = @min(x.uses, 900);
    if (q.len == 0) return 1 + x.uses;
    const has = std.ascii.indexOfIgnoreCase;
    if (std.ascii.startsWithIgnoreCase(x.name, q)) return 4000 + used;
    if (has(x.name, q)) |i| if (x.name[i - 1] == ' ') return 3000 + used else return 2000 + used;
    if (has(x.generic, q) != null or has(x.words, q) != null or has(first(x.exec), q) != null) return 1000 + used;
    return 0;
}

// Icons

extern fn ph_image(d: [*]const u8, n: c_int, w: *c_int, h: *c_int) ?[*]u8;
extern fn ph_free(p: ?*anyopaque) void;
extern fn dr_svg(text: [*:0]u8, rgba: [*]u8, size: c_int) c_int;

const Key = struct { name: []const u8, size: i32 };
const Ctx = struct {
    pub fn hash(_: Ctx, k: Key) u64 {
        return std.hash.Wyhash.hash(@intCast(k.size), k.name);
    }
    pub fn eql(_: Ctx, a: Key, b: Key) bool {
        return a.size == b.size and std.mem.eql(u8, a.name, b.name);
    }
};
/// size*size pixels, 0xAARRGGBB; null when there is no such icon.
var cache: std.HashMapUnmanaged(Key, ?[]u32, Ctx, 80) = .empty;
var themes: std.ArrayList([]const u8) = .empty;
var roots: []const []const u8 = &.{};

pub fn forgetIcons() void {
    var it = cache.iterator();
    while (it.next()) |e| {
        gpa.free(e.key_ptr.name);
        if (e.value_ptr.*) |p| gpa.free(p);
    }
    cache.clearRetainingCapacity();
    themes = .empty;
}
/// `size` is in real pixels.
pub fn icon(name: []const u8, size: i32) ?[]u32 {
    if (name.len == 0 or size <= 0 or size > 512) return null;
    if (cache.get(.{ .name = name, .size = size })) |p| return p;
    if (cache.count() > 400) forgetIcons();
    const px = find(name, size);
    cache.put(gpa, .{ .name = gpa.dupe(u8, name) catch return px, .size = size }, px) catch {};
    return px;
}
fn find(name: []const u8, size: i32) ?[]u32 {
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    if (name[0] == '/') return read(a, name, size);
    if (themes.items.len == 0) chain();
    for (themes.items) |t| for (roots) |r| {
        if (inTheme(a, r, t, name, size)) |p| return p;
    };
    for ([_][]const u8{ "/usr/share/pixmaps", "/usr/share/icons" }) |r| for ([_][]const u8{ ".png", ".svg" }) |e| {
        if (read(a, std.fmt.allocPrint(a, "{s}/{s}{s}", .{ r, name, e }) catch return null, size)) |p| return p;
    };
    return null;
}
/// The chosen theme, then what it builds on, then the common one.
fn chain() void {
    roots = dirs(gpa, "icons");
    const add = struct {
        fn f(n: []const u8, depth: u8) void {
            if (n.len == 0 or std.mem.indexOfScalar(u8, n, '/') != null) return;
            for (themes.items) |t| if (std.mem.eql(u8, t, n)) return;
            themes.append(gpa, gpa.dupe(u8, n) catch return) catch return;
            if (depth == 0) return;
            for (roots) |r| {
                const p = std.fs.path.join(gpa, &.{ r, n, "index.theme" }) catch return;
                defer gpa.free(p);
                const t = std.fs.cwd().readFileAlloc(gpa, p, 1 << 20) catch continue;
                defer gpa.free(t);
                var it = std.mem.splitScalar(u8, t, '\n');
                while (it.next()) |l| if (std.mem.startsWith(u8, l, "Inherits=")) {
                    var k = std.mem.tokenizeAny(u8, l[9..], ",\r");
                    while (k.next()) |x| f(x, depth - 1);
                };
                return;
            }
        }
    }.f;
    add(look.cfg.s.icons, 3);
    if (look.cfg.s.icons.len == 0) for ([_][]const u8{ "Papirus", "breeze", "Adwaita" }) |t| add(t, 0);
    add("hicolor", 0);
}
fn inTheme(a: std.mem.Allocator, root: []const u8, t: []const u8, name: []const u8, size: i32) ?[]u32 {
    const base = std.fs.path.join(a, &.{ root, t }) catch return null;
    std.fs.cwd().access(base, .{}) catch return null;
    // Vector first, then the picture nearest above the size, then below.
    const groups = [_][]const u8{ "apps", "status", "devices", "places", "actions", "categories", "mimetypes", "panel" };
    for (groups) |g| for ([_][]const u8{ "scalable", "48", "64", "32", "22", "24", "16" }) |s| for ([_]bool{ true, false }) |by_size| {
        const p = if (by_size) std.fmt.allocPrint(a, "{s}/{s}{s}/{s}/{s}.svg", .{ base, s, if (s[0] == 's') "" else blk: {
            break :blk std.fmt.allocPrint(a, "x{s}", .{s}) catch return null;
        }, g, name }) catch return null else std.fmt.allocPrint(a, "{s}/{s}/{s}/{s}.svg", .{ base, g, s, name }) catch return null;
        if (read(a, p, size)) |x| return x;
    };
    const sizes = [_]i32{ 16, 22, 24, 32, 48, 64, 96, 128, 256, 512 };
    var order: [sizes.len]i32 = sizes;
    std.mem.sort(i32, &order, size, struct {
        fn lt(want: i32, x: i32, y: i32) bool {
            const bx = x >= want;
            const by = y >= want;
            return if (bx != by) bx else if (bx) x < y else x > y;
        }
    }.lt);
    for (groups[0..4]) |g| for (order) |s| {
        const p = std.fmt.allocPrint(a, "{s}/{d}x{d}/{s}/{s}.png", .{ base, s, s, g, name }) catch return null;
        if (read(a, p, size)) |x| return x;
    };
    return null;
}
fn read(a: std.mem.Allocator, path: []const u8, size: i32) ?[]u32 {
    const t = std.fs.cwd().readFileAllocOptions(a, path, 4 << 20, null, .@"1", 0) catch return null;
    const n: usize = @intCast(size * size);
    if (std.mem.endsWith(u8, path, ".svg") or std.mem.startsWith(u8, t, "<")) {
        const rgba = a.alloc(u8, n * 4) catch return null;
        @memset(rgba, 0);
        if (dr_svg(t.ptr, rgba.ptr, size) == 0) return null;
        const o = gpa.alloc(u32, n) catch return null;
        var any: u32 = 0;
        for (o, 0..) |*p, i| {
            p.* = @as(u32, rgba[i * 4 + 3]) << 24 | @as(u32, rgba[i * 4]) << 16 | @as(u32, rgba[i * 4 + 1]) << 8 | rgba[i * 4 + 2];
            any |= p.*;
        }
        if (any == 0) {
            gpa.free(o);
            return null;
        }
        return o;
    }
    var w: c_int = 0;
    var h: c_int = 0;
    const px = ph_image(t.ptr, @intCast(t.len), &w, &h) orelse return null;
    defer ph_free(px);
    return scaled(px, w, h, size);
}
/// Shrinks or grows a picture into a square, averaging, clear parts kept.
pub fn scaled(px: [*]const u8, w: i32, h: i32, size: i32) ?[]u32 {
    if (w <= 0 or h <= 0) return null;
    const o = gpa.alloc(u32, @intCast(size * size)) catch return null;
    @memset(o, 0);
    const k = @as(f32, @floatFromInt(@max(w, h))) / @as(f32, @floatFromInt(size));
    const ox = (@as(f32, @floatFromInt(size)) - @as(f32, @floatFromInt(w)) / k) / 2;
    const oy = (@as(f32, @floatFromInt(size)) - @as(f32, @floatFromInt(h)) / k) / 2;
    for (0..@intCast(size)) |y| for (0..@intCast(size)) |x| {
        const x0 = (@as(f32, @floatFromInt(x)) - ox) * k;
        const y0 = (@as(f32, @floatFromInt(y)) - oy) * k;
        const ax = std.math.clamp(@as(i32, @intFromFloat(@floor(x0))), 0, w);
        const ay = std.math.clamp(@as(i32, @intFromFloat(@floor(y0))), 0, h);
        const bx = std.math.clamp(@max(ax + 1, @as(i32, @intFromFloat(@floor(x0 + k)))), 0, w);
        const by = std.math.clamp(@max(ay + 1, @as(i32, @intFromFloat(@floor(y0 + k)))), 0, h);
        if (x0 + k <= 0 or y0 + k <= 0) continue;
        var s: [4]u64 = .{ 0, 0, 0, 0 };
        var n: u64 = 0;
        var j = ay;
        while (j < by) : (j += 1) {
            var i = ax;
            while (i < bx) : (i += 1) {
                const q = px[@as(usize, @intCast(j * w + i)) * 4 ..][0..4];
                for (0..3) |c| s[c] += @as(u64, q[c]) * q[3];
                s[3] += q[3];
                n += 1;
            }
        }
        if (n == 0 or s[3] == 0) continue;
        o[y * @as(usize, @intCast(size)) + x] = @as(u32, @intCast(s[3] / n)) << 24 | @as(u32, @intCast(s[0] / s[3])) << 16 | @as(u32, @intCast(s[1] / s[3])) << 8 | @as(u32, @intCast(s[2] / s[3]));
    };
    return o;
}

const Paint = @import("wl.zig").Paint;
/// Draws an icon, or a tile with the first letter when there is none.
pub fn drawIcon(p: *Paint, name: []const u8, label: []const u8, x: i32, y: i32, size: i32) void {
    const px = p.n(size);
    if (icon(name, px)) |im| return p.cv.image(p.n(x), p.n(y), px, px, im);
    p.round(.{ .x = x, .y = y, .w = size, .h = size }, @divTrunc(size, 5), look.th.accent_deep);
    var i: usize = 0;
    if (label.len > 0) _ = common.text.decode(label, &i);
    var up: [4]u8 = undefined;
    const s = if (i == 1) blk: {
        up[0] = std.ascii.toUpper(label[0]);
        break :blk up[0..1];
    } else label[0..i];
    _ = p.text(.{ .x = x, .y = y, .w = size, .h = size }, s, @divTrunc(size * 5, 8), look.th.accent_text, .{ .center = true, .bold = true });
}

test "desktop files" {
    var ar = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const x = parse(a, "x", "[Desktop Entry]\nType=Application\nName=Foo Bar\nExec=foo %U --x 5%%\nTerminal=true\n[Desktop Action new]\nName=No\n").?;
    try std.testing.expectEqualStrings("Foo Bar", x.name);
    try std.testing.expectEqualStrings("foo  --x 5%", x.exec);
    try std.testing.expect(x.term);
    try std.testing.expect(score(&x, "bar") > score(&x, "oo"));
    try std.testing.expect(score(&x, "zzz") == 0);
    try std.testing.expect(parse(a, "y", "[Desktop Entry]\nName=H\nExec=h\nNoDisplay=true\n") == null);
}
