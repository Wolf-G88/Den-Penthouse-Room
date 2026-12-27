//! The desktop itself: wallpaper, icons, widgets and the right-click menu.
//! Icons and widgets are small surfaces of their own, so one changing never
//! redraws the whole screen. Where they are put is kept in layout.conf.
const std = @import("std");
const wl = @import("wl.zig");
const c = wl.c;
const look = @import("look.zig");
const pict = @import("pict.zig");
const room = @import("room.zig");
const run = @import("run.zig");
const sys = @import("sys.zig");
const pop = @import("pop.zig");
const panel = @import("panel.zig");
const ai = @import("ai.zig");
const files = @import("files.zig");
const clip = @import("clip.zig");
const apps = @import("apps.zig");
const notify = @import("notify.zig");
const main = @import("main.zig");
const common = @import("common");
const conf = common.conf;
const gfx = common.gfx;
const Surf = wl.Surf;
const Paint = wl.Paint;
const gpa = std.heap.c_allocator;

/// A screen's size in logical pixels.
pub fn sizeOf(o: *wl.Out) [2]i32 {
    for (room.st.screens.items) |s| if (std.mem.eql(u8, s.name, o.name)) return .{ s.w, s.h };
    return .{ @max(320, o.w), @max(200, o.h) };
}

var dir_arena: std.heap.ArenaAllocator = .init(gpa);
/// The user's DESKTOP, PICTURES, DOWNLOAD, DOCUMENTS, MUSIC or VIDEOS folder.
pub fn userDir(comptime name: []const u8) []const u8 {
    const S = struct {
        // Names the folder, or every call would share one answer.
        const which = name;
        var got: []const u8 = "";
    };
    if (S.got.len == 0) S.got = findDir(dir_arena.allocator(), name);
    return S.got;
}
fn findDir(a: std.mem.Allocator, name: []const u8) []const u8 {
    const home = std.posix.getenv("HOME") orelse "/";
    const cfg = std.posix.getenv("XDG_CONFIG_HOME") orelse "";
    const p = (if (cfg.len > 0) std.fs.path.join(a, &.{ cfg, "user-dirs.dirs" }) else std.fs.path.join(a, &.{ home, ".config/user-dirs.dirs" })) catch return home;
    const t = std.fs.cwd().readFileAlloc(a, p, 1 << 16) catch "";
    var kb: [40]u8 = undefined;
    const key = std.fmt.bufPrint(&kb, "XDG_{s}_DIR", .{name}) catch return home;
    var it = std.mem.splitScalar(u8, t, '\n');
    while (it.next()) |raw| {
        const l = conf.split(raw) orelse continue;
        if (!std.mem.eql(u8, l.key, key)) continue;
        const v = std.mem.trim(u8, l.value, "\"");
        if (std.mem.startsWith(u8, v, "$HOME/")) return std.fs.path.join(a, &.{ home, v[6..] }) catch home;
        if (v.len > 0 and v[0] == '/') return v;
    }
    const usual = [_][2][]const u8{ .{ "DESKTOP", "Desktop" }, .{ "PICTURES", "Pictures" }, .{ "DOWNLOAD", "Downloads" }, .{ "DOCUMENTS", "Documents" }, .{ "MUSIC", "Music" }, .{ "VIDEOS", "Videos" } };
    for (usual) |u| if (std.mem.eql(u8, u[0], name)) return std.fs.path.join(a, &.{ home, u[1] }) catch home;
    return home;
}
/// Opens a folder in the file manager.
pub fn openDir(p: []const u8) void {
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    const b = a.alloc(u8, 8192) catch return;
    run.spawn(conf.filesCommand(b, look.cfg.s.apps_files, run.quote(a, p)));
}

// Wallpaper


var walls: std.ArrayList(*Surf) = .empty;
const wall_do: wl.Do = .{ .draw = drawWall, .press = pressWall, .motion = moveWall, .release = letWall, .key = deskKey, .closed = goneWall };
fn goneWall(s: *Surf) void {
    remove(&walls, s);
}
fn remove(l: *std.ArrayList(*Surf), s: *Surf) void {
    for (l.items, 0..) |x, i| if (x == s) {
        _ = l.swapRemove(i);
        return;
    };
}
pub fn screens() void {
    outer: for (wl.outs.items) |o| {
        if (!o.ready) continue;
        for (walls.items) |w| if (w.o.out == o) continue :outer;
        const s = Surf.layered(.{ .name = "den-room-wall", .do = &wall_do, .layer = c.ZWLR_LAYER_SHELL_V1_LAYER_BACKGROUND, .keys = c.ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_ON_DEMAND, .anchor = 15, .zone = -1, .out = o, .clear = false, .still = true }) orelse continue;
        walls.append(gpa, s) catch {};
    }
    place();
}
fn drawWall(_: *Surf, p: *Paint) void {
    const s = &look.cfg.s;
    if (wallpaper(&p.cv, s.wallpaper, s.wallpaper_mode, .whole)) return;
    look.scene(&p.cv);
    _ = pict.convert(s.wallpaper, .whole, onPicture, 0);
}
fn onPicture(ok: bool, _: usize) void {
    if (ok) for (walls.items) |s| s.redraw();
}
/// Draws a picture over a whole canvas. False when it can't be read.
pub fn wallpaper(cv: *gfx.Canvas, name: []const u8, mode: conf.Fill, size: pict.Size) bool {
    const pic = pict.load(name, size) orelse return false;
    defer pic.free();
    const px = pic.px;
    const iw = pic.w;
    const ih = pic.h;
    // Behind the parts of a picture that can be seen through.
    const back = [3]u32{ look.th.scene_bottom >> 16 & 255, look.th.scene_bottom >> 8 & 255, look.th.scene_bottom & 255 };
    for (0..@as(usize, @intCast(iw)) * @as(usize, @intCast(ih))) |i| {
        const q = px[i * 4 ..][0..4];
        if (q[3] == 255) continue;
        for (q[0..3], back) |*v, u| v.* = @intCast((@as(u32, v.*) * q[3] + u * (255 - @as(u32, q[3]))) / 255);
    }
    const W: f32 = @floatFromInt(cv.w);
    const H: f32 = @floatFromInt(cv.h);
    // A picture that is meant to fill the screen does so without its paper frame.
    const in: Inner = if (mode == .fill) photo(px, iw, ih) else .{ .x = 0, .y = 0, .w = iw, .h = ih };
    const fw: f32 = @floatFromInt(in.w);
    const fh: f32 = @floatFromInt(in.h);
    // Picture pixels per screen pixel.
    const k: f32 = switch (mode) {
        .fill => @min(fw / W, fh / H),
        .fit => @max(fw / W, fh / H),
        .center, .tile => 1,
    };
    const ox = (fw - W * k) / 2;
    const oy = (fh - H * k) / 2;
    const w: usize = @intCast(cv.w);
    for (0..@intCast(cv.h)) |y| {
        const row = cv.px[y * w ..][0..w];
        for (row, 0..) |*d, x| {
            var sx = @as(f32, @floatFromInt(x)) * k + (if (mode == .tile) 0 else ox);
            var sy = @as(f32, @floatFromInt(y)) * k + (if (mode == .tile) 0 else oy);
            if (mode == .tile) {
                sx = @mod(sx, fw);
                sy = @mod(sy, fh);
            }
            if (sx < 0 or sy < 0 or sx >= fw or sy >= fh) {
                d.* = look.th.scene_bottom;
                continue;
            }
            d.* = sample(px, iw, ih, sx + @as(f32, @floatFromInt(in.x)), sy + @as(f32, @floatFromInt(in.y)), k);
        }
    }
    return true;
}
const Inner = struct { x: i32, y: i32, w: i32, h: i32 };
/// VRChat saves its prints as a full HD photo on a white sheet of 2048x1440,
/// with room for a note below. This is where the photo is.
fn photo(px: [*]const u8, w: i32, h: i32) Inner {
    const whole: Inner = .{ .x = 0, .y = 0, .w = w, .h = h };
    if (w != 2048 or h != 1440) return whole;
    const all = struct {
        fn white(p: [*]const u8, x: i32, y: i32) bool {
            const q = p[@as(usize, @intCast(y * 2048 + x)) * 4 ..];
            return q[0] > 240 and q[1] > 240 and q[2] > 240;
        }
    };
    var i: i32 = 0;
    while (i < 2048) : (i += 16) if (!all.white(px, i, 30)) return whole;
    i = 0;
    while (i < 1440) : (i += 16) if (!all.white(px, 30, i) or !all.white(px, 2017, i)) return whole;
    return .{ .x = 64, .y = 69, .w = 1920, .h = 1080 };
}
test photo {
    const a = std.testing.allocator;
    const px = try a.alloc(u8, 2048 * 1440 * 4);
    defer a.free(px);
    @memset(px, 255);
    try std.testing.expectEqual(@as(i32, 1920), photo(px.ptr, 2048, 1440).w);
    px[(30 * 2048 + 160) * 4] = 0;
    try std.testing.expectEqual(@as(i32, 2048), photo(px.ptr, 2048, 1440).w);
}
fn sample(px: [*]const u8, w: i32, h: i32, x: f32, y: f32, k: f32) u32 {
    var s: [3]f32 = .{ 0, 0, 0 };
    if (k > 1.05) {
        // Shrinking: the average of everything under the pixel.
        const x0: i32 = @intFromFloat(x);
        const y0: i32 = @intFromFloat(y);
        const x1 = @min(w, @max(x0 + 1, @as(i32, @intFromFloat(x + k))));
        const y1 = @min(h, @max(y0 + 1, @as(i32, @intFromFloat(y + k))));
        var j = y0;
        while (j < y1) : (j += 1) {
            var i = x0;
            while (i < x1) : (i += 1) {
                const q = px[@as(usize, @intCast(j * w + i)) * 4 ..];
                for (0..3) |n| s[n] += @floatFromInt(q[n]);
            }
        }
        const n: f32 = @floatFromInt((x1 - x0) * (y1 - y0));
        for (&s) |*v| v.* /= n;
    } else {
        const x0: i32 = @intFromFloat(x);
        const y0: i32 = @intFromFloat(y);
        const fx = x - @floor(x);
        const fy = y - @floor(y);
        const x1 = @min(w - 1, x0 + 1);
        const y1 = @min(h - 1, y0 + 1);
        for ([_]struct { i32, i32, f32 }{ .{ x0, y0, (1 - fx) * (1 - fy) }, .{ x1, y0, fx * (1 - fy) }, .{ x0, y1, (1 - fx) * fy }, .{ x1, y1, fx * fy } }) |q| {
            const at = px[@as(usize, @intCast(q[1] * w + q[0])) * 4 ..];
            for (0..3) |n| s[n] += @as(f32, @floatFromInt(at[n])) * q[2];
        }
    }
    return @as(u32, @intFromFloat(@min(255, s[0]))) << 16 | @as(u32, @intFromFloat(@min(255, s[1]))) << 8 | @as(u32, @intFromFloat(@min(255, s[2])));
}
fn pressWall(s: *Surf, b: u32, x: f32, y: f32) void {
    panel.here = s.o.out.?.name;
    if (b == c.BTN_LEFT) {
        const m = wl.modsNow();
        if (!m.ctrl and !m.shift) select(null);
        band.from = .{ x, y };
        band.wall = s;
        return;
    }
    select(null);
    if (b == c.BTN_RIGHT) deskMenu(@intFromFloat(x), @intFromFloat(y));
}

