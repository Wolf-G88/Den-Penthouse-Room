//! The settings window. It only edits the plain text files in
//! ~/.config/den-room, so everything here can be done by hand too.
const std = @import("std");
const wl = @import("wl.zig");
const c = wl.c;
const look = @import("look.zig");
const room = @import("room.zig");
const run = @import("run.zig");
const pop = @import("pop.zig");
const desk = @import("desk.zig");
const pict = @import("pict.zig");
const pick = @import("pick.zig");
const more = @import("setpages.zig");
const clip = @import("clip.zig");
const Line = @import("save.zig").Line;
const main = @import("main.zig");
const common = @import("common");
const conf = common.conf;
const theme = common.theme;
const gfx = common.gfx;
const Surf = wl.Surf;
const Paint = wl.Paint;
const gpa = std.heap.c_allocator;

pub var gone = false;
var win: *Surf = undefined;
const Page = enum { look, sizes, desktop, panel, fonts, colours, screens, input, shortcuts, defaults, startup, programs, access, ai, remote, power, login, about };
const names = [_]struct { Page, []const u8, look.Sign }{
    .{ .look, "Look", .paw },            .{ .sizes, "Sizes", .screen },
    .{ .colours, "Colors", .moon },   .{ .fonts, "Fonts and icons", .clipboard },
    .{ .desktop, "Desktop", .screen },   .{ .panel, "Panel", .terminal },   .{ .screens, "Screens", .screen },
    .{ .input, "Keyboard, mouse", .mic }, .{ .shortcuts, "Shortcuts", .gear }, .{ .defaults, "Default programs", .globe },
    .{ .startup, "Startup", .restart },   .{ .programs, "Other programs", .terminal }, .{ .access, "Accessibility", .speaker },
    .{ .ai, "AI usage", .pulse },             .{ .remote, "Remote control", .globe },
    .{ .power, "Power", .power },         .{ .login, "Login", .lock },         .{ .about, "About", .bell },
};
var page: Page = .look;
var scroll: i32 = 0;
var tall: i32 = 0;
var said: []const u8 = "";
var said_buf: [300]u8 = undefined;

const SW = 200;
const do: wl.Do = .{ .draw = draw, .act = act, .press = pressed, .wheel = wheel, .key = key, .closed = closed };
fn closed(_: *Surf) void {
    gone = true;
}
pub fn open(p: []const u8) !void {
    page = std.meta.stringToEnum(Page, p) orelse .look;
    clip.only_read = true;
    clip.init();
    run.ask("fc-list : family 2>/dev/null | cut -d, -f1 | sort -u", "", 0, onFonts);
    login = loginState();
    run.ask("busctl call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager CanHibernate", "", 0, onHibernate);
    win = Surf.window(.{ .name = "", .do = &do, .w = 920, .h = 640, .clear = false }, "Settings", "den-room-settings") orelse return error.NoWindow;
}
/// Whether this computer can hibernate, which needs enough swap space.
var hibernates = false;
fn onHibernate(t: []const u8, _: usize) void {
    hibernates = std.mem.indexOf(u8, t, "\"yes\"") != null or std.mem.indexOf(u8, t, "\"challenge\"") != null;
    redraw();
}
pub fn redraw() void {
    win.redraw();
}
pub fn say(comptime f: []const u8, a: anytype) void {
    said = std.fmt.bufPrint(&said_buf, f, a) catch "";
}

// A page is described from top to bottom each time it is drawn. What can be
// clicked is remembered in `acts`.

const Act = union(enum) {
    set: [2][]const u8,
    /// A screen and its new line, which has to be confirmed.
    screen: [2][]const u8,
    call: struct { f: *const fn (usize) void, arg: usize },
    edit: Field,
};
const Field = struct { key: []const u8, value: []const u8, to: *const fn ([]const u8, []const u8) void };
var frame: std.heap.ArenaAllocator = .init(gpa);
var acts: std.ArrayList(Act) = .empty;
var S: *Surf = undefined;
pub var P: *Paint = undefined;
pub var Y: i32 = 0;
pub const X = SW + 28;
pub fn R() i32 {
    return P.w - 28;
}
pub fn A() std.mem.Allocator {
    return frame.allocator();
}
pub fn print(comptime f: []const u8, a: anytype) []const u8 {
    return std.fmt.allocPrint(A(), f, a) catch "";
}
pub fn seen(h: i32) bool {
    return Y + h > 0 and Y < P.h;
}
pub fn button(r: gfx.Rect, what: []const u8, on: bool, a: Act) void {
    acts.append(A(), a) catch return;
    if (r.y + r.h < 0 or r.y > P.h) return;
    const hot = S.hit(r, 2, acts.items.len - 1);
    look.button(P, r, what, if (on) .main else .plain, hot);
}
pub fn heading(s: []const u8) void {
    Y += 10;
    if (seen(30)) _ = P.text(.{ .x = X, .y = Y, .w = R() - X, .h = 30 }, s, look.font() + 3, look.th.accent, .{ .bold = true });
    Y += 36;
}
pub fn note(s: []const u8) void {
    var lines: [8][]const u8 = undefined;
    const n = pop.wrap(P, s, look.font() - 1, R() - X, &lines);
    for (lines[0..n]) |l| {
        if (seen(20)) _ = P.text(.{ .x = X, .y = Y, .w = R() - X, .h = 20 }, l, look.font() - 1, look.th.dim, .{});
        Y += 20;
    }
    Y += 8;
}
pub fn label(s: []const u8) void {
    if (seen(34)) _ = P.text(.{ .x = X, .y = Y, .w = 200, .h = 34 }, s, look.font(), look.th.text, .{});
}
pub const CX = X + 210;
pub fn toggle(s: []const u8, k: []const u8, on: bool) void {
    label(s);
    const r: gfx.Rect = .{ .x = CX, .y = Y + 4, .w = 52, .h = 26 };
    acts.append(A(), .{ .set = .{ k, if (on) "no" else "yes" } }) catch return;
    if (seen(34)) {
        look.knob(P, r, on, S.hit(.{ .x = X, .y = Y, .w = CX - X + 60, .h = 34 }, 2, acts.items.len - 1));
    }
    Y += 40;
}
const scales = [_]f32{ 0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3 };
fn scaleChips(x: *i32, o: room.Screen, want: []const u8) void {
    const w = @as(f32, @floatFromInt(o.w)) * o.scale;
    const h = @as(f32, @floatFromInt(o.h)) * o.scale;
    // A step that leaves too little room to use the desktop is not offered.
    for (scales) |k| if (k <= 1 or @abs(o.scale - k) < 0.01 or (@max(w, h) / k >= 958 and @min(w, h) / k >= 538)) chip(x, CX, print("{d:.0}%", .{k * 100}), @abs(o.scale - k) < 0.01, .{ .screen = .{ o.name, screenWith(want, "scale", print("{d}", .{k})) } });
}
/// Like `step`, for a size that is 0 while it follows something else.
fn stepAuto(s: []const u8, comptime f: []const u8, by: i32, now: i32) void {
    const own = @field(look.cfg.s, f) > 0;
    const k = comptime conf.keyName(f);
    label(s);
    button(.{ .x = CX, .y = Y + 2, .w = 34, .h = 30 }, "-", false, .{ .set = .{ k, print("{d}", .{@max(8, now - by)}) } });
    if (seen(34)) _ = P.text(.{ .x = CX + 38, .y = Y, .w = 84, .h = 34 }, print("{d}", .{now}), look.font(), look.th.text, .{ .center = true, .bold = true });
    button(.{ .x = CX + 126, .y = Y + 2, .w = 34, .h = 30 }, "+", false, .{ .set = .{ k, print("{d}", .{now + by}) } });
    var x: i32 = CX + 172;
    chip(&x, x, "Follow the panel", !own, .{ .set = .{ k, "0" } });
    Y += 40;
}
/// Two buttons around a value that is not in room.conf.
fn stepCall(s: []const u8, shown: []const u8, f: *const fn (usize) void, arg: usize) void {
    label(s);
    button(.{ .x = CX, .y = Y + 2, .w = 34, .h = 30 }, "-", false, .{ .call = .{ .f = f, .arg = arg * 2 } });
    if (seen(34)) _ = P.text(.{ .x = CX + 38, .y = Y, .w = 84, .h = 34 }, shown, look.font(), look.th.text, .{ .center = true, .bold = true });
    button(.{ .x = CX + 126, .y = Y + 2, .w = 34, .h = 30 }, "+", false, .{ .call = .{ .f = f, .arg = arg * 2 + 1 } });
    Y += 40;
}
pub const Choice = struct { []const u8, []const u8 };
/// Buttons in a row, wrapping; the chosen one is lit.
pub fn choice(s: []const u8, k: []const u8, cur: []const u8, list: []const Choice) void {
    label(s);
    var x: i32 = CX;
    for (list) |o| chip(&x, CX, o[0], std.mem.eql(u8, o[1], cur), .{ .set = .{ k, o[1] } });
    Y += 40;
}
pub fn chip(x: *i32, left: i32, s: []const u8, on: bool, a: Act) void {
    const w = P.width(s, look.font(), on) + 24;
    if (x.* + w > R() and x.* > left) {
        x.* = left;
        Y += 36;
    }
    button(.{ .x = x.*, .y = Y + 2, .w = w, .h = 30 }, s, on, a);
    x.* += w + 6;
}
pub fn step(s: []const u8, comptime f: []const u8, by: i32, unit: []const u8) void {
    const cur = @field(look.cfg.s, f);
    const k = comptime conf.keyName(f);
    label(s);
    button(.{ .x = CX, .y = Y + 2, .w = 34, .h = 30 }, "-", false, .{ .set = .{ k, print("{d}", .{cur - by}) } });
    if (seen(34)) _ = P.text(.{ .x = CX + 38, .y = Y, .w = 84, .h = 34 }, print("{d}{s}", .{ cur, unit }), look.font(), look.th.text, .{ .center = true, .bold = true });
    button(.{ .x = CX + 126, .y = Y + 2, .w = 34, .h = 30 }, "+", false, .{ .set = .{ k, print("{d}", .{cur + by}) } });
    Y += 40;
}
var editing: Line = .{};
var editing_key: std.ArrayList(u8) = .empty;
var editing_to: ?*const fn ([]const u8, []const u8) void = null;
/// What is typed in the box of this key at the moment.
pub fn typing(k: []const u8) ?[]const u8 {
    return if (editing_to != null and std.mem.eql(u8, editing_key.items, k)) editing.t.items else null;
}
pub fn caught(t: []const u8) void {
    more.caught(t);
}
pub fn field(s: []const u8, k: []const u8, cur: []const u8, hint: []const u8, to: *const fn ([]const u8, []const u8) void) void {
    label(s);
    box(.{ .x = CX, .y = Y + 1, .w = R() - CX, .h = 32 }, k, cur, hint, to);
    Y += 40;
}
fn box(r: gfx.Rect, k: []const u8, cur: []const u8, hint: []const u8, to: *const fn ([]const u8, []const u8) void) void {
    boxAs(r, k, cur, cur, hint, to);
}
/// Shows something easier to read until it is clicked.
fn boxAs(r: gfx.Rect, k0: []const u8, cur: []const u8, shown: []const u8, hint: []const u8, to: *const fn ([]const u8, []const u8) void) void {
    const k = A().dupe(u8, k0) catch return;
    const v = A().dupe(u8, cur) catch return;
    acts.append(A(), .{ .edit = .{ .key = k, .value = v, .to = to } }) catch return;
    if (r.y + r.h < 0 or r.y > P.h) return;
    const on = editing_to == to and std.mem.eql(u8, editing_key.items, k);
    const hot = S.hit(r, 2, acts.items.len - 1);
    P.round(r, 6, if (on or hot) look.th.accent else look.th.line);
    P.round(r.inset(1), 5, gfx.mix(look.th.surface, look.th.raised, 60));
    if (on) return editing.draw(P, r, look.font(), hint);
    const t = shown;
    _ = P.text(.{ .x = r.x + 10, .y = r.y, .w = r.w - 18, .h = r.h }, if (t.len > 0) t else hint, look.font(), if (t.len > 0) look.th.text else look.th.dim, .{});
}
pub fn setField(k: []const u8, v: []const u8) void {
    main.save(k, v);
}
fn finish() void {
    const f = editing_to orelse return;
    editing_to = null;
    f(editing_key.items, std.mem.trim(u8, editing.t.items, " "));
}

