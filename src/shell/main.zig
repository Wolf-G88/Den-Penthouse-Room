//! den-room-shell: everything drawn around the windows. The window manager
//! starts it, and starts it again if it ever stops; windows never notice.
const std = @import("std");
const common = @import("common");
const conf = common.conf;
const text = common.text;
const wl = @import("wl.zig");
const c = wl.c;
const look = @import("look.zig");
const room = @import("room.zig");
const run = @import("run.zig");
const sys = @import("sys.zig");
const bus = @import("bus.zig");
const apps = @import("apps.zig");
const panel = @import("panel.zig");
const desk = @import("desk.zig");
const menu = @import("menu.zig");
const pop = @import("pop.zig");
const tray = @import("tray.zig");
const notify = @import("notify.zig");
const quick = @import("quick.zig");
const clip = @import("clip.zig");
const shot = @import("shot.zig");
const set = @import("set.zig");
const ai = @import("ai.zig");
const agent = @import("agent.zig");
const card = @import("card.zig");
const guard = @import("guard.zig");
const remote = @import("remote.zig");
const posix = std.posix;
const gpa = std.heap.c_allocator;
pub const std_options: std.Options = .{ .log_level = .info };

pub fn local(t: i64) c.tm {
    var v: c.time_t = @intCast(t);
    var o: c.tm = undefined;
    _ = c.localtime_r(&v, &o);
    return o;
}
pub fn fmt(b: []u8, f: [:0]const u8, t: *const c.tm) []const u8 {
    return b[0..c.strftime(b.ptr, b.len, f, t)];
}
fn now(b: []u8, f: [:0]const u8) []const u8 {
    const t = local(std.time.timestamp());
    return fmt(b, f, &t);
}
pub fn timeText(b: []u8, secs: bool) []const u8 {
    if (secs) return now(b, if (look.cfg.s.clock_24h) "%H:%M:%S" else "%-I:%M:%S %p");
    return now(b, if (look.cfg.s.clock_24h) "%H:%M" else "%-I:%M %p");
}
pub fn dateText(b: []u8) []const u8 {
    return now(b, "%a, %b %-d");
}
pub fn longDate(b: []u8) []const u8 {
    return now(b, "%A, %B %-d");
}
pub fn timeOf(b: []u8, at: i64) []const u8 {
    const t = local(at);
    return fmt(b, if (look.cfg.s.clock_24h) "%H:%M" else "%-I:%M %p", &t);
}
var os_name: []const u8 = "";
pub fn osName() []const u8 {
    if (os_name.len > 0) return os_name;
    os_name = "Linux";
    const t = std.fs.cwd().readFileAlloc(gpa, "/etc/os-release", 1 << 16) catch return os_name;
    var it = std.mem.splitScalar(u8, t, '\n');
    while (it.next()) |l| if (std.mem.startsWith(u8, l, "PRETTY_NAME=")) {
        os_name = std.mem.trim(u8, l[12..], "\"");
    };
    return os_name;
}
var uts: ?posix.utsname = null;
pub fn kernel() []const u8 {
    if (uts == null) uts = posix.uname();
    return std.mem.sliceTo(&uts.?.release, 0);
}

/// Changes one setting. Both programs pick it up when the file changes.
pub fn save(key: []const u8, value: []const u8) void {
    var b: [32]u8 = undefined;
    conf.set("room.conf", key, conf.within(&b, key, value)) catch |e| {
        std.log.err("room.conf could not be written: {s}", .{@errorName(e)});
        notify.say("dialog-error", "The setting was not saved", "Your settings file could not be written.", "");
    };
}
/// Opens the settings window, a program of its own so it costs nothing until then.
pub fn settings(page: []const u8) void {
    // One window is enough: the open one goes to that page.
    for (room.st.windows.items) |w| if (std.mem.eql(u8, w.app, "den-room-settings")) {
        if (page.len > 0) room.send("do settings-page {s}", .{page});
        return room.send("focus {d}", .{w.id});
    };
    var b: [300]u8 = undefined;
    run.spawn(std.fmt.bufPrint(&b, "exec {s} settings {s}", .{ posix.getenv("DEN_ROOM_SHELL") orelse "den-room-shell", page }) catch return);
}

