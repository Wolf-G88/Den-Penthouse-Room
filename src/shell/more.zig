//! The right-click menus of the panel: what belongs to the thing that was
//! pressed first, then what is the same everywhere.
const std = @import("std");
const wl = @import("wl.zig");
const look = @import("look.zig");
const room = @import("room.zig");
const apps = @import("apps.zig");
const pop = @import("pop.zig");
const run = @import("run.zig");
const sys = @import("sys.zig");
const quick = @import("quick.zig");
const notify = @import("notify.zig");
const clip = @import("clip.zig");
const desk = @import("desk.zig");
const files = @import("files.zig");
const tasks = @import("tasks.zig");
const remote = @import("remote.zig");
const panel = @import("panel.zig");
const main = @import("main.zig");
const Surf = wl.Surf;

const Go = *const fn (usize) void;
/// Where the open menu belongs, for the smaller ones behind its lines.
var at: [2]i32 = .{ 0, 0 };
var up = false;
/// Where the mouse was, for what opens over the panel instead.
var mx: i32 = 0;
/// The name of the part that was pressed, or "".
var part: []const u8 = "";
var arg: usize = 0;

fn line() void {
    pop.add(.{ .label = "", .line = true });
}
fn show() void {
    pop.show(at[0], at[1], up);
}
/// Runs something the window manager knows.
fn doing(comptime what: []const u8) Go {
    return struct {
        fn f(_: usize) void {
            room.send("do " ++ what, .{});
        }
    }.f;
}
/// Changes a switch in the settings.
fn flip(comptime name: []const u8, comptime field: []const u8) Go {
    return struct {
        fn f(_: usize) void {
            main.save(name, if (@field(look.cfg.s, field)) "no" else "yes");
        }
    }.f;
}
fn plain(comptime g: anytype) Go {
    return struct {
        fn f(_: usize) void {
            g();
        }
    }.f;
}

// Parts of the panel

pub fn own(s: *Surf, x: i32, name: []const u8, n: usize) void {
    part = name;
    arg = n;
    mx = x;
    at = panel.nextTo(s, x, 240);
    up = !panel.top();
    const eql = std.mem.eql;
    quick.forgetFor();
    if (eql(u8, name, "network")) return quick.readFor(.network, ownNow);
    if (eql(u8, name, "sound")) return quick.readFor(.sound, ownNow);
    if (eql(u8, name, "battery")) return quick.readFor(.power, ownNow);
    ownNow();
}
fn ownNow() void {
    const a = pop.fresh();
    const list = .{ .menu = start, .desk = desktops, .network = network, .sound = sound, .battery = battery, .clipboard = clipboard, .bell = bell, .clock = clock, .cpu = processor, .memory = memory, .speed = speed, .showdesktop = showDesktop, .layout = layout, .remote = control };
    inline for (std.meta.fields(@TypeOf(list))) |f| if (std.mem.eql(u8, f.name, part)) {
        @field(list, f.name)(a);
        line();
    };
    if (panel.partNo(part) != null) pop.add(.{ .label = "Where this shows", .go = whereMenu, .more = true });
    pop.add(.{ .label = "Task Manager", .sign = .pulse, .go = doing("tasks") });
    if (part.len > 0) {
        pop.add(.{ .label = "Panel", .go = panelMenu, .more = true });
    } else {
        line();
        panelRows();
    }
    show();
}
fn panelMenu(_: usize) void {
    _ = pop.fresh();
    panelRows();
    show();
}
fn panelRows() void {
    pop.add(.{ .label = "Panel settings", .sign = .gear, .go = panel.openSettings, .arg = 1 });
    pop.add(.{ .label = if (panel.top()) "Move panel to the bottom" else "Move panel to the top", .sign = .screen, .go = panel.flip });
    line();
    pop.add(.{ .label = "Restart the shell (windows stay)", .sign = .restart, .go = panel.restart });
}
fn whereMenu(_: usize) void {
    const i = panel.partNo(part) orelse return;
    _ = pop.fresh();
    pop.add(.{ .label = panel.parts[i][1] });
    for (panel.where_names, 0..) |n, k| pop.add(.{ .label = n, .ticked = panel.whereIs(part) == @as(panel.Where, @enumFromInt(k)), .go = panel.moveTo, .arg = i * 3 + k });
    show();
}
fn popUp(comptime f: fn (*Surf, i32) void) Go {
    return struct {
        fn g(_: usize) void {
            if (panel.barHere()) |s| f(s, mx);
        }
    }.g;
}
const A = std.mem.Allocator;

