//! Settings: plain text files in ~/.config/den-room, one `name = value` per
//! line. A line that makes no sense is skipped and reported, never fatal.
const std = @import("std");
const gpa = std.heap.c_allocator;

pub const max_desktops = 12;

pub const Night = enum { off, on, auto };
pub const Fill = enum { fill, fit, center, tile };
pub const Side = enum { bottom, top };
/// One button per program (with its name or not), or one per window.
/// In the order vendor/stb.c counts them.
pub const Format = enum { png, jpeg, bmp };
pub const Buttons = enum { icons, names, separate };
pub const Place = enum { center, right };
/// What a button or the lid does.
pub const Press = enum { nothing, @"screen-off", lock, sleep, hibernate, restart, @"shut-down", ask };
/// How the AI usage widget shows its numbers.
pub const Meters = enum { round, bars };
pub const Saver = enum { stars, lines, clock, logo };
pub const Look = enum { theme, light, dark };
pub const Align = enum { left, center };

/// Names map to the file by turning `_` into `.` once: `panel_size` is `panel.size`.
pub const Settings = struct {
    theme: []const u8 = "wolf",
    font: []const u8 = "",
    font_size: i32 = 13,
    icons: []const u8 = "",
    wallpaper: []const u8 = "",
    wallpaper_mode: Fill = .fill,
    panel_side: Side = .bottom,
    panel_size: i32 = 44,
    /// 0 for these two: they follow the panel's height.
    panel_icon_size: i32 = 0,
    tray_icon_size: i32 = 0,
    /// Between the icons by the clock.
    tray_icon_space: i32 = 8,
    battery_percent: bool = false,
    menu_icon_size: i32 = 24,
    menu_font_size: i32 = 13,
    panel_left: []const u8 = "menu desktops pins windows",
    panel_right: []const u8 = "network sound battery layout clock bell showdesktop",
    /// What waits behind the small arrow instead.
    panel_hidden: []const u8 = "tray clipboard",
    panel_buttons: Buttons = .icons,
    panel_align: Align = .left,
    /// Icons of single programs, apart from where "tray" is; between ";".
    tray_shown: []const u8 = "",
    tray_hidden: []const u8 = "",
    tray_off: []const u8 = "",
    panel_pins: []const u8 = "files terminal browser settings",
    desktop_icons: bool = true,
    desktop_icon_size: i32 = 40,
    desktop_label_size: i32 = 12,
    desktop_icon_space: i32 = 4,
    popup_size: i32 = 100,
    switcher_size: i32 = 100,
    desktop_widgets: []const u8 = "clock system cpu memory disk network",
    desktops: i32 = 6,
    clock_24h: bool = false,
    window_snap: bool = true,
    window_titlebar: i32 = 28,
    window_border: i32 = 1,
    /// 0: like all other text.
    window_title_size: i32 = 0,
    night_mode: Night = .off,
    night_warmth: i32 = 4000,
    night_from: []const u8 = "20:00",
    night_to: []const u8 = "07:00",
    keyboard_layout: []const u8 = "",
    keyboard_variant: []const u8 = "",
    keyboard_options: []const u8 = "",
    keyboard_rate: i32 = 30,
    keyboard_delay: i32 = 350,
    mouse_speed: f32 = 0,
    mouse_natural: bool = false,
    touchpad_tap: bool = true,
    touchpad_natural: bool = true,
    cursor_theme: []const u8 = "",
    cursor_size: i32 = 24,
    clipboard_history: bool = true,
    /// Speakers may go to 150%.
    sound_over_100: bool = false,
    /// Asks for name, folder and format after each screenshot.
    screenshot_ask: bool = true,
    /// Empty: Screenshots in the Pictures folder.
    screenshot_folder: []const u8 = "",
    screenshot_format: Format = .png,
    screen_off: i32 = 0,
    power_button_ac: Press = .ask,
    power_button_battery: Press = .ask,
    power_sleep_ac: Press = .sleep,
    power_sleep_battery: Press = .sleep,
    /// Plugged in, a shut laptop goes on working.
    power_lid_ac: Press = .@"screen-off",
    power_lid_battery: Press = .sleep,
    /// AI services that may be checked, each only with the user's yes.
    ai_claude: bool = false,
    ai_codex: bool = false,
    ai_copilot: bool = false,
    /// Minutes between checks.
    ai_every: i32 = 10,
    ai_style: Meters = .round,
    apps_files: []const u8 = "penthouse",
    apps_terminal: []const u8 = "",
    apps_browser: []const u8 = "",
    apps_tasks: []const u8 = "den-task-manager",
    apps_lock: []const u8 = "swaylock -f -c 1a2230",
    /// Behind the lock: a file, by its full name or as one in the settings
    /// folder. Without that file, or left empty, the lock screen is plain.
    apps_lock_picture: []const u8 = "/usr/share/den-room/wolf-tech.jpg",
    /// Where it stands. The lock itself is to the left of it.
    apps_lock_place: Place = .center,
    apps_xwayland: bool = true,
    /// Minutes without a key or the mouse; 0 for never.
    saver_after: i32 = 0,
    saver_style: Saver = .stars,
    lock_after: i32 = 0,
    lock_sleep: bool = false,
    /// Percent left when a message comes; 0 for none.
    battery_low: i32 = 15,
    /// How programs made for GNOME look: like the theme here, or always so.
    apps_look: Look = .theme,
    /// Bigger picture around the mouse, in percent.
    zoom_size: i32 = 200,
    /// Shift, Ctrl, Alt and the Windows key wait for the next key.
    keyboard_sticky: bool = false,
    /// For systems that do these in a way of their own; empty for the usual.
    system_restart: []const u8 = "",
    system_shut_down: []const u8 = "",
    system_sleep: []const u8 = "",
    system_hibernate: []const u8 = "",
    /// A command that speaks for the system's Wi-Fi, see README.
    system_wifi: []const u8 = "",
    /// The system's own window for networks.
    system_network: []const u8 = "",

    /// The full name of the picture behind the lock, if it is there.
    pub fn lockPicture(s: *const Settings, a: std.mem.Allocator) ?[]const u8 {
        const n = s.apps_lock_picture;
        if (n.len == 0) return null;
        const p = if (n[0] == '/') a.dupe(u8, n) catch return null else path(a, n);
        if (std.fs.cwd().statFile(p)) |t| if (t.kind == .file) return p else {} else |_| {}
        a.free(p);
        return null;
    }
};