fn draw(s: *Surf, p: *Paint) void {
    _ = frame.reset(.retain_capacity);
    acts = .empty;
    S = s;
    P = p;
    const th = &look.th;
    p.fill(.{ .w = s.w, .h = s.h }, th.surface);
    const top = p.cv.push(p.r(.{ .x = SW, .w = s.w - SW, .h = s.h - @as(i32, if (said.len > 0) 38 else 0) }));
    Y = 14 - scroll;
    switch (page) {
        inline else => |t| @field(pages, @tagName(t))(),
    }
    tall = Y + scroll + 20;
    p.cv.clip = top;
    if (said.len > 0) {
        p.fill(.{ .x = SW, .y = s.h - 38, .w = s.w - SW, .h = 38 }, th.accent_deep);
        _ = p.text(.{ .x = X, .y = s.h - 38, .w = R() - X, .h = 38 }, said, look.font(), th.accent_text, .{});
    }
    if (tall > s.h) {
        const h: f32 = @floatFromInt(s.h);
        const k = h / @as(f32, @floatFromInt(tall));
        p.fill(.{ .x = s.w - 7, .y = @intFromFloat(@as(f32, @floatFromInt(scroll)) * k), .w = 4, .h = @intFromFloat(h * k) }, th.accent_deep);
    }
    // The side last, over anything that was cut off.
    p.fill(.{ .w = SW, .h = s.h }, th.panel);
    p.fill(.{ .x = SW, .w = 1, .h = s.h }, th.line);
    const rh = sideRow(s.h);
    side = std.math.clamp(side, 0, @max(0, 28 + rh * @as(i32, names.len) - s.h));
    for (names, 0..) |n, i| {
        const r: gfx.Rect = .{ .x = 8, .y = 14 - side + @as(i32, @intCast(i)) * rh, .w = SW - 16, .h = rh - 4 };
        if (r.y + r.h < 0 or r.y > s.h) continue;
        const on = n[0] == page;
        const hot = s.hit(r, 1, i);
        if (on or hot) look.lit(p, r, on);
        const col = if (on) th.accent_text else th.panel_text;
        look.sign(p, n[2], r.x + 10, r.y + @divTrunc(r.h - 20, 2), 20, if (on) col else th.accent);
        _ = p.text(.{ .x = r.x + 40, .y = r.y, .w = r.w - 44, .h = r.h }, n[1], look.font(), col, .{ .bold = on });
    }
}
/// The list of pages gets tighter in a lower window, and then scrolls.
var side: i32 = 0;
fn sideRow(h: i32) i32 {
    return std.math.clamp(@divTrunc(h - 24, @as(i32, names.len)), 32, 42);
}
pub fn show(p: []const u8) void {
    finish();
    go(std.meta.stringToEnum(Page, p) orelse return);
}
fn go(p: Page) void {
    page = p;
    scroll = 0;
    said = "";
    if (p == .login) login = loginState();
    redraw();
}
fn pressed(s: *Surf, _: u32, _: f32, _: f32) void {
    finish();
    s.redraw();
}
fn act(s: *Surf, id: u32, arg: usize, _: u32) void {
    defer s.redraw();
    if (id == 1) {
        finish();
        return go(names[arg][0]);
    }
    if (arg >= acts.items.len) return;
    switch (acts.items[arg]) {
        .set => |v| {
            finish();
            said = "";
            var b: [32]u8 = undefined;
            const most = conf.within(&b, v[0], v[1]);
            if (!std.mem.eql(u8, most, v[1])) say("{s} is as far as this goes.", .{most});
            main.save(v[0], v[1]);
        },
        .screen => |v| {
            finish();
            tryScreen(v[0], v[1]);
        },
        .call => |v| {
            finish();
            v.f(v.arg);
        },
        .edit => |v| {
            if (editing_to == v.to and std.mem.eql(u8, editing_key.items, v.key)) return;
            const k = gpa.dupe(u8, v.key) catch return;
            defer gpa.free(k);
            const t = gpa.dupe(u8, v.value) catch return;
            defer gpa.free(t);
            finish();
            editing.set(t);
            // Typing takes the place of what is there; an arrow key keeps it.
            editing.all = t.len > 0;
            editing_key.clearRetainingCapacity();
            editing_key.appendSlice(gpa, k) catch {};
            editing_to = v.to;
        },
    }
}
fn wheel(s: *Surf, d: f32) void {
    if (wl.mouse_x < SW and tall_side(s)) {
        side += @intFromFloat(d * 3);
        return s.redraw();
    }
    scroll = std.math.clamp(scroll + @as(i32, @intFromFloat(d * 4)), 0, @max(0, tall - s.h));
    s.redraw();
}
fn tall_side(s: *Surf) bool {
    return 28 + sideRow(s.h) * @as(i32, names.len) > s.h;
}
fn key(s: *Surf, k: wl.Key) void {
    defer s.redraw();
    if (editing_to == null) {
        switch (k.sym) {
            c.XKB_KEY_Escape => {
                gone = true;
            },
            c.XKB_KEY_Next => wheel(s, 100),
            c.XKB_KEY_Prior => wheel(s, -100),
            c.XKB_KEY_Down => wheel(s, 12),
            c.XKB_KEY_Up => wheel(s, -12),
            else => {},
        }
        return;
    }
    switch (k.sym) {
        c.XKB_KEY_Escape => editing_to = null,
        c.XKB_KEY_Return, c.XKB_KEY_KP_Enter, c.XKB_KEY_Tab => finish(),
        else => _ = editing.key(k),
    }
}

