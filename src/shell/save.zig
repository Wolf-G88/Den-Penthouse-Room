//! The window after a screenshot: its name, its folder and its format.
//! It is an ordinary window, so it can be moved, sized and left open.
const std = @import("std");
const wl = @import("wl.zig");
const c = wl.c;
const look = @import("look.zig");
const desk = @import("desk.zig");
const run = @import("run.zig");
const main = @import("main.zig");
const notify = @import("notify.zig");
const clip = @import("clip.zig");
const common = @import("common");
const conf = common.conf;
const gfx = common.gfx;
const text = common.text;
const Surf = wl.Surf;
const Paint = wl.Paint;
const gpa = std.heap.c_allocator;
extern fn ph_picture(rgba: [*]const u8, w: c_int, h: c_int, kind: c_int, n: *c_int) ?[*]u8;
extern fn ph_free(p: ?*anyopaque) void;

pub const Format = conf.Format;
pub const Picture = struct { rgba: []u8, w: u32, h: u32 };
const endings = [_][2][]const u8{ .{ ".png", "png" }, .{ ".jpg", "jpeg" }, .{ ".jpeg", "jpeg" }, .{ ".bmp", "bmp" } };

pub fn ending(f: Format) []const u8 {
    return switch (f) {
        .png => ".png",
        .jpeg => ".jpg",
        .bmp => ".bmp",
    };
}
/// Where screenshots go unless the user says otherwise. Caller owns it.
pub fn folder() []const u8 {
    const own = look.cfg.s.screenshot_folder;
    if (own.len > 0) return full(own);
    return std.fs.path.join(gpa, &.{ desk.userDir("PICTURES"), "Screenshots" }) catch "";
}
/// A typed folder as a whole path. Caller owns it.
fn full(p0: []const u8) []const u8 {
    const p = std.mem.trim(u8, p0, " ");
    const home = std.posix.getenv("HOME") orelse "/";
    const joined = if (p.len == 0) gpa.dupe(u8, home) else if (std.mem.eql(u8, p, "~")) gpa.dupe(u8, home) else if (std.mem.startsWith(u8, p, "~/")) std.fs.path.join(gpa, &.{ home, p[2..] }) else if (p[0] != '/') std.fs.path.join(gpa, &.{ home, p }) else std.fs.path.resolve(gpa, &.{p});
    return joined catch "";
}
pub fn stamp(b: []u8) []const u8 {
    const t = main.local(std.time.timestamp());
    return main.fmt(b, "Screenshot %Y-%m-%d %H.%M.%S", &t);
}
/// Makes a folder and those above it. The standard library's own version never
/// ends where nothing can be made, such as in /proc.
pub fn makeAll(dir: []const u8) !void {
    var i: usize = 1;
    while (i <= dir.len) : (i += 1) {
        if (i < dir.len and dir[i] != '/') continue;
        std.posix.mkdir(dir[0..i], 0o755) catch |e| switch (e) {
            error.PathAlreadyExists => {},
            // Above us may be folders we can't write in and needn't.
            else => if (i == dir.len) return e,
        };
    }
}
/// Writes the picture whole or not at all.
pub fn write(p: Picture, dir: []const u8, name: []const u8, f: Format) !void {
    var n: c_int = 0;
    const d = ph_picture(p.rgba.ptr, @intCast(p.w), @intCast(p.h), @intFromEnum(f), &n) orelse return error.Encode;
    defer ph_free(d);
    try makeAll(dir);
    var at = try std.fs.cwd().openDir(dir, .{});
    defer at.close();
    var b: [64]u8 = undefined;
    const part = try std.fmt.bufPrint(&b, ".den-room-{x}.part", .{std.time.nanoTimestamp()});
    errdefer at.deleteFile(part) catch {};
    {
        const file = try at.createFile(part, .{ .exclusive = true });
        defer file.close();
        try file.writeAll(d[0..@intCast(n)]);
    }
    try at.rename(part, name);
}
/// Without asking: a free name in the usual folder.
pub fn quiet(p: Picture) !void {
    const dir = folder();
    defer gpa.free(dir);
    const f = look.cfg.s.screenshot_format;
    var tb: [64]u8 = undefined;
    const base = stamp(&tb);
    var i: u32 = 1;
    while (i < 100) : (i += 1) {
        const name = if (i == 1) try std.fmt.allocPrint(gpa, "{s}{s}", .{ base, ending(f) }) else try std.fmt.allocPrint(gpa, "{s} {d}{s}", .{ base, i, ending(f) });
        defer gpa.free(name);
        if (exists(dir, name)) continue;
        try write(p, dir, name, f);
        return saved(dir, name);
    }
}
fn exists(dir: []const u8, name: []const u8) bool {
    var d = std.fs.cwd().openDir(dir, .{}) catch return false;
    defer d.close();
    d.access(name, .{}) catch return false;
    return true;
}
fn saved(dir: []const u8, name: []const u8) void {
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    const path = std.fs.path.join(a, &.{ dir, name }) catch return;
    const cmd = std.fmt.allocPrint(a, "xdg-open {s}", .{run.quote(a, path)}) catch return;
    notify.say(path, "Screenshot saved", std.fmt.allocPrint(a, "{s}\nin {s}", .{ name, dir }) catch name, cmd);
}