const limits = .{
    .tray_icon_space = .{ 0, 40 },
    .font_size = .{ 9, 32 },
    .panel_size = .{ 32, 96 },
    .desktops = .{ 1, max_desktops },
    .desktop_icon_size = .{ 16, 192 },
    .desktop_icon_space = .{ 0, 100 },
    .popup_size = .{ 50, 300 },
    .switcher_size = .{ 50, 300 },
    .window_title_size = .{ 0, 40 },
    .desktop_label_size = .{ 7, 32 },
    .panel_icon_size = .{ 0, 90 },
    .tray_icon_size = .{ 0, 90 },
    .menu_icon_size = .{ 12, 96 },
    .menu_font_size = .{ 8, 32 },
    .window_border = .{ 0, 16 },
    .window_titlebar = .{ 18, 64 },
    .night_warmth = .{ 1800, 6500 },
    .keyboard_rate = .{ 1, 200 },
    .keyboard_delay = .{ 100, 3000 },
    .mouse_speed = .{ -1, 1 },
    .cursor_size = .{ 12, 128 },
    .screen_off = .{ 0, 1440 },
    .ai_every = .{ 5, 240 },
    .saver_after = .{ 0, 1440 },
    .lock_after = .{ 0, 1440 },
    .battery_low = .{ 0, 90 },
    .zoom_size = .{ 125, 1000 },
};