// Pages

const pages = struct {
    pub fn look() void {
        const s = &lk.cfg.s;
        heading("Theme");
        var x: i32 = X;
        for (theme.built_in) |t| chip(&x, X, print("{c}{s}", .{ std.ascii.toUpper(t.name[0]), t.name[1..] }), std.mem.eql(u8, t.name, s.theme), .{ .set = .{ "theme", t.name } });
        for (userThemes()) |t| chip(&x, X, t, std.mem.eql(u8, t, s.theme), .{ .set = .{ "theme", t } });
        Y += 42;
        for (theme.built_in) |t| if (std.mem.eql(u8, t.name, s.theme)) note(t.about);
        if (lk.why.items.len > 0) note(lk.why.items);
        note("Make your own under Colors, or drop a .theme file into ~/.config/den-room/themes. Every theme is checked first: it can only hold colors, and text has to stay readable.");
        heading("Wallpaper");
        label("Your own picture");
        x = CX;
        chip(&x, CX, "Browse...", false, .{ .call = .{ .f = browse, .arg = 0 } });
        if (s.wallpaper.len > 0) chip(&x, CX, "No picture", false, .{ .set = .{ "wallpaper", "" } });
        Y += 40;
        field("Where it is", "wallpaper", s.wallpaper, "The theme's own scene. Browse, or type a path", setWall);
        choice("How it fits", "wallpaper.mode", @tagName(s.wallpaper_mode), &.{ .{ "Fill", "fill" }, .{ "Fit", "fit" }, .{ "Center", "center" }, .{ "Tile", "tile" } });
        if (walls == null) findWalls();
        if (s.wallpaper.len > 0) {
            keepWall(s.wallpaper);
            if (std.fs.cwd().access(s.wallpaper, .{})) |_| {} else |_| note("This picture is not there any more, so the desktop shows the theme's own scene.");
        }
        const tw = 156;
        const per = @max(1, @divTrunc(R() - X + 10, tw + 10));
        const n = walls.?.len + 1;
        for (0..n) |i| {
            const k: i32 = @intCast(i);
            const r: gfx.Rect = .{ .x = X + @mod(k, per) * (tw + 10), .y = Y + @divTrunc(k, per) * 98, .w = tw, .h = 88 };
            const path = if (i == 0) "" else walls.?[i - 1].path;
            acts.append(A(), .{ .call = .{ .f = pickWall, .arg = i } }) catch continue;
            if (r.y > P.h or r.y + r.h < 0) continue;
            const hot = S.hit(r, 2, acts.items.len - 1);
            const on = std.mem.eql(u8, path, s.wallpaper);
            P.fill(r, if (on) lk.th.alert_shine else if (hot) lk.th.accent else lk.th.line);
            const q = P.r(r.inset(2));
            const px = if (i == 0) &scene_thumb else &walls.?[i - 1].px;
            if (px.*) |im| {
                if (im.w == q.w and im.h == q.h) {
                    P.cv.image(q.x, q.y, q.w, q.h, im.px);
                    continue;
                }
            }
            P.fill(r.inset(2), lk.th.raised);
            if (wanted == null) {
                wanted = .{ .i = i, .w = q.w, .h = q.h };
                run.after(1, thumb, 0);
            }
        }
        Y += @divTrunc(@as(i32, @intCast(n)) + per - 1, per) * 98;
        note("Pictures from your Pictures folder show up here by themselves. Browse finds them anywhere else.");
    }
    pub fn colours() void {
        heading("Your own colors");
        note("Click a color code to change it, like #5bb8f0. The first change makes a theme called \"mine\" from the one in use; the built-in ones stay as they are.");
        inline for (std.meta.fields(theme.Theme)) |f| {
            const v = @field(lk.th, f.name);
            label(comptime nice(f.name));
            if (seen(34)) {
                P.round(.{ .x = CX, .y = Y + 3, .w = 60, .h = 28 }, 5, lk.th.line);
                P.round(.{ .x = CX + 1, .y = Y + 4, .w = 58, .h = 26 }, 4, v);
            }
            box(.{ .x = CX + 72, .y = Y + 1, .w = 130, .h = 32 }, comptime conf.keyName(f.name), print("#{x:0>6}", .{v}), "", setColour);
            Y += 38;
        }
    }
    pub fn fonts() void {
        const s = &lk.cfg.s;
        heading("Font");
        step("Size", "font_size", 1, "");
        note("Font, colors and icons are separate choices. Click one to use it everywhere on the desktop.");
        var x: i32 = X;
        chip(&x, X, "Automatic", s.font.len == 0, .{ .set = .{ "font", "" } });
        for (font_list) |f| chip(&x, X, f, std.mem.eql(u8, f, s.font), .{ .set = .{ "font", f } });
        Y += 40;
        heading("Icons");
        x = X;
        if (icon_list == null) icon_list = iconThemes(false);
        chip(&x, X, "Automatic", s.icons.len == 0, .{ .set = .{ "icons", "" } });
        for (icon_list.?) |f| chip(&x, X, f, std.mem.eql(u8, f, s.icons), .{ .set = .{ "icons", f } });
        Y += 40;
        heading("Mouse pointer");
        if (cursor_list == null) cursor_list = iconThemes(true);
        step("Size", "cursor_size", 8, "");
        x = X;
        chip(&x, X, "Automatic", s.cursor_theme.len == 0, .{ .set = .{ "cursor.theme", "" } });
        for (cursor_list.?) |f| chip(&x, X, f, std.mem.eql(u8, f, s.cursor_theme), .{ .set = .{ "cursor.theme", f } });
        Y += 40;
        note("Programs that are open may keep their old pointer until they start again.");
    }
    pub fn sizes() void {
        const s = &lk.cfg.s;
        heading("Everything at once");
        for (room.st.screens.items) |o| {
            label(if (room.st.screens.items.len > 1) o.name else "Scaling");
            var x: i32 = CX;
            scaleChips(&x, o, screenLine(o.name));
            Y += 40;
        }
        step("Text", "font_size", 1, "");
        heading("Desktop icons");
        step("Icons", "desktop_icon_size", 4, "");
        step("Text under them", "desktop_label_size", 1, "");
        step("Space between", "desktop_icon_space", 4, "");
        heading("Panel");
        step("Height", "panel_size", 2, "");
        stepAuto("Icons", "panel_icon_size", 2, pnl.iconSize(s.panel_size));
        stepAuto("Icons by the clock", "tray_icon_size", 2, pnl.traySize(s.panel_size));
        step("Space between those", "tray_icon_space", 2, "");
        heading("Start menu");
        const m = dsk.keptSize("menu") orelse [2]i32{ mnu.W, mnu.H };
        stepCall("Width", print("{d}", .{m[0]}), growMenu, 0);
        stepCall("Height", print("{d}", .{m[1]}), growMenu, 1);
        step("Icons", "menu_icon_size", 2, "");
        step("Text", "menu_font_size", 1, "");
        heading("Widgets");
        for (dsk.all_widgets, dsk.widget_names, 0..) |w, l, i| if (dsk.hasWidget(w)) {
            const z = dsk.keptSize(w) orelse [2]i32{ dsk.usual_width, 0 };
            stepCall(l, print("{d}%", .{@divTrunc(z[0] * 100 + dsk.usual_width / 2, dsk.usual_width)}), growWidget, i);
        };
        note("Each widget can also be dragged by its edges.");
        heading("Windows");
        step("Title bar", "window_titlebar", 2, "");
        step("Title text", "window_title_size", 1, " (0: usual)");
        step("Border", "window_border", 1, "");
        step("Alt+Tab pictures", "switcher_size", 10, "%");
        heading("Pop-ups");
        step("All of them", "popup_size", 10, "%");
        for (pop.names, 0..) |n, i| stepCall(n[1], print("{d}%", .{dsk.keptZoom(n[0])}), growPopup, i);
        note("Most of them can also be dragged by their edges.");
        heading("Mouse pointer");
        step("Size", "cursor_size", 4, "");
        button(.{ .x = X, .y = Y + 6, .w = 260, .h = 32 }, "Back to the usual sizes", false, .{ .call = .{ .f = usualSizes, .arg = 0 } });
        Y += 50;
    }
    pub fn desktop() void {
        const s = &lk.cfg.s;
        heading("Desktops");
        step("How many", "desktops", 1, "");
        heading("On the desktop");
        toggle("Icons", "desktop.icons", s.desktop_icons);
        step("Icon size", "desktop_icon_size", 4, "");
        label("Widgets");
        var x: i32 = CX;
        for (dsk.all_widgets, dsk.widget_names, 0..) |w, l, i| chip(&x, CX, l, dsk.hasWidget(w), .{ .call = .{ .f = flipWidget, .arg = i } });
        Y += 44;
        note("Drag icons and widgets anywhere, and drag a widget's edge to resize it. Ctrl and the mouse wheel resize the icons.");
        button(.{ .x = X, .y = Y, .w = 230, .h = 32 }, "Line everything up again", false, .{ .call = .{ .f = tidy, .arg = 0 } });
        Y += 44;
        heading("Windows");
        toggle("Snap at the edges", "window.snap", s.window_snap);
        step("Title bar height", "window_titlebar", 2, "");
        toggle("24 hour clock", "clock.24h", s.clock_24h);
        toggle("Remember copied text", "clipboard.history", s.clipboard_history);
        heading("Sound");
        toggle("Go past 100%", "sound.over_100", s.sound_over_100);
        note("Up to 150%, for sound that is too quiet. It can crackle, and small speakers may not like it for long.");
        heading("Screenshots");
        toggle("Ask where to save", "screenshot.ask", s.screenshot_ask);
        field("Folder", "screenshot.folder", s.screenshot_folder, "Screenshots, in your Pictures folder", setField);
        choice("Format", "screenshot.format", @tagName(s.screenshot_format), &.{ .{ "PNG", "png" }, .{ "JPEG", "jpeg" }, .{ "BMP", "bmp" } });
        note("Each screenshot is copied as well, so it can be pasted right away.");
    }
    pub fn panel() void {
        const s = &lk.cfg.s;
        heading("Panel");
        choice("Where", "panel.side", @tagName(s.panel_side), &.{ .{ "Bottom", "bottom" }, .{ "Top", "top" } });
        step("Height", "panel_size", 4, "");
        label("On the left");
        var x: i32 = CX;
        for (parts_left, 0..) |w, i| chip(&x, CX, comptime_nice(w), listed(s.panel_left, w), .{ .call = .{ .f = flipLeft, .arg = i } });
        Y += 44;
        heading("Programs and windows");
        choice("Buttons", "panel.buttons", @tagName(s.panel_buttons), &.{ .{ "One per program", "icons" }, .{ "One per program, with names", "names" }, .{ "One per window", "separate" } });
        choice("Line them up", "panel.align", @tagName(s.panel_align), &.{ .{ "Left", "left" }, .{ "Center", "center" } });
        note("Drag the buttons on the panel into any order. To pin a program, right-click its button or its name in the start menu.");
        heading("Icons by the clock");
        note("Drag an icon onto the small arrow to put it away, and out of the arrow's window to have it on the panel.");
        stepAuto("Size", "tray_icon_size", 2, pnl.traySize(s.panel_size));
        step("Space between them", "tray_icon_space", 2, "");
        toggle("Battery percentage", "battery.percent", s.battery_percent);
        for (pnl.parts, 0..) |q, i| {
            label(q[1]);
            x = CX;
            for (pnl.where_names, 0..) |n, k| chip(&x, CX, n, pnl.whereIs(q[0]) == @as(pnl.Where, @enumFromInt(k)), .{ .call = .{ .f = pnl.moveTo, .arg = i * 3 + k } });
            Y += 40;
        }
        const kn = tray.known();
        defer gpa.free(kn);
        tray_known = A().dupe(u8, kn) catch "";
        var it = std.mem.tokenizeScalar(u8, tray_known, ';');
        var i: usize = 0;
        while (it.next()) |n| : (i += 1) {
            if (i == 0) heading("Icons of single programs");
            label(n);
            x = CX;
            for (pnl.where_names, 0..) |w, k| chip(&x, CX, w, tray.whereName(n) == @as(pnl.Where, @enumFromInt(k)), .{ .call = .{ .f = moveTray, .arg = i * 3 + k } });
            Y += 40;
        }
        note("Drag the icons on the panel to change their order. A right-click on the desktop's own ones has these choices too.");
        heading("As text");
        field("Order on the left", "panel.left", s.panel_left, "", setField);
        field("Order on the right", "panel.right", s.panel_right, "", setField);
        field("Behind the arrow", "panel.hidden", s.panel_hidden, "nothing", setField);
        field("Pinned programs", "panel.pins", s.panel_pins, "files terminal browser settings", setField);
    }
    pub fn ai() void {
        const s = &lk.cfg.s;
        heading("AI usage");
        note("A widget on the desktop that shows how much of each AI you have used. Nothing is checked until you turn it on here, one by one. Your sign-ins are never read or copied: your own programs are asked, on this computer.");
        for (ais.list, 0..) |x, i| {
            const on = ais.isOn(i);
            label(x.name);
            const r: gfx.Rect = .{ .x = CX, .y = Y + 4, .w = 52, .h = 26 };
            acts.append(A(), .{ .call = .{ .f = flipAi, .arg = i } }) catch return;
            if (seen(34)) lk.knob(P, r, on, S.hit(.{ .x = X, .y = Y, .w = CX - X + 60, .h = 34 }, 2, acts.items.len - 1));
            const known = on and tried[i];
            if (known) _ = P.text(.{ .x = CX + 68, .y = Y, .w = R() - CX - 68, .h = 34 }, A().dupe(u8, ais.says(i)) catch "", lk.font(), lk.th.accent, .{});
            Y += 38;
            note(x.about);
            if (known and ais.wantsSignIn(i)) {
                button(.{ .x = X, .y = Y, .w = 260, .h = 30 }, "Sign in, in a terminal", true, .{ .call = .{ .f = ais.signIn, .arg = i } });
                button(.{ .x = X + 270, .y = Y, .w = 120, .h = 30 }, "Try again", false, .{ .call = .{ .f = tryAi, .arg = i } });
                Y += 40;
            }
            Y += 6;
        }
        note("Google's Gemini is not here: Google offers no approved way for a desktop to read those limits.");
        heading("How it looks");
        choice("Style", "ai.style", @tagName(s.ai_style), &.{ .{ "Round meters", "round" }, .{ "Bars", "bars" } });
        choice("Check every", "ai.every", print("{d}", .{s.ai_every}), &.{ .{ "5 minutes", "5" }, .{ "10 minutes", "10" }, .{ "30 minutes", "30" } });
        note("Nothing runs in between. While the widget is off the desktop, nothing is checked at all.");
        label("Widget");
        var x: i32 = CX;
        chip(&x, CX, "On the desktop", dsk.hasWidget("ai"), .{ .call = .{ .f = flipAiWidget, .arg = 0 } });
        Y += 44;
    }
    pub fn screens() void {
        const s = &lk.cfg.s;
        if (room.st.screens.items.len == 0) note("The window manager did not answer.");
        for (room.st.screens.items, 0..) |o, i| {
            const want = screenLine(o.name);
            heading(o.name);
            if (screenLine(o.name).len > 0) note(print("In use: {s}", .{want}));
            var x: i32 = CX;
            const others = room.st.screens.items.len > 1;
            if (others) {
                label("Use it as");
                var lit: usize = 0;
                for (room.st.screens.items) |q| lit += @intFromBool(!q.off and !q.twin);
                chip(&x, CX, "Its own screen", !o.off and !o.twin, .{ .screen = .{ o.name, without(without(want, "off"), "mirror") } });
                // The last one that shows something of its own has to stay.
                if (lit > 1 or o.off or o.twin) {
                    for (room.st.screens.items) |q| if (!std.mem.eql(u8, q.name, o.name) and !q.off and !q.twin) chip(&x, CX, print("The same as {s}", .{q.name}), o.twin and std.mem.indexOf(u8, want, print("mirror {s}", .{q.name})) != null, .{ .screen = .{ o.name, screenWith(without(want, "off"), "mirror", q.name) } });
                    chip(&x, CX, "Off", o.off, .{ .screen = .{ o.name, print("{s} off", .{without(without(want, "off"), "mirror")}) } });
                }
                Y += 40;
            }
            if (!o.off and !o.twin) {
                label("Scaling");
                x = CX;
                scaleChips(&x, o, want);
                Y += 40;
            }
            if (o.off) continue;
            if (o.modes.len > 0) {
                label("Resolution");
                x = CX;
                for (o.modes) |m| chip(&x, CX, m, std.mem.indexOf(u8, want, m) != null, .{ .screen = .{ o.name, screenWith(want, "mode", m) } });
                Y += 40;
            }
            label("Turned");
            x = CX;
            for ([_][]const u8{ "0", "90", "180", "270" }, 0..) |t, n| chip(&x, CX, t, o.turn == n, .{ .screen = .{ o.name, screenWith(want, "turn", t) } });
            Y += 40;
            if (o.vrr) {
                const on = std.mem.indexOf(u8, want, "vrr") != null;
                label("Variable refresh rate");
                x = CX;
                chip(&x, CX, "Off", !on, .{ .screen = .{ o.name, without(want, "vrr") } });
                chip(&x, CX, "On", on, .{ .screen = .{ o.name, print("{s} vrr", .{without(want, "vrr")}) } });
                Y += 40;
            }
            if (others and !o.twin) {
                label("Place");
                x = CX;
                for (room.st.screens.items, 0..) |q, j| if (j != i and !q.off and !q.twin) {
                    chip(&x, CX, print("Right of {s}", .{q.name}), false, .{ .set = .{ print("screen.{s}", .{o.name}), screenWith(want, "at", print("{d},{d}", .{ q.x + q.w, q.y })) } });
                    chip(&x, CX, print("Left of {s}", .{q.name}), false, .{ .set = .{ print("screen.{s}", .{o.name}), screenWith(want, "at", print("{d},{d}", .{ q.x - o.w, q.y })) } });
                    chip(&x, CX, print("Above {s}", .{q.name}), false, .{ .set = .{ print("screen.{s}", .{o.name}), screenWith(want, "at", print("{d},{d}", .{ q.x, q.y - o.h })) } });
                    chip(&x, CX, print("Below {s}", .{q.name}), false, .{ .set = .{ print("screen.{s}", .{o.name}), screenWith(want, "at", print("{d},{d}", .{ q.x, q.y + q.h })) } });
                };
                Y += 40;
            }
            button(.{ .x = X, .y = Y, .w = 200, .h = 32 }, "Back to automatic", false, .{ .call = .{ .f = resetScreen, .arg = i } });
            Y += 44;
        }
        heading("Night light");
        choice("When", "night.mode", @tagName(s.night_mode), &.{ .{ "Off", "off" }, .{ "On", "on" }, .{ "By the clock", "auto" } });
        step("Warmth", "night_warmth", 200, " K");
        field("From", "night.from", s.night_from, "20:00", setTime);
        field("Until", "night.to", s.night_to, "07:00", setTime);
        for (room.st.screens.items) |o| if (!o.night) note(print("{s} did not accept color changes, so night light can't work on it.", .{o.name}));
        note("The screensaver, the lock and switching the screen off are under Power.");
    }
    pub fn input() void {
        const s = &lk.cfg.s;
        more.keyboard();
        heading("Keys that are held down");
        step("Repeats a second", "keyboard_rate", 5, "");
        step("Delay before that", "keyboard_delay", 50, " ms");
        heading("Mouse");
        label("Speed");
        var x: i32 = CX;
        for ([_]f32{ -0.8, -0.4, 0, 0.4, 0.8 }, [_][]const u8{ "Slowest", "Slow", "Normal", "Fast", "Fastest" }) |v, l| chip(&x, CX, l, @abs(s.mouse_speed - v) < 0.05, .{ .set = .{ "mouse.speed", print("{d}", .{v}) } });
        Y += 40;
        toggle("Reverse scrolling", "mouse.natural", s.mouse_natural);
        heading("Touchpad");
        toggle("Tap to click", "touchpad.tap", s.touchpad_tap);
        toggle("Reverse scrolling", "touchpad.natural", s.touchpad_natural);
    }
    pub fn shortcuts() void {
        more.shortcuts();
        const list = allShortcuts();
        for (list, 0..) |b, i| {
            if (seen(34)) _ = P.text(.{ .x = X, .y = Y, .w = 200, .h = 32 }, more.keysInWords(b[0]), lk.font(), if (b[1].len == 0) lk.th.dim else lk.th.text, .{ .bold = true });
            boxAs(.{ .x = CX, .y = Y + 1, .w = R() - CX - 170, .h = 30 }, b[0], b[1], more.inWords(b[1]), "off", setShortcut);
            if (b[1].len > 0) {
                button(.{ .x = R() - 162, .y = Y + 1, .w = 108, .h = 30 }, "Other keys", false, .{ .call = .{ .f = more.changeKeys, .arg = i } });
                button(.{ .x = R() - 48, .y = Y + 1, .w = 48, .h = 30 }, "Off", false, .{ .call = .{ .f = more.turnOff, .arg = i } });
            }
            Y += 36;
        }
        heading("By hand");
        field("Add one", "+", "", "Meta+G = run gimp", addShortcut);
        note("Click what a shortcut does to write it by hand. Meta is the Windows key. Everything a shortcut can do: den-room shortcuts, in a terminal.");
    }
    pub fn programs() void {
        const s = &lk.cfg.s;
        heading("Programs the desktop opens");
        note("Commands, for what the pages before this one don't offer.");
        field("File manager", "apps.files", s.apps_files, "penthouse", setField);
        field("Terminal", "apps.terminal", s.apps_terminal, "The first one installed", setField);
        field("Browser", "apps.browser", s.apps_browser, "The system's own choice", setField);
        field("Task manager", "apps.tasks", s.apps_tasks, "den-task-manager", setField);
        field("Lock screen", "apps.lock", s.apps_lock, "", setField);
        field("Lock screen picture", "apps.lock_picture", s.apps_lock_picture, "None", setField);
        choice("Where it stands", "apps.lock_place", @tagName(s.apps_lock_place), &.{ .{ "Center", "center" }, .{ "Right", "right" } });
        toggle("Programs made for X11", "apps.xwayland", s.apps_xwayland);
        note("Den Penthouse needs that switched on. It takes effect at the next login, and costs nothing until such a program is opened.");
    }
    pub fn defaults() void {
        more.defaults();
    }
    pub fn startup() void {
        more.startup();
    }
    pub fn remote() void {
        more.remote();
    }
    pub fn access() void {
        more.access();
    }
    /// What a button or the lid may do. The lid can't ask, and restarting by it helps nobody.
    fn press(name: []const u8, k: []const u8, cur: conf.Press, is_lid: bool) void {
        label(name);
        var x: i32 = CX;
        for ([_]struct { conf.Press, []const u8 }{ .{ .nothing, "Nothing" }, .{ .@"screen-off", "Screen off" }, .{ .lock, "Lock" }, .{ .sleep, "Sleep" }, .{ .hibernate, "Hibernate" }, .{ .restart, "Restart" }, .{ .@"shut-down", "Shut down" }, .{ .ask, "Ask" } }) |o| {
            if (o[0] == .hibernate and !hibernates and cur != .hibernate) continue;
            if (is_lid and (o[0] == .restart or o[0] == .ask) and cur != o[0]) continue;
            chip(&x, CX, o[1], cur == o[0], .{ .set = .{ k, @tagName(o[0]) } });
        }
        Y += 40;
    }
    pub fn power() void {
        const s = &lk.cfg.s;
        const laptop = common.supply.read().battery;
        heading(if (laptop) "Plugged in" else "Buttons");
        press("Power button", "power.button_ac", s.power_button_ac, false);
        press("Sleep button", "power.sleep_ac", s.power_sleep_ac, false);
        if (laptop) {
            press("Closing the lid", "power.lid_ac", s.power_lid_ac, true);
            heading("On battery");
            press("Power button", "power.button_battery", s.power_button_battery, false);
            press("Sleep button", "power.sleep_battery", s.power_sleep_battery, false);
            press("Closing the lid", "power.lid_battery", s.power_lid_battery, true);
            note("With the lid set to Nothing, Screen off or Lock, programs and the internet keep running. If the plug is pulled while the lid is shut, the choice for battery counts within half a minute.");
            note("With another screen connected, closing the lid only switches the laptop's own screen off.");
        }
        note(if (hibernates) "Ask opens the window with Lock, Sleep, Log out, Restart and Shut down." else "Ask opens the window with Lock, Sleep, Log out, Restart and Shut down. Hibernate is missing here because this computer is not set up for it.");
        if (laptop) more.battery();
        more.away();
    }
    pub fn login() void {
        const L = @This().state;
        heading("Login without a password");
        note(switch (L()) {
            .on => "On: the computer goes straight to this desktop when it starts.",
            .off => "Off: the login screen asks who you are and for your password.",
            .unknown => "This login screen is not one Den Penthouse Room can set up. SDDM and LightDM work.",
        });
        note("Anyone who switches the computer on can then use it. Your password stays, and is still needed to install programs or change the system. You can turn this back at any time.");
        if (L() != .unknown) {
            button(.{ .x = X, .y = Y, .w = 260, .h = 34 }, if (L() == .on) "Ask for the password again" else "Log me in without a password", L() == .off, .{ .call = .{ .f = flipLogin, .arg = @intFromBool(L() == .off) } });
            Y += 46;
            note("A terminal opens and asks for your password once, because this is a system setting.");
        }
    }
    fn state() Login {
        return set_login();
    }
    pub fn about() void {
        heading("Den Penthouse Room " ++ @import("options").version);
        note("A lean desktop by Wolf Tech. Open source, MIT license. No telemetry, no indexer, nothing started behind your back.");
        for ([_][2][]const u8{ .{ "System", main.osName() }, .{ "Kernel", main.kernel() }, .{ "Shell restarts", print("{d}", .{room.st.restarts}) }, .{ "Settings folder", conf.path(A(), "") } }) |r| {
            label(r[0]);
            if (seen(34)) _ = P.text(.{ .x = CX, .y = Y, .w = R() - CX, .h = 34 }, r[1], lk.font(), lk.th.dim, .{});
            Y += 32;
        }
        Y += 10;
        button(.{ .x = X, .y = Y, .w = 230, .h = 32 }, "Open the settings folder", false, .{ .call = .{ .f = openFolder, .arg = 0 } });
        button(.{ .x = X + 240, .y = Y, .w = 230, .h = 32 }, "Restart the shell", false, .{ .call = .{ .f = restartShell, .arg = 0 } });
        Y += 44;
        note("If a setting ever goes wrong, Ctrl+Alt+Backspace restarts the shell without closing any window. Lines that make no sense are skipped and named here:");
        for (room.st.problems.items) |t| note(t);
        if (room.st.problems.items.len == 0) note("No mistakes found.");
    }
};
// The page functions share names with these.
const lk = look;
const dsk0 = desk;
const ai0 = @import("ai.zig");
const ais = ai0;
const pnl = @import("panel.zig");
const mnu = @import("menu.zig");
const dsk = desk;
fn set_login() Login {
    return login;
}