// A frame drawn over the desktop with the mouse takes the icons in it

var band: struct { from: ?[2]f32 = null, wall: ?*Surf = null, surf: ?*Surf = null } = .{};
const band_do: wl.Do = .{ .draw = drawBand, .closed = goneBand };
fn drawBand(s: *Surf, p: *Paint) void {
    p.shade(.{ .w = s.w, .h = s.h }, look.th.accent_deep, 90);
    for ([_]gfx.Rect{ .{ .w = s.w, .h = 1 }, .{ .y = s.h - 1, .w = s.w, .h = 1 }, .{ .w = 1, .h = s.h }, .{ .x = s.w - 1, .w = 1, .h = s.h } }) |r| p.shade(r, look.th.accent, 256);
}
fn goneBand(_: *Surf) void {
    band.surf = null;
}
fn moveWall(s: *Surf, x1: f32, y1: f32) void {
    const f = band.from orelse return;
    if (band.wall != s) return;
    const x = std.math.clamp(x1, 0, @as(f32, @floatFromInt(s.w)));
    const y = std.math.clamp(y1, 0, @as(f32, @floatFromInt(s.h)));
    if (band.surf == null and @abs(x - f[0]) + @abs(y - f[1]) < 8) return;
    const r: gfx.Rect = .{ .x = @intFromFloat(@min(x, f[0])), .y = @intFromFloat(@min(y, f[1])), .w = @max(2, @as(i32, @intFromFloat(@abs(x - f[0])))), .h = @max(2, @as(i32, @intFromFloat(@abs(y - f[1])))) };
    if (band.surf) |b| {
        b.resize(r.w, r.h);
        b.move(.{ r.y, 0, 0, r.x });
        b.redraw();
    } else band.surf = Surf.layered(.{ .name = "den-room-band", .do = &band_do, .layer = c.ZWLR_LAYER_SHELL_V1_LAYER_BOTTOM, .w = r.w, .h = r.h, .anchor = c.ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT, .zone = -1, .margin = .{ r.y, 0, 0, r.x }, .out = s.o.out, .ghost = true });
    if (s.o.out != mainOut()) return;
    const more = wl.modsNow().ctrl or wl.modsNow().shift;
    for (things.items) |t| if (t.kind == .icon) {
        const in = t.x < r.x + r.w and r.x < t.x + t.w and t.y < r.y + r.h and r.y < t.y + t.h;
        light(t, in or (more and t.sel));
    };
}
fn letWall(_: *Surf, _: u32, _: f32, _: f32) void {
    band.from = null;
    if (band.surf) |b| b.close();
    band.surf = null;
}
/// Keys while the desktop was clicked last.
fn deskKey(_: *Surf, k: wl.Key) void {
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    switch (k.sym) {
        c.XKB_KEY_Escape => select(null),
        c.XKB_KEY_Return, c.XKB_KEY_KP_Enter => openAll(0),
        c.XKB_KEY_Delete, c.XKB_KEY_KP_Delete => trashAll(0),
        c.XKB_KEY_F2 => if (selected) |t| if (movable(t)) files.rename(t.path, t.name, t.exec.len > 0, .{ t.x, t.y + t.h }),
        c.XKB_KEY_a, c.XKB_KEY_A => if (k.mods.ctrl) {
            for (things.items) |t| if (t.kind == .icon) light(t, true);
        } else jump(k.text),
        c.XKB_KEY_c, c.XKB_KEY_C, c.XKB_KEY_x, c.XKB_KEY_X => if (k.mods.ctrl) {
            const l = chosen(a);
            if (l.len > 0) files.copyAll(l, k.sym == c.XKB_KEY_x or k.sym == c.XKB_KEY_X);
        } else jump(k.text),
        c.XKB_KEY_v, c.XKB_KEY_V => if (k.mods.ctrl) pasteHere(0) else jump(k.text),
        c.XKB_KEY_Left => walk(-1, 0),
        c.XKB_KEY_Right => walk(1, 0),
        c.XKB_KEY_Up => walk(0, -1),
        c.XKB_KEY_Down => walk(0, 1),
        else => if (!k.mods.ctrl and !k.mods.alt) jump(k.text),
    }
}
/// To the next icon in a direction.
fn walk(dx: i32, dy: i32) void {
    const s = selected orelse {
        for (things.items) |t| if (t.kind == .icon) return select(t);
        return;
    };
    var best: ?*Thing = null;
    var far: i32 = std.math.maxInt(i32);
    for (things.items) |t| {
        if (t == s or t.kind != .icon) continue;
        const along = (t.x - s.x) * dx + (t.y - s.y) * dy;
        const aside = @as(i32, @intCast(@abs((t.x - s.x) * dy + (t.y - s.y) * dx)));
        if (along < 10 or along + 3 * aside >= far) continue;
        far = along + 3 * aside;
        best = t;
    }
    if (best) |t| select(t);
}
/// To the next icon whose name starts with what was typed.
fn jump(text: []const u8) void {
    if (text.len == 0 or text[0] <= ' ') return;
    const n = things.items.len;
    const from = for (things.items, 0..) |t, i| {
        if (t == selected) break i + 1;
    } else 0;
    for (0..n) |i| {
        const t = things.items[(from + i) % n];
        if (t.kind == .icon and std.ascii.startsWithIgnoreCase(t.name, text)) return select(t);
    }
}
/// Home and the trash stay what and where they are.
fn movable(t: *const Thing) bool {
    return t.kind == .icon and !std.mem.eql(u8, t.path, "trash:") and !std.mem.eql(u8, t.path, std.posix.getenv("HOME") orelse "/");
}
fn chosen(a: std.mem.Allocator) []const []const u8 {
    var o: std.ArrayList([]const u8) = .empty;
    for (things.items) |t| if (t.sel and movable(t)) o.append(a, a.dupe(u8, t.path) catch break) catch break;
    return o.items;
}
fn howMany() usize {
    var n: usize = 0;
    for (things.items) |t| n += @intFromBool(t.sel);
    return n;
}
fn openAll(_: usize) void {
    // Opening some can change the list.
    var l: [12]*Thing = undefined;
    var n: usize = 0;
    for (things.items) |t| if (t.sel and n < l.len) {
        l[n] = t;
        n += 1;
    };
    for (l[0..n]) |t| open(t);
}
fn trashAll(_: usize) void {
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const l = chosen(ar.allocator());
    if (l.len > 0) files.allToTrash(l);
}
fn copyAll(cut: usize) void {
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const l = chosen(ar.allocator());
    if (l.len > 0) files.copyAll(l, cut == 1);
}
/// The icon that would take what is being dragged.
var target: ?*Thing = null;
fn aim(t: ?*Thing) void {
    if (target == t) return;
    const old = target;
    target = t;
    for ([_]?*Thing{ old, t }) |x| if (x) |y| if (y.surf) |s| s.redraw();
}
fn under(held: *Thing, x: i32, y: i32) ?*Thing {
    if (!movable(held)) return null;
    for (things.items) |t| {
        if (t == held or t.sel or t.kind != .icon or (!t.dir and t.exec.len == 0)) continue;
        // The middle of it, so that icons can still be put side by side.
        if (x >= t.x + @divTrunc(t.w, 6) and x < t.x + t.w - @divTrunc(t.w, 6) and y >= t.y and y < t.y + t.h - 10) return t;
    }
    return null;
}
fn putBack() void {
    for (things.items) |t| if (t.sel) {
        t.want = t.from;
        t.go();
    };
}
fn dropOn(t: *Thing) void {
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    const l = chosen(a);
    if (l.len == 0) return;
    if (std.mem.eql(u8, t.path, "trash:")) return files.allToTrash(l);
    if (t.dir) return files.moveInto(t.path, l);
    var cmd: std.ArrayList(u8) = .empty;
    cmd.appendSlice(a, t.exec) catch return;
    for (l) |p| cmd.print(a, " {s}", .{run.quote(a, p)}) catch return;
    run.startOn(cmd.items, t.name, strong(t));
}
/// The mouse took an icon over a window: from here on it is files that are
/// dragged, for the program in there.
pub fn pickUp() void {
    const t = for (things.items) |t| {
        if (t.kind == .icon and t.down != null and t.dragged) break t;
    } else return;
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    const l = chosen(a);
    if (l.len == 0 or !wl.dragFiles(files.uris(a, l))) return;
    t.down = null;
    aim(null);
    putBack();
}

