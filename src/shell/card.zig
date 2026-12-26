//! Questions that stay on the screen while everything around them can still
//! be used: programs that are open when the user leaves, a new screen size,
//! a program that stopped answering, and one that wants to see the windows.
const std = @import("std");
const wl = @import("wl.zig");
const c = wl.c;
const look = @import("look.zig");
const room = @import("room.zig");
const run = @import("run.zig");
const pop = @import("pop.zig");
const panel = @import("panel.zig");
const desk = @import("desk.zig");
const apps = @import("apps.zig");
const gfx = @import("common").gfx;

const Kind = enum { leaving, screen, hung, windows };
const W = 440;
var up: [4]?*wl.Surf = @splat(null);
/// What the leaving is: logout, restart or shut-down.
var way: enum { logout, restart, @"shut-down" } = .logout;
var until: i64 = 0;
var hung: u32 = 0;
/// Which question about the windows this is, who asks, and whether the answer
/// can be and is to be remembered.
var share: u32 = 0;
var who_b: [80]u8 = undefined;
var who: []const u8 = "";
var can_keep = false;
var remember = true;
/// The lit button of the screen question. Starts on the safe one.
var keep = false;

const do: wl.Do = .{ .draw = draw, .act = act, .key = key, .closed = closed };

fn kindOf(s: *wl.Surf) Kind {
    for (up, 0..) |x, i| if (x == s) return @enumFromInt(i);
    return .leaving;
}
fn closed(s: *wl.Surf) void {
    for (&up) |*x| if (x.* == s) {
        x.* = null;
    };
}
fn drop(k: Kind) void {
    if (up[@intFromEnum(k)]) |s| s.close();
    up[@intFromEnum(k)] = null;
}
fn show(k: Kind, h: i32) void {
    const slot = &up[@intFromEnum(k)];
    if (slot.*) |s| {
        s.resize(W, h);
        return s.redraw();
    }
    const o = panel.outHere() orelse return;
    const a = panel.area(o);
    // Whatever the screen has become, all of it has to be on there.
    const z = @min(wl.zoom("den-room-question"), @min(@as(f32, @floatFromInt(a.w - 16)) / W, @as(f32, @floatFromInt(a.h - 16)) / @as(f32, @floatFromInt(h))));
    const x = a.x + @divTrunc(a.w - wl.times(W, z), 2);
    const y = if (k == .screen) a.y + @divTrunc(a.h - wl.times(h, z), 2) else a.y + @min(24, a.h - wl.times(h, z));
    slot.* = wl.Surf.layered(.{
        .name = "den-room-question",
        .do = &do,
        .layer = c.ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY,
        .anchor = c.ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT,
        .zone = -1,
        .margin = .{ y, 0, 0, x },
        .w = W,
        .h = h,
        .out = o,
        .zoom = z,
        // The answer about the screen can be given without a mouse that is
        // hard to find; the others must not take the keys from a program.
        .keys = if (k == .screen) c.ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_EXCLUSIVE else c.ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE,
    });
}