var watch_cfg: i32 = -1;
var watch_desk: i32 = -1;
fn watchDir(dir: []const u8) i32 {
    const IN = std.os.linux.IN;
    const fd = posix.inotify_init1(IN.CLOEXEC | IN.NONBLOCK) catch return -1;
    _ = posix.inotify_add_watch(fd, dir, IN.CLOSE_WRITE | IN.MOVED_TO | IN.MOVED_FROM | IN.DELETE | IN.CREATE) catch {
        posix.close(fd);
        return -1;
    };
    return fd;
}
fn onConfig(_: usize) void {
    var b: [4096]u8 align(8) = undefined;
    var any = false;
    while (true) {
        const n = posix.read(watch_cfg, &b) catch break;
        if (n == 0) break;
        any = any or conf.touched(b[0..n]);
    }
    if (any) run.after(60, reload, 0);
    if (!settings_only) remote.recheck();
}
/// Also when the folder was missing until now.
pub fn watchDesk() void {
    if (watch_desk >= 0 or settings_only) return;
    const d = desk.userDir("DESKTOP");
    @import("save.zig").makeAll(d) catch {};
    watch_desk = watchDir(d);
    if (watch_desk >= 0) run.watch(watch_desk, onDesk, 0);
}
fn onDesk(_: usize) void {
    var b: [4096]u8 align(8) = undefined;
    while ((posix.read(watch_desk, &b) catch 0) > 0) {}
    run.after(250, desk.refresh, 0);
}
pub var settings_only = false;
fn reload(_: usize) void {
    var old = look.cfg;
    const old_th = look.th;
    look.load();
    const a = &old.s;
    const b = &look.cfg.s;
    const eql = std.mem.eql;
    if (!eql(u8, a.font, b.font)) text.reinit(b.font);
    if (!eql(u8, a.icons, b.icons)) apps.forgetIcons();
    if (settings_only) set.redraw() else {
        const all = !std.meta.eql(old_th, look.th) or a.font_size != b.font_size or !eql(u8, a.font, b.font) or !eql(u8, a.icons, b.icons);
        const wall = !eql(u8, a.wallpaper, b.wallpaper) or a.wallpaper_mode != b.wallpaper_mode;
        const moved = a.panel_size != b.panel_size or a.panel_side != b.panel_side;
        if (moved) panel.rebuild();
        if (moved or all or wall or a.desktop_icons != b.desktop_icons or !eql(u8, a.desktop_widgets, b.desktop_widgets)) desk.rebuild(all or wall);
        if (a.popup_size != b.popup_size) wl.rezoom();
        if (a.desktop_icon_size != b.desktop_icon_size or a.desktop_label_size != b.desktop_label_size or a.desktop_icon_space != b.desktop_icon_space) desk.sizeIcons();
        if (a.sound_over_100 and !b.sound_over_100) quick.backTo100();
        const n0 = @as(usize, @intFromBool(a.ai_claude)) + @intFromBool(a.ai_codex) + @intFromBool(a.ai_copilot);
        if (n0 != ai.onCount() or a.ai_style != b.ai_style) desk.aiShape(ai.heightFor(n0, a.ai_style));
        ai.changed();
        guard.programs();
        panel.redraw();
        desk.tick(true);
        if (pop.cur) |s| s.redraw();
    }
    old.deinit();
}

fn zooms(name: []const u8) bool {
    if (!std.mem.startsWith(u8, name, "den-room-")) return false;
    for (pop.names) |n| if (std.mem.eql(u8, n[0], name[9..])) return true;
    return false;
}
fn zoomed(s: *wl.Surf) void {
    desk.keepZoom(s.o.name[9..], wl.times(100, s.o.zoom));
}