pub const Config = struct {
    arena: std.heap.ArenaAllocator,
    s: Settings = .{},
    /// `screen.NAME = ...` lines.
    screens: std.ArrayList([2][]const u8) = .empty,
    /// `start = command` lines. Empty unless the user adds some.
    start: std.ArrayList([]const u8) = .empty,
    problems: std.ArrayList([]const u8) = .empty,

    pub fn deinit(c: *Config) void {
        c.arena.deinit();
    }
};

pub fn keyName(comptime field: []const u8) []const u8 {
    comptime {
        var out: [field.len]u8 = field[0..field.len].*;
        for (&out) |*ch| if (ch.* == '_') {
            ch.* = '.';
            break;
        };
        const done = out;
        return &done;
    }
}

pub const Line = struct { key: []const u8, value: []const u8 };

/// Splits a `name = value` line; null for blanks and comments.
pub fn split(raw: []const u8) ?Line {
    const l = std.mem.trim(u8, raw, " \t\r");
    if (l.len == 0 or l[0] == '#') return null;
    const eq = std.mem.indexOfScalar(u8, l, '=') orelse return .{ .key = l, .value = "" };
    return .{ .key = std.mem.trim(u8, l[0..eq], " \t"), .value = std.mem.trim(u8, l[eq + 1 ..], " \t") };
}

fn yes(v: []const u8) ?bool {
    for ([_][]const u8{ "yes", "on", "true", "1" }) |w| if (std.ascii.eqlIgnoreCase(v, w)) return true;
    for ([_][]const u8{ "no", "off", "false", "0" }) |w| if (std.ascii.eqlIgnoreCase(v, w)) return false;
    return null;
}

fn apply(comptime name: []const u8, slot: anytype, v: []const u8) bool {
    const T = @TypeOf(slot.*);
    switch (T) {
        []const u8 => slot.* = v,
        bool => slot.* = yes(v) orelse return false,
        i32, f32 => {
            const n = if (T == i32) std.fmt.parseInt(i32, v, 10) catch return false else std.fmt.parseFloat(f32, v) catch return false;
            if (T == f32 and !std.math.isFinite(n)) return false;
            const lim = @field(limits, name);
            if (n < lim[0] or n > lim[1]) return false;
            slot.* = n;
        },
        else => slot.* = std.meta.stringToEnum(T, v) orelse return false,
    }
    return true;
}

pub fn parse(text: []const u8) Config {
    var c: Config = .{ .arena = .init(gpa) };
    add(&c, text, "room.conf", true);
    return c;
}
/// Lines of a further file; they win over what is there. Programs to start are
/// only taken from the user's own.
fn add(c: *Config, text: []const u8, file: []const u8, own: bool) void {
    const a = c.arena.allocator();
    var it = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (it.next()) |raw| {
        n += 1;
        const l = split(raw) orelse continue;
        const v = a.dupe(u8, l.value) catch continue;
        if (std.mem.startsWith(u8, l.key, "screen.") and !std.mem.eql(u8, l.key, "screen.off")) {
            c.screens.append(a, .{ a.dupe(u8, l.key[7..]) catch continue, v }) catch {};
            continue;
        }
        if (std.mem.eql(u8, l.key, "start")) {
            if (own and v.len > 0) c.start.append(a, v) catch {};
            continue;
        }
        const ok = found: {
            inline for (std.meta.fields(Settings)) |f| {
                if (std.mem.eql(u8, l.key, comptime keyName(f.name))) break :found apply(f.name, &@field(c.s, f.name), v);
            }
            break :found false;
        };
        if (!ok) c.problems.append(a, std.fmt.allocPrint(a, "{s} line {d}: \"{s}\" was skipped", .{ file, n, std.mem.trim(u8, raw, " \t\r") }) catch continue) catch {};
    }
}