fn nice(comptime f: []const u8) []const u8 {
    comptime {
        var o: [f.len]u8 = f[0..f.len].*;
        for (&o) |*ch| if (ch.* == '_') {
            ch.* = ' ';
        };
        o[0] = std.ascii.toUpper(o[0]);
        const d = o;
        return &d;
    }
}
fn comptime_nice(w: []const u8) []const u8 {
    const o = A().dupe(u8, w) catch return w;
    o[0] = std.ascii.toUpper(o[0]);
    return o;
}
const parts_left = [_][]const u8{ "menu", "desktops", "pins", "windows" };
const tray = @import("tray.zig");
var tray_known: []const u8 = "";
fn moveTray(v: usize) void {
    var it = std.mem.tokenizeScalar(u8, tray_known, ';');
    var i: usize = 0;
    while (it.next()) |n| : (i += 1) if (i == v / 3) return tray.setWhere(n, @enumFromInt(v % 3));
}
fn listed(list: []const u8, w: []const u8) bool {
    var it = std.mem.tokenizeScalar(u8, list, ' ');
    while (it.next()) |x| if (std.mem.eql(u8, x, w)) return true;
    return false;
}
fn flip(k: []const u8, cur: []const u8, parts: []const []const u8, i: usize) void {
    var o: std.ArrayList(u8) = .empty;
    if (listed(cur, parts[i])) {
        var it = std.mem.tokenizeScalar(u8, cur, ' ');
        while (it.next()) |x| if (!std.mem.eql(u8, x, parts[i])) o.print(A(), "{s}{s}", .{ if (o.items.len > 0) " " else "", x }) catch {};
    } else {
        // In front of the first one that usually comes after it.
        var done = false;
        var it = std.mem.tokenizeScalar(u8, cur, ' ');
        while (it.next()) |x| {
            for (parts[i + 1 ..]) |n| if (!done and std.mem.eql(u8, n, x)) {
                done = true;
                o.print(A(), "{s}{s}", .{ if (o.items.len > 0) " " else "", parts[i] }) catch {};
            };
            o.print(A(), "{s}{s}", .{ if (o.items.len > 0) " " else "", x }) catch {};
        }
        if (!done) o.print(A(), "{s}{s}", .{ if (o.items.len > 0) " " else "", parts[i] }) catch {};
    }
    main.save(k, o.items);
}
fn flipLeft(i: usize) void {
    flip("panel.left", look.cfg.s.panel_left, &parts_left, i);
}
/// Checked in this window too, to show at once whether it works.
var tried: [ai0.count]bool = @splat(false);
fn flipAi(i: usize) void {
    const on = !ai0.isOn(i);
    main.save(ai0.list[i].key, if (on) "yes" else "no");
    // Turned on, it is there to be seen; with the last one off it leaves.
    if (desk.hasWidget("ai") != on and (on or ai0.onCount() == 1)) desk.toggleWidget("ai");
    if (on) tryAi(i);
}
fn tryAi(i: usize) void {
    tried[i] = true;
    ai0.try_(i);
}
fn flipAiWidget(_: usize) void {
    desk.toggleWidget("ai");
}
fn flipWidget(i: usize) void {
    desk.toggleWidget(desk.all_widgets[i]);
}
fn tidy(_: usize) void {
    conf.write("layout.conf", "") catch {};
    room.send("do restart-shell", .{});
}
fn restartShell(_: usize) void {
    room.send("do restart-shell", .{});
}
fn openFolder(_: usize) void {
    const p = conf.path(gpa, "");
    defer gpa.free(p);
    desk.openDir(p);
}
fn growMenu(i: usize) void {
    var m = dsk0.keptSize("menu") orelse [2]i32{ mnu.W, mnu.H };
    const by: i32 = if (i & 1 == 1) 20 else -20;
    m[i / 2] = std.math.clamp(m[i / 2] + by, if (i < 2) @as(i32, 400) else 300, 4000);
    dsk0.keepSize("menu", m[0], m[1]);
}
fn growPopup(i: usize) void {
    const n = pop.names[i / 2][0];
    dsk0.keepZoom(n, dsk0.keptZoom(n) + if (i & 1 == 1) @as(i32, 10) else -10);
    room.send("do resize-widget popup", .{});
}
fn usualSizes(_: usize) void {
    inline for (.{ "font_size", "desktop_icon_size", "desktop_label_size", "desktop_icon_space", "panel_size", "panel_icon_size", "tray_icon_size", "tray_icon_space", "menu_icon_size", "menu_font_size", "window_titlebar", "window_title_size", "window_border", "switcher_size", "popup_size", "cursor_size" }) |f| conf.set("room.conf", comptime conf.keyName(f), null) catch {};
    dsk0.usualSizes();
    room.send("do resize-widget all", .{});
}
fn growWidget(i: usize) void {
    room.send("do resize-widget {s} {s}", .{ dsk0.all_widgets[i / 2], if (i & 1 == 1) "10" else "-10" });
    // The shell writes the new size down.
    run.after(150, again, 0);
}
fn again(_: usize) void {
    redraw();
}
fn setTime(k: []const u8, v: []const u8) void {
    if (conf.clock(v) == null) return say("\"{s}\" is not a time like 20:30", .{v});
    said = "";
    main.save(k, v);
}