// Things that can be dragged and stay where they are put

const Kind = enum { clock, system, cpu, memory, disk, network, ai, icon };
const Thing = struct {
    kind: Kind,
    /// "widget.cpu" or "icon.NAME": its line in layout.conf.
    key: []const u8,
    name: []const u8 = "",
    path: []const u8 = "",
    icon: []const u8 = "",
    exec: []const u8 = "",
    dir: bool = false,
    surf: ?*Surf = null,
    w: i32,
    h: i32,
    // Where the window manager has it, and where it should go.
    x: i32 = 0,
    y: i32 = 0,
    want: [2]i32 = .{ 0, 0 },
    sent: [2]i32 = .{ 0, 0 },
    flying: bool = false,
    down: ?[2]f32 = null,
    /// The mouse while a move is on its way, and whether it let go by then.
    /// Only the last place counts, and only once the move has landed.
    late: ?[2]f32 = null,
    let_go: bool = false,
    /// Where it was before it was dragged.
    from: [2]i32 = .{ 0, 0 },
    sel: bool = false,
    dragged: bool = false,
    clicked: i64 = 0,

    fn free(t: *Thing) void {
        if (t.surf) |s| s.close();
        for ([_][]const u8{ t.key, t.name, t.path, t.icon, t.exec }) |s| if (s.len > 0) gpa.free(s);
        gpa.destroy(t);
    }
    fn go(t: *Thing) void {
        const s = t.surf orelse return;
        if (t.flying) return;
        if (t.want[0] == t.sent[0] and t.want[1] == t.sent[1]) return;
        t.sent = t.want;
        t.flying = true;
        s.move(.{ t.sent[1], 0, 0, t.sent[0] });
        // Until this answer, mouse positions still count from the old place.
        const cb = c.wl_display_sync(wl.display);
        _ = c.wl_callback_add_listener(cb, &landed, s);
    }
};
const landed: c.wl_callback_listener = .{ .done = onLanded };
fn onLanded(d: ?*anyopaque, cb: ?*c.wl_callback, _: u32) callconv(.c) void {
    c.wl_callback_destroy(cb);
    for (things.items) |t| if (t.surf != null and @as(?*anyopaque, t.surf) == d) {
        t.flying = false;
        t.x = t.sent[0];
        t.y = t.sent[1];
        const s = t.surf.?;
        if (t.late) |p| {
            t.late = null;
            moveThing(s, p[0], p[1]);
        } else t.go();
        if (t.let_go) {
            t.let_go = false;
            letThing(s, c.BTN_LEFT, 0, 0);
        }
        return;
    };
}
var things: std.ArrayList(*Thing) = .empty;
var selected: ?*Thing = null;
const thing_do: wl.Do = .{ .draw = drawThing, .press = pressThing, .motion = moveThing, .release = letThing, .leave = leaveThing, .closed = goneThing, .stretch = &.{ .sides = sidesOf, .limits = limitsOf, .done = stretched } };
fn sidesOf(s: *Surf) wl.Sides {
    return if (s.ctx(Thing).kind == .icon) .{} else .{ .l = true, .r = true, .t = true, .b = true };
}
fn limitsOf(s: *Surf) [4]i32 {
    const t = s.ctx(Thing);
    const a = panel.area(s.o.out.?);
    return .{ 120, @divTrunc(heightOf(t.kind) * 2, 5), a.w, a.h };
}
fn stretched(s: *Surf, r: gfx.Rect) void {
    const t = s.ctx(Thing);
    t.w = r.w;
    t.h = r.h;
    t.x = r.x;
    t.y = r.y;
    t.want = .{ r.x, r.y };
    t.sent = t.want;
    keepSpot(t);
    keepSize(t.key[7..], r.w, r.h);
}
fn keepSpot(t: *Thing) void {
    var b: [40]u8 = undefined;
    // From the first widget moved on, the others stay where they are too,
    // rather than close the gap.
    if (t.kind != .icon) for (things.items) |q| {
        if (q == t or q.kind == .icon) continue;
        const saved = conf.read(gpa, "layout.conf") orelse gpa.dupe(u8, "") catch return;
        defer gpa.free(saved);
        if (find(saved, q.key) == null) conf.set("layout.conf", q.key, std.fmt.bufPrint(&b, "{d} {d}", .{ q.want[0], q.want[1] }) catch continue) catch {};
    };
    conf.set("layout.conf", t.key, std.fmt.bufPrint(&b, "{d} {d}", .{ t.want[0], t.want[1] }) catch return) catch {};
}
/// Remembers how big the user made something.
pub fn keepSize(name: []const u8, w: i32, h: i32) void {
    var k: [40]u8 = undefined;
    var b: [40]u8 = undefined;
    conf.set("layout.conf", std.fmt.bufPrint(&k, "size.{s}", .{name}) catch return, std.fmt.bufPrint(&b, "{d} {d}", .{ w, h }) catch return) catch {};
}
/// How big the user made a kind of pop-up, in percent. "" is all of them.
pub fn keptZoom(name: []const u8) i32 {
    const all = look.cfg.s.popup_size;
    if (name.len == 0) return all;
    if (conf.safe_mode) return 100;
    const saved = conf.read(gpa, "layout.conf") orelse return all;
    defer gpa.free(saved);
    var k: [60]u8 = undefined;
    const key = std.fmt.bufPrint(&k, "zoom.{s}", .{name}) catch return all;
    var it = std.mem.splitScalar(u8, saved, '\n');
    while (it.next()) |raw| {
        const l = conf.split(raw) orelse continue;
        if (std.mem.eql(u8, l.key, key)) return std.math.clamp(std.fmt.parseInt(i32, l.value, 10) catch return all, 50, 300);
    }
    return all;
}
pub fn keepZoom(name: []const u8, percent: ?i32) void {
    var k: [60]u8 = undefined;
    var b: [12]u8 = undefined;
    const v: ?[]const u8 = if (percent) |p| std.fmt.bufPrint(&b, "{d}", .{std.math.clamp(p, 50, 300)}) catch return else null;
    conf.set("layout.conf", std.fmt.bufPrint(&k, "zoom.{s}", .{name}) catch return, v) catch {};
}
/// For surfaces: how much bigger than drawn, by their name.
pub fn zoomOf(name: []const u8) f32 {
    if (!std.mem.startsWith(u8, name, "den-room-")) return 1;
    for (pop.names) |n| if (std.mem.eql(u8, n[0], name[9..])) return @as(f32, @floatFromInt(keptZoom(name[9..]))) / 100;
    return 1;
}
pub fn keptSize(name: []const u8) ?[2]i32 {
    if (conf.safe_mode) return null;
    const saved = conf.read(gpa, "layout.conf") orelse return null;
    defer gpa.free(saved);
    var k: [40]u8 = undefined;
    const z = find(saved, std.fmt.bufPrint(&k, "size.{s}", .{name}) catch return null) orelse return null;
    return if (z[0] > 0 and z[1] > 0) z else null;
}
fn goneThing(s: *Surf) void {
    s.ctx(Thing).surf = null;
}
fn select(t: ?*Thing) void {
    selected = t;
    for (things.items) |x| light(x, x == t);
}
fn light(t: *Thing, on: bool) void {
    if (t.sel == on) return;
    t.sel = on;
    if (on) selected = t else if (selected == t) selected = null;
    if (t.surf) |s| s.redraw();
}
pub const all_widgets = [_][]const u8{ "clock", "system", "cpu", "memory", "disk", "network", "ai" };
pub const widget_names = [_][]const u8{ "Clock", "System", "Processor cores", "Memory", "Disk", "Network", "AI usage" };
/// Widgets are drawn for this width; `usual` is what they start with.
const WW = 300;
fn usualSize(k: Kind) [2]i32 {
    return .{ 264, @divTrunc(heightOf(k) * 264, WW) };
}
fn heightOf(k: Kind) i32 {
    return switch (k) {
        .clock => 112,
        .system => 156,
        .cpu => if (sys.cores > 16) 176 else 140,
        .memory => if (sys.swap_all > 0) 118 else 80,
        .disk => 84,
        .network => 142,
        .ai => ai.height(),
        .icon => iconH(),
    };
}
fn has(list: []const u8, name: []const u8) bool {
    var it = std.mem.tokenizeScalar(u8, list, ' ');
    while (it.next()) |x| if (std.mem.eql(u8, x, name)) return true;
    return false;
}
pub fn hasWidget(name: []const u8) bool {
    return has(look.cfg.s.desktop_widgets, name);
}