/// Path of a file in the settings folder. Caller owns it.
pub fn path(a: std.mem.Allocator, name: []const u8) []const u8 {
    if (std.posix.getenv("DEN_ROOM_CONFIG")) |d| if (d.len > 0) return std.fs.path.join(a, &.{ d, name }) catch @panic("oom");
    if (std.posix.getenv("XDG_CONFIG_HOME")) |d| if (d.len > 0) return std.fs.path.join(a, &.{ d, "den-room", name }) catch @panic("oom");
    return std.fs.path.join(a, &.{ std.posix.getenv("HOME") orelse "/", ".config/den-room", name }) catch @panic("oom");
}

pub fn read(a: std.mem.Allocator, name: []const u8) ?[]u8 {
    const p = path(a, name);
    defer a.free(p);
    return std.fs.cwd().readFileAlloc(a, p, 1 << 20) catch null;
}

/// What the system Room is part of sets for everyone, and after it whoever
/// looks after this computer. Written like room.conf; neither has to exist.
const shared = [_][]const u8{ "/usr/share/den-room/defaults.conf", "/etc/den-room/room.conf" };

pub fn load() Config {
    var c: Config = .{ .arena = .init(gpa) };
    if (std.posix.getenv("DEN_ROOM_DEFAULTS")) |p| addFile(&c, p) else for (shared) |p| addFile(&c, p);
    if (safe_mode) return c;
    const t = read(gpa, "room.conf") orelse return c;
    defer gpa.free(t);
    add(&c, t, "room.conf", true);
    return c;
}
fn addFile(c: *Config, p: []const u8) void {
    const t = std.fs.cwd().readFileAlloc(gpa, p, 1 << 20) catch return;
    defer gpa.free(t);
    add(c, t, p, false);
}
/// Set by --safe: ignore the user's files, in case one of them is the trouble.
pub var safe_mode = false;

/// Writes a whole file so that a crash midway leaves the old one.
pub fn write(name: []const u8, data: []const u8) !void {
    const p = path(gpa, name);
    defer gpa.free(p);
    if (std.fs.path.dirname(p)) |d| try std.fs.cwd().makePath(d);
    var buf: [4096]u8 = undefined;
    // Follow a link, so settings kept elsewhere (dotfiles) stay there.
    var rb: [std.fs.max_path_bytes]u8 = undefined;
    const real = std.fs.cwd().realpath(p, &rb) catch p;
    var f = try std.fs.cwd().atomicFile(real, .{ .write_buffer = &buf });
    defer f.deinit();
    try f.file_writer.interface.writeAll(data);
    try f.finish();
}

/// Replaces `key` in a file's text, or adds it. Comments and order stay.
pub fn edited(a: std.mem.Allocator, text: []const u8, key: []const u8, value: ?[]const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var done = value == null;
    var it = std.mem.splitScalar(u8, std.mem.trimRight(u8, text, "\n"), '\n');
    while (it.next()) |raw| {
        if (split(raw)) |l| if (std.mem.eql(u8, l.key, key)) {
            if (value) |v| if (!done) try out.print(a, "{s} = {s}\n", .{ key, v });
            done = true;
            continue;
        };
        if (raw.len == 0 and it.peek() == null) continue;
        try out.print(a, "{s}\n", .{raw});
    }
    if (!done) try out.print(a, "{s} = {s}\n", .{ key, value.? });
    return out.toOwnedSlice(a);
}

/// A number for a setting, kept within what that setting can be. Anything
/// else comes back as it was.
pub fn within(b: []u8, key: []const u8, value: []const u8) []const u8 {
    inline for (std.meta.fields(Settings)) |f| if (f.type == i32 or f.type == f32) {
        if (std.mem.eql(u8, key, comptime keyName(f.name))) {
            const n = (if (f.type == i32) std.fmt.parseInt(i32, value, 10) else std.fmt.parseFloat(f32, value)) catch return value;
            const lim = @field(limits, f.name);
            return std.fmt.bufPrint(b, "{d}", .{std.math.clamp(n, lim[0], lim[1])}) catch value;
        }
    };
    return value;
}