fn start(_: A) void {
    pop.add(.{ .label = "Den Penthouse Room" });
    pop.add(.{ .label = "Start menu", .sign = .paw, .go = plain(@import("menu.zig").toggle) });
    pop.add(.{ .label = "Files", .go = doing("files") });
    pop.add(.{ .label = "Terminal", .sign = .terminal, .go = doing("terminal") });
    line();
    pop.add(.{ .label = "Settings", .sign = .gear, .go = panel.openSettings });
    pop.add(.{ .label = "Screens", .sign = .screen, .go = panel.openSettings, .arg = 4 });
    pop.add(.{ .label = "About this computer", .go = panel.openSettings, .arg = 8 });
    line();
    pop.add(.{ .label = "Lock", .sign = .lock, .go = doing("lock") });
    pop.add(.{ .label = "Leave...", .sign = .power, .go = plain(@import("power.zig").open) });
}
fn desktops(a: A) void {
    pop.add(.{ .label = std.fmt.allocPrint(a, "Desktop {d}", .{arg + 1}) catch "" });
    if (room.st.desk != arg + 1) pop.add(.{ .label = "Go there", .go = toDesk });
    var here: usize = 0;
    for (room.st.windows.items) |w| {
        if (w.desk == arg + 1) here += 1;
        if (w.focused and w.desk != arg + 1) pop.add(.{ .label = "Bring the window in use here", .go = bring, .arg = w.id });
    }
    pop.add(.{ .label = "Show all windows", .go = doing("overview") });
    if (here > 0) pop.add(.{ .label = std.fmt.allocPrint(a, "Close its {d} window{s}", .{ here, if (here == 1) "" else "s" }) catch "", .danger = true, .go = closeDesk });
    line();
    const n = look.cfg.s.desktops;
    if (n < @import("common").conf.max_desktops) pop.add(.{ .label = "One more desktop", .go = countDesks, .arg = @intCast(n + 1) });
    if (n > 1) pop.add(.{ .label = "One desktop fewer", .go = countDesks, .arg = @intCast(n - 1) });
}
fn toDesk(_: usize) void {
    room.send("do desktop {d}", .{arg + 1});
}
fn bring(id: usize) void {
    room.send("send {d} {d}", .{ id, arg + 1 });
}
fn closeDesk(_: usize) void {
    for (room.st.windows.items) |w| if (w.desk == arg + 1) room.send("close {d}", .{w.id});
}
fn countDesks(n: usize) void {
    var b: [8]u8 = undefined;
    main.save("desktops", std.fmt.bufPrint(&b, "{d}", .{n}) catch return);
}

fn network(a: A) void {
    const q = quick;
    pop.add(.{ .label = if (q.wire.len > 0) "Network: cable" else for (q.nets) |n| {
        if (n.on) break std.fmt.allocPrint(a, "Network: {s}", .{n.a}) catch "Network";
    } else if (q.link == .none) "Not connected" else "Network" });
    if (q.have_wifi) pop.add(.{ .label = "Wi-Fi", .ticked = q.wifi_on, .go = q.flipWifi });
    if (q.have_bt) pop.add(.{ .label = "Bluetooth", .ticked = q.bt_on, .go = q.flipBt });
    if (q.have_wifi and q.have_bt) pop.add(.{ .label = "Flight mode", .ticked = !q.wifi_on and !q.bt_on, .go = q.flight });
    line();
    pop.add(.{ .label = if (q.have_wifi) "Choose a network" else "Networks", .sign = .wifi, .go = openNet, .arg = 0 });
    pop.add(.{ .label = "Bluetooth devices", .sign = .bluetooth, .go = openNet, .arg = 1 });
    for (q.nets, 0..) |n, i| if (n.on) pop.add(.{ .label = std.fmt.allocPrint(a, "Disconnect from {s}", .{n.a}) catch "", .go = q.dropNet, .arg = i });
    for (q.devs, 0..) |d, i| if (d.on and i < 4) pop.add(.{ .label = std.fmt.allocPrint(a, "Disconnect {s}", .{d.a}) catch "", .go = q.dropDev, .arg = i });
    if (q.address.len > 0) pop.add(.{ .label = std.fmt.allocPrint(a, "Copy address {s}", .{q.address}) catch "", .sign = .clipboard, .go = copyAddress });
    if (q.helper.len > 0) pop.add(.{ .label = "Edit connections", .sign = .gear, .go = helper });
}
fn openNet(i: usize) void {
    const s = panel.barHere() orelse return;
    quick.tab = if (i == 0) .wifi else .bluetooth;
    quick.toggle(.network, s, mx);
}
fn copyAddress(_: usize) void {
    clip.give(quick.address, .text);
}
fn helper(_: usize) void {
    run.spawn(quick.helper);
}