/// Reads the settings and the Desktop folder again.
pub fn rebuild(all: bool) void {
    selected = null;
    target = null;
    if (all) for (walls.items) |w| w.redraw();
    for (things.items) |t| t.free();
    things.clearRetainingCapacity();
    var it = std.mem.tokenizeScalar(u8, look.cfg.s.desktop_widgets, ' ');
    while (it.next()) |n| {
        const k = std.meta.stringToEnum(Kind, n) orelse continue;
        if (k == .icon) continue;
        add(.{ .kind = k, .key = std.fmt.allocPrint(gpa, "widget.{s}", .{n}) catch continue, .w = usualSize(k)[0], .h = usualSize(k)[1] });
    }
    if (look.cfg.s.desktop_icons) readDesktop();
    place();
}
fn add(t: Thing) void {
    const x = gpa.create(Thing) catch return;
    x.* = t;
    things.append(gpa, x) catch {};
}
fn dupe(s: []const u8) []const u8 {
    return if (s.len == 0) "" else gpa.dupe(u8, s) catch "";
}
fn iconW() i32 {
    const l = look.cfg.s.desktop_label_size;
    return @max(6 * l, look.cfg.s.desktop_icon_size + 4 * l);
}
fn iconH() i32 {
    return look.cfg.s.desktop_icon_size + 14 + 2 * (look.cfg.s.desktop_label_size + 5);
}
/// The icons have a new size: each stays where it is, and those the user
/// never moved line up again.
pub fn sizeIcons() void {
    for (things.items) |t| if (t.kind == .icon) {
        t.w = iconW();
        t.h = iconH();
        if (t.surf) |s| s.resize(t.w, t.h);
    };
    place();
}
/// Makes one widget bigger or smaller by some percent of its usual size.
pub fn growWidget(name: []const u8, by: i32) void {
    for (things.items) |t| if (t.kind != .icon and std.mem.eql(u8, t.key[7..], name)) {
        const u = usualSize(t.kind);
        // From the size it has, so a shape made by hand is kept.
        const now = @max(1, @divTrunc(t.w * 100 + @divTrunc(u[0], 2), u[0]));
        const to = std.math.clamp(now + by, 46, 400);
        const o = mainOut() orelse return;
        const a = panel.area(o);
        const w = std.math.clamp(@divTrunc(u[0] * to, 100), 120, a.w);
        const h = std.math.clamp(@divTrunc(t.h * w, t.w), 30, a.h);
        keepSize(name, w, h);
        return place();
    };
}
/// The usual width, for showing a kept size in percent.
pub const usual_width = 264;
pub fn stepIcons(up: bool) void {
    const z = &look.cfg.s.desktop_icon_size;
    const by = @max(4, @divTrunc(z.*, 32) * 4);
    z.* = std.math.clamp(if (up) z.* + by else z.* - by, 16, 192);
    sizeIcons();
    // Written once the wheel rests.
    run.after(400, saveIcons, 0);
}
fn saveIcons(_: usize) void {
    var b: [8]u8 = undefined;
    main.save("desktop.icon_size", std.fmt.bufPrint(&b, "{d}", .{look.cfg.s.desktop_icon_size}) catch return);
}
fn keyOf(path: []const u8) ![]const u8 {
    var k: std.ArrayList(u8) = .empty;
    try k.appendSlice(gpa, "icon.");
    // A name may hold anything; the file's lines may not.
    for (std.fs.path.basename(path)) |ch| if (ch == '=' or ch == '%' or ch == '#' or ch < 32) try k.print(gpa, "%{x:0>2}", .{ch}) else try k.append(gpa, ch);
    return k.toOwnedSlice(gpa);
}
/// A renamed file stays where it was.
pub fn follow(old: []const u8, new: []const u8) void {
    const a = keyOf(old) catch return;
    defer gpa.free(a);
    const b = keyOf(new) catch return;
    defer gpa.free(b);
    for (things.items) |t| if (std.mem.eql(u8, t.key, a)) {
        var v: [40]u8 = undefined;
        conf.set("layout.conf", b, std.fmt.bufPrint(&v, "{d} {d}", .{ t.want[0], t.want[1] }) catch return) catch {};
    };
    conf.set("layout.conf", a, null) catch {};
}
fn icon(name: []const u8, path: []const u8, pic: []const u8, exec: []const u8, dir: bool) void {
    add(.{ .kind = .icon, .key = keyOf(path) catch return, .name = dupe(name), .path = dupe(path), .icon = dupe(pic), .exec = dupe(exec), .dir = dir, .w = iconW(), .h = iconH() });
}
fn readDesktop() void {
    const home = std.posix.getenv("HOME") orelse "/";
    icon("Home", home, "", "", true);
    icon("Trash", "trash:", "", "", true);
    const dir = userDir("DESKTOP");
    // Some set the Desktop to be the home folder itself; that is no desktop.
    if (std.mem.eql(u8, std.mem.trimRight(u8, dir, "/"), home)) return;
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    var d = std.fs.cwd().openDir(dir, .{ .iterate = true }) catch return;
    defer d.close();
    const E = struct { n: []const u8, dir: bool };
    var l: std.ArrayList(E) = .empty;
    var it = d.iterate();
    while (it.next() catch null) |e| {
        if (e.name[0] == '.' or l.items.len >= 200) continue;
        const is_dir = if (e.kind == .directory) true else if (e.kind == .sym_link) (if (d.statFile(e.name)) |s| s.kind == .directory else |_| false) else false;
        l.append(a, .{ .n = a.dupe(u8, e.name) catch continue, .dir = is_dir }) catch {};
    }
    std.mem.sort(E, l.items, {}, struct {
        fn lt(_: void, x: E, y: E) bool {
            return if (x.dir != y.dir) x.dir else std.ascii.lessThanIgnoreCase(x.n, y.n);
        }
    }.lt);
    for (l.items) |e| {
        const p = std.fs.path.join(a, &.{ dir, e.n }) catch continue;
        if (!e.dir and std.mem.endsWith(u8, e.n, ".desktop")) if (apps.parse(a, e.n, d.readFileAlloc(a, e.n, 256 << 10) catch "")) |x| {
            icon(x.name, p, x.icon, x.exec, false);
            continue;
        };
        icon(e.n, p, "", "", e.dir);
    }
}
/// The Desktop folder changed.
pub fn refresh(_: usize) void {
    rebuild(false);
}
fn mainOut() ?*wl.Out {
    // The screen at the top left is where icons and widgets live.
    var best: ?*wl.Out = null;
    var bx: i32 = std.math.maxInt(i32);
    for (wl.outs.items) |o| {
        if (!o.ready) continue;
        for (room.st.screens.items) |s| if (std.mem.eql(u8, s.name, o.name) and s.x + s.y < bx) {
            best = o;
            bx = s.x + s.y;
        };
    }
    return best;
}
/// Puts everything where the user left it, and what is new in free spots.
pub fn place() void {
    const o = mainOut() orelse return;
    const z = sizeOf(o);
    const a = panel.area(o);
    const saved = conf.read(gpa, "layout.conf") orelse gpa.dupe(u8, "") catch return;
    defer gpa.free(saved);
    for (things.items) |t| if (t.kind != .icon) {
        const kept = keptSize(t.key[7..]) orelse usualSize(t.kind);
        t.w = std.math.clamp(kept[0], 60, a.w);
        t.h = std.math.clamp(kept[1], 30, a.h);
        if (t.surf) |s| s.resize(t.w, t.h);
    };
    var wx = a.x + a.w - 10;
    var column: i32 = 0;
    var wy = a.y + 8;
    for (things.items) |t| {
        const spot = if (conf.safe_mode) null else find(saved, t.key);
        if (spot) |s| {
            t.want = s;
        } else if (t.kind != .icon) {
            var tries: u32 = 0;
            while (tries < 40) : (tries += 1) {
                if (wy + t.h > a.y + a.h and wy > a.y + 8) {
                    wy = a.y + 8;
                    wx -= @max(column, t.w) + 12;
                    column = 0;
                }
                column = @max(column, t.w);
                t.want = .{ wx - t.w, wy };
                // Below whatever the user has put here.
                const covers = for (things.items) |q| {
                    if (q == t or q.kind == .icon) continue;
                    const u = find(saved, q.key) orelse continue;
                    if (t.want[0] < u[0] + q.w and u[0] < t.want[0] + t.w and wy < u[1] + q.h and u[1] < wy + t.h) break u[1] + q.h;
                } else null;
                wy = (covers orelse break) + 12;
            }
            wy += t.h + 12;
        } else continue;
        // A smaller screen must not hide anything, but the saved spot stays.
        t.want = .{ std.math.clamp(t.want[0], 0, @max(0, z[0] - t.w)), std.math.clamp(t.want[1], a.y - 6, @max(a.y, a.y + a.h + 6 - t.h)) };
    }
    const rows = @max(1, @divTrunc(a.h, iconH() + look.cfg.s.desktop_icon_space));
    var cell: i32 = 0;
    for (things.items) |t| {
        if (t.kind != .icon or (!conf.safe_mode and find(saved, t.key) != null)) continue;
        while (cell < 1000) : (cell += 1) {
            const x = a.x + 6 + @divTrunc(cell, rows) * (iconW() + look.cfg.s.desktop_icon_space);
            const y = a.y + 4 + @mod(cell, rows) * (iconH() + look.cfg.s.desktop_icon_space);
            const taken = for (things.items) |q| {
                if (q == t or (q.kind == .icon and find(saved, q.key) == null)) continue;
                if (@abs(q.want[0] - x) < @divTrunc(iconW() * 3, 5) and @abs(q.want[1] - y) < @divTrunc(iconH() * 3, 5) and q.kind == .icon) break true;
            } else false;
            if (taken) continue;
            t.want = .{ @min(x, z[0] - t.w), y };
            cell += 1;
            break;
        }
    }
    for (things.items) |t| {
        if (t.surf == null) {
            t.x = t.want[0];
            t.y = t.want[1];
            t.sent = t.want;
            t.surf = Surf.layered(.{ .name = if (t.kind == .icon) "den-room-icon" else "den-room-widget", .do = &thing_do, .layer = c.ZWLR_LAYER_SHELL_V1_LAYER_BOTTOM, .w = t.w, .h = t.h, .anchor = c.ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT, .zone = -1, .margin = .{ t.y, 0, 0, t.x }, .out = o, .still = t.kind == .icon, .ctx = t });
        } else t.go();
    }
}
fn find(text: []const u8, key: []const u8) ?[2]i32 {
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        const l = conf.split(raw) orelse continue;
        if (!std.mem.eql(u8, l.key, key)) continue;
        var w = std.mem.tokenizeScalar(u8, l.value, ' ');
        const x = std.fmt.parseInt(i16, w.next() orelse return null, 10) catch return null;
        const y = std.fmt.parseInt(i16, w.next() orelse return null, 10) catch return null;
        return .{ x, y };
    }
    return null;
}