pub fn set(file: []const u8, key: []const u8, value: ?[]const u8) !void {
    const old = read(gpa, file);
    defer if (old) |o| gpa.free(o);
    const new = try edited(gpa, old orelse "", key, value);
    defer gpa.free(new);
    try write(file, new);
}

/// Whether these inotify events are about files that hold settings, and not
/// ones the shell only keeps notes in.
pub fn touched(ev: []const u8) bool {
    return anyName(ev, struct {
        fn f(_: void, name: []const u8) bool {
            return std.mem.eql(u8, name, "room.conf") or std.mem.eql(u8, name, "shortcuts.conf") or std.mem.endsWith(u8, name, ".theme");
        }
    }.f, {});
}
/// Whether one of these events is about the file with this name.
pub fn named(ev: []const u8, file: []const u8) bool {
    return anyName(ev, struct {
        fn f(want: []const u8, name: []const u8) bool {
            return std.mem.eql(u8, name, want);
        }
    }.f, file);
}
fn anyName(ev: []const u8, comptime f: anytype, x: anytype) bool {
    const E = std.os.linux.inotify_event;
    var i: usize = 0;
    while (i + @sizeOf(E) <= ev.len) {
        const len = std.mem.readInt(u32, ev[i + 12 ..][0..4], .little);
        const name = std.mem.sliceTo(ev[i + @sizeOf(E) .. @min(ev.len, i + @sizeOf(E) + len)], 0);
        i += @sizeOf(E) + len;
        if (f(x, name)) return true;
    }
    return false;
}

/// Minutes since midnight from "20:30".
pub fn clock(v: []const u8) ?i32 {
    const col = std.mem.indexOfScalar(u8, v, ':') orelse return null;
    const h = std.fmt.parseInt(u8, v[0..col], 10) catch return null;
    const m = std.fmt.parseInt(u8, v[col + 1 ..], 10) catch return null;
    if (h > 23 or m > 59) return null;
    return @as(i32, h) * 60 + m;
}

test "good lines are used and bad ones are reported" {
    const t = std.testing;
    var c = parse("# hi\npanel.size = 50\ndesktops = 99\nnight.mode = auto\nnonsense\nscreen.HDMI-A-1 = scale 2\nscreen.off = 5\nstart = foo --bar\n");
    defer c.deinit();
    try t.expectEqual(@as(i32, 50), c.s.panel_size);
    try t.expectEqual(@as(i32, 6), c.s.desktops);
    try t.expectEqual(Night.auto, c.s.night_mode);
    try t.expectEqual(@as(i32, 5), c.s.screen_off);
    try t.expectEqual(@as(usize, 2), c.problems.items.len);
    try t.expectEqualStrings("HDMI-A-1", c.screens.items[0][0]);
    try t.expectEqualStrings("foo --bar", c.start.items[0]);
}
test "the user's lines win over the system's" {
    const t = std.testing;
    var c: Config = .{ .arena = .init(gpa) };
    defer c.deinit();
    add(&c, "apps.terminal = theirs\napps.files = theirs\nstart = never\nbad\n", "/x", false);
    add(&c, "apps.files = mine\nstart = mine\n", "room.conf", true);
    try t.expectEqualStrings("theirs", c.s.apps_terminal);
    try t.expectEqualStrings("mine", c.s.apps_files);
    try t.expectEqual(@as(usize, 1), c.start.items.len);
    try t.expectEqualStrings("/x line 4: \"bad\" was skipped", c.problems.items[0]);
}
test "folder commands fit where they are built" {
    var b: [1024]u8 = undefined;
    for ([_][]const u8{ "", "zfiles", "/usr/bin/a-rather-long-file-manager-name --new-window" }) |x| {
        const r = filesCommand(&b, x, "\"$HOME\"");
        try std.testing.expect(std.mem.startsWith(u8, r, "d="));
    }
}
test "numbers stay within their limits" {
    var b: [32]u8 = undefined;
    try std.testing.expectEqualStrings("0", within(&b, "tray.icon_space", "-2"));
    try std.testing.expectEqualStrings("96", within(&b, "panel.size", "98"));
    try std.testing.expectEqualStrings("0.4", within(&b, "mouse.speed", "0.4"));
    try std.testing.expectEqualStrings("Inter", within(&b, "font", "Inter"));
    try std.testing.expectEqualStrings("x", within(&b, "font.size", "x"));
}
test "changing one setting keeps the rest of the file" {
    const t = std.testing;
    const r = try edited(t.allocator, "# mine\nfont.size = 12\n\ntheme = x\n", "font.size", "16");
    defer t.allocator.free(r);
    try t.expectEqualStrings("# mine\nfont.size = 16\n\ntheme = x\n", r);
    const n = try edited(t.allocator, "", "theme", "wolf");
    defer t.allocator.free(n);
    try t.expectEqualStrings("theme = wolf\n", n);
}
test "every setting has a file name and sane default" {
    var c = parse("");
    defer c.deinit();
    inline for (std.meta.fields(Settings)) |f| try std.testing.expect((comptime keyName(f.name)).len == f.name.len);
    try std.testing.expectEqual(@as(?i32, 20 * 60), clock(c.s.night_from));
}