/// One line of text that can be changed.
pub const Line = struct {
    t: std.ArrayList(u8) = .empty,
    at: usize = 0,
    /// All of it is marked: typing replaces it.
    all: bool = false,
    /// Except this much at the end, such as ".txt".
    tail: usize = 0,

    pub fn set(l: *Line, s: []const u8) void {
        l.t.clearRetainingCapacity();
        l.t.appendSlice(gpa, s) catch {};
        l.at = l.t.items.len;
        l.all = false;
        l.tail = 0;
    }
    fn wipe(l: *Line) void {
        if (!l.all) return;
        l.t.replaceRangeAssumeCapacity(0, l.t.items.len - l.tail, "");
        l.at = 0;
        l.all = false;
    }
    pub fn put(l: *Line, s: []const u8) void {
        l.wipe();
        l.t.insertSlice(gpa, l.at, s) catch return;
        l.at += s.len;
    }
    fn back(l: *Line) usize {
        var i = l.at;
        while (i > 0) {
            i -= 1;
            if (l.t.items[i] & 0xc0 != 0x80) break;
        }
        return i;
    }
    fn next(l: *Line) usize {
        var i = l.at;
        while (i < l.t.items.len) {
            i += 1;
            if (i == l.t.items.len or l.t.items[i] & 0xc0 != 0x80) break;
        }
        return i;
    }
    /// The text with its cursor, inside a frame that is already there.
    pub fn draw(l: *const Line, p: *Paint, r: gfx.Rect, fs: i32, hint: []const u8) void {
        const th = &look.th;
        const was = p.cv.push(p.r(r.inset(2)));
        defer p.cv.clip = was;
        const t = l.t.items;
        const upto = p.width(t[0..l.at], fs, false);
        const x = r.x + 10 - if (l.all) 0 else @max(0, upto - (r.w - 24));
        const marked = if (l.all) t[0 .. t.len - l.tail] else "";
        if (marked.len > 0) p.fill(.{ .x = x - 2, .y = r.y + 5, .w = p.width(marked, fs, false) + 4, .h = r.h - 10 }, th.accent_deep);
        const w = p.text(.{ .x = x, .y = r.y, .w = 8000, .h = r.h }, marked, fs, th.accent_text, .{});
        _ = p.text(.{ .x = x + w, .y = r.y, .w = 8000, .h = r.h }, if (t.len > 0) t[marked.len..] else hint, fs, if (t.len > 0) th.text else th.dim, .{});
        if (!l.all) p.fill(.{ .x = x + upto, .y = r.y + 7, .w = 2, .h = r.h - 14 }, th.accent);
    }
    /// Whether the text changed.
    pub fn key(l: *Line, k: wl.Key) bool {
        const was_all = l.all;
        switch (k.sym) {
            c.XKB_KEY_BackSpace, c.XKB_KEY_Delete => {
                if (l.all) {
                    l.wipe();
                    return true;
                }
                const a = if (k.sym == c.XKB_KEY_Delete) l.at else l.back();
                const b = if (k.sym == c.XKB_KEY_Delete) l.next() else l.at;
                l.t.replaceRangeAssumeCapacity(a, b - a, "");
                l.at = a;
                return a != b;
            },
            c.XKB_KEY_Left => l.at = if (was_all) 0 else l.back(),
            c.XKB_KEY_Right => l.at = if (was_all) l.t.items.len - l.tail else l.next(),
            c.XKB_KEY_Home => l.at = 0,
            c.XKB_KEY_End => l.at = l.t.items.len,
            c.XKB_KEY_a, c.XKB_KEY_A => if (k.mods.ctrl) {
                l.all = l.t.items.len > 0;
                l.tail = 0;
                return false;
            } else {
                l.put(k.text);
                return true;
            },
            c.XKB_KEY_c, c.XKB_KEY_C, c.XKB_KEY_x, c.XKB_KEY_X => {
                if (!k.mods.ctrl) {
                    l.put(k.text);
                    return true;
                }
                // Only the whole text can be marked in these boxes.
                const t = l.t.items[0 .. l.t.items.len - if (l.all) l.tail else 0];
                if (t.len == 0) return false;
                clip.give(t, .text);
                if (k.sym != c.XKB_KEY_x and k.sym != c.XKB_KEY_X) return false;
                l.all = true;
                l.wipe();
                return true;
            },
            c.XKB_KEY_v, c.XKB_KEY_V => {
                l.put(if (k.mods.ctrl) std.mem.sliceTo(std.mem.trim(u8, clip.newest(), " \r\n\t"), '\n') else k.text);
                return true;
            },
            else => {
                if (k.text.len == 0 or k.mods.ctrl or k.mods.alt) return false;
                l.put(k.text);
                return true;
            },
        }
        l.all = false;
        return false;
    }
};

