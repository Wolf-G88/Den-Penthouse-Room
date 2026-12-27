//! Pages and parts of the settings window that look things up on this
//! computer: keyboard layouts, installed programs, what starts at login.
const std = @import("std");
const look = @import("look.zig");
const room = @import("room.zig");
const run = @import("run.zig");
const apps = @import("apps.zig");
const desk = @import("desk.zig");
const main = @import("main.zig");
const notify = @import("notify.zig");
const set = @import("set.zig");
const common = @import("common");
const conf = common.conf;
const gpa = std.heap.c_allocator;
const CX = set.CX;
const X = set.X;
const eql = std.mem.eql;
var keepers: std.heap.ArenaAllocator = .init(gpa);

/// What the start menu finds besides programs: a name, more words for it,
/// and the page it is on.
pub const Found = struct { name: []const u8, words: []const u8, page: []const u8 };
pub const findable = [_]Found{
    .{ .name = "Wallpaper", .words = "background picture desktop image", .page = "look" },
    .{ .name = "Theme and colors", .words = "colours dark light skin appearance look style", .page = "look" },
    .{ .name = "Your own colors", .words = "colours theme mine", .page = "colours" },
    .{ .name = "Text and icon sizes", .words = "bigger smaller font zoom", .page = "sizes" },
    .{ .name = "Display and scaling", .words = "screens monitor resolution refresh rate hz turn rotate mirror duplicate extend projector vrr", .page = "screens" },
    .{ .name = "Night light", .words = "blue light warm colors evening", .page = "screens" },
    .{ .name = "Fonts, icons and mouse pointer", .words = "cursor typeface", .page = "fonts" },
    .{ .name = "Desktops, icons and widgets", .words = "virtual workspaces clock screenshots", .page = "desktop" },
    .{ .name = "Panel", .words = "taskbar tray start menu pinned clock", .page = "panel" },
    .{ .name = "Keyboard layout and language", .words = "input typing repeat", .page = "input" },
    .{ .name = "Mouse and touchpad", .words = "pointer speed scrolling tap", .page = "input" },
    .{ .name = "Shortcuts", .words = "hotkeys keys keyboard", .page = "shortcuts" },
    .{ .name = "Default programs", .words = "apps browser mail music video pictures pdf open with terminal file manager", .page = "defaults" },
    .{ .name = "Startup programs", .words = "apps autostart login start boot", .page = "startup" },
    .{ .name = "Power and sleep", .words = "lid button battery hibernate suspend energy", .page = "power" },
    .{ .name = "Screensaver and lock", .words = "screen saver idle automatic password", .page = "power" },
    .{ .name = "Login", .words = "password sign in automatic", .page = "login" },
    .{ .name = "Accessibility", .words = "magnifier zoom sticky keys screen reader orca big text ease of access", .page = "access" },
    .{ .name = "AI usage", .words = "claude codex limits meters", .page = "ai" },
    .{ .name = "Remote control", .words = "vr headset parabellum share screen single windows permission allowed", .page = "remote" },
    .{ .name = "About this computer", .words = "version system information", .page = "about" },
};
pub fn score(f: *const Found, q: []const u8) u32 {
    if (q.len < 2) return 0;
    const has = std.ascii.indexOfIgnoreCase;
    if (has(f.name, q)) |i| return if (i == 0) 3500 else if (f.name[i - 1] == ' ') 2500 else 0;
    if (has(f.words, q)) |i| return if (i == 0 or f.words[i - 1] == ' ') 900 else 0;
    return 0;
}

/// What is being looked for in a box, kept once it is no longer typed in.
var sought: [3][]const u8 = @splat("");
const seekers = [_][]const u8{ "?layout", "?program", "?start" };
fn seek(comptime n: usize, label: []const u8, hint: []const u8) []const u8 {
    set.field(label, seekers[n], sought[n], hint, keepSought);
    return set.A().dupe(u8, std.mem.trim(u8, set.typing(seekers[n]) orelse sought[n], " ")) catch "";
}
fn keepSought(k: []const u8, v: []const u8) void {
    for (seekers, &sought) |s, *o| if (eql(u8, s, k)) {
        if (o.len > 0) gpa.free(o.*);
        o.* = if (v.len > 0) gpa.dupe(u8, v) catch "" else "";
    };
}
fn row(name: []const u8, dim: []const u8, what: []const u8, lit: bool, f: *const fn (usize) void, arg: usize) void {
    const P = set.P;
    const y = set.Y;
    if (set.seen(34)) {
        const r = P.cv.push(P.r(.{ .x = X, .y = y, .w = set.R() - X - 112, .h = 34 }));
        defer P.cv.clip = r;
        const w = P.text(.{ .x = X, .y = y, .w = set.R() - X - 114, .h = 34 }, name, look.font(), look.th.text, .{});
        if (dim.len > 0) _ = P.text(.{ .x = X + w + 14, .y = y, .w = @max(1, set.R() - X - 130 - w), .h = 34 }, dim, look.font() - 1, look.th.dim, .{});
    }
    set.button(.{ .x = set.R() - 100, .y = y + 2, .w = 100, .h = 30 }, what, lit, .{ .call = .{ .f = f, .arg = arg } });
    set.Y += 38;
}

