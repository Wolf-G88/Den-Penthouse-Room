//! Small things the shell looks after by itself: a battery that runs low, and
//! how programs made for GNOME look.
const std = @import("std");
const look = @import("look.zig");
const sys = @import("sys.zig");
const notify = @import("notify.zig");
const run = @import("run.zig");
const common = @import("common");

/// 0 while there is enough, then one more with each message.
var told: u2 = 0;
/// Called after the battery was read.
pub fn battery() void {
    const b = sys.battery orelse return;
    const n = warn(&told, b.pct, b.charging, look.cfg.s.battery_low) orelse return;
    var t: [80]u8 = undefined;
    const left = std.fmt.bufPrint(&t, "{d}% left. {s}", .{ b.pct, if (n == 1) "Plug the computer in soon." else "Plug it in now or save your work: it can switch off any moment." }) catch "";
    notify.warn("battery-caution", if (n == 1) "The battery is running low" else "The battery is almost empty", left);
}
/// Which message is due: 1 when it gets low, 2 when it is almost empty.
fn warn(state: *u2, pct: anytype, charging: bool, low: i32) ?u2 {
    if (charging or low <= 0 or pct > low + 2) state.* = 0;
    if (charging or low <= 0 or pct > low) return null;
    const n: u2 = if (pct <= @max(1, @divTrunc(low, 3))) 2 else 1;
    if (n <= state.*) return null;
    state.* = n;
    return n;
}
test warn {
    const t = std.testing;
    var s: u2 = 0;
    try t.expectEqual(null, warn(&s, @as(i32, 50), false, 15));
    try t.expectEqual(1, warn(&s, @as(i32, 15), false, 15).?);
    try t.expectEqual(null, warn(&s, @as(i32, 14), false, 15));
    try t.expectEqual(2, warn(&s, @as(i32, 5), false, 15).?);
    try t.expectEqual(null, warn(&s, @as(i32, 4), false, 15));
    try t.expectEqual(null, warn(&s, @as(i32, 4), true, 15));
    try t.expectEqual(2, warn(&s, @as(i32, 4), false, 15).?);
    s = 0;
    try t.expectEqual(null, warn(&s, @as(i32, 4), false, 0));
}

/// Programs made with GTK are told dark or light. Dark, with all window
/// buttons, is what the package sets up for this desktop alone, so only light
/// has to be written down, and only what was written here is taken back.
pub fn programs() void {
    if (common.conf.safe_mode) return;
    const light = switch (look.cfg.s.apps_look) {
        .theme => common.theme.contrast(look.th.surface, 0) > common.theme.contrast(look.th.surface, 0xffffff),
        .light => true,
        .dark => false,
    };
    if (was) |w| if (w == light) return;
    was = light;
    run.spawn(if (light)
        \\command -v gsettings >/dev/null || exit 0
        \\k=org.gnome.desktop.interface
        \\gsettings set $k color-scheme prefer-light; gsettings set $k gtk-theme Adwaita
    else
        \\command -v gsettings >/dev/null || exit 0
        \\k=org.gnome.desktop.interface
        \\[ "$(gsettings get $k color-scheme 2>/dev/null)" = "'prefer-light'" ] || exit 0
        \\gsettings reset $k color-scheme; [ "$(gsettings get $k gtk-theme)" != "'Adwaita'" ] || gsettings reset $k gtk-theme
    );
}
var was: ?bool = null;