const Field = enum { name, folder, new };
const Win = struct {
    pic: Picture,
    surf: *Surf = undefined,
    name: Line = .{},
    dir: Line = .{},
    new: Line = .{},
    making: bool = false,
    on: Field = .name,
    format: Format,
    /// The folders inside the chosen one.
    subs: std.ArrayList([]const u8) = .empty,
    found: bool = false,
    scroll: usize = 0,
    fits: usize = 1,
    said: []const u8 = "",
    /// Pressed Save on a name that is taken: once more replaces it.
    sure: bool = false,
    thumb: []u32 = &.{},
    tw: i32 = 0,
    th: i32 = 0,
    ask: bool = true,

    fn list(w: *Win) void {
        for (w.subs.items) |s| gpa.free(s);
        w.subs.clearRetainingCapacity();
        w.scroll = 0;
        w.found = false;
        const p = full(w.dir.t.items);
        defer gpa.free(p);
        var d = std.fs.cwd().openDir(p, .{ .iterate = true }) catch return;
        defer d.close();
        w.found = true;
        var it = d.iterate();
        while (it.next() catch null) |e| {
            if (e.name[0] == '.' or w.subs.items.len > 5000) continue;
            if (e.kind == .sym_link or e.kind == .unknown) {
                const st = d.statFile(e.name) catch continue;
                if (st.kind != .directory) continue;
            } else if (e.kind != .directory) continue;
            w.subs.append(gpa, gpa.dupe(u8, e.name) catch continue) catch {};
        }
        std.mem.sort([]const u8, w.subs.items, {}, struct {
            fn less(_: void, a: []const u8, b: []const u8) bool {
                return std.ascii.lessThanIgnoreCase(a, b);
            }
        }.less);
    }
    fn go(w: *Win, p: []const u8) void {
        w.dir.set(p);
        w.fresh();
        w.list();
    }
    /// Something changed, so what was said about it is old.
    fn fresh(w: *Win) void {
        w.said = "";
        w.sure = false;
    }
    fn free(w: *Win) void {
        gpa.free(w.pic.rgba);
        if (w.thumb.len > 0) gpa.free(w.thumb);
        for (w.subs.items) |s| gpa.free(s);
        w.subs.deinit(gpa);
        for ([_]*Line{ &w.name, &w.dir, &w.new }) |l| l.t.deinit(gpa);
        gpa.destroy(w);
    }
    fn line(w: *Win, f: Field) *Line {
        return switch (f) {
            .name => &w.name,
            .folder => &w.dir,
            .new => &w.new,
        };
    }
    fn focus(w: *Win, f: Field) void {
        if (w.on == f) return;
        if (w.on == .new) w.making = false;
        w.line(w.on).all = false;
        w.on = f;
        w.line(f).all = f != .new and w.line(f).t.items.len > 0;
    }
};