// Colours

fn userThemes() []const []const u8 {
    var o: std.ArrayList([]const u8) = .empty;
    const p = conf.path(A(), "themes");
    var d = std.fs.cwd().openDir(p, .{ .iterate = true }) catch return o.items;
    defer d.close();
    var it = d.iterate();
    while (it.next() catch null) |e| if (std.mem.endsWith(u8, e.name, ".theme")) o.append(A(), A().dupe(u8, e.name[0 .. e.name.len - 6]) catch continue) catch {};
    return o.items;
}
fn setColour(k: []const u8, v: []const u8) void {
    var cur: std.ArrayList(u8) = .empty;
    defer cur.deinit(gpa);
    if (std.mem.eql(u8, look.cfg.s.theme, "mine")) {
        const t = conf.read(gpa, "themes/mine.theme") orelse return;
        defer gpa.free(t);
        cur.appendSlice(gpa, t) catch {};
    } else inline for (std.meta.fields(theme.Theme)) |f| cur.print(gpa, "{s} = #{x:0>6}\n", .{ comptime conf.keyName(f.name), @field(look.th, f.name) }) catch {};
    if (theme.color(v) == null) return say("\"{s}\" is not a color like #5bb8f0", .{v});
    const new = conf.edited(gpa, cur.items, k, v) catch return;
    defer gpa.free(new);
    var why: std.ArrayList(u8) = .empty;
    defer why.deinit(gpa);
    if (theme.parse(new, &why) == null) return say("Not changed: {s}", .{why.items});
    said = "";
    conf.write("themes/mine.theme", new) catch return;
    if (!std.mem.eql(u8, look.cfg.s.theme, "mine")) main.save("theme", "mine");
}