fn pressThing(s: *Surf, b: u32, x: f32, y: f32) void {
    const t = s.ctx(Thing);
    panel.here = s.o.out.?.name;
    const m = wl.modsNow();
    if (t.kind != .icon) select(null) else if (b == c.BTN_LEFT and (m.ctrl or m.shift)) {
        light(t, !t.sel);
        if (!t.sel) return;
    } else if (!t.sel) select(t);
    if (b == c.BTN_LEFT) {
        t.down = .{ x, y };
        t.dragged = false;
    } else if (b == c.BTN_RIGHT) thingMenu(t, t.x + @as(i32, @intFromFloat(x)), t.y + @as(i32, @intFromFloat(y)));
}
fn moveThing(s: *Surf, x: f32, y: f32) void {
    const t = s.ctx(Thing);
    const d = t.down orelse return;
    if (t.flying and t.kind == .icon) {
        t.late = .{ x, y };
        return;
    }
    if (!t.dragged and @abs(x - d[0]) + @abs(y - d[1]) < 6) return;
    if (!t.dragged) for (things.items) |q| {
        q.from = q.want;
    };
    t.dragged = true;
    const z = sizeOf(s.o.out.?);
    t.want = .{ std.math.clamp(t.x + @as(i32, @intFromFloat(x - d[0])), 0, @max(0, z[0] - t.w)), std.math.clamp(t.y + @as(i32, @intFromFloat(y - d[1])), 0, @max(0, z[1] - t.h)) };
    t.go();
    if (t.kind != .icon) return;
    // The other chosen ones come along.
    for (things.items) |q| if (q.sel and q != t) {
        q.want = .{ std.math.clamp(q.from[0] + t.want[0] - t.from[0], 0, @max(0, z[0] - q.w)), std.math.clamp(q.from[1] + t.want[1] - t.from[1], 0, @max(0, z[1] - q.h)) };
        q.go();
    };
    aim(under(t, t.x + @as(i32, @intFromFloat(x)), t.y + @as(i32, @intFromFloat(y))));
}
fn letThing(s: *Surf, b: u32, _: f32, _: f32) void {
    const t = s.ctx(Thing);
    if (b != c.BTN_LEFT or t.down == null) return;
    if (t.flying and t.kind == .icon) {
        t.let_go = true;
        return;
    }
    t.down = null;
    t.late = null;
    if (t.dragged) {
        if (target) |q| {
            aim(null);
            putBack();
            return dropOn(q);
        }
        // Line up neatly without jumping far.
        const g: i32 = if (t.kind == .icon) 4 else 2;
        for (things.items) |q| if (q == t or (t.kind == .icon and q.sel)) {
            q.want = .{ @divTrunc(q.want[0] + @divTrunc(g, 2), g) * g, @divTrunc(q.want[1] + @divTrunc(g, 2), g) * g };
            q.go();
            keepSpot(q);
        };
        return;
    }
    if (t.kind == .ai and ai.onCount() == 0) return main.settings("ai");
    if (t.kind != .icon) return;
    const now = std.time.milliTimestamp();
    if (howMany() > 1 and !wl.modsNow().ctrl and !wl.modsNow().shift) select(t);
    if (now - t.clicked < 450) {
        t.clicked = 0;
        open(t);
    } else t.clicked = now;
}
fn leaveThing(s: *Surf) void {
    if (s.ctx(Thing).let_go) return;
    s.ctx(Thing).down = null;
    aim(null);
}
fn open(t: *Thing) void {
    if (t.exec.len > 0) return run.startOn(t.exec, t.name, strong(t));
    if (t.dir) return openDir(t.path);
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    run.spawn(std.fmt.allocPrint(a, "exec xdg-open {s}", .{run.quote(a, t.path)}) catch return);
}