/// Takes the picture over; it is freed with the window.
pub fn open(p: Picture) !void {
    const w = try gpa.create(Win);
    w.* = .{ .pic = p, .format = look.cfg.s.screenshot_format };
    errdefer gpa.destroy(w);
    var tb: [64]u8 = undefined;
    w.name.set(stamp(&tb));
    w.name.all = true;
    const f = folder();
    defer gpa.free(f);
    // It may not be there before the first one is saved.
    if (look.cfg.s.screenshot_folder.len == 0) makeAll(f) catch {};
    w.go(f);
    w.surf = Surf.window(.{ .name = "den-room-save", .do = &do, .w = 720, .h = 540, .clear = false, .ctx = w }, "Save the screenshot", "den-room-screenshot") orelse return error.NoWindow;
}
fn end(w: *Win) void {
    w.surf.close();
    w.free();
}
fn copyOnly(w: *Win) void {
    end(w);
    notify.say("camera-photo", "Screenshot copied, not saved", "Paste it anywhere with Ctrl+V.", "");
}
fn closed(s: *Surf) void {
    const w = s.ctx(Win);
    w.free();
    notify.say("camera-photo", "Screenshot copied, not saved", "Paste it anywhere with Ctrl+V.", "");
}

/// What the name says about the format, and the name without that.
fn split(n: []const u8) struct { []const u8, ?Format } {
    for (endings) |e| if (n.len > e[0].len and std.ascii.endsWithIgnoreCase(n, e[0])) return .{ n[0 .. n.len - e[0].len], std.meta.stringToEnum(Format, e[1]) };
    return .{ n, null };
}
fn save(w: *Win) void {
    w.said = "";
    const parts = split(std.mem.trim(u8, w.name.t.items, " "));
    const f = parts[1] orelse w.format;
    if (parts[0].len == 0) {
        w.said = "Give it a name first.";
        return w.focus(.name);
    }
    if (std.mem.indexOfScalar(u8, parts[0], '/') != null) {
        w.said = "A name can't have a / in it.";
        return w.focus(.name);
    }
    if (parts[0].len > 240) {
        w.said = "That name is too long.";
        return w.focus(.name);
    }
    const typed = std.mem.trim(u8, w.name.t.items, " ");
    const name = if (parts[1] != null) gpa.dupe(u8, typed) catch return else std.fmt.allocPrint(gpa, "{s}{s}", .{ typed, ending(f) }) catch return;
    defer gpa.free(name);
    const dir = full(w.dir.t.items);
    defer gpa.free(dir);
    if (exists(dir, name) and !w.sure) {
        w.sure = true;
        w.said = "That name is taken. Press Replace to overwrite it.";
        return;
    }
    write(w.pic, dir, name, f) catch |e| {
        w.sure = false;
        w.said = switch (e) {
            error.AccessDenied, error.PermissionDenied, error.ReadOnlyFileSystem => "You may not write in that folder. Choose another one.",
            error.NoSpaceLeft, error.DiskQuota => "The disk is full.",
            error.NotDir => "That is not a folder.",
            else => "It could not be saved there. Choose another folder.",
        };
        return;
    };
    // The next one starts where this one went.
    const s = &look.cfg.s;
    const usual = std.fs.path.join(gpa, &.{ desk.userDir("PICTURES"), "Screenshots" }) catch "";
    defer gpa.free(usual);
    const keep = if (std.mem.eql(u8, dir, usual)) "" else dir;
    if (!std.mem.eql(u8, s.screenshot_folder, keep)) main.save("screenshot.folder", keep);
    if (s.screenshot_format != f) main.save("screenshot.format", @tagName(f));
    if (s.screenshot_ask != w.ask) main.save("screenshot.ask", if (w.ask) "yes" else "no");
    saved(dir, name);
    end(w);
}
fn make(w: *Win) void {
    const n = std.mem.trim(u8, w.new.t.items, " ");
    if (n.len == 0) return w.focus(.name);
    const base = full(w.dir.t.items);
    defer gpa.free(base);
    const p = std.fs.path.join(gpa, &.{ base, n }) catch return;
    defer gpa.free(p);
    if (std.mem.indexOfScalar(u8, n, '/') != null) {
        w.said = "A name can't have a / in it.";
        return;
    }
    makeAll(p) catch {
        w.said = "The folder could not be made here.";
        return;
    };
    w.focus(.name);
    w.go(p);
}