fn greet(_: usize) void {
    if (conf.safe_mode) notify.say("dialog-warning", "Started with the built-in settings", "Something kept failing with your own ones. They are still in ~/.config/den-room.", "") else if (room.st.restarts > 0) notify.say("", "The shell was restarted", "Your windows were not touched.", "");
}
var last_problem: u64 = 0;
var checked = false;
var told = false;
fn onChange() void {
    if (settings_only) return set.redraw();
    if (!started) {
        started = true;
        begin();
    }
    var sum: u64 = 17;
    for (room.st.screens.items) |s| sum = sum *% 31 +% @as(u64, @intCast(@as(i64, s.x) * 7 + @as(i64, s.y) * 11 + @as(i64, s.w) * 13 + s.h));
    if (sum != screen_sum) {
        screen_sum = sum;
        desk.place();
        card.moved();
        remote.moved();
    }
    card.changed();
    panel.redraw();
    if (!told) {
        told = true;
        // Once the panel has its place, so the card lands above it.
        run.after(500, greet, 0);
    }
    const list = room.st.problems.items;
    var h: u64 = 0;
    for (list) |p| h ^= std.hash.Wyhash.hash(1, p);
    if (h != last_problem and list.len > 0) {
        // At login nobody just changed anything: the log has it, and
        // `den-room check` tells.
        if (checked) notify.say("dialog-warning", "A line in your settings was skipped", list[0], "") else for (list) |p| std.log.warn("{s}", .{p});
    }
    checked = true;
    last_problem = h;
}
var started = false;
var screen_sum: u64 = 0;
/// The first state is in: now everything has its real size.
fn begin() void {
    panel.screens();
    desk.rebuild(false);
    desk.screens();
    ai.changed();
}
fn onScreens() void {
    if (settings_only or !started) return;
    panel.screens();
    desk.screens();
    desk.place();
}
fn onAt(name: []const u8) void {
    for (wl.outs.items) |o| if (std.mem.eql(u8, o.name, name)) {
        panel.here = o.name;
    };
}
fn onDo(line: []const u8) void {
    if (settings_only) {
        if (std.mem.startsWith(u8, line, "caught ")) set.caught(line[7..]);
        if (std.mem.startsWith(u8, line, "settings-page ")) set.show(line[14..]);
        return;
    }
    var it = std.mem.tokenizeScalar(u8, line, ' ');
    const verb = it.next() orelse return;
    const rest = std.mem.trim(u8, line[verb.len..], " ");
    const eql = std.mem.eql;
    if (eql(u8, verb, "menu")) menu.toggle();
    if (eql(u8, verb, "settings")) settings(rest);
    if (eql(u8, verb, "screenshot")) shot.take(rest);
    if (eql(u8, verb, "clipboard")) if (panel.outHere()) |o| clip.openAt(o, room.at_x, room.at_y);
    if (eql(u8, verb, "volume")) quick.volumeAct(rest);
    if (eql(u8, verb, "microphone")) quick.micMute();
    if (eql(u8, verb, "brightness")) quick.brightAct(rest);
    if (eql(u8, verb, "media")) run.spawn(if (eql(u8, rest, "next")) "playerctl next" else if (eql(u8, rest, "previous")) "playerctl previous" else "playerctl play-pause");
    if (eql(u8, verb, "resize-widget")) {
        // Also sent after a pop-up got a new size.
        wl.rezoom();
        const n = it.next() orelse return;
        const by = it.next() orelse return desk.place();
        desk.growWidget(n, std.fmt.parseInt(i32, by, 10) catch return);
    }
    if (eql(u8, verb, "carry")) panel.carry(it.next(), it.next(), it.next());
    if (eql(u8, verb, "icon-out")) desk.pickUp();
    if (eql(u8, verb, "icon-size")) desk.stepIcons(eql(u8, rest, "up"));
    if (eql(u8, verb, "power")) @import("power.zig").open();
    if (eql(u8, verb, "saver")) if (eql(u8, rest, "on")) @import("saver.zig").start() else @import("saver.zig").stop();
    if (eql(u8, verb, "notice")) {
        const cut = std.mem.indexOfScalar(u8, rest, '|') orelse rest.len;
        notify.say("dialog-warning", rest[0..cut], rest[@min(rest.len, cut + 1)..], "");
    }
    if (eql(u8, verb, "leaving")) card.leaving(rest);
    if (eql(u8, verb, "keep-screen")) card.screen(std.fmt.parseInt(i64, rest, 10) catch 0);
    if (eql(u8, verb, "hung")) card.stuck(std.fmt.parseInt(u32, rest, 10) catch return);
    if (eql(u8, verb, "share-windows")) card.windows(rest);
    if (eql(u8, verb, "launch")) run.startOn(rest, "", @import("apps.zig").strong(rest));
    if (eql(u8, verb, "window-menu")) @import("more.zig").window(std.fmt.parseInt(u32, rest, 10) catch return, room.at_x, room.at_y, false);
}
fn minute(_: usize) void {
    panel.redraw();
    desk.tick(true);
    nextMinute();
}
fn nextMinute() void {
    const t = std.time.milliTimestamp();
    run.after(60_000 - @mod(t, 60_000) + 30, minute, 0);
}
var beat: u32 = 0;
fn numbers(_: usize) void {
    beat +%= 1;
    const on_panel = has("cpu") or has("memory") or has("speed");
    if (on_panel or desk.wantsNumbers()) {
        sys.sample();
        desk.tick(false);
        if (on_panel) panel.redraw();
    }
    if (beat % 5 == 0) {
        const old = quick.link;
        quick.readLink();
        if (old != quick.link) panel.redraw();
    }
    if (beat % 15 == 0) {
        sys.slow();
        guard.battery();
        panel.redraw();
    }
    run.after(2000, numbers, 0);
}
fn has(w: []const u8) bool {
    return std.mem.indexOf(u8, look.cfg.s.panel_hidden, w) != null or std.mem.indexOf(u8, look.cfg.s.panel_right, w) != null or std.mem.indexOf(u8, look.cfg.s.panel_left, w) != null;
}