/// The first terminal that is installed, with the word some of them want in
/// front of a command.
const terminals = "foot konsole kitty alacritty gnome-terminal ptyxis xfce4-terminal x-terminal-emulator xterm";
const none_there = "gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications --method org.freedesktop.Notifications.Notify 'Den Penthouse Room' 'uint32 0' 'utilities-terminal' 'No terminal is installed' 'Install one, such as foot or konsole. It can be chosen in Settings, Default programs.' '@as []' '@a{sv} {}' 'int32 0' >/dev/null";
pub const any_terminal = "for t in " ++ terminals ++ "; do command -v $t >/dev/null && exec $t; done; " ++ none_there;
/// Runs a command in the terminal the user chose, or in the first one.
pub fn inTerminal(b: []u8, own: []const u8, cmd: []const u8) []const u8 {
    if (own.len > 0) return std.fmt.bufPrint(b, "exec {s} -e {s}", .{ own, cmd }) catch cmd;
    return std.fmt.bufPrint(b, "for t in $TERMINAL {s}; do command -v $t >/dev/null || continue; case $t in gnome-terminal|ptyxis) exec $t -- {s};; *) exec $t -e {s};; esac; done; {s}", .{ terminals, cmd, cmd, none_there }) catch cmd;
}
/// Opens a folder, given as the shell reads it. Without the program chosen
/// for that another file manager does it, and without any the user is told.
/// Not xdg-open: with no file manager it hands folders to the browser.
pub fn filesCommand(b: []u8, cmd: []const u8, dir: []const u8) []const u8 {
    const name = cmd[0 .. std.mem.indexOfScalar(u8, cmd, ' ') orelse cmd.len];
    return std.fmt.bufPrint(b,
        \\d={2s}
        \\case {0s} in zfiles|*/zfiles) [ "$d" != trash: ] || d="${{XDG_DATA_HOME:-$HOME/.local/share}}/Trash/files";; esac
        \\command -v {0s} >/dev/null && exec {1s} "$d"
        \\[ "$d" = trash: ] && d=trash:///
        \\for f in nautilus dolphin thunar nemo pcmanfm-qt pcmanfm caja; do command -v $f >/dev/null && exec $f "$d"; done
        \\exec gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications --method org.freedesktop.Notifications.Notify 'Den Penthouse Room' 'uint32 0' 'system-file-manager' 'No file manager is installed' 'Den Penthouse is made for this desktop: github.com/Wolf-G88/Den-Penthouse. Any other one works too, and can be chosen in Settings, Default programs.' '@as []' '@a{{sv}} {{}}' 'int32 0'
    , .{ if (name.len > 0) name else "penthouse", if (cmd.len > 0) cmd else "penthouse", dir }) catch cmd;
}