const Id = enum(u32) { format = 1, sub, up, place, new, save, copy, ask, name, folder, newname, _ };
const places = [_]struct { []const u8, gfx.Icon }{ .{ "Screenshots", .picture }, .{ "Pictures", .picture }, .{ "Desktop", .desktop }, .{ "Documents", .document }, .{ "Downloads", .download }, .{ "Home", .home } };
/// Caller owns it.
fn placePath(i: usize) []const u8 {
    if (i == 0) return std.fs.path.join(gpa, &.{ desk.userDir("PICTURES"), "Screenshots" }) catch "";
    return gpa.dupe(u8, switch (i) {
        1 => desk.userDir("PICTURES"),
        2 => desk.userDir("DESKTOP"),
        3 => desk.userDir("DOCUMENTS"),
        4 => desk.userDir("DOWNLOAD"),
        else => std.posix.getenv("HOME") orelse "/",
    }) catch "";
}

const do: wl.Do = .{ .draw = draw, .act = act, .key = key, .wheel = wheel, .closed = closed };
const side = 16;
fn field(s: *Surf, p: *Paint, w: *Win, r: gfx.Rect, f: Field, id: Id) void {
    const th = &look.th;
    const l = w.line(f);
    const on = w.on == f;
    const hot = s.hit(r, @intFromEnum(id), 0);
    p.round(r, 6, if (on or hot) th.accent else th.line);
    p.round(r.inset(1), 5, gfx.mix(th.surface, th.raised, 60));
    const was = p.cv.push(p.r(r.inset(2)));
    defer p.cv.clip = was;
    const fs = look.font();
    // The end being typed at stays in sight.
    const upto = p.width(l.t.items[0..l.at], fs, false);
    const shift = @max(0, upto - (r.w - 24));
    const x = r.x + 10 - shift;
    if (on and l.all) p.fill(.{ .x = x - 2, .y = r.y + 6, .w = p.width(l.t.items, fs, false) + 4, .h = r.h - 12 }, th.accent_deep);
    _ = p.text(.{ .x = x, .y = r.y, .w = 8000, .h = r.h }, l.t.items, fs, if (on and l.all) th.accent_text else th.text, .{});
    if (on and !l.all) p.fill(.{ .x = x + upto, .y = r.y + 7, .w = 2, .h = r.h - 14 }, th.accent);
}
fn label(p: *Paint, x: i32, y: i32, t: []const u8) void {
    _ = p.text(.{ .x = x, .y = y, .w = 300, .h = 20 }, t, look.font() - 1, look.th.dim, .{});
}
fn draw(s: *Surf, p: *Paint) void {
    const w = s.ctx(Win);
    const th = &look.th;
    const fs = look.font();
    p.fill(.{ .w = s.w, .h = s.h }, th.surface);
    // The picture, as large as its corner allows.
    const box: gfx.Rect = .{ .x = side, .y = side, .w = @divTrunc(s.w * 2, 5) - side, .h = 164 };
    p.fill(box, gfx.mix(th.surface, 0, 90));
    preview(p, w, box);
    var b: [64]u8 = undefined;
    _ = p.text(.{ .x = box.x, .y = box.y + box.h + 2, .w = box.w, .h = 20 }, std.fmt.bufPrint(&b, "{d} x {d}", .{ w.pic.w, w.pic.h }) catch "", fs - 1, th.dim, .{ .center = true });

    const x = box.x + box.w + 18;
    const rw = s.w - side - x;
    label(p, x, side - 4, "Name");
    field(s, p, w, .{ .x = x, .y = side + 18, .w = rw, .h = 34 }, .name, .name);
    label(p, x, side + 60, "Format");
    const f = split(std.mem.trim(u8, w.name.t.items, " "))[1] orelse w.format;
    var fx = x;
    for ([_][]const u8{ "PNG", "JPEG", "BMP" }, 0..) |n, i| {
        const r: gfx.Rect = .{ .x = fx, .y = side + 82, .w = 74, .h = 32 };
        look.button(p, r, n, if (@intFromEnum(f) == i) .main else .plain, s.hit(r, @intFromEnum(Id.format), i));
        fx += 82;
    }
    _ = p.text(.{ .x = fx + 4, .y = side + 82, .w = s.w - side - fx - 4, .h = 32 }, switch (f) {
        .png => "Exact picture",
        .jpeg => "Smaller file",
        .bmp => "Large, for old programs",
    }, fs - 1, th.dim, .{});
    label(p, x, side + 122, "Folder");
    field(s, p, w, .{ .x = x, .y = side + 144, .w = rw, .h = 34 }, .folder, .folder);

    // Places, then the folders inside the chosen one.
    const top = side + 200;
    const foot = s.h - 60;
    const row = fs + 17;
    const pw = 158;
    const here = full(w.dir.t.items);
    defer gpa.free(here);
    for (places, 0..) |q, i| {
        const r: gfx.Rect = .{ .x = side, .y = top + @as(i32, @intCast(i)) * row, .w = pw, .h = row - 2 };
        if (r.y + r.h > foot) break;
        const path = placePath(i);
        defer gpa.free(path);
        const on = std.mem.eql(u8, path, here);
        const hot = s.hit(r, @intFromEnum(Id.place), i);
        if (on or hot) look.lit(p, r, on);
        const col = if (on) th.accent_text else th.text;
        p.icon(q[1], r.x + 8, r.y + @divTrunc(r.h - 18, 2), 18, if (on) col else th.accent);
        _ = p.text(.{ .x = r.x + 34, .y = r.y, .w = r.w - 38, .h = r.h }, q[0], fs, col, .{});
    }
    const lx = side + pw + 14;
    const lw = s.w - side - lx;
    const frame: gfx.Rect = .{ .x = lx, .y = top, .w = lw, .h = foot - top };
    p.round(frame, 7, th.line);
    p.round(frame.inset(1), 6, gfx.mix(th.surface, 0, 40));
    const up: gfx.Rect = .{ .x = lx + 5, .y = top + 5, .w = lw - 130, .h = 30 };
    if (s.hit(up, @intFromEnum(Id.up), 0)) look.lit(p, up, false);
    p.icon(.up, up.x + 7, up.y + 6, 18, th.accent);
    _ = p.text(.{ .x = up.x + 32, .y = up.y, .w = up.w - 36, .h = up.h }, "Up one folder", fs, th.text, .{});
    const nb: gfx.Rect = .{ .x = lx + lw - 119, .y = top + 6, .w = 112, .h = 28 };
    look.button(p, nb, "New folder", .plain, s.hit(nb, @intFromEnum(Id.new), 0));
    var y: i32 = top + 40;
    if (w.making) {
        p.icon(.folder, lx + 12, y + @divTrunc(32 - 18, 2), 18, th.accent);
        field(s, p, w, .{ .x = lx + 36, .y = y, .w = lw - 46, .h = 32 }, .new, .newname);
        y += 38;
    }
    w.fits = @intCast(@max(1, @divTrunc(foot - 4 - y, row)));
    w.scroll = @min(w.scroll, w.subs.items.len -| w.fits);
    for (w.subs.items[w.scroll..], w.scroll..) |n, i| {
        if (y + row > foot - 2) break;
        const r: gfx.Rect = .{ .x = lx + 5, .y = y, .w = lw - 18, .h = row - 2 };
        if (s.hit(r, @intFromEnum(Id.sub), i)) look.lit(p, r, false);
        gfx.fileIcon(&p.cv, .folder, p.n(r.x + 7), p.n(r.y + @divTrunc(r.h - 18, 2)), p.n(18), th.accent, th.surface);
        _ = p.text(.{ .x = r.x + 32, .y = r.y, .w = r.w - 38, .h = r.h }, n, fs, th.text, .{});
        y += row;
    }
    if (w.subs.items.len == 0 and !w.making) _ = p.text(.{ .x = lx, .y = top + 44, .w = lw, .h = 40 }, if (w.found) "No folders in here" else "This folder will be made when you save", fs, th.dim, .{ .center = true });
    if (w.subs.items.len > w.fits) {
        const h: f32 = @floatFromInt(foot - top - 46);
        const n: f32 = @floatFromInt(w.subs.items.len);
        const a = h * @as(f32, @floatFromInt(w.scroll)) / n;
        p.fill(.{ .x = lx + lw - 9, .y = top + 40 + @as(i32, @intFromFloat(a)), .w = 4, .h = @intFromFloat(@max(12, h * @as(f32, @floatFromInt(w.fits)) / n)) }, th.accent_deep);
    }

    const sb: gfx.Rect = .{ .x = s.w - side - 118, .y = s.h - 48, .w = 118, .h = 34 };
    const cb: gfx.Rect = .{ .x = sb.x - 128, .y = sb.y, .w = 118, .h = 34 };
    look.button(p, sb, if (w.sure) "Replace" else "Save", if (w.sure) .danger else .main, s.hit(sb, @intFromEnum(Id.save), 0));
    look.button(p, cb, "Only copy", .plain, s.hit(cb, @intFromEnum(Id.copy), 0));
    const ar: gfx.Rect = .{ .x = side, .y = sb.y, .w = cb.x - side - 10, .h = 34 };
    if (w.said.len > 0) {
        var lines: [2][]const u8 = undefined;
        const n = @import("pop.zig").wrap(p, w.said, fs - 1, ar.w, &lines);
        for (lines[0..n], 0..) |l, i| _ = p.text(.{ .x = ar.x, .y = ar.y + @divTrunc(34 - @as(i32, @intCast(n)) * 17, 2) + @as(i32, @intCast(i)) * 17, .w = ar.w, .h = 17 }, l, fs - 1, th.alert_shine, .{ .bold = true });
        return;
    }
    const hot = s.hit(ar, @intFromEnum(Id.ask), 0);
    const tick: gfx.Rect = .{ .x = ar.x, .y = ar.y + 8, .w = 18, .h = 18 };
    p.round(tick, 4, if (hot or w.ask) th.accent else th.line);
    p.round(tick.inset(1), 3, if (w.ask) th.accent_deep else th.raised);
    if (w.ask) p.icon(.check, tick.x + 2, tick.y + 2, 14, th.accent_text);
    _ = p.text(.{ .x = ar.x + 27, .y = ar.y, .w = ar.w - 27, .h = 34 }, "Ask me every time", fs, th.text, .{});
}
fn preview(p: *Paint, w: *Win, box: gfx.Rect) void {
    const q = p.r(box);
    const iw: i32 = @intCast(w.pic.w);
    const ih: i32 = @intCast(w.pic.h);
    const k = @min(1, @min(@as(f32, @floatFromInt(q.w)) / @as(f32, @floatFromInt(iw)), @as(f32, @floatFromInt(q.h)) / @as(f32, @floatFromInt(ih))));
    const tw = @max(1, @as(i32, @intFromFloat(@as(f32, @floatFromInt(iw)) * k)));
    const th = @max(1, @as(i32, @intFromFloat(@as(f32, @floatFromInt(ih)) * k)));
    if (tw != w.tw or th != w.th) {
        const px = gpa.alloc(u32, @intCast(tw * th)) catch return;
        shrink(w.pic, px, @intCast(tw), @intCast(th));
        if (w.thumb.len > 0) gpa.free(w.thumb);
        w.thumb = px;
        w.tw = tw;
        w.th = th;
    }
    p.cv.image(q.x + @divTrunc(q.w - tw, 2), q.y + @divTrunc(q.h - th, 2), tw, th, w.thumb);
}
/// Each new dot is the average of those it stands for.
fn shrink(p: Picture, out: []u32, w: usize, h: usize) void {
    for (0..h) |y| {
        const y0 = y * p.h / h;
        const y1 = @max(y0 + 1, (y + 1) * p.h / h);
        for (0..w) |x| {
            const x0 = x * p.w / w;
            const x1 = @max(x0 + 1, (x + 1) * p.w / w);
            var sum: [3]usize = .{ 0, 0, 0 };
            for (y0..y1) |j| for (x0..x1) |i| {
                const q = p.rgba[(j * p.w + i) * 4 ..][0..3];
                for (&sum, q) |*a, v| a.* += v;
            };
            const n = (y1 - y0) * (x1 - x0);
            out[y * w + x] = @intCast(0xff000000 | (sum[0] / n) << 16 | (sum[1] / n) << 8 | sum[2] / n);
        }
    }
}
fn act(s: *Surf, id: u32, i: usize, b: u32) void {
    if (b != c.BTN_LEFT) return;
    const w = s.ctx(Win);
    switch (@as(Id, @enumFromInt(id))) {
        .format => {
            w.format = @enumFromInt(i);
            // An ending that was typed gives way to the button.
            const n = split(w.name.t.items);
            if (n[1] != null) w.name.t.shrinkRetainingCapacity(n[0].len);
            w.name.at = @min(w.name.at, w.name.t.items.len);
            w.fresh();
        },
        .place => {
            w.focus(.name);
            const p = placePath(i);
            defer gpa.free(p);
            w.go(p);
        },
        .sub => if (i < w.subs.items.len) {
            w.focus(.name);
            const base = full(w.dir.t.items);
            defer gpa.free(base);
            const p = std.fs.path.join(gpa, &.{ base, w.subs.items[i] }) catch return;
            defer gpa.free(p);
            w.go(p);
        },
        .up => {
            w.focus(.name);
            const base = full(w.dir.t.items);
            defer gpa.free(base);
            w.go(std.fs.path.dirname(base) orelse "/");
        },
        .new => {
            w.fresh();
            w.making = true;
            w.new.set("New folder");
            w.focus(.new);
            w.new.all = true;
        },
        .save => return if (w.making and w.on == .new) {
            make(w);
            s.redraw();
        } else pressSave(s, w),
        .copy => return copyOnly(w),
        .ask => {
            w.ask = !w.ask;
        },
        .name, .folder, .newname => {
            const f: Field = switch (@as(Id, @enumFromInt(id))) {
                .name => .name,
                .folder => .folder,
                else => .new,
            };
            const l = w.line(f);
            if (w.on == f and !l.all) {
                for (s.hits.items) |h| if (h.id == id) {
                    l.at = text.hit(l.t.items, look.font(), @as(i32, @intFromFloat(wl.mouse_x)) - h.r.x - 10);
                };
            } else if (w.on == f) {
                l.all = false;
            } else w.focus(f);
        },
        else => {},
    }
    s.redraw();
}
/// Draws again only when the window is still there.
fn pressSave(s: *Surf, w: *Win) void {
    save(w);
    if (!s.dead) s.redraw();
}
fn wheel(s: *Surf, d: f32) void {
    const w = s.ctx(Win);
    if (d < 0) w.scroll -|= 2 else w.scroll = @min(w.scroll + 2, w.subs.items.len -| w.fits);
    s.redraw();
}
fn key(s: *Surf, k: wl.Key) void {
    const w = s.ctx(Win);
    switch (k.sym) {
        c.XKB_KEY_Escape => {
            if (w.on != .new) return copyOnly(w);
            w.focus(.name);
        },
        c.XKB_KEY_Return, c.XKB_KEY_KP_Enter => {
            if (w.on != .new) return pressSave(s, w);
            make(w);
        },
        c.XKB_KEY_Tab => w.focus(if (w.on == .name) .folder else .name),
        else => if (w.line(w.on).key(k)) {
            w.fresh();
            if (w.on == .folder) w.list();
        },
    }
    s.redraw();
}

test "endings choose the format" {
    try std.testing.expectEqual(Format.jpeg, split("a.JPG")[1].?);
    try std.testing.expectEqualStrings("a.b", split("a.b.png")[0]);
    try std.testing.expect(split("Screenshot 2026-12-22 20.32.10")[1] == null);
    try std.testing.expect(split(".png")[1] == null);
}
test "one line of text" {
    var l: Line = .{};
    defer l.t.deinit(gpa);
    l.set("né");
    l.at = l.back();
    l.put("x");
    try std.testing.expectEqualStrings("nxé", l.t.items);
    _ = l.key(.{ .sym = c.XKB_KEY_Delete, .text = "", .mods = .{} });
    try std.testing.expectEqualStrings("nx", l.t.items);
    l.all = true;
    _ = l.key(.{ .sym = c.XKB_KEY_b, .text = "b", .mods = .{} });
    try std.testing.expectEqualStrings("b", l.t.items);
}
