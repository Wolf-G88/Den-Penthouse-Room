//! Colours. A theme is a plain text file that can only name colours, so a
//! theme from a stranger can't run anything. It is checked before use.
const std = @import("std");
const conf = @import("conf.zig");
const gpa = std.heap.c_allocator;

pub const Theme = struct {
    // The scene behind everything when no wallpaper is chosen, top to bottom.
    scene_top: u32 = 0x0a1122,
    scene_middle: u32 = 0x123f86,
    scene_bottom: u32 = 0x14171d,
    scene_line: u32 = 0xc11a35,
    panel: u32 = 0x0d1118,
    panel_text: u32 = 0xeaf3fb,
    surface: u32 = 0x11161e,
    raised: u32 = 0x232b37,
    text: u32 = 0xf0f5fa,
    dim: u32 = 0x9fb0c4,
    line: u32 = 0x2b62a8,
    accent: u32 = 0x4dbaf7,
    accent_deep: u32 = 0x1b5fc2,
    accent_text: u32 = 0xffffff,
    alert: u32 = 0xb0162f,
    alert_shine: u32 = 0xff4660,
    title: u32 = 0x123a7a,
    title_end: u32 = 0x14181f,
    title_text: u32 = 0xffffff,
    title_idle: u32 = 0x1d222b,
    title_idle_text: u32 = 0x9fb0c4,
};

pub const Named = struct { name: []const u8, about: []const u8, text: []const u8 };
pub const built_in = [_]Named{
    .{ .name = "wolf", .about = "Sky blue, deep blue, crimson, charcoal", .text = "" },
    .{ .name = "charcoal", .about = "Quiet greys with a sky blue accent", .text =
    \\panel = #23272f
    \\surface = #2b3039
    \\raised = #3a414d
    \\line = #4a5361
    \\title.end = #2b3039
    \\title.idle = #2b3039
    \\scene.top = #3d444f
    \\scene.middle = #2a2f38
    \\scene.bottom = #181b20
    \\scene.line = #5bb8f0
    \\title = #3a414d
    \\accent.deep = #3b6ea5
    },
    .{ .name = "daylight", .about = "Light, for bright rooms", .text =
    \\scene.top = #bfe3fa
    \\scene.middle = #5bb8f0
    \\scene.bottom = #1d5fbf
    \\panel = #eef3f8
    \\panel.text = #1b2430
    \\surface = #f7fafc
    \\raised = #dde6ef
    \\text = #1b2430
    \\dim = #566273
    \\line = #b9c6d4
    \\accent = #1d6fc4
    \\accent.deep = #1d5fbf
    \\title = #1d5fbf
    \\title.end = #3f86d6
    \\title.idle = #dde6ef
    \\title.idle_text = #566273
    },
};

/// Text that must stay readable on what it is drawn on.
const pairs = .{
    .{ "text", "surface", 4.5 },         .{ "text", "raised", 4.0 },
    .{ "panel_text", "panel", 4.5 },     .{ "dim", "surface", 3.0 },
    .{ "accent_text", "accent_deep", 3.5 }, .{ "title_text", "title", 4.0 },
    .{ "title_text", "title_end", 3.0 }, .{ "title_idle_text", "title_idle", 3.0 },
    .{ "accent_text", "alert", 3.5 },
};

pub fn color(v: []const u8) ?u32 {
    if (v.len != 7 or v[0] != '#') return null;
    return std.fmt.parseInt(u24, v[1..], 16) catch null;
}

fn light(col: u32) f32 {
    var l: f32 = 0;
    for ([_]u5{ 16, 8, 0 }, [_]f32{ 0.2126, 0.7152, 0.0722 }) |sh, w| {
        const v = @as(f32, @floatFromInt((col >> sh) & 255)) / 255;
        l += w * (if (v <= 0.04045) v / 12.92 else std.math.pow(f32, (v + 0.055) / 1.055, 2.4));
    }
    return l;
}
pub fn contrast(a: u32, b: u32) f32 {
    const x = light(a);
    const y = light(b);
    return (@max(x, y) + 0.05) / (@min(x, y) + 0.05);
}

/// Reads a theme. `why` gets a sentence when it is refused.
pub fn parse(text: []const u8, why: *std.ArrayList(u8)) ?Theme {
    var t: Theme = .{};
    var it = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    outer: while (it.next()) |raw| {
        n += 1;
        const l = conf.split(raw) orelse continue;
        if (std.mem.eql(u8, l.key, "about") or std.mem.eql(u8, l.key, "author")) continue;
        inline for (std.meta.fields(Theme)) |f| if (std.mem.eql(u8, l.key, comptime conf.keyName(f.name))) {
            @field(t, f.name) = color(l.value) orelse {
                why.print(gpa, "line {d}: \"{s}\" is not a colour like #5bb8f0", .{ n, l.value }) catch {};
                return null;
            };
            continue :outer;
        };
        why.print(gpa, "line {d}: there is no colour called \"{s}\"", .{ n, l.key }) catch {};
        return null;
    }
    inline for (pairs) |p| {
        const r = contrast(@field(t, p[0]), @field(t, p[1]));
        if (r < p[2]) {
            why.print(gpa, "\"{s}\" is too close to \"{s}\" to read (contrast {d:.1}, needs {d:.1})", .{ comptime conf.keyName(p[0]), comptime conf.keyName(p[1]), r, @as(f32, p[2]) }) catch {};
            return null;
        }
    }
    return t;
}

pub fn goodName(name: []const u8) bool {
    if (name.len == 0 or name.len > 64 or name[0] == '.') return false;
    for (name) |ch| if (ch == '/' or ch < 32) return false;
    return true;
}

/// The named theme, or the default with the reason in `why`.
pub fn load(name: []const u8, why: *std.ArrayList(u8)) Theme {
    if (!conf.safe_mode and goodName(name)) {
        var nb: [100]u8 = undefined;
        const file = std.fmt.bufPrint(&nb, "themes/{s}.theme", .{name}) catch unreachable;
        if (conf.read(gpa, file)) |t| {
            defer gpa.free(t);
            var y: std.ArrayList(u8) = .empty;
            defer y.deinit(gpa);
            if (parse(t, &y)) |ok| return ok;
            why.print(gpa, "Theme \"{s}\" was not used. In {s}.theme, {s}.", .{ name, name, y.items }) catch {};
            return .{};
        }
    }
    for (built_in) |b| if (std.mem.eql(u8, b.name, name)) return parse(b.text, why) orelse .{};
    why.print(gpa, "There is no theme called \"{s}\".", .{name}) catch {};
    return .{};
}

test "built-in themes pass their own check" {
    for (built_in) |b| {
        var why: std.ArrayList(u8) = .empty;
        defer why.deinit(gpa);
        if (parse(b.text, &why) == null) {
            std.debug.print("{s}: {s}\n", .{ b.name, why.items });
            return error.BadTheme;
        }
    }
}
test "unreadable, unknown and broken themes are refused" {
    for ([_][]const u8{ "text = #303030", "exec = rm", "panel = red", "panel = #12345" }) |bad| {
        var why: std.ArrayList(u8) = .empty;
        defer why.deinit(gpa);
        try std.testing.expect(parse(bad, &why) == null);
        try std.testing.expect(why.items.len > 0);
    }
}