// Keyboard

const Layout = struct { code: []const u8, variant: []const u8, name: []const u8 };
var known: ?[]const Layout = null;
fn layouts() []const Layout {
    if (known) |k| return k;
    const a = keepers.allocator();
    known = &.{};
    const t = std.fs.cwd().readFileAlloc(a, "/usr/share/X11/xkb/rules/evdev.lst", 4 << 20) catch return known.?;
    known = parseLayouts(a, t);
    return known.?;
}
fn parseLayouts(a: std.mem.Allocator, t: []const u8) []const Layout {
    var o: std.ArrayList(Layout) = .empty;
    var part: enum { other, layout, variant } = .other;
    var it = std.mem.splitScalar(u8, t, '\n');
    while (it.next()) |raw| {
        const l = std.mem.trim(u8, raw, " \t\r");
        if (l.len == 0) continue;
        if (l[0] == '!') {
            part = if (eql(u8, l, "! layout")) .layout else if (eql(u8, l, "! variant")) .variant else .other;
            continue;
        }
        const e = std.mem.indexOfAny(u8, l, " \t") orelse continue;
        const rest = std.mem.trim(u8, l[e..], " \t");
        switch (part) {
            .other => {},
            .layout => if (!eql(u8, l[0..e], "custom")) o.append(a, .{ .code = l[0..e], .variant = "", .name = rest }) catch break,
            .variant => if (std.mem.indexOf(u8, rest, ": ")) |i| {
                o.append(a, .{ .code = rest[0..i], .variant = l[0..e], .name = rest[i + 2 ..] }) catch break;
            },
        }
    }
    return o.items;
}
test parseLayouts {
    var ar = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer ar.deinit();
    const l = parseLayouts(ar.allocator(), "! model\n  pc105  Generic\n\n! layout\n  us              English (US)\n  de              German\n! variant\n  neo             de: German (Neo 2)\n! option\n  grp  Switching\n");
    try std.testing.expectEqual(@as(usize, 3), l.len);
    try std.testing.expectEqualStrings("German (Neo 2)", l[2].name);
    try std.testing.expectEqualStrings("de", l[2].code);
}
const Pair = [2][]const u8;
/// The layouts in use, each with its variant.
fn inUse(a: std.mem.Allocator) []Pair {
    var o: std.ArrayList(Pair) = .empty;
    const s = &look.cfg.s;
    var v = std.mem.splitScalar(u8, s.keyboard_variant, ',');
    var it = std.mem.splitScalar(u8, if (s.keyboard_layout.len > 0) s.keyboard_layout else "us", ',');
    while (it.next()) |l| o.append(a, .{ std.mem.trim(u8, l, " "), std.mem.trim(u8, v.next() orelse "", " ") }) catch break;
    return o.items;
}
fn writeLayouts(l: []const Pair) void {
    const a = set.A();
    var c: std.ArrayList(u8) = .empty;
    var v: std.ArrayList(u8) = .empty;
    var any = false;
    for (l, 0..) |p, i| {
        c.print(a, "{s}{s}", .{ if (i > 0) "," else "", p[0] }) catch return;
        v.print(a, "{s}{s}", .{ if (i > 0) "," else "", p[1] }) catch return;
        any = any or p[1].len > 0;
    }
    main.save("keyboard.variant", if (any) v.items else "");
    main.save("keyboard.layout", c.items);
}
fn addLayout(i: usize) void {
    const l = layouts();
    if (i >= l.len) return;
    const a = set.A();
    const now = inUse(a);
    for (now) |p| if (eql(u8, p[0], l[i].code) and eql(u8, p[1], l[i].variant)) return set.say("{s} is already there.", .{l[i].name});
    // More than four can't be told apart by the keyboard.
    if (now.len >= 4) return set.say("Four layouts are the most. Remove one first.", .{});
    var o: std.ArrayList(Pair) = .empty;
    o.appendSlice(a, now) catch return;
    o.append(a, .{ l[i].code, l[i].variant }) catch return;
    writeLayouts(o.items);
    keepSought(seekers[0], "");
}
fn dropLayout(i: usize) void {
    var o: std.ArrayList(Pair) = .empty;
    const now = inUse(set.A());
    if (now.len < 2) return;
    for (now, 0..) |p, k| if (k != i) o.append(set.A(), p) catch return;
    writeLayouts(o.items);
}
fn firstLayout(i: usize) void {
    const now = inUse(set.A());
    if (i >= now.len) return;
    const p = now[i];
    std.mem.copyBackwards(Pair, now[1 .. i + 1], now[0..i]);
    now[0] = p;
    writeLayouts(now);
}
pub fn keyboard() void {
    const s = &look.cfg.s;
    set.heading("Keyboard layout");
    const now = inUse(set.A());
    for (now, 0..) |p, i| {
        const name = for (layouts()) |l| {
            if (eql(u8, l.code, p[0]) and eql(u8, l.variant, p[1])) break l.name;
        } else p[0];
        if (i > 0) set.button(.{ .x = set.R() - 210, .y = set.Y + 2, .w = 100, .h = 30 }, "Make first", false, .{ .call = .{ .f = firstLayout, .arg = i } });
        if (now.len > 1) row(name, if (i == 0) "used first" else "", "Remove", false, dropLayout, i) else {
            if (set.seen(34)) _ = set.P.text(.{ .x = X, .y = set.Y, .w = set.R() - X, .h = 34 }, name, look.font(), look.th.text, .{});
            set.Y += 38;
        }
    }
    const q = seek(0, "Add a layout", "Type a language or country");
    if (q.len > 1) {
        var n: usize = 0;
        for ([_]bool{ true, false }) |front| for (layouts(), 0..) |l, i| {
            const at = std.ascii.indexOfIgnoreCase(l.name, q);
            const code = eql(u8, l.code, q) and l.variant.len == 0;
            if ((at == null and !code) or front != (at == 0 or code)) continue;
            if (n < 10) row(l.name, "", "Add", false, addLayout, i);
            n += 1;
        };
        if (n == 0) set.note("No layout with that name.") else if (n > 10) set.note(set.print("And {d} more. Type more of the name.", .{n - 10}));
    }
    if (now.len > 1) {
        set.note("Windows+Space changes to the next layout, and so does a click on the sign by the clock.");
        const sw = [_]set.Choice{ .{ "Only that", "" }, .{ "Alt+Shift too", "grp:alt_shift_toggle" }, .{ "Ctrl+Shift too", "grp:ctrl_shift_toggle" }, .{ "Caps Lock too", "grp:caps_toggle" } };
        set.choice("Changed by", "keyboard.options", s.keyboard_options, &sw);
    }
    set.field("Other options", "keyboard.options", s.keyboard_options, "None. For experts: names from xkeyboard-config", set.setField);
}