// Fonts, icons, wallpapers

var keepers: std.heap.ArenaAllocator = .init(gpa);
var font_list: []const []const u8 = &.{};
var icon_list: ?[]const []const u8 = null;
var cursor_list: ?[]const []const u8 = null;
fn onFonts(t: []const u8, _: usize) void {
    var o: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, t, '\n');
    while (it.next()) |l| if (l.len > 0 and l[0] != '.' and o.items.len < 300) o.append(keepers.allocator(), keepers.allocator().dupe(u8, l) catch continue) catch {};
    font_list = o.items;
    redraw();
}
fn iconThemes(cursors: bool) []const []const u8 {
    const a = keepers.allocator();
    var o: std.ArrayList([]const u8) = .empty;
    const home = std.posix.getenv("HOME") orelse "/";
    for ([_][]const u8{ std.fs.path.join(a, &.{ home, ".local/share/icons" }) catch "", std.fs.path.join(a, &.{ home, ".icons" }) catch "", "/usr/share/icons" }) |r| {
        var d = std.fs.cwd().openDir(r, .{ .iterate = true }) catch continue;
        defer d.close();
        var it = d.iterate();
        while (it.next() catch null) |e| {
            var sub = d.openDir(e.name, .{}) catch continue;
            defer sub.close();
            const cur = if (sub.access("cursors", .{})) |_| true else |_| false;
            if (cursors != cur and cursors) continue;
            if (!cursors) {
                var any = false;
                for ([_][]const u8{ "apps", "scalable", "48x48", "32x32", "places", "16x16" }) |n| any = any or if (sub.access(n, .{})) |_| true else |_| false;
                if (!any or std.mem.eql(u8, e.name, "hicolor")) continue;
            }
            o.append(a, a.dupe(u8, e.name) catch continue) catch {};
        }
    }
    std.mem.sort([]const u8, o.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.ascii.lessThanIgnoreCase(x, y);
        }
    }.lt);
    return o.items;
}
const Pic = struct { w: i32, h: i32, px: []u32 };
const Wall = struct { path: []const u8, px: ?Pic = null };
var walls: ?[]*Wall = null;
var scene_thumb: ?Pic = null;
var wanted: ?struct { i: usize, w: i32, h: i32 } = null;
fn findWalls() void {
    const a = keepers.allocator();
    var o: std.ArrayList(*Wall) = .empty;
    const home = std.posix.getenv("HOME") orelse "/";
    const dirs = [_][]const u8{ desk.userDir("PICTURES"), std.fs.path.join(a, &.{ home, ".local/share/wallpapers" }) catch "", "/usr/share/backgrounds", "/usr/share/wallpapers" };
    for (dirs) |d| pictures(a, &o, d, 4);
    walls = o.items;
}
fn pictures(a: std.mem.Allocator, o: *std.ArrayList(*Wall), dir: []const u8, depth: u8) void {
    var d = std.fs.cwd().openDir(dir, .{ .iterate = true }) catch return;
    defer d.close();
    var it = d.iterate();
    // Plasma keeps one picture in many sizes; one of each is enough.
    const one = std.mem.endsWith(u8, dir, "contents/images");
    while (it.next() catch null) |e| {
        if (o.items.len >= 500) return;
        if (e.name[0] == '.' or std.mem.eql(u8, e.name, "Screenshots") or std.mem.eql(u8, e.name, "images_dark")) continue;
        const p = std.fs.path.join(a, &.{ dir, e.name }) catch return;
        if (e.kind == .directory) {
            if (depth > 0) pictures(a, o, p, depth - 1);
            continue;
        }
        const x = std.fs.path.extension(e.name);
        const ok = for (pick.kinds) |w| {
            if (!std.mem.eql(u8, w, ".svg") and std.ascii.eqlIgnoreCase(x, w)) break true;
        } else false;
        if (!ok or std.mem.startsWith(u8, e.name, "screenshot.")) continue;
        o.append(a, wall(a, p) orelse return) catch return;
        if (one) return;
    }
}
fn wall(a: std.mem.Allocator, path: []const u8) ?*Wall {
    const w = a.create(Wall) catch return null;
    w.* = .{ .path = path };
    return w;
}
/// Puts the picture in use first when it is from somewhere else.
fn keepWall(path: []const u8) void {
    for (walls.?) |w| if (std.mem.eql(u8, w.path, path)) return;
    const a = keepers.allocator();
    const o = a.alloc(*Wall, walls.?.len + 1) catch return;
    @memcpy(o[1..], walls.?);
    o[0] = wall(a, a.dupe(u8, path) catch return) orelse return;
    walls = o;
}
fn thumb(_: usize) void {
    const q = wanted orelse return;
    wanted = null;
    defer redraw();
    if (q.i > walls.?.len) return;
    const px = keepers.allocator().alloc(u32, @intCast(q.w * q.h)) catch return;
    @memset(px, look.th.raised);
    var cv = gfx.Canvas.init(px, q.w, q.h);
    if (q.i == 0) look.scene(&cv) else {
        const w = walls.?[q.i - 1];
        // Drawn again once there is a copy that can be read.
        if (!desk.wallpaper(&cv, w.path, .fill, .small)) _ = pict.convert(w.path, .small, onThumb, @intFromPtr(w));
    }
    for (px) |*p| p.* |= 0xff000000;
    const slot = if (q.i == 0) &scene_thumb else &walls.?[q.i - 1].px;
    slot.* = .{ .w = q.w, .h = q.h, .px = px };
}
fn onThumb(ok: bool, p: usize) void {
    const w: *Wall = @ptrFromInt(p);
    if (ok) w.px = null;
    redraw();
}
fn browse(_: usize) void {
    said = "";
    const cur = look.cfg.s.wallpaper;
    pick.picture(if (cur.len > 0) std.fs.path.dirname(cur) orelse "" else desk.userDir("PICTURES"), onPicked);
}
fn onPicked(path: ?[]const u8, why: []const u8) void {
    if (path) |p| setWall("", p) else if (why.len > 0) say("{s}", .{why});
    redraw();
}
fn pickWall(i: usize) void {
    setWall("", if (i == 0) "" else walls.?[i - 1].path);
}
/// The picture that is being tried out, until it is known that it can be shown.
var trying: []const u8 = "";
fn setWall(_: []const u8, typed: []const u8) void {
    said = "";
    trying = "";
    const p = pict.plain(keepers.allocator(), typed);
    if (std.mem.eql(u8, p, look.cfg.s.wallpaper)) return;
    if (p.len == 0) return main.save("wallpaper", "");
    if (p[0] != '/') return say("Type the whole path, like /home/you/Pictures/photo.jpg, or use Browse.", .{});
    // Settings are kept one to a line, without spaces around them.
    if (std.mem.indexOfAny(u8, p, "\n\r") != null or std.mem.trim(u8, p, " \t").len != p.len) return say("This file's name starts or ends with a space. Rename it and try again.", .{});
    const st = std.fs.cwd().statFile(p) catch |e| return say("{s}", .{if (e == error.AccessDenied) "You are not allowed to open this file." else "There is no file at this place."});
    if (st.kind == .directory) return say("This is a folder. Choose a picture in it.", .{});
    if (pict.load(p, .small)) |pic| {
        pic.free();
        return main.save("wallpaper", p);
    }
    trying = keepers.allocator().dupe(u8, p) catch return;
    if (!pict.convert(p, .small, onTried, @intFromPtr(trying.ptr))) return unreadable();
    say("Reading the picture...", .{});
}
fn unreadable() void {
    say("This file can't be shown as a picture. The background stays as it was.", .{});
}
fn onTried(ok: bool, p: usize) void {
    // Something else was chosen in the meantime.
    if (trying.len == 0 or @intFromPtr(trying.ptr) != p) return;
    said = "";
    if (ok) main.save("wallpaper", trying) else unreadable();
    trying = "";
    redraw();
}