fn sound(a: A) void {
    const q = quick;
    pop.add(.{ .label = std.fmt.allocPrint(a, "Sound {d:.0}%", .{q.volume * 100}) catch "Sound" });
    pop.add(.{ .label = "Mute", .ticked = q.muted, .go = mute });
    pop.add(.{ .label = "Mute the microphone", .ticked = q.mic_muted, .go = plain(q.micMute) });
    pop.add(.{ .label = "Go past 100%", .ticked = look.cfg.s.sound_over_100, .go = flip("sound.over_100", "sound_over_100") });
    line();
    if (q.sinks.len > 0) pop.add(.{ .label = "Play through", .sign = .speaker, .go = sinkMenu, .more = true });
    if (q.mics.len > 0) pop.add(.{ .label = "Record with", .sign = .mic, .go = micMenu, .more = true });
    pop.add(.{ .label = "Sound levels", .go = openQuick(.sound) });
    if (q.helper.len > 0) pop.add(.{ .label = "Volume of each program", .sign = .gear, .go = helper });
}
fn openQuick(comptime k: quick.Kind) Go {
    return struct {
        fn f(_: usize) void {
            if (panel.barHere()) |s| quick.toggle(k, s, mx);
        }
    }.f;
}
fn mute(_: usize) void {
    quick.volumeAct("mute");
}
fn sinkMenu(_: usize) void {
    devices("Play through", quick.sinks, quick.pickSink);
}
fn micMenu(_: usize) void {
    devices("Record with", quick.mics, quick.pickMic);
}
fn devices(title: []const u8, rows: []const quick.Row, go: Go) void {
    _ = pop.fresh();
    pop.add(.{ .label = title });
    for (rows, 0..) |r, i| pop.add(.{ .label = if (r.a.len > 0) r.a else r.b, .ticked = r.on, .go = go, .arg = i });
    show();
}

fn battery(a: A) void {
    if (sys.battery) |b| pop.add(.{ .label = std.fmt.allocPrint(a, "Battery {d}%, {s}", .{ b.pct, if (b.charging) "plugged in" else "in use" }) catch "Battery" }) else pop.add(.{ .label = "Power" });
    if (quick.profile.len > 0) {
        for (quick.profiles, [_][]const u8{ "Save power", "Balanced", "Full speed" }, 0..) |x, n, i| pop.add(.{ .label = n, .ticked = std.mem.eql(u8, quick.profile, x[0]), .go = quick.setProfile, .arg = i });
        line();
    }
    if (quick.bright >= 0) pop.add(.{ .label = "Brightness", .go = openQuick(.power) });
    pop.add(.{ .label = "Night light", .ticked = room.st.night, .go = doing("night") });
    pop.add(.{ .label = "Show the percentage", .ticked = look.cfg.s.battery_percent, .go = flip("battery.percent", "battery_percent") });
    line();
    pop.add(.{ .label = "Screen off", .sign = .screen, .go = screenOff });
    pop.add(.{ .label = "Sleep", .sign = .sleep, .go = @import("power.zig").go, .arg = 1 });
    pop.add(.{ .label = "Power settings", .sign = .gear, .go = panel.openSettings, .arg = 6 });
}
fn screenOff(_: usize) void {
    // The click itself must not wake it again.
    run.after(700, struct {
        fn f(_: usize) void {
            room.send("do screens-off", .{});
        }
    }.f, 0);
}