// Shortcuts

const Word = struct { []const u8, []const u8 };
const words = [_]Word{
    .{ "menu", "Start menu" },                     .{ "files", "File manager" },
    .{ "terminal", "Terminal" },                   .{ "settings", "Settings" },
    .{ "tasks", "Task manager" },                  .{ "clipboard", "Copied text" },
    .{ "screenshot", "Screenshot of everything" }, .{ "screenshot area", "Screenshot of a part" },
    .{ "screenshot window", "Screenshot of the window" },
    .{ "close", "Close the window" },              .{ "minimize", "Minimize the window" },
    .{ "maximize", "Maximize the window" },        .{ "fullscreen", "Whole screen" },
    .{ "snap left", "Window to the left half" },   .{ "snap right", "Window to the right half" },
    .{ "snap up", "Window up" },                   .{ "snap down", "Window down" },
    .{ "overview", "All windows and desktops" },   .{ "show-desktop", "Show the desktop" },
    .{ "switch", "Next window" },                  .{ "switch-back", "Previous window" },
    .{ "desktop next", "Next desktop" },           .{ "desktop previous", "Previous desktop" },
    .{ "send next", "Window to the next desktop" }, .{ "send previous", "Window to the previous desktop" },
    .{ "lock", "Lock" },                           .{ "power", "Power window" },
    .{ "logout", "Log out" },                      .{ "restart", "Restart" },
    .{ "shut-down", "Shut down" },                 .{ "screens-off", "Screens off" },
    .{ "saver", "Screensaver" },                   .{ "night", "Night light" },
    .{ "layout next", "Next keyboard layout" },    .{ "magnify", "Magnifier" },
    .{ "magnify in", "Magnify more" },             .{ "magnify out", "Magnify less" },
    .{ "sticky", "Sticky keys" },
    .{ "volume up", "Louder" },                    .{ "volume down", "Quieter" },
    .{ "volume mute", "Sound off" },               .{ "microphone mute", "Microphone off" },
    .{ "brightness up", "Brighter" },              .{ "brightness down", "Darker" },
    .{ "media play", "Play or pause" },            .{ "media next", "Next song" },
    .{ "media previous", "Previous song" },        .{ "restart-shell", "Restart the shell" },
    .{ "reload", "Read the settings again" },
};
/// An action in everyday words.
pub fn inWords(what: []const u8) []const u8 {
    for (words) |w| if (eql(u8, w[0], what)) return w[1];
    const starts = std.mem.startsWith;
    if (starts(u8, what, "desktop ")) return set.print("Go to desktop {s}", .{what[8..]});
    if (starts(u8, what, "send ")) return set.print("Window to desktop {s}", .{what[5..]});
    if (starts(u8, what, "run ")) return set.print("Start {s}", .{nameOf(what[4..])});
    return what;
}
pub fn keysInWords(k: []const u8) []const u8 {
    const a = set.A();
    var o: []const u8 = k;
    for ([_][2][]const u8{ .{ "Meta", "Windows" }, .{ "XF86Audio", "" }, .{ "XF86Mon", "" }, .{ "XF86", "" } }) |r| o = std.mem.replaceOwned(u8, a, o, r[0], r[1]) catch return k;
    return o;
}
/// A program by its command, or the command when nothing here has it.
fn nameOf(cmd: []const u8) []const u8 {
    apps.load();
    for (apps.list.items) |x| if (eql(u8, x.exec, cmd)) return x.name;
    return cmd;
}
var step: enum { none, wait, got } = .none;
var got_keys: []const u8 = "";
/// The keys whose action moves to the ones being pressed.
var moving: []const u8 = "";
pub fn askKeys(_: usize) void {
    moving = "";
    step = .wait;
    room.send("do catch-keys", .{});
}
pub fn changeKeys(i: usize) void {
    const l = set.allShortcuts();
    if (i >= l.len) return;
    askKeys(0);
    moving = gpa.dupe(u8, l[i][0]) catch "";
}
pub fn turnOff(i: usize) void {
    const l = set.allShortcuts();
    if (i < l.len) set.setShortcut(l[i][0], "");
}
fn never(_: usize) void {
    if (step == .wait) room.send("do catch-keys off", .{});
    step = .none;
}
/// The window manager tells which keys were pressed; nothing for Escape.
pub fn caught(t: []const u8) void {
    if (step != .wait) return;
    step = .none;
    const k = std.mem.trim(u8, t, " ");
    defer set.redraw();
    if (k.len == 0) return;
    got_keys = gpa.dupe(u8, k) catch return;
    if (moving.len == 0) {
        step = .got;
        return;
    }
    if (std.ascii.eqlIgnoreCase(moving, k)) return;
    const l = set.allShortcuts();
    const had = actionOf(l, k);
    const what = set.A().dupe(u8, actionOf(l, moving)) catch return;
    if (what.len == 0) return;
    set.setShortcut(k, what);
    set.setShortcut(moving, "");
    if (had.len > 0) set.say("{s} used to be: {s}.", .{ keysInWords(k), inWords(had) });
}
fn actionOf(l: []const [2][]const u8, k: []const u8) []const u8 {
    for (l) |x| if (std.ascii.eqlIgnoreCase(x[0], k)) return x[1];
    return "";
}
fn doWord(i: usize) void {
    done(words[i][0]);
}
fn doApp(i: usize) void {
    if (i < apps.list.items.len) done(set.print("run {s}", .{command(&apps.list.items[i])}));
}
fn command(x: *const apps.App) []const u8 {
    return if (x.term) set.print("${{TERMINAL:-x-terminal-emulator}} -e {s}", .{x.exec}) else x.exec;
}
fn doTyped(_: []const u8, v: []const u8) void {
    if (v.len > 0) done(set.print("run {s}", .{v}));
}
fn done(what: []const u8) void {
    if (step != .got) return;
    step = .none;
    set.setShortcut(got_keys, what);
    set.say("{s}: {s}", .{ keysInWords(got_keys), inWords(what) });
}
pub fn shortcuts() void {
    set.heading("Shortcuts");
    switch (step) {
        .none => {
            set.button(.{ .x = X, .y = set.Y, .w = 200, .h = 34 }, "Add a shortcut", true, .{ .call = .{ .f = askKeys, .arg = 0 } });
            set.Y += 46;
        },
        .wait => {
            if (set.seen(34)) _ = set.P.text(.{ .x = X, .y = set.Y, .w = set.R() - X - 110, .h = 34 }, if (moving.len > 0) set.print("Press the new keys for: {s}", .{inWords(actionOf(set.allShortcuts(), moving))}) else "Press the keys now, all together", look.font() + 1, look.th.alert_shine, .{ .bold = true });
            set.button(.{ .x = set.R() - 100, .y = set.Y, .w = 100, .h = 34 }, "Cancel", false, .{ .call = .{ .f = never, .arg = 0 } });
            set.Y += 40;
            set.note("Escape cancels.");
        },
        .got => {
            if (set.seen(34)) _ = set.P.text(.{ .x = X, .y = set.Y, .w = set.R() - X - 110, .h = 34 }, set.print("What should {s} do?", .{keysInWords(got_keys)}), look.font() + 1, look.th.text, .{ .bold = true });
            set.button(.{ .x = set.R() - 100, .y = set.Y, .w = 100, .h = 34 }, "Cancel", false, .{ .call = .{ .f = never, .arg = 0 } });
            set.Y += 42;
            const had = actionOf(set.allShortcuts(), got_keys);
            if (had.len > 0) set.note(set.print("At the moment: {s}. What you choose here takes its place.", .{inWords(had)}));
            const q = seek(1, "Start a program", "Type its name");
            matches(q, "Use it", doApp);
            set.field("Or a command", "?command", "", "Type it and press Enter", doTyped);
            set.label("Or this");
            var x: i32 = CX;
            for (words, 0..) |w, i| set.chip(&x, CX, w[1], false, .{ .call = .{ .f = doWord, .arg = i } });
            set.Y += 50;
        },
    }
}
/// Installed programs by name, each with a button.
fn matches(q: []const u8, what: []const u8, f: *const fn (usize) void) void {
    if (q.len == 0) return;
    apps.load();
    var top: [8]struct { i: usize, s: u32 } = undefined;
    var n: usize = 0;
    for (apps.list.items, 0..) |*x, i| {
        const s = apps.score(x, q);
        if (s == 0) continue;
        var k = @min(n, top.len);
        while (k > 0 and top[k - 1].s < s) : (k -= 1) if (k < top.len) {
            top[k] = top[k - 1];
        };
        if (k < top.len) top[k] = .{ .i = i, .s = s };
        n += 1;
    }
    for (top[0..@min(n, top.len)]) |t| row(apps.list.items[t.i].name, apps.list.items[t.i].generic, what, false, f, t.i);
    if (n == 0) set.note("No installed program with that name.");
}