// Menus

var menu_thing: []const u8 = "";
fn picked() ?*Thing {
    for (things.items) |t| if (std.mem.eql(u8, t.key, menu_thing)) return t;
    return null;
}
fn thingMenu(t: *Thing, x: i32, y: i32) void {
    const a = pop.fresh();
    menu_thing = a.dupe(u8, t.key) catch return;
    menu_xy = .{ x, y };
    if (t.kind == .icon and howMany() > 1) {
        const n = howMany();
        pop.add(.{ .label = std.fmt.allocPrint(a, "Open all {d}", .{n}) catch "Open", .go = openAll });
        const l = chosen(a);
        if (l.len > 0) {
            pop.add(.{ .label = "", .line = true });
            pop.add(.{ .label = "Cut", .go = copyAll, .arg = 1 });
            pop.add(.{ .label = "Copy", .go = copyAll });
            pop.add(.{ .label = std.fmt.allocPrint(a, "Move {d} to trash", .{l.len}) catch "Move to trash", .go = trashAll, .danger = true });
        }
        return pop.show(x, y, false);
    }
    if (t.kind == .icon) {
        pop.add(.{ .label = "Open", .go = menuOpen });
        if (std.mem.eql(u8, t.path, "trash:")) {
            const n = files.trashed();
            pop.add(.{ .label = "", .line = true });
            pop.add(if (n == 0) .{ .label = "The trash is empty" } else .{ .label = std.fmt.allocPrint(a, "Empty trash ({d})", .{n}) catch "Empty trash", .go = menuEmpty, .danger = true });
            return pop.show(x, y, false);
        }
        const home = std.mem.eql(u8, t.path, std.posix.getenv("HOME") orelse "/");
        if (t.exec.len > 0) {
            if (std.fs.cwd().readFileAlloc(a, t.path, 256 << 10)) |text| {
                offers = files.extras(a, text);
                for (offers, 0..) |e, i| pop.add(.{ .label = e.name, .go = menuExtra, .arg = i });
            } else |_| {}
            if (menuApp(t) != null) pop.add(.{ .label = "Pin to panel", .go = menuPin });
        } else if (t.dir) {
            pop.add(.{ .label = "Open a terminal here", .sign = .terminal, .go = menuTerminal });
        } else pop.add(.{ .label = "Open with", .go = menuWith, .more = true });
        const own = files.hasPenthouse();
        if (!home) {
            pop.add(.{ .label = "Show in Den Penthouse", .sign = .paw, .go = menuShow });
            pop.add(.{ .label = "", .line = true });
            pop.add(.{ .label = "Cut", .go = menuCut });
            pop.add(.{ .label = "Copy", .go = menuCopy });
        }
        if (t.dir and clip.files() != null) pop.add(.{ .label = "Paste into this folder", .go = menuPaste });
        if (!home) {
            pop.add(.{ .label = "Rename", .go = menuRename });
            pop.add(.{ .label = "Move to trash", .go = menuTrash, .danger = true });
        }
        if (own) {
            pop.add(.{ .label = "", .line = true });
            pop.add(.{ .label = "Properties", .go = menuProperties });
        }
    } else {
        if (t.kind == .ai) {
            if (ai.onCount() > 0) pop.add(.{ .label = "Check now", .sign = .restart, .go = ai.now });
            for (0..ai.count) |i| if (ai.wantsSignIn(i)) pop.add(.{ .label = std.fmt.allocPrint(a, "Sign in to {s}", .{ai.list[i].name}) catch "Sign in", .sign = .terminal, .go = ai.signIn, .arg = i });
            pop.add(.{ .label = "Round meters", .ticked = look.cfg.s.ai_style == .round, .go = aiStyle, .arg = 0 });
            pop.add(.{ .label = "Bars", .ticked = look.cfg.s.ai_style == .bars, .go = aiStyle, .arg = 1 });
            pop.add(.{ .label = "Which AIs, and how often", .sign = .gear, .go = panel.openSettings, .arg = 5 });
            pop.add(.{ .label = "", .line = true });
        }
        pop.add(.{ .label = "Take this off the desktop", .go = menuHide });
        pop.add(.{ .label = "Back to its usual spot and size", .go = menuReset });
        pop.add(.{ .label = "", .line = true });
        pop.add(.{ .label = "Desktop settings", .sign = .gear, .go = panel.openSettings, .arg = 3 });
    }
    pop.show(x, y, false);
}
fn aiStyle(i: usize) void {
    main.save("ai.style", if (i == 0) "round" else "bars");
}
fn menuOpen(_: usize) void {
    if (picked()) |t| open(t);
}
var offers: []files.Extra = &.{};
fn menuExtra(i: usize) void {
    if (i < offers.len) offers[i].open();
}
/// An icon says for itself whether it asks for the stronger graphics card. One
/// put here by an older version does not, so there the installed program does.
fn strong(t: *Thing) bool {
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    const x = apps.parse(a, "", std.fs.cwd().readFileAlloc(a, t.path, 256 << 10) catch return false) orelse return false;
    if (x.strong) return true;
    const own = menuApp(t) orelse return false;
    return own.strong and std.mem.eql(u8, own.id, std.fs.path.stem(t.path)) and std.mem.eql(u8, own.exec, t.exec);
}
/// The installed program that an icon on the desktop starts.
fn menuApp(t: *Thing) ?*apps.App {
    apps.load();
    const id = std.fs.path.stem(t.path);
    for (apps.list.items) |*x| if (std.mem.eql(u8, x.id, id)) return x;
    for (apps.list.items) |*x| if (std.mem.eql(u8, x.exec, t.exec)) return x;
    return null;
}
fn menuPin(_: usize) void {
    if (picked()) |t| if (menuApp(t)) |x| panel.pin(x.id);
}
fn menuTerminal(_: usize) void {
    if (picked()) |t| files.terminalIn(t.path);
}
fn menuWith(_: usize) void {
    if (picked()) |t| files.openWith(t.path, menu_xy);
}
fn menuShow(_: usize) void {
    const t = picked() orelse return;
    if (files.hasPenthouse()) files.penthouse("select", t.path) else openDir(userDir("DESKTOP"));
}
fn menuProperties(_: usize) void {
    if (picked()) |t| files.penthouse("properties", t.path);
}
fn menuCut(_: usize) void {
    if (picked()) |t| files.copy(t.path, true);
}
fn menuCopy(_: usize) void {
    if (picked()) |t| files.copy(t.path, false);
}
fn menuPaste(_: usize) void {
    if (picked()) |t| files.paste(t.path);
}
fn pasteHere(_: usize) void {
    files.paste(userDir("DESKTOP"));
}
fn menuRename(_: usize) void {
    if (picked()) |t| files.rename(t.path, t.name, t.exec.len > 0, menu_xy);
}
fn menuEmpty(_: usize) void {
    files.askEmpty();
}
fn menuTrash(_: usize) void {
    if (picked()) |t| files.toTrash(t.path);
}
fn menuHide(_: usize) void {
    if (picked()) |t| toggleWidget(t.key[7..]);
}
fn menuReset(_: usize) void {
    const t = picked() orelse return;
    conf.set("layout.conf", t.key, null) catch {};
    var b: [40]u8 = undefined;
    conf.set("layout.conf", std.fmt.bufPrint(&b, "size.{s}", .{t.key[7..]}) catch return, null) catch {};
    place();
}
pub fn toggleWidget(name: []const u8) void {
    var o: std.ArrayList(u8) = .empty;
    defer o.deinit(gpa);
    const had = hasWidget(name);
    // In the usual order, whatever order they were chosen in.
    for (all_widgets) |w| {
        const on = if (std.mem.eql(u8, w, name)) !had else hasWidget(w);
        if (on) o.print(gpa, "{s}{s}", .{ if (o.items.len > 0) " " else "", w }) catch {};
    }
    main.save("desktop.widgets", o.items);
}
fn deskMenu(x: i32, y: i32) void {
    _ = pop.fresh();
    pop.add(.{ .label = "Open Den Penthouse", .sign = .paw, .go = doing("files") });
    pop.add(.{ .label = "Open a terminal", .sign = .terminal, .go = doing("terminal") });
    pop.add(.{ .label = "New folder", .go = newFolder });
    if (clip.files() != null) pop.add(.{ .label = "Paste", .go = pasteHere });
    pop.add(.{ .label = "", .line = true });
    pop.add(.{ .label = "Wallpaper and colors", .sign = .screen, .go = panel.openSettings, .arg = 2 });
    pop.add(.{ .label = "Widgets", .go = widgetMenu, .more = true });
    pop.add(.{ .label = "Desktop icons", .ticked = look.cfg.s.desktop_icons, .go = flipIcons });
    pop.add(.{ .label = "Icon size", .go = sizeMenu, .more = true });
    pop.add(.{ .label = "Line everything up again", .go = tidy });
    pop.add(.{ .label = "Settings", .sign = .gear, .go = panel.openSettings });
    pop.add(.{ .label = "", .line = true });
    pop.add(.{ .label = "Restart the shell (windows stay)", .sign = .restart, .go = panel.restart });
    pop.add(.{ .label = "Leave...", .sign = .power, .go = leave });
    menu_xy = .{ x, y };
    pop.show(x, y, false);
}
var menu_xy: [2]i32 = .{ 0, 0 };
fn doing(comptime what: []const u8) *const fn (usize) void {
    return struct {
        fn f(_: usize) void {
            room.send("do " ++ what, .{});
        }
    }.f;
}
fn leave(_: usize) void {
    @import("power.zig").open();
}
fn flipIcons(_: usize) void {
    main.save("desktop.icons", if (look.cfg.s.desktop_icons) "no" else "yes");
}
const icon_sizes = [_]i32{ 28, 40, 64, 96 };
fn sizeMenu(_: usize) void {
    _ = pop.fresh();
    for (icon_sizes, [_][]const u8{ "Small", "Medium", "Large", "Extra large" }, 0..) |z, l, i| pop.add(.{ .label = l, .ticked = look.cfg.s.desktop_icon_size == z, .go = pickSize, .arg = i });
    pop.show(menu_xy[0], menu_xy[1], false);
}
fn pickSize(i: usize) void {
    look.cfg.s.desktop_icon_size = icon_sizes[i];
    sizeIcons();
    saveIcons(0);
}
fn widgetMenu(_: usize) void {
    _ = pop.fresh();
    for (all_widgets, widget_names, 0..) |w, l, i| pop.add(.{ .label = l, .ticked = hasWidget(w), .go = flipWidget, .arg = i });
    pop.show(menu_xy[0], menu_xy[1], false);
}
fn flipWidget(i: usize) void {
    toggleWidget(all_widgets[i]);
}
fn tidy(_: usize) void {
    // Only the places start over; sizes were chosen for a reason.
    const old = conf.read(gpa, "layout.conf") orelse return;
    defer gpa.free(old);
    var o: std.ArrayList(u8) = .empty;
    defer o.deinit(gpa);
    var it = std.mem.splitScalar(u8, old, '\n');
    while (it.next()) |l| if (std.mem.startsWith(u8, l, "size.") or std.mem.startsWith(u8, l, "zoom.")) o.print(gpa, "{s}\n", .{l}) catch return;
    conf.write("layout.conf", o.items) catch {};
    place();
}
/// Forgets every size made by hand, but not where things are.
pub fn usualSizes() void {
    const old = conf.read(gpa, "layout.conf") orelse return;
    defer gpa.free(old);
    var o: std.ArrayList(u8) = .empty;
    defer o.deinit(gpa);
    var it = std.mem.splitScalar(u8, std.mem.trimRight(u8, old, "\n"), '\n');
    while (it.next()) |l| if (!std.mem.startsWith(u8, l, "size.") and !std.mem.startsWith(u8, l, "zoom.")) o.print(gpa, "{s}\n", .{l}) catch return;
    conf.write("layout.conf", o.items) catch {};
}
fn newFolder(_: usize) void {
    const dir = userDir("DESKTOP");
    @import("save.zig").makeAll(dir) catch {};
    main.watchDesk();
    var d = std.fs.cwd().openDir(dir, .{}) catch return notify.say("dialog-error", "The folder was not made", "Your Desktop folder can't be opened.", "");
    defer d.close();
    var b: [40]u8 = undefined;
    var i: u32 = 1;
    while (i < 100) : (i += 1) {
        const n = if (i == 1) "New folder" else std.fmt.bufPrint(&b, "New folder {d}", .{i}) catch return;
        d.makeDir(n) catch |e| if (e == error.PathAlreadyExists) continue else return notify.say("dialog-error", "The folder was not made", if (e == error.NoSpaceLeft) "The disk is full." else "Your Desktop folder does not let anything be written to it.", "");
        refresh(0);
        return;
    }
}

