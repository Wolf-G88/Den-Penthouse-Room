//! What shortcuts, the panel and `den-room do ...` can ask for.
const std = @import("std");
const S = @import("server.zig");
const view = @import("view.zig");
const View = view.View;
const overview = @import("overview.zig");
const output = @import("output.zig");
const ipc = @import("ipc.zig");
const lock = @import("lock.zig");
const main = @import("main.zig");
const conf = @import("common").conf;
const c = @import("c.zig").c;
const input = @import("input.zig");
const leave = @import("leave.zig");
const trial = @import("trial.zig");
const zoom = @import("zoom.zig");

fn deskArg(a: []const u8) ?usize {
    const n = S.desks();
    if (std.mem.eql(u8, a, "next")) return (S.desk + 1) % n;
    if (std.mem.eql(u8, a, "previous")) return (S.desk + n - 1) % n;
    const i = std.fmt.parseInt(usize, a, 10) catch return null;
    return if (i >= 1 and i <= n) i - 1 else null;
}

/// Where a snap key takes a window from where it is.
pub fn snapNext(at: view.Place, dir: enum { left, right, up, down }) ?view.Place {
    return switch (dir) {
        .left => switch (at) {
            .right => .free,
            .top_right => .top_left,
            .bottom_right => .bottom_left,
            .top_left, .bottom_left => at,
            else => .left,
        },
        .right => switch (at) {
            .left => .free,
            .top_left => .top_right,
            .bottom_left => .bottom_right,
            .top_right, .bottom_right => at,
            else => .right,
        },
        .up => switch (at) {
            .left => .top_left,
            .right => .top_right,
            .bottom_left => .left,
            .bottom_right => .right,
            else => .max,
        },
        .down => switch (at) {
            .left => .bottom_left,
            .right => .bottom_right,
            .top_left => .left,
            .top_right => .right,
            .bottom_left, .bottom_right => at,
            .max => .free,
            .free => null,
        },
    };
}

var shown_desktop: std.ArrayList(u32) = .empty;