fn clipboard(a: A) void {
    const n = clip.held();
    pop.add(.{ .label = "Clipboard" });
    pop.add(.{ .label = "Show what was copied", .sign = .clipboard, .go = popUp(clip.toggle) });
    pop.add(.{ .label = "Remember copied text", .ticked = look.cfg.s.clipboard_history, .go = flip("clipboard.history", "clipboard_history") });
    if (n > 0) pop.add(.{ .label = std.fmt.allocPrint(a, "Forget all {d}", .{n}) catch "Forget all", .danger = true, .go = plain(clip.empty) });
}
fn bell(a: A) void {
    const n = notify.held();
    pop.add(.{ .label = "Notifications" });
    pop.add(.{ .label = "Show them", .sign = .bell, .go = popUp(notify.toggle) });
    pop.add(.{ .label = "Do not disturb", .ticked = notify.quiet, .go = quiet });
    if (n > 0) pop.add(.{ .label = std.fmt.allocPrint(a, "Clear all {d}", .{n}) catch "Clear all", .danger = true, .go = plain(notify.clearAll) });
}
fn quiet(_: usize) void {
    notify.setQuiet(!notify.quiet);
}
fn clock(a: A) void {
    var b: [48]u8 = undefined;
    pop.add(.{ .label = a.dupe(u8, main.longDate(&b)) catch "Clock" });
    pop.add(.{ .label = "Calendar", .go = popUp(@import("calendar.zig").toggle) });
    pop.add(.{ .label = "24 hour clock", .ticked = look.cfg.s.clock_24h, .go = flip("clock.24h", "clock_24h") });
    pop.add(.{ .label = "Copy the date and time", .sign = .clipboard, .go = copyTime });
    onDesk("clock");
}
fn copyTime(_: usize) void {
    const t = main.local(std.time.timestamp());
    var b: [40]u8 = undefined;
    clip.give(main.fmt(&b, if (look.cfg.s.clock_24h) "%Y-%m-%d %H:%M" else "%Y-%m-%d %-I:%M %p", &t), .text);
}
fn onDesk(comptime name: []const u8) void {
    pop.add(.{ .label = "On the desktop as well", .ticked = desk.hasWidget(name), .go = struct {
        fn f(_: usize) void {
            desk.toggleWidget(name);
        }
    }.f });
}
fn processor(a: A) void {
    pop.add(.{ .label = std.fmt.allocPrint(a, "Processor {d:.0}%, {d} cores", .{ sys.total * 100, sys.cores }) catch "" });
    onDesk("cpu");
}
fn memory(a: A) void {
    var b: [2][24]u8 = undefined;
    pop.add(.{ .label = std.fmt.allocPrint(a, "Memory: {s} of {s}", .{ sys.size(&b[0], @floatFromInt(sys.mem_used)), sys.size(&b[1], @floatFromInt(sys.mem_all)) }) catch "" });
    onDesk("memory");
}
fn speed(a: A) void {
    var b: [2][24]u8 = undefined;
    pop.add(.{ .label = std.fmt.allocPrint(a, "↓ {s}/s   ↑ {s}/s", .{ sys.size(&b[0], sys.down), sys.size(&b[1], sys.up) }) catch "" });
    onDesk("network");
}
fn layout(a: A) void {
    pop.add(.{ .label = "Keyboard layout" });
    var it = std.mem.splitScalar(u8, room.st.layouts, ',');
    var i: usize = 1;
    while (it.next()) |l| : (i += 1) pop.add(.{ .label = std.ascii.allocUpperString(a, l) catch "", .ticked = i == room.st.layout, .go = toLayout, .arg = i });
    pop.add(.{ .label = "Layouts", .sign = .gear, .go = panel.openSettings, .arg = 9 });
}
fn toLayout(i: usize) void {
    room.send("do layout {d}", .{i});
}
/// Programs that use the mouse and keyboard right now.
fn control(a: A) void {
    remote.rows(a);
    pop.add(.{ .label = "Remote control settings", .sign = .gear, .go = panel.openSettings, .arg = 10 });
}
fn showDesktop(_: A) void {
    pop.add(.{ .label = "Show desktop", .go = doing("show-desktop") });
    pop.add(.{ .label = "Show all windows", .go = doing("overview") });
    pop.add(.{ .label = "Desktop settings", .sign = .gear, .go = panel.openSettings, .arg = 3 });
}

// Programs and windows