// Drawing

/// Redraws widgets showing numbers, or the clock.
pub fn tick(clock: bool) void {
    for (things.items) |t| {
        const mine = switch (t.kind) {
            .icon, .ai => false,
            .clock => clock,
            .system => clock,
            else => !clock,
        };
        if (mine) if (t.surf) |s| s.redraw();
    }
}
/// Whether anything needs the processor and memory numbers.
pub fn wantsNumbers() bool {
    for (things.items) |t| if (t.kind != .icon and t.kind != .clock and t.kind != .ai) return true;
    return false;
}
/// New numbers from an AI service.
pub fn redrawAi() void {
    for (things.items) |t| if (t.kind == .ai) if (t.surf) |s| s.redraw();
}
/// The widget holds more or fewer services than before: its height follows,
/// its writing keeps the size it had.
pub fn aiShape(was: i32) void {
    const is = ai.height();
    if (is != was) if (keptSize("ai")) |z| keepSize("ai", z[0], @max(30, @divTrunc(z[1] * is, was)));
    place();
    redrawAi();
}
pub fn redraw() void {
    for (things.items) |t| if (t.surf) |s| s.redraw();
}
fn drawThing(s: *Surf, p0: *Paint) void {
    const t = s.ctx(Thing);
    if (t.kind == .icon) return drawIcon(t, p0);
    const th = &look.th;
    look.card(p0, .{ .w = s.w, .h = s.h }, false);
    // Writing grows and shrinks with the widget, as far as both sides allow.
    // Room left over goes to the bars.
    const made = heightOf(t.kind);
    const k0 = @min(@as(f32, @floatFromInt(s.w)) / WW, @as(f32, @floatFromInt(s.h)) / @as(f32, @floatFromInt(made)));
    var scaled = p0.*;
    scaled.s *= k0;
    const p = &scaled;
    const extra = @max(0, @as(i32, @intFromFloat(@as(f32, @floatFromInt(s.h)) / k0)) - made);
    var b: [120]u8 = undefined;
    var b2: [40]u8 = undefined;
    var b3: [40]u8 = undefined;
    const f = look.font() + 1;
    const w: i32 = @intFromFloat(@as(f32, @floatFromInt(s.w)) / k0);
    switch (t.kind) {
        .clock => {
            _ = p.text(.{ .y = 14 + @divTrunc(extra, 2), .w = w, .h = 52 }, main.timeText(&b, false), 42, th.text, .{ .center = true, .bold = true });
            _ = p.text(.{ .y = 72 + @divTrunc(extra, 2), .w = w, .h = 24 }, main.longDate(&b), f + 1, th.accent, .{ .center = true });
        },
        .system => {
            title(p, "System", "", w);
            const up = sys.uptime / 60;
            const rows = [_][2][]const u8{
                .{ "OS", main.osName() },
                .{ "Desktop", "Den Penthouse Room " ++ @import("options").version },
                .{ "Kernel", main.kernel() },
                .{ "Up", if (up >= 1440) std.fmt.bufPrint(&b, "{d} d {d} h", .{ up / 1440, up % 1440 / 60 }) catch "" else std.fmt.bufPrint(&b, "{d} h {d} min", .{ up / 60, up % 60 }) catch "" },
            };
            for (rows, 0..) |r, i| {
                const y = 42 + @as(i32, @intCast(i)) * (25 + @divTrunc(extra, 4));
                _ = p.text(.{ .x = 18, .y = y, .w = 70, .h = 24 }, r[0], f - 1, th.dim, .{});
                _ = p.text(.{ .x = 88, .y = y, .w = w - 104, .h = 24 }, r[1], f - 1, th.text, .{});
            }
        },
        .cpu => {
            title(p, "Processor", std.fmt.bufPrint(&b, "{d:.0}%", .{sys.total * 100}) catch "", w);
            const n: i32 = @intCast(@max(1, sys.cores));
            const lines: i32 = if (n > 16) 2 else 1;
            const per = @divTrunc(n + lines - 1, lines);
            const step = @as(f32, @floatFromInt(w - 36)) / @as(f32, @floatFromInt(per));
            const ch: i32 = (if (lines == 2) @as(i32, 50) else 66) + @divTrunc(extra, lines);
            for (0..sys.cores) |i| {
                const k: i32 = @intCast(i);
                const x: i32 = 18 + @as(i32, @intFromFloat(@as(f32, @floatFromInt(@mod(k, per))) * step));
                const x2: i32 = 18 + @as(i32, @intFromFloat(@as(f32, @floatFromInt(@mod(k, per) + 1)) * step));
                const y = 42 + @divTrunc(k, per) * (ch + 12);
                look.column(p, .{ .x = x, .y = y, .w = @max(2, x2 - x - @as(i32, if (n > 8) 4 else 8)), .h = ch }, sys.core[i], look.level(sys.core[i]));
                if (per <= 16 and lines == 1) _ = p.text(.{ .x = x, .y = y + ch + 1, .w = x2 - x - @as(i32, if (n > 8) 4 else 8), .h = 18 }, std.fmt.bufPrint(&b, "{d}", .{i + 1}) catch "", 11, th.dim, .{ .center = true });
            }
        },
        .memory => {
            title(p, "Memory", std.fmt.bufPrint(&b, "{s} of {s}", .{ sys.size(&b2, @floatFromInt(sys.mem_used)), sys.size(&b3, @floatFromInt(sys.mem_all)) }) catch "", w);
            const v = ratio(sys.mem_used, sys.mem_all);
            const more = if (sys.swap_all > 0) @divTrunc(extra, 2) else extra;
            look.bar(p, .{ .x = 18, .y = 46, .w = w - 36, .h = 14 + more }, v, look.level(v));
            if (sys.swap_all > 0) {
                const sv = ratio(sys.swap_used, sys.swap_all);
                _ = p.text(.{ .x = 18, .y = 66 + more, .w = 100, .h = 22 }, "Swap", f - 2, th.dim, .{});
                _ = p.text(.{ .x = 100, .y = 66 + more, .w = w - 118, .h = 22 }, std.fmt.bufPrint(&b, "{s} of {s}", .{ sys.size(&b2, @floatFromInt(sys.swap_used)), sys.size(&b3, @floatFromInt(sys.swap_all)) }) catch "", f - 2, th.dim, .{ .right = true });
                look.bar(p, .{ .x = 18, .y = 90 + more, .w = w - 36, .h = 10 + more }, sv, look.level(sv));
            }
        },
        .disk => {
            title(p, "Disk", std.fmt.bufPrint(&b, "{s} free", .{sys.size(&b2, @floatFromInt(sys.disk_free))}) catch "", w);
            const v = ratio(sys.disk_used, sys.disk_all);
            look.bar(p, .{ .x = 18, .y = 48, .w = w - 36, .h = 14 + extra }, v, look.level(v));
        },
        .network => {
            title(p, "Network", "", w);
            _ = p.text(.{ .x = 100, .y = 10, .w = w - 118, .h = 26 }, std.fmt.bufPrint(&b, "↓ {s}/s   ↑ {s}/s", .{ sys.size(&b2, sys.down), sys.size(&b3, sys.up) }) catch "", f - 1, th.dim, .{ .right = true });
            const g: gfx.Rect = .{ .x = 18, .y = 44, .w = w - 36, .h = 84 + extra };
            p.fill(.{ .x = g.x, .y = g.y + g.h, .w = g.w, .h = 1 }, th.line);
            var top: f32 = 10 * 1024;
            for (sys.hist) |h| top = @max(top, @max(h[0], h[1]));
            for ([_]u32{ th.accent, th.alert_shine }, 0..) |col, j| for (0..sys.hist_len - 1) |i| {
                const X = struct {
                    fn x(q: gfx.Rect, n: usize) f32 {
                        return @as(f32, @floatFromInt(q.x)) + @as(f32, @floatFromInt(q.w)) * @as(f32, @floatFromInt(n)) / (sys.hist_len - 1);
                    }
                    fn y(q: gfx.Rect, v: f32) f32 {
                        return @as(f32, @floatFromInt(q.y + q.h)) - 1 - v * @as(f32, @floatFromInt(q.h - 4));
                    }
                };
                p.line(X.x(g, i), X.y(g, sys.hist[i][j] / top), X.x(g, i + 1), X.y(g, sys.hist[i + 1][j] / top), 1.8, col);
            };
        },
        .ai => ai.draw(p, w, extra),
        .icon => unreachable,
    }
}
fn ratio(a: u64, b: u64) f32 {
    return @as(f32, @floatFromInt(a)) / @as(f32, @floatFromInt(@max(1, b)));
}
pub fn title(p: *Paint, a: []const u8, b: []const u8, w: i32) void {
    _ = p.text(.{ .x = 18, .y = 10, .w = 120, .h = 26 }, a, look.font() + 2, look.th.accent, .{ .bold = true });
    _ = p.text(.{ .x = 100, .y = 10, .w = w - 118, .h = 26 }, b, look.font(), look.th.text, .{ .right = true });
}
fn drawIcon(t: *Thing, p: *Paint) void {
    const on = t.sel or target == t;
    if (on) {
        p.shade(.{ .w = t.w, .h = t.h }, look.th.accent_deep, 120);
        p.shade(.{ .y = t.h - 2, .w = t.w, .h = 2 }, look.th.accent, 256);
    }
    const z = look.cfg.s.desktop_icon_size;
    const x = @divTrunc(t.w - z, 2);
    if (t.icon.len > 0) apps.drawIcon(p, t.icon, t.name, x, 6, z) else if (std.mem.eql(u8, t.path, "trash:")) p.icon(.trash, x, 6, z, look.th.accent) else if (std.mem.eql(u8, t.name, "Home")) p.icon(.home, x, 6, z, look.th.accent) else if (t.dir) p.icon(.folder, x, 6, z, gfx.folder_col) else {
        const e = std.fs.path.extension(t.name);
        const sym: gfx.Icon = for ([_]struct { []const u8, gfx.Icon }{ .{ ".png .jpg .jpeg .gif .webp .svg .bmp", .picture }, .{ ".mp3 .flac .ogg .wav .m4a .opus", .music }, .{ ".mp4 .mkv .webm .mov .avi", .video }, .{ ".zip .gz .xz .7z .rar .tar .deb", .archive }, .{ ".sh .py .zig .c .js .html .rs", .code } }) |k| {
            if (e.len > 1) if (std.ascii.indexOfIgnoreCase(k[0], e)) |i| if (i + e.len == k[0].len or k[0][i + e.len] == ' ') break k[1];
        } else .document;
        gfx.fileIcon(&p.cv, sym, p.n(x), p.n(6), p.n(z), look.th.accent, look.th.raised);
    }
    var lines: [2][]const u8 = undefined;
    const l0 = look.cfg.s.desktop_label_size;
    const n = pop.wrap(p, t.name, l0, t.w - 6, &lines);
    for (lines[0..n], 0..) |l, i| {
        const r: gfx.Rect = .{ .x = 3, .y = z + 9 + @as(i32, @intCast(i)) * (l0 + 5), .w = t.w - 6, .h = l0 + 5 };
        // A dark edge, so names read on any wallpaper.
        for ([_][2]i32{ .{ 1, 1 }, .{ -1, 1 }, .{ 1, -1 }, .{ -1, -1 } }) |d| _ = p.text(.{ .x = r.x + d[0], .y = r.y + d[1], .w = r.w, .h = r.h }, l, l0, 0x000000, .{ .center = true });
        _ = p.text(r, l, l0, 0xffffff, .{ .center = true });
    }
}