pub fn leaving(what: []const u8) void {
    way = std.meta.stringToEnum(@TypeOf(way), what) orelse return drop(.leaving);
    pop.close();
    drop(.hung);
    show(.leaving, tall());
}
fn tall() i32 {
    return 156 + 26 * @as(i32, @intCast(@min(6, @max(1, room.st.windows.items.len))));
}
pub fn screen(seconds: i64) void {
    if (seconds <= 0) {
        run.cancel(tick, 0);
        return drop(.screen);
    }
    until = std.time.milliTimestamp() + seconds * 1000;
    keep = false;
    // Its place depends on the screen, which has just changed.
    drop(.screen);
    run.after(250, tick, 0);
}
fn tick(_: usize) void {
    if (std.time.milliTimestamp() >= until) return drop(.screen);
    show(.screen, 178);
    run.after(500, tick, 0);
}
/// The screens have other sizes now.
pub fn moved() void {
    if (up[1] != null) drop(.screen);
    if (up[0] != null) {
        drop(.leaving);
        show(.leaving, tall());
    }
    if (up[3] != null) {
        drop(.windows);
        show(.windows, sharing());
    }
}
/// `ID keep|once PROGRAM`; 0 when nobody waits for the answer any more.
pub fn windows(line: []const u8) void {
    var it = std.mem.tokenizeScalar(u8, line, ' ');
    const id = std.fmt.parseInt(u32, it.next() orelse "", 10) catch return;
    if (id == 0) return drop(.windows);
    if (id == share and up[3] != null) return;
    drop(.windows);
    share = id;
    can_keep = std.mem.eql(u8, it.next() orelse "", "keep");
    remember = true;
    const raw = it.rest();
    const n = if (apps.ofWindow(raw)) |a| a.name else raw;
    var e = @min(n.len, who_b.len);
    while (e > 0 and e < n.len and n[e] & 0xc0 == 0x80) e -= 1;
    @memcpy(who_b[0..e], n[0..e]);
    who = who_b[0..e];
    pop.close();
    show(.windows, sharing());
}
fn sharing() i32 {
    return if (can_keep) 202 else 164;
}
pub fn stuck(id: u32) void {
    // The question about leaving is about this program already.
    if (room.window(id) == null or up[@intFromEnum(Kind.leaving)] != null) return;
    hung = id;
    show(.hung, 164);
}
/// Windows came or went.
pub fn changed() void {
    if (up[0] != null) if (room.st.windows.items.len == 0) drop(.leaving) else show(.leaving, tall());
    if (up[2] != null and room.window(hung) == null) drop(.hung);
}
fn nameOf(w: *const room.Window) []const u8 {
    if (w.title.len > 0) return w.title;
    return if (apps.ofWindow(w.app)) |a| a.name else w.app;
}
fn draw(s: *wl.Surf, p: *wl.Paint) void {
    const th = &look.th;
    const fs = look.font();
    look.card(p, .{ .w = s.w, .h = s.h }, true);
    const no: gfx.Rect = .{ .x = s.w - 312, .y = s.h - 52, .w = 130, .h = 36 };
    const yes: gfx.Rect = .{ .x = s.w - 172, .y = s.h - 52, .w = 152, .h = 36 };
    const k = kindOf(s);
    var b: [200]u8 = undefined;
    const title = gfx.Rect{ .x = 70, .y = 14, .w = s.w - 86, .h = 28 };
    const first = gfx.Rect{ .x = 70, .y = 44, .w = s.w - 86, .h = 24 };
    const second = gfx.Rect{ .x = 70, .y = 68, .w = s.w - 86, .h = 24 };
    switch (k) {
        .leaving => {
            const n = room.st.windows.items.len;
            look.sign(p, if (way == .logout) .logout else if (way == .restart) .restart else .power, 22, 20, 32, th.alert_shine);
            _ = p.text(title, if (n == 1) "One program is still open" else std.fmt.bufPrint(&b, "{d} windows are still open", .{n}) catch "", fs + 3, th.text, .{ .bold = true });
            _ = p.text(first, "It may be asking whether to save your work.", fs, th.dim, .{});
            for (room.st.windows.items, 0..) |*w, i| {
                if (i == 6) break;
                const r: gfx.Rect = .{ .x = 62, .y = 74 + @as(i32, @intCast(i)) * 26, .w = s.w - 78, .h = 26 };
                if (s.hit(r, 3, w.id)) look.lit(p, r, false);
                _ = p.text(.{ .x = 70, .y = r.y, .w = r.w - 16, .h = 26 }, nameOf(w), fs, th.text, .{});
            }
            look.button(p, no, "Stay here", .plain, s.hit(no, 1, 0));
            look.button(p, yes, switch (way) {
                .logout => "Log out anyway",
                .restart => "Restart anyway",
                .@"shut-down" => "Shut down anyway",
            }, .danger, s.hit(yes, 2, 0));
        },
        .screen => {
            look.sign(p, .screen, 22, 20, 32, th.accent);
            _ = p.text(title, "Keep this screen setting?", fs + 3, th.text, .{ .bold = true });
            _ = p.text(first, "Without an answer the old one comes back", fs, th.text, .{});
            const left = @max(0, @divTrunc(until - std.time.milliTimestamp() + 999, 1000));
            _ = p.text(second, std.fmt.bufPrint(&b, "in {d} second{s}.", .{ left, if (left == 1) "" else "s" }) catch "", fs, th.text, .{});
            look.bar(p, .{ .x = 70, .y = 102, .w = s.w - 92, .h = 6 }, @as(f32, @floatFromInt(left)) / 15, th.accent);
            const over_no = s.hit(no, 1, 0);
            const over_yes = s.hit(yes, 2, 0);
            if (over_no) keep = false;
            if (over_yes) keep = true;
            p.round((if (keep) yes else no).inset(-3), 9, th.accent);
            look.button(p, no, "Go back", .plain, over_no);
            look.button(p, yes, "Keep it", .main, over_yes);
        },
        .hung => {
            look.sign(p, .pulse, 22, 20, 32, th.alert_shine);
            const w = room.window(hung);
            _ = p.text(title, if (w) |x| std.fmt.bufPrint(&b, "{s} is not responding", .{if (apps.ofWindow(x.app)) |a| a.name else if (x.app.len > 0) x.app else nameOf(x)}) catch "A program is not responding" else "", fs + 3, th.text, .{ .bold = true });
            _ = p.text(first, "It may just be busy. Closing it loses what", fs, th.dim, .{});
            _ = p.text(second, "was not saved in it.", fs, th.dim, .{});
            look.button(p, no, "Wait", .plain, s.hit(no, 1, 0));
            look.button(p, yes, "Close it now", .danger, s.hit(yes, 2, 0));
        },
        .windows => {
            look.sign(p, .screen, 22, 20, 32, th.alert_shine);
            _ = p.text(title, "Show your windows?", fs + 3, th.text, .{ .bold = true });
            var lines: [2][]const u8 = undefined;
            const n = pop.wrap(p, std.fmt.bufPrint(&b, "{s} wants to see what is in each window you have open.", .{who}) catch "", fs, first.w, &lines);
            for (lines[0..n], 0..) |l, i| _ = p.text(if (i == 0) first else second, l, fs, th.dim, .{});
            if (can_keep) {
                const r: gfx.Rect = .{ .x = 62, .y = 99, .w = s.w - 78, .h = 32 };
                look.knob(p, .{ .x = 70, .y = 102, .w = 52, .h = 26 }, remember, s.hit(r, 4, 0));
                _ = p.text(.{ .x = 134, .y = 102, .w = s.w - 150, .h = 26 }, "Don't ask again for this program", fs, th.text, .{});
            }
            look.button(p, no, "Don't allow", .plain, s.hit(no, 1, 0));
            look.button(p, yes, "Allow", .main, s.hit(yes, 2, 0));
        },
    }
}
fn act(s: *wl.Surf, id: u32, arg: usize, _: u32) void {
    if (id == 3) return room.send("focus {d}", .{arg});
    if (id == 4) {
        remember = !remember;
        return s.redraw();
    }
    answer(kindOf(s), id == 2);
}
fn answer(k: Kind, yes: bool) void {
    switch (k) {
        .leaving => room.send("do {s}", .{if (yes) "leave-anyway" else "stay"}),
        .screen => room.send("do {s}", .{if (yes) "keep-screen" else "undo-screen"}),
        .hung => if (yes) room.send("end {d}", .{hung}),
        .windows => if (!yes) room.send("share-windows {d} no", .{share}) else if (can_keep and remember) room.send("share-windows {d} keep {s}", .{ share, who }) else room.send("share-windows {d} once", .{share}),
    }
    if (k == .screen) run.cancel(tick, 0);
    drop(k);
}
fn key(s: *wl.Surf, k: wl.Key) void {
    if (kindOf(s) != .screen) return;
    switch (k.sym) {
        c.XKB_KEY_Escape => answer(.screen, false),
        c.XKB_KEY_Return, c.XKB_KEY_KP_Enter => answer(.screen, keep),
        c.XKB_KEY_Left, c.XKB_KEY_Right, c.XKB_KEY_Tab => {
            keep = !keep;
            s.redraw();
        },
        else => {},
    }
}