/// Returns false for an action that does not exist.
pub fn run(line: []const u8) void {
    _ = tryRun(line);
}
pub fn tryRun(line: []const u8) bool {
    var it = std.mem.tokenizeScalar(u8, line, ' ');
    const verb = it.next() orelse return false;
    const arg = it.next() orelse "";
    const eql = std.mem.eql;
    if (eql(u8, verb, "run")) {
        const cmd = std.mem.trim(u8, line[@min(line.len, std.mem.indexOf(u8, line, "run").? + 3)..], " ");
        if (cmd.len == 0) return false;
        S.spawnOwn(cmd);
        return true;
    }
    const act = std.meta.stringToEnum(enum { files, terminal, tasks, close, minimize, maximize, fullscreen, snap, desktop, send, overview, @"switch", @"switch-back", @"show-desktop", night, @"screens-off", lock, @"restart-shell", reload, logout, @"focus-next", menu, settings, screenshot, clipboard, volume, microphone, brightness, media, power, @"window-menu", @"resize-widget", restart, @"shut-down", stay, @"leave-anyway", saver, launch, layout, @"try-screen", @"keep-screen", @"undo-screen", @"catch-keys", magnify, sticky, @"settings-page", sleep, hibernate }, verb) orelse return false;
    if (overview.active()) switch (act) {
        .overview, .@"switch", .@"switch-back" => {},
        else => overview.close(),
    };
    const f = S.focused;
    switch (act) {
        .files => {
            // Without Den Penthouse the system's own choice opens instead.
            var buf: [1024]u8 = undefined;
            S.spawn(conf.filesCommand(&buf, S.cfg.s.apps_files, "\"$HOME\""));
        },
        .terminal => S.spawn(terminal()),
        .tasks => {
            var buf: [1024]u8 = undefined;
            const cmd = S.cfg.s.apps_tasks;
            const name = cmd[0 .. std.mem.indexOfScalar(u8, cmd, ' ') orelse cmd.len];
            // One is enough: the open one comes to the front.
            for (S.views.items) |v| if (eql(u8, v.appId(), std.fs.path.basename(name))) {
                view.focus(v, true);
                return true;
            };
            S.spawn(std.fmt.bufPrint(&buf, "command -v {s} >/dev/null && exec {s}; for t in plasma-systemmonitor gnome-system-monitor mate-system-monitor xfce4-taskmanager; do command -v $t >/dev/null && exec $t; done; exec gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications --method org.freedesktop.Notifications.Notify 'Den Penthouse Room' 'uint32 0' '' 'No task manager is installed' 'Den Task Manager is the one used here. Another can be chosen in Settings, Other programs.' '@as []' '@a{{sv}} {{}}' 'int32 8000'", .{ name, cmd }) catch cmd);
        },
        .close => if (f) |v| v.close(),
        .minimize => if (f) |v| v.setMinimized(true),
        .maximize => if (f) |v| v.toggleMax(),
        .fullscreen => if (f) |v| v.setFull(!v.full),
        .snap => {
            const v = f orelse return true;
            const place = if (eql(u8, arg, "left")) snapNext(v.place, .left) else if (eql(u8, arg, "right")) snapNext(v.place, .right) else if (eql(u8, arg, "up")) snapNext(v.place, .up) else if (eql(u8, arg, "down")) snapNext(v.place, .down) else return false;
            if (v.full) return true;
            if (place) |p| v.setPlace(p) else v.setMinimized(true);
        },
        .desktop => view.showDesk(deskArg(arg) orelse return false),
        .send => {
            const d = deskArg(arg) orelse return false;
            const v = f orelse return true;
            v.moveToDesk(d);
            view.focus(v, true);
        },
        .overview => overview.toggle(),
        .@"switch", .@"focus-next" => overview.cycle(false),
        .@"switch-back" => overview.cycle(true),
        .@"show-desktop" => showDesktop(),
        .night => {
            const on = !output.nightOn();
            conf.set("room.conf", "night.mode", if (on) "on" else "off") catch {};
            S.cfg.s.night_mode = if (on) .on else .off;
            output.updateNight();
        },
        .@"screens-off" => output.sleep(true),
        .lock => lock.ask(),
        .@"restart-shell" => main.restartShell(),
        .reload => main.reload(),
        .logout => leave.ask(.logout),
        .restart => leave.ask(.restart),
        .@"shut-down" => leave.ask(.@"shut-down"),
        .sleep => @import("machine.zig").do(.sleep),
        .hibernate => @import("machine.zig").do(.hibernate),
        .stay, .@"leave-anyway" => leave.answer(act == .@"leave-anyway"),
        .saver => input.saverOn(),
        .layout => input.nextLayout(arg),
        .@"try-screen" => trial.begin(arg, std.mem.trim(u8, line[@min(line.len, std.mem.indexOfScalarPos(u8, line, 0, '=') orelse line.len)..], "= ")),
        .@"keep-screen", .@"undo-screen" => trial.end(act == .@"keep-screen"),
        .@"catch-keys" => input.catchKeys(!eql(u8, arg, "off")),
        .magnify => zoom.step(arg),
        .sticky => {
            const on = !S.cfg.s.keyboard_sticky;
            conf.set("room.conf", "keyboard.sticky", if (on) "yes" else "no") catch {};
            S.cfg.s.keyboard_sticky = on;
        },
        // The rest is drawn by the shell.
        .menu, .settings, .screenshot, .clipboard, .volume, .microphone, .brightness, .media, .power, .@"window-menu", .@"resize-widget", .launch, .@"settings-page" => {
            var b: [300]u8 = undefined;
            if (act == .screenshot and eql(u8, arg, "window")) {
                const v = f orelse return true;
                const o = v.output() orelse return true;
                const t = v.barH();
                ipc.tell(std.fmt.bufPrint(&b, "do screenshot window {s} {d} {d} {d} {d}", .{ o.out.name, v.box.x - o.full.x, v.box.y - t - o.full.y, v.box.width, v.box.height + t }) catch return false);
                return true;
            }
            ipc.tell(std.fmt.bufPrint(&b, "do {s}", .{line}) catch return false);
        },
    }
    return true;
}

fn showDesktop() void {
    var any = false;
    for (S.views.items) |v| any = any or v.visible();
    if (any) {
        shown_desktop.clearRetainingCapacity();
        var i = S.views.items.len;
        while (i > 0) {
            i -= 1;
            const v = S.views.items[i];
            if (!v.visible()) continue;
            shown_desktop.append(S.gpa, v.id) catch {};
        }
        for (shown_desktop.items) |id| if (view.byId(id)) |v| v.setMinimized(true);
        return;
    }
    for (shown_desktop.items) |id| if (view.byId(id)) |v| {
        if (v.desk == S.desk) view.focus(v, true);
    };
    shown_desktop.clearRetainingCapacity();
}

/// The user's terminal, or the first one installed.
fn terminal() []const u8 {
    if (S.cfg.s.apps_terminal.len > 0) return S.cfg.s.apps_terminal;
    return conf.any_terminal;
}

test "snap keys walk the quarters and back" {
    const t = std.testing;
    try t.expectEqual(view.Place.left, snapNext(.free, .left).?);
    try t.expectEqual(view.Place.top_left, snapNext(.left, .up).?);
    try t.expectEqual(view.Place.top_right, snapNext(.top_left, .right).?);
    try t.expectEqual(view.Place.right, snapNext(.top_right, .down).?);
    try t.expectEqual(view.Place.free, snapNext(.right, .left).?);
    try t.expect(snapNext(.free, .down) == null);
}