// Screens

fn screenLine(name: []const u8) []const u8 {
    for (look.cfg.screens.items) |l| if (std.mem.eql(u8, l[0], name)) return l[1];
    return "";
}
/// The line with one part changed.
fn screenWith(old: []const u8, k: []const u8, v: []const u8) []const u8 {
    const rest = without(old, k);
    return print("{s}{s}{s} {s}", .{ rest, if (rest.len > 0) " " else "", k, v });
}
/// The line without one of its parts.
fn without(old: []const u8, k: []const u8) []const u8 {
    var o: std.ArrayList(u8) = .empty;
    var it = std.mem.tokenizeAny(u8, old, " \t");
    while (it.next()) |t| {
        const val = if (paired(t)) it.next() orelse "" else "";
        if (std.mem.eql(u8, t, k)) continue;
        o.print(A(), "{s}{s}{s}{s}", .{ if (o.items.len > 0) " " else "", t, if (val.len > 0) " " else "", val }) catch {};
    }
    return o.items;
}
fn paired(t: []const u8) bool {
    for ([_][]const u8{ "scale", "mode", "at", "turn", "mirror" }) |w| if (std.mem.eql(u8, t, w)) return true;
    return false;
}
/// Uses the new line for a while; unless the user says that it is good, the
/// window manager puts the old one back.
fn tryScreen(name: []const u8, new: []const u8) void {
    const old = screenLine(name);
    const t = std.mem.trim(u8, new, " ");
    if (std.mem.eql(u8, old, t)) return;
    room.send("do try-screen {s} = {s}", .{ name, old });
    conf.set("room.conf", print("screen.{s}", .{name}), if (t.len > 0) t else null) catch return say("Not saved", .{});
}
fn resetScreen(i: usize) void {
    if (i < room.st.screens.items.len) tryScreen(room.st.screens.items[i].name, "");
}