pub fn main() !u8 {
    const args = try std.process.argsAlloc(gpa);
    if (args.len == 8 and std.mem.eql(u8, args[1], "lock-words")) {
        look.load();
        try text.init(look.cfg.s.font);
        var n: [5]i32 = undefined;
        for (&n, args[3..]) |*v, a| v.* = std.math.clamp(try std.fmt.parseInt(i32, a, 10), 0, 16000);
        n[2] = std.math.clamp(n[2], 1, 4);
        try @import("words.zig").write(args[2], n);
        return 0;
    }
    // A command of the user's own, at login or behind a shortcut. The window
    // manager does not know the installed programs; this does.
    if (args.len == 3 and std.mem.eql(u8, args[1], "start")) {
        const cmd = if (@import("apps.zig").strong(args[2])) common.gpu.on(gpa, args[2]) else args[2];
        run.exec(try gpa.dupeZ(u8, cmd));
    }
    if (args.len == 2 and std.mem.eql(u8, args[1], "choose-screen")) return remote.chooser();
    var page: []const u8 = "";
    for (args[1..]) |a| {
        if (std.mem.eql(u8, a, "--safe")) conf.safe_mode = true else if (std.mem.eql(u8, a, "settings")) settings_only = true else page = a;
    }
    posix.sigaction(posix.SIG.PIPE, &.{ .handler = .{ .handler = posix.SIG.IGN }, .mask = posix.sigemptyset(), .flags = 0 }, null);
    if (!settings_only) _ = posix.prctl(.SET_PDEATHSIG, .{posix.SIG.TERM}) catch 0;
    _ = c.setlocale(c.LC_TIME, "");
    look.load();
    try text.init(look.cfg.s.font);
    room.on_change = onChange;
    room.on_do = onDo;
    room.on_at = onAt;
    wl.zoom = desk.zoomOf;
    wl.zooms = zooms;
    wl.zoomed = zoomed;
    wl.screen = desk.sizeOf;
    try wl.connect(onScreens);
    if (wl.layer_shell == null) return error.NotDenRoom;
    room.connect() catch |e| if (!settings_only) return e;
    if (!conf.safe_mode or settings_only) {
        const d = conf.path(gpa, "");
        @import("save.zig").makeAll(d) catch {};
        watch_cfg = watchDir(d);
        if (watch_cfg >= 0) {
            const t = conf.path(gpa, "themes");
            std.fs.cwd().makePath(t) catch {};
            _ = posix.inotify_add_watch(watch_cfg, t, std.os.linux.IN.CLOSE_WRITE | std.os.linux.IN.MOVED_TO) catch {};
            run.watch(watch_cfg, onConfig, 0);
        }
    }
    if (settings_only) try set.open(page) else {
        sys.sample();
        sys.slow();
        if (bus.session.open(false)) {
            notify.init();
            tray.init();
            remote.init();
            bus.session.work();
        }
        clip.init();
        @import("tasks.zig").init();
        quick.init();
        agent.init();
        guard.programs();
        watchDesk();
        nextMinute();
        run.after(1000, numbers, 0);
    }
    try loop();
    return 0;
}
fn loop() !void {
    var fds: std.ArrayList(posix.pollfd) = .empty;
    while (true) {
        wl.sweep();
        while (c.wl_display_prepare_read(wl.display) != 0) {
            if (c.wl_display_dispatch_pending(wl.display) < 0) return;
        }
        // Closing a surface while handling the events above.
        wl.sweep();
        _ = c.wl_display_flush(wl.display);
        fds.clearRetainingCapacity();
        const IN = posix.POLL.IN;
        try fds.append(gpa, .{ .fd = c.wl_display_get_fd(wl.display), .events = IN, .revents = 0 });
        try fds.append(gpa, .{ .fd = room.fd, .events = IN, .revents = 0 });
        const nw = run.watches.items.len;
        for (run.watches.items) |w| try fds.append(gpa, .{ .fd = w.fd, .events = IN, .revents = 0 });
        for (run.jobs.items) |j| try fds.append(gpa, .{ .fd = j.fd, .events = IN, .revents = 0 });
        var wait = run.tick();
        if (wl.repeat_at != 0) {
            const r: i32 = @intCast(std.math.clamp(wl.repeat_at - std.time.milliTimestamp(), 0, 1000));
            wait = if (wait < 0) r else @min(wait, r);
        }
        // A timer may have asked for something to be drawn or stopped.
        if (run.watches.items.len != nw or fds.items.len != 2 + nw + run.jobs.items.len) wait = 0;
        _ = c.wl_display_flush(wl.display);
        _ = posix.poll(fds.items, wait) catch 0;
        const f = fds.items;
        if (f[0].revents != 0) {
            if (c.wl_display_read_events(wl.display) < 0) return;
        } else c.wl_display_cancel_read(wl.display);
        if (c.wl_display_dispatch_pending(wl.display) < 0) return;
        if (f[1].revents != 0 and !room.read()) {
            if (!settings_only) return;
            posix.close(room.fd);
            room.fd = -1;
        }
        // Handlers can add and remove these, so each is looked up again.
        for (f[2..]) |p| if (p.revents != 0) {
            const w = for (run.watches.items) |w| {
                if (w.fd == p.fd) break w;
            } else null;
            if (w) |x| {
                x.f(x.ctx);
                continue;
            }
            for (run.jobs.items) |j| if (j.fd == p.fd) {
                run.ready(j);
                break;
            };
        };
        wl.repeat();
        if (settings_only and set.gone) return;
    }
}
test {
    std.testing.refAllDecls(@This());
}