// Default programs

const Kind = struct { name: []const u8, types: []const u8 };
const kinds = [_]Kind{
    .{ .name = "Web browser", .types = "x-scheme-handler/https x-scheme-handler/http text/html application/xhtml+xml" },
    .{ .name = "Mail", .types = "x-scheme-handler/mailto message/rfc822" },
    .{ .name = "Music", .types = "audio/mpeg audio/flac audio/ogg audio/x-vorbis+ogg audio/x-opus+ogg audio/mp4 audio/aac audio/x-wav audio/x-ms-wma audio/x-m4a" },
    .{ .name = "Videos", .types = "video/mp4 video/x-matroska video/webm video/quicktime video/x-msvideo video/vnd.avi video/mpeg video/ogg video/x-ms-wmv video/x-flv" },
    .{ .name = "Pictures", .types = "image/png image/jpeg image/gif image/webp image/bmp image/tiff image/avif image/heif image/jxl" },
    .{ .name = "PDF files", .types = "application/pdf" },
    .{ .name = "Text files", .types = "text/plain text/markdown text/x-log" },
    .{ .name = "Packed files", .types = "application/zip application/x-tar application/x-compressed-tar application/x-xz-compressed-tar application/x-bzip-compressed-tar application/x-7z-compressed application/vnd.rar application/gzip" },
};
const cand = struct { kind: usize, id: []const u8, name: []const u8, on: bool };
var cands: std.ArrayList(cand) = .empty;
var asked = false;
pub fn readDefaults() void {
    asked = true;
    var cmd: std.ArrayList(u8) = .empty;
    defer cmd.deinit(gpa);
    cmd.appendSlice(gpa,
        \\one() {
        \\ echo "K $1"
        \\ echo "D $(xdg-mime query default "$2" 2>/dev/null)"
        \\ (IFS=:; for i in ${XDG_DATA_HOME:-$HOME/.local/share} ${XDG_DATA_DIRS:-/usr/local/share:/usr/share}; do
        \\  grep -RlsE --include='*.desktop' "^MimeType=(.*;)?$2(;|\$)" "$i/applications" | while read -r f; do f=${f#"$i/applications/"}; echo "C $f" | tr / -; done
        \\ done)
        \\}
        \\
    ) catch return;
    for (kinds, 0..) |k, i| cmd.print(gpa, "one {d} {s}\n", .{ i, k.types[0 .. std.mem.indexOfScalar(u8, k.types, ' ') orelse k.types.len] }) catch return;
    run.ask(cmd.items, "", 0, onDefaults);
}
fn onDefaults(t: []const u8, _: usize) void {
    const a = keepers.allocator();
    apps.load();
    cands.clearRetainingCapacity();
    var k: usize = 0;
    var def: []const u8 = "";
    var it = std.mem.tokenizeScalar(u8, t, '\n');
    outer: while (it.next()) |l| {
        if (l.len < 2) continue;
        const v = std.mem.trim(u8, l[2..], " ");
        if (l[0] == 'K') k = std.fmt.parseInt(usize, v, 10) catch 0;
        if (l[0] == 'D') def = v;
        if (l[0] == 'K' or v.len < 9 or !std.mem.endsWith(u8, v, ".desktop")) continue;
        const id = v[0 .. v.len - 8];
        for (cands.items) |x| if (x.kind == k and eql(u8, x.id, id)) continue :outer;
        for (apps.list.items) |x| if (eql(u8, x.id, id)) {
            cands.append(gpa, .{ .kind = k, .id = a.dupe(u8, id) catch return, .name = a.dupe(u8, x.name) catch return, .on = eql(u8, def, v) }) catch return;
            break;
        };
    }
    set.redraw();
}
/// Only for the kinds of file it says it can open, so that nothing ends up
/// with a program that shows an error.
fn choose(i: usize) void {
    if (i >= cands.items.len) return;
    const x = cands.items[i];
    var b: [2600]u8 = undefined;
    const cmd = std.fmt.bufPrint(&b,
        \\id={s}.desktop; l=
        \\for m in {s}; do
        \\ (IFS=:; for i in ${{XDG_DATA_HOME:-$HOME/.local/share}} ${{XDG_DATA_DIRS:-/usr/local/share:/usr/share}}; do
        \\  grep -RlsE --include='*.desktop' "^MimeType=(.*;)?$m(;|\$)" "$i/applications" | while read -r f; do echo "${{f#"$i/applications/"}}" | tr / -; done | grep -qxF "$id" && exit 0
        \\ done; exit 1) && l="$l $m"
        \\done
        \\mkdir -p "${{XDG_CONFIG_HOME:-$HOME/.config}}"
        \\[ -n "$l" ] && xdg-mime default "$id" $l && echo ok
    , .{ run.quote(set.A(), x.id), kinds[x.kind].types }) catch return;
    // The panel and Windows+B follow the system's choice again.
    if (x.kind == 0 and look.cfg.s.apps_browser.len > 0) main.save("apps.browser", "");
    run.ask(cmd, "", 0, onChosen);
}
fn onChosen(t: []const u8, _: usize) void {
    if (!std.mem.startsWith(u8, t, "ok")) set.say("The choice was not saved: the system's list of programs could not be written.", .{});
    readDefaults();
}
fn byCategory(label: []const u8, key: []const u8, cur: []const u8, cat: []const u8, usual: []const u8, usual_name: []const u8) void {
    apps.load();
    set.label(label);
    var x: i32 = CX;
    set.chip(&x, CX, usual_name, cur.len == 0 or eql(u8, cur, usual), .{ .set = .{ key, usual } });
    var lit = cur.len == 0 or eql(u8, cur, usual);
    for (apps.list.items) |a| {
        if (!listed(a.cats, cat) or a.term) continue;
        const cmd = firstWord(a.exec);
        if (eql(u8, std.fs.path.basename(cmd), std.fs.path.basename(usual)) and usual.len > 0) continue;
        const on = eql(u8, cur, cmd) or eql(u8, cur, std.fs.path.basename(cmd));
        lit = lit or on;
        set.chip(&x, CX, a.name, on, .{ .set = .{ key, cmd } });
    }
    if (!lit) set.chip(&x, CX, cur, true, .{ .set = .{ key, cur } });
    set.Y += 42;
}
fn firstWord(s: []const u8) []const u8 {
    return s[0 .. std.mem.indexOfScalar(u8, s, ' ') orelse s.len];
}
fn listed(list: []const u8, w: []const u8) bool {
    var it = std.mem.tokenizeScalar(u8, list, ';');
    while (it.next()) |x| if (eql(u8, x, w)) return true;
    return false;
}
pub fn defaults() void {
    if (!asked) readDefaults();
    set.heading("Open these with");
    for (kinds, 0..) |k, n| {
        set.label(k.name);
        var x: i32 = CX;
        var any = false;
        for (cands.items, 0..) |q, i| if (q.kind == n) {
            any = true;
            set.chip(&x, CX, q.name, q.on, .{ .call = .{ .f = choose, .arg = i } });
        };
        if (!any and set.seen(34)) _ = set.P.text(.{ .x = CX, .y = set.Y, .w = set.R() - CX, .h = 34 }, "No program for this is installed", look.font(), look.th.dim, .{});
        set.Y += 42;
    }
    set.note("For one single kind of file: right-click a file on the desktop, Open with, Always open these with.");
    set.heading("The desktop's own buttons");
    byCategory("File manager", "apps.files", look.cfg.s.apps_files, "FileManager", "penthouse", "Den Penthouse");
    byCategory("Terminal", "apps.terminal", look.cfg.s.apps_terminal, "TerminalEmulator", "", "First one installed");
}

// Programs started at login

const Auto = struct { name: []const u8, exec: []const u8 };
var autos: ?[]const Auto = null;
/// What programs have put into ~/.config/autostart. It is never started,
/// only shown, so that the user can choose.
fn autostart() []const Auto {
    if (autos) |x| return x;
    const a = keepers.allocator();
    var o: std.ArrayList(Auto) = .empty;
    autos = &.{};
    const base = std.posix.getenv("XDG_CONFIG_HOME") orelse "";
    const dir = if (base.len > 0) std.fs.path.join(a, &.{ base, "autostart" }) catch return autos.? else std.fs.path.join(a, &.{ std.posix.getenv("HOME") orelse "/", ".config/autostart" }) catch return autos.?;
    var d = std.fs.cwd().openDir(dir, .{ .iterate = true }) catch return autos.?;
    defer d.close();
    var it = d.iterate();
    while (it.next() catch null) |e| {
        if (!std.mem.endsWith(u8, e.name, ".desktop") or o.items.len >= 60) continue;
        const x = apps.parse(a, e.name, d.readFileAlloc(a, e.name, 256 << 10) catch continue) orelse continue;
        o.append(a, .{ .name = x.name, .exec = x.exec }) catch break;
    }
    autos = o.items;
    return o.items;
}
fn onList(cmd: []const u8) bool {
    for (look.cfg.start.items) |s| if (eql(u8, s, cmd)) return true;
    return false;
}
fn addApp(i: usize) void {
    if (i >= apps.list.items.len) return;
    const x = &apps.list.items[i];
    if (onList(command(x))) return set.say("{s} is already on the list.", .{x.name});
    set.addStart("", command(x));
    keepSought(seekers[2], "");
    set.say("{s} starts at the next login.", .{x.name});
}
fn addAuto(i: usize) void {
    const l = autostart();
    if (i < l.len) set.addStart("", l[i].exec);
}
fn tryStart(i: usize) void {
    if (i < look.cfg.start.items.len) run.startOn(look.cfg.start.items[i], "", apps.strong(look.cfg.start.items[i]));
}
pub fn startup() void {
    set.heading("Started at login");
    set.note("Nothing starts on its own here. Only what is on this list does.");
    const list = look.cfg.start.items;
    if (list.len == 0) set.note("The list is empty.");
    for (list, 0..) |v, i| {
        const n = nameOf(v);
        set.button(.{ .x = set.R() - 210, .y = set.Y + 2, .w = 100, .h = 30 }, "Start now", false, .{ .call = .{ .f = tryStart, .arg = i } });
        row(n, if (n.ptr != v.ptr) set.print("{s}", .{v[0..@min(v.len, 30)]}) else "", "Remove", false, set.dropStart, i);
    }
    set.heading("Add one");
    const q = seek(2, "An installed program", "Type its name");
    matches(q, "Add", addApp);
    set.field("Or a command", "start", "", "Type it and press Enter", set.addStart);
    var any = false;
    for (autostart(), 0..) |x, i| if (!onList(x.exec)) {
        if (!any) {
            set.heading("Programs that asked to start by themselves");
            set.note("They signed themselves up for this, so they are off until you add them.");
            any = true;
        }
        row(x.name, "", "Add", false, addAuto, i);
    };
}

// Accessibility

fn magnify(i: usize) void {
    room.send("do magnify {s}", .{([_][]const u8{ "in", "out", "off" })[i]});
}
var orca: ?bool = null;
fn hasOrca() bool {
    if (orca == null) orca = if (std.fs.cwd().access("/usr/bin/orca", .{})) |_| true else |_| false;
    return orca.?;
}
fn startOrca(_: usize) void {
    run.start("orca --replace", "Orca");
}
fn orcaLogin(_: usize) void {
    for (look.cfg.start.items, 0..) |s, i| if (eql(u8, s, "orca")) return set.dropStart(i);
    set.addStart("", "orca");
}
pub fn access() void {
    const s = &look.cfg.s;
    set.heading("Easier to see");
    set.step("Text", "font_size", 1, "");
    set.step("Pop-ups", "popup_size", 10, "%");
    set.step("Mouse pointer", "cursor_size", 8, "");
    set.note("Scaling makes everything bigger at once: Settings, Screens.");
    set.heading("Magnifier");
    set.label("Now");
    var x: i32 = CX;
    for ([_][]const u8{ "Closer", "Further away", "Off" }, 0..) |n, i| set.chip(&x, CX, n, false, .{ .call = .{ .f = magnify, .arg = i } });
    set.Y += 42;
    set.step("Starts at", "zoom_size", 25, "%");
    set.note("Windows+plus and Windows+minus work anywhere, and Windows+0 switches it off. The picture follows the mouse.");
    set.heading("Easier to type");
    set.toggle("Sticky keys", "keyboard.sticky", s.keyboard_sticky);
    set.note("Shift, Ctrl and Alt can be pressed one after the other instead of held down. Pressed twice, a key stays until it is pressed again.");
    set.step("Delay before repeating", "keyboard_delay", 50, " ms");
    set.heading("Screen reader");
    if (!hasOrca()) return set.note("Orca reads the text in programs aloud. It is not installed; the package is called orca.");
    set.label("Orca");
    x = CX;
    set.chip(&x, CX, "Start it now", false, .{ .call = .{ .f = startOrca, .arg = 0 } });
    set.chip(&x, CX, "Start it at login", onList("orca"), .{ .call = .{ .f = orcaLogin, .arg = 0 } });
    set.Y += 42;
    set.note("It reads programs. The desktop's own panel, menus and settings can't be read by it yet.");
}

// Programs that may use the mouse and keyboard

pub fn remote() void {
    set.heading("Remote control");
    set.note("A program, such as one for a VR headset, can ask to see a screen and to use the mouse and keyboard. A question opens first, and nothing works until you allow it. These may do it without asking again:");
    var n: usize = 0;
    for (allowed.list(set.A())) |x| {
        const id = set.A().dupeZ(u8, x.key) catch return;
        row(x.value, "", "Ask again", false, forget, @intFromPtr(id.ptr));
        n += 1;
    }
    if (n == 0) set.note("None so far.");
    set.Y += 6;
    set.note("Ask again takes the permission back, and stops the program if it is in control right now.");
    set.heading("Single windows");
    set.note("A program can also ask to see each open window on its own, for example to hang them up around you in a VR headset. These may do it without asking again:");
    n = 0;
    var it = std.mem.splitScalar(u8, conf.read(set.A(), windows_file) orelse "", '\n');
    while (it.next()) |l| if (conf.split(l)) |x| {
        const id = set.A().dupeZ(u8, x.key) catch return;
        row(if (x.value.len > 0) x.value else x.key, "", "Ask again", false, forgetWindows, @intFromPtr(id.ptr));
        n += 1;
    };
    if (n == 0) set.note("None so far.");
}
/// Written by the window manager, which looks at it again when it changes.
const windows_file = "windows.conf";
fn forgetWindows(p: usize) void {
    conf.set(windows_file, std.mem.span(@as([*:0]const u8, @ptrFromInt(p))), null) catch {};
    set.redraw();
}
fn forget(p: usize) void {
    allowed.drop(std.mem.span(@as([*:0]const u8, @ptrFromInt(p))));
    set.redraw();
}
const allowed = @import("remote.zig").allowed;

// When nobody is there

fn minutes(label: []const u8, key: []const u8, cur: i32) void {
    set.label(label);
    var x: i32 = CX;
    var lit = false;
    for ([_]i32{ 0, 1, 3, 5, 10, 15, 30, 60 }) |m| {
        lit = lit or m == cur;
        set.chip(&x, CX, if (m == 0) "Never" else set.print("{d} min", .{m}), m == cur, .{ .set = .{ key, set.print("{d}", .{m}) } });
    }
    if (!lit) set.chip(&x, CX, set.print("{d} min", .{cur}), true, .{ .set = .{ key, set.print("{d}", .{cur}) } });
    set.Y += 42;
}
fn showSaver(_: usize) void {
    // Letting go of the button would end it straight away.
    run.after(700, sendSaver, 0);
}
fn sendSaver(_: usize) void {
    room.send("do saver", .{});
}
pub fn away() void {
    const s = &look.cfg.s;
    set.heading("When nobody is there");
    minutes("Screensaver after", "saver.after", s.saver_after);
    set.choice("Which one", "saver.style", @tagName(s.saver_style), &.{ .{ "Stars", "stars" }, .{ "Lines", "lines" }, .{ "Clock", "clock" }, .{ "Logo", "logo" } });
    set.button(.{ .x = CX, .y = set.Y, .w = 120, .h = 30 }, "Try it", false, .{ .call = .{ .f = showSaver, .arg = 0 } });
    set.Y += 42;
    minutes("Lock after", "lock.after", s.lock_after);
    minutes("Screen off after", "screen_off", s.screen_off);
    set.toggle("Lock when it sleeps", "lock.sleep", s.lock_sleep);
    set.note("A film or a game that asks for it keeps all of this from happening.");
}
pub fn battery() void {
    const cur = look.cfg.s.battery_low;
    set.label("Say when it gets low");
    var x: i32 = CX;
    for ([_]i32{ 0, 10, 15, 20, 30 }) |m| set.chip(&x, CX, if (m == 0) "Never" else set.print("At {d}%", .{m}), m == cur, .{ .set = .{ "battery.low", set.print("{d}", .{m}) } });
    set.Y += 42;
}
