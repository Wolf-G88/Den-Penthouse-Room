//! Shortcuts, from ~/.config/den-room/shortcuts.conf: `Meta+E = files`.
const std = @import("std");
const c = @import("c.zig").c;
const conf = @import("common").conf;
const S = @import("server.zig");
const gpa = S.gpa;

pub const defaults = @embedFile("shortcuts");

pub const Bind = struct { mods: u32, sym: u32, action: []const u8 };

pub const shift: u32 = c.WLR_MODIFIER_SHIFT;
pub const ctrl: u32 = c.WLR_MODIFIER_CTRL;
pub const alt: u32 = c.WLR_MODIFIER_ALT;
pub const logo: u32 = c.WLR_MODIFIER_LOGO;
pub const all: u32 = shift | ctrl | alt | logo;

pub const Keys = struct {
    arena: std.heap.ArenaAllocator,
    binds: std.ArrayList(Bind) = .empty,
    /// What tapping Meta alone does.
    tap: []const u8 = "",
    problems: std.ArrayList([]const u8) = .empty,

    pub fn find(k: *const Keys, mods: u32, sym: u32) ?[]const u8 {
        for (k.binds.items) |b| if (b.mods == mods and b.sym == sym) return b.action;
        return null;
    }
};

pub fn combo(text: []const u8) ?struct { u32, u32 } {
    var mods: u32 = 0;
    var it = std.mem.splitScalar(u8, text, '+');
    while (it.next()) |raw| {
        const t = std.mem.trim(u8, raw, " ");
        const m: u32 = if (is(t, "meta") or is(t, "super") or is(t, "win")) logo else if (is(t, "ctrl") or is(t, "control")) ctrl else if (is(t, "alt")) alt else if (is(t, "shift")) shift else 0;
        if (m != 0) {
            mods |= m;
            if (it.peek() == null) return .{ mods, 0 };
            continue;
        }
        if (it.peek() != null) return null;
        var b: [64]u8 = undefined;
        const name = std.fmt.bufPrintZ(&b, "{s}", .{alias(t)}) catch return null;
        const sym = c.xkb_keysym_from_name(name, c.XKB_KEYSYM_CASE_INSENSITIVE);
        if (sym == c.XKB_KEY_NoSymbol) return null;
        return .{ mods, c.xkb_keysym_to_lower(sym) };
    }
    return null;
}
fn is(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}
/// Everyday names for keys X11 calls something else.
fn alias(t: []const u8) []const u8 {
    const names = .{ .{ "Enter", "Return" }, .{ "Esc", "Escape" }, .{ "PrintScreen", "Print" }, .{ "PageUp", "Prior" }, .{ "PageDown", "Next" }, .{ "Del", "Delete" }, .{ "Plus", "plus" }, .{ "-", "minus" }, .{ "=", "equal" }, .{ ",", "comma" }, .{ ".", "period" }, .{ "/", "slash" }, .{ "`", "grave" } };
    inline for (names) |n| if (is(t, n[0])) return n[1];
    return t;
}

/// Reads the built-in shortcuts, then the user's on top. A combination the
/// user sets to nothing (`Meta+D =`) is switched off.
pub fn load() Keys {
    var k: Keys = .{ .arena = .init(gpa) };
    add(&k, defaults, false);
    if (!conf.safe_mode) if (conf.read(k.arena.allocator(), "shortcuts.conf")) |t| add(&k, t, true);
    return k;
}
fn add(k: *Keys, text: []const u8, users: bool) void {
    const a = k.arena.allocator();
    var it = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (it.next()) |raw| {
        n += 1;
        const l = conf.split(raw) orelse continue;
        const cb = combo(l.key) orelse {
            if (users) k.problems.append(a, std.fmt.allocPrint(a, "shortcuts.conf line {d}: there is no key called \"{s}\"", .{ n, l.key }) catch continue) catch {};
            continue;
        };
        const act = a.dupe(u8, l.value) catch continue;
        if (cb[1] == 0) {
            if (cb[0] == logo) k.tap = act;
            continue;
        }
        for (k.binds.items, 0..) |b, i| if (b.mods == cb[0] and b.sym == cb[1]) {
            _ = k.binds.swapRemove(i);
            break;
        };
        if (act.len > 0) k.binds.append(a, .{ .mods = cb[0], .sym = cb[1], .action = act }) catch {};
    }
}

test "shortcuts" {
    const t = std.testing;
    const e = combo("Meta+E").?;
    try t.expectEqual(logo, e[0]);
    try t.expectEqual(@as(u32, 'e'), e[1]);
    try t.expectEqual(@as(u32, c.XKB_KEY_Print), combo("shift+PrintScreen").?[1]);
    try t.expect(combo("Meta+Banana") == null);
    try t.expect(combo("Banana+E") == null);
    try t.expectEqual(@as(u32, 0), combo("Meta").?[1]);
    var k: Keys = .{ .arena = .init(gpa) };
    defer k.arena.deinit();
    add(&k, defaults, true);
    try t.expectEqual(@as(usize, 0), k.problems.items.len);
    try t.expectEqualStrings("files", k.find(logo, 'e').?);
    add(&k, "Meta+E = run foo\nMeta+D =", true);
    try t.expectEqualStrings("run foo", k.find(logo, 'e').?);
    try t.expect(k.find(logo, 'd') == null);
}