var win: u32 = 0;
/// The program's key on the panel, or its id.
var key_buf: [256]u8 = undefined;
var key: []const u8 = "";
var extra: []files.Extra = &.{};
fn setKey(k: []const u8) void {
    const n = @min(k.len, key_buf.len);
    std.mem.copyForwards(u8, key_buf[0..n], k[0..n]);
    key = key_buf[0..n];
}
/// Opening it, and what else its makers put into such a menu.
fn openRows(a: A, running: bool) void {
    extra = &.{};
    const app = tasks.appOf(key);
    var again = running;
    if (app) |x| if (std.fs.cwd().readFileAlloc(a, x.file, 256 << 10)) |t| {
        extra = files.extras(a, t);
        extra = extra[0..@min(extra.len, 6)];
        // "New window" says it better than "Open another".
        for (extra) |e| if (std.ascii.startsWithIgnoreCase(e.name, "new window") or std.ascii.startsWithIgnoreCase(e.name, "open a new window")) {
            again = false;
        };
    } else |_| {};
    if (!running) pop.add(.{ .label = "Open", .go = openIt }) else if (again and !std.mem.eql(u8, key, "settings")) pop.add(.{ .label = "Open another", .go = openIt });
    for (extra, 0..) |e, i| pop.add(.{ .label = e.name, .go = openExtra, .arg = i });
    if (std.mem.eql(u8, key, "files")) pop.add(.{ .label = "Go to a folder", .go = folderMenu, .more = true });
    if (std.mem.eql(u8, key, "settings")) pop.add(.{ .label = "Go to a page", .go = pageMenu, .more = true });
}
fn openIt(_: usize) void {
    panel.openPin(key);
}
fn openExtra(i: usize) void {
    if (i < extra.len) run.spawn(extra[i].exec);
}
const folders = [_][]const u8{ "Home", "Desktop", "Downloads", "Documents", "Pictures", "Music", "Videos" };
fn folder(i: usize) []const u8 {
    return switch (i) {
        0 => std.posix.getenv("HOME") orelse "/",
        1 => desk.userDir("DESKTOP"),
        2 => desk.userDir("DOWNLOAD"),
        3 => desk.userDir("DOCUMENTS"),
        4 => desk.userDir("PICTURES"),
        5 => desk.userDir("MUSIC"),
        else => desk.userDir("VIDEOS"),
    };
}
fn folderMenu(_: usize) void {
    _ = pop.fresh();
    for (folders, 0..) |n, i| if (std.fs.cwd().access(folder(i), .{})) |_| pop.add(.{ .label = n, .go = goFolder, .arg = i }) else |_| {};
    show();
}
fn goFolder(i: usize) void {
    desk.openDir(folder(i));
}
const pages = [_][2][]const u8{ .{ "Look", "look" }, .{ "Sizes", "sizes" }, .{ "Desktop", "desktop" }, .{ "Panel", "panel" }, .{ "Screens", "screens" }, .{ "Shortcuts", "shortcuts" }, .{ "Programs", "programs" }, .{ "AI usage", "ai" }, .{ "Power", "power" } };
fn pageMenu(_: usize) void {
    _ = pop.fresh();
    for (pages, 0..) |p, i| pop.add(.{ .label = p[0], .go = goPage, .arg = i });
    show();
}
fn goPage(i: usize) void {
    main.settings(pages[i][1]);
}
/// Where it can be found again.
fn keepRows(pinned: bool) void {
    if (key.len == 0) return;
    pop.add(if (pinned) .{ .label = "Remove from panel", .go = unpinIt } else .{ .label = "Pin to panel", .go = pinIt });
    if (look.cfg.s.desktop_icons) if (tasks.appOf(key)) |x| {
        var b: [std.fs.max_path_bytes]u8 = undefined;
        const to = std.fmt.bufPrint(&b, "{s}/{s}", .{ desk.userDir("DESKTOP"), std.fs.path.basename(x.file) }) catch return;
        if (std.fs.cwd().access(to, .{})) |_| {} else |_| pop.add(.{ .label = "Put on the desktop", .go = toDesktop });
    };
}
fn unpinIt(_: usize) void {
    panel.unpin(key);
}
fn pinIt(_: usize) void {
    panel.pin(key);
}
fn toDesktop(_: usize) void {
    const x = tasks.appOf(key) orelse return;
    var ar = std.heap.ArenaAllocator.init(wl.gpa);
    defer ar.deinit();
    const a = ar.allocator();
    const to = std.fs.path.join(a, &.{ desk.userDir("DESKTOP"), std.fs.path.basename(x.file) }) catch return;
    run.spawn(std.fmt.allocPrint(a, "cp -L -n -- {s} {s} && chmod u+wx {s}", .{ run.quote(a, x.file), run.quote(a, to), run.quote(a, to) }) catch return);
}
/// A program on the panel with no window or several.
pub fn program(s: *Surf, x: i32, t: tasks.Task) void {
    at = panel.nextTo(s, x, 200);
    up = !panel.top();
    const a = pop.fresh();
    setKey(t.key);
    const n = t.wins.items.len;
    pop.add(.{ .label = a.dupe(u8, tasks.name(t)) catch "" });
    openRows(a, n > 0);
    line();
    if (n > 1) {
        pop.add(.{ .label = std.fmt.allocPrint(a, "Show all {d}", .{n}) catch "", .go = allOf("focus") });
        pop.add(.{ .label = "Minimize all", .go = allOf("minimize") });
        pop.add(.{ .label = std.fmt.allocPrint(a, "Close all {d}", .{n}) catch "Close all", .danger = true, .go = allOf("close") });
        line();
    }
    if (key.len > 0 and key[0] != '#') keepRows(t.pinned);
    pop.add(.{ .label = "Task Manager", .sign = .pulse, .go = doing("tasks") });
    show();
}
fn allOf(comptime cmd: []const u8) Go {
    return struct {
        fn f(_: usize) void {
            for (tasks.winsOf(key)) |w| room.send(cmd ++ " {d}", .{w});
        }
    }.f;
}
fn to_(comptime cmd: []const u8) Go {
    return struct {
        fn f(_: usize) void {
            room.send(cmd ++ " {d}", .{win});
        }
    }.f;
}
/// Choices for one window, from the panel or its title bar.
pub fn window(id: u32, x: i32, y: i32, above: bool) void {
    const w = room.window(id) orelse return;
    const a = pop.fresh();
    win = id;
    at = .{ x, y };
    up = above;
    const pin = tasks.pinOf(id);
    const app = apps.ofWindow(w.app);
    setKey(pin orelse if (app) |v| v.id else "");
    pop.add(.{ .label = a.dupe(u8, if (app) |v| v.name else if (std.mem.eql(u8, w.app, "den-room-settings")) "Settings" else if (w.title.len > 0) w.title else w.app) catch "" });
    if (key.len > 0) openRows(a, true);
    line();
    pop.add(.{ .label = if (w.max) "Restore" else "Maximize", .go = to_("maximize") });
    pop.add(.{ .label = "Minimize", .go = to_("minimize") });
    pop.add(.{ .label = "Fullscreen", .ticked = if (w.whole) true else null, .go = to_("fullscreen") });
    pop.add(.{ .label = "Always on top", .ticked = w.above, .go = to_("above") });
    pop.add(.{ .label = "Put it in half or a corner", .go = snapMenu, .more = true });
    if (room.st.desks > 1) pop.add(.{ .label = "Move to desktop", .go = deskMenu, .more = true });
    line();
    keepRows(pin != null);
    pop.add(.{ .label = "Close", .go = to_("close"), .danger = true });
    pop.add(.{ .label = "It hangs: end it now", .go = askEnd, .danger = true });
    show();
}
fn snapMenu(_: usize) void {
    _ = pop.fresh();
    inline for (.{ .{ "Left half", "left" }, .{ "Right half", "right" }, .{ "Top left", "top_left" }, .{ "Top right", "top_right" }, .{ "Bottom left", "bottom_left" }, .{ "Bottom right", "bottom_right" }, .{ "Back to its own size", "free" } }) |p| pop.add(.{ .label = p[0], .go = struct {
        fn f(_: usize) void {
            room.send("snap {d} " ++ p[1], .{win});
        }
    }.f });
    show();
}
fn deskMenu(_: usize) void {
    const w = room.window(win) orelse return;
    const a = pop.fresh();
    for (1..room.st.desks + 1) |d| pop.add(.{ .label = std.fmt.allocPrint(a, "Desktop {d}", .{d}) catch "", .ticked = w.desk == d, .go = sendDesk, .arg = d });
    show();
}
fn sendDesk(d: usize) void {
    room.send("send {d} {d}", .{ win, d });
}
fn askEnd(_: usize) void {
    const w = room.window(win) orelse return;
    var b: [160]u8 = undefined;
    const app = apps.ofWindow(w.app);
    files.sure(.{ .sign = .power, .title = "End this program now?", .lines = .{ std.fmt.bufPrint(&b, "{s} closes at once, with all its windows.", .{if (app) |x| x.name else w.app[0..@min(w.app.len, 60)]}) catch "It closes at once.", "What isn't saved is lost." }, .no = "Leave it", .yes = "End it", .go = struct {
        fn f() void {
            room.send("end {d}", .{win});
        }
    }.f });
}