// Shortcuts

const defaults = @embedFile("shortcuts");
fn same(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}
pub fn allShortcuts() []const [2][]const u8 {
    var o: std.ArrayList([2][]const u8) = .empty;
    for ([_][]const u8{ conf.read(A(), "shortcuts.conf") orelse "", defaults }, 0..) |t, n| {
        var it = std.mem.splitScalar(u8, t, '\n');
        outer: while (it.next()) |raw| {
            const l = conf.split(raw) orelse continue;
            if (n == 1) for (o.items) |x| if (same(x[0], l.key)) continue :outer;
            o.append(A(), .{ l.key, l.value }) catch {};
        }
    }
    return o.items;
}
pub fn setShortcut(k: []const u8, v: []const u8) void {
    var it = std.mem.splitScalar(u8, defaults, '\n');
    const plain = while (it.next()) |raw| {
        const l = conf.split(raw) orelse continue;
        if (same(l.key, k)) break l.value;
    } else null;
    // Back to the built-in one: no line of our own is needed.
    const usual = plain != null and std.mem.eql(u8, plain.?, v);
    conf.set("shortcuts.conf", k, if (usual or (plain == null and v.len == 0)) null else v) catch return say("Not saved", .{});
    said = "";
}
fn addShortcut(_: []const u8, v: []const u8) void {
    if (v.len == 0) return;
    const l = conf.split(v) orelse return;
    if (l.value.len == 0) return say("Write the keys, then = and what they do, like: Meta+G = run gimp", .{});
    setShortcut(l.key, l.value);
}

// Programs started at login

pub fn addStart(_: []const u8, v: []const u8) void {
    if (v.len == 0) return;
    const old = conf.read(gpa, "room.conf") orelse gpa.dupe(u8, "") catch return;
    defer gpa.free(old);
    const new = std.fmt.allocPrint(gpa, "{s}{s}start = {s}\n", .{ old, if (old.len > 0 and old[old.len - 1] != '\n') "\n" else "", v }) catch return;
    defer gpa.free(new);
    conf.write("room.conf", new) catch {};
}
pub fn dropStart(i: usize) void {
    const old = conf.read(gpa, "room.conf") orelse return;
    defer gpa.free(old);
    var o: std.ArrayList(u8) = .empty;
    defer o.deinit(gpa);
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, std.mem.trimRight(u8, old, "\n"), '\n');
    while (it.next()) |raw| {
        if (conf.split(raw)) |l| if (std.mem.eql(u8, l.key, "start") and l.value.len > 0) {
            defer n += 1;
            if (n == i) continue;
        };
        o.print(gpa, "{s}\n", .{raw}) catch {};
    }
    conf.write("room.conf", o.items) catch {};
}

// Login without a password

const Login = enum { on, off, unknown };
var login: Login = .unknown;
fn loginState() Login {
    for ([_][]const u8{ "/etc/sddm.conf.d/zz-den-room-login.conf", "/etc/lightdm/lightdm.conf.d/zz-den-room-login.conf" }) |p| if (std.fs.cwd().access(p, .{})) |_| return .on else |_| {};
    for ([_][]const u8{ "/usr/bin/sddm", "/usr/sbin/lightdm" }) |p| if (std.fs.cwd().access(p, .{})) |_| return .off else |_| {};
    return .unknown;
}
fn flipLogin(on: usize) void {
    var b: [500]u8 = undefined;
    const t = look.cfg.s.apps_terminal;
    // `do run` goes through the window manager, which knows the terminals.
    const cmd = std.fmt.bufPrint(&b, "for t in {s} konsole foot kitty alacritty xterm x-terminal-emulator; do command -v $t >/dev/null && exec $t -e den-room-login {s}; done", .{ if (std.mem.indexOfScalar(u8, t, ' ') == null) t else "", if (on == 1) "on" else "off" }) catch return;
    run.spawn(cmd);
    say("Answer in the terminal that opened, then come back to this page.", .{});
}
test "one part of a screen line changes, the rest stays" {
    try std.testing.expectEqualStrings("scale 2", without("mirror DP-1 scale 2", "mirror"));
    try std.testing.expectEqualStrings("vrr mode 1920x1080@60 scale 2", screenWith("scale 1.5 vrr mode 1920x1080@60", "scale", "2"));
}
