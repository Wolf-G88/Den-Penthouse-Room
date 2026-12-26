//! A mouse and a keyboard that we move for a program in remote control. They
//! exist only while one is, and let go of everything when it ends.
const std = @import("std");
const wl = @import("wl.zig");
const c = wl.c;
const room = @import("room.zig");
const posix = std.posix;
const gpa = std.heap.c_allocator;

var mouse: ?*c.zwlr_virtual_pointer_v1 = null;
var keys: ?*c.zwp_virtual_keyboard_v1 = null;
var state: ?*c.xkb_state = null;
/// The keymap `keys` has, as text, and the count it was taken at.
var text: []const u8 = "";
var seen: u32 = 0;
var down: std.ArrayList(u32) = .empty;
var held: std.ArrayList(u32) = .empty;

fn now() u32 {
    return @truncate(@as(u64, @bitCast(std.time.milliTimestamp())));
}
fn fixed(v: f64) c.wl_fixed_t {
    return @intFromFloat(@round(std.math.clamp(v, -100_000, 100_000) * 256));
}
pub fn able() bool {
    return wl.hand_mouse != null and wl.hand_keys != null and wl.seat != null;
}
pub fn take() void {
    if (mouse == null) if (wl.hand_mouse) |m| {
        mouse = c.zwlr_virtual_pointer_manager_v1_create_virtual_pointer(m, wl.seat);
    };
    if (keys == null) if (wl.hand_keys) |m| {
        keys = c.zwp_virtual_keyboard_manager_v1_create_virtual_keyboard(m, wl.seat);
        seen = wl.keymaps -% 1;
        sameKeys();
    };
}
pub fn letGo() void {
    if (mouse) |m| {
        for (held.items) |b| c.zwlr_virtual_pointer_v1_button(m, now(), b, 0);
        c.zwlr_virtual_pointer_v1_frame(m);
        c.zwlr_virtual_pointer_v1_destroy(m);
    }
    if (keys) |k| {
        if (state != null) while (down.pop()) |code| {
            c.zwp_virtual_keyboard_v1_key(k, now(), code, 0);
            _ = c.xkb_state_update_key(state, code + 8, c.XKB_KEY_UP);
            tellMods(k);
        };
        c.zwp_virtual_keyboard_v1_destroy(k);
    }
    if (state) |s| c.xkb_state_unref(s);
    if (text.len > 0) gpa.free(text);
    mouse = null;
    keys = null;
    state = null;
    text = "";
    held.clearRetainingCapacity();
    down.clearRetainingCapacity();
}
/// Gives our keyboard the layout of the real one. Its keymap also comes back
/// to us each time ours is used, so an equal one is left alone.
fn sameKeys() void {
    const k = keys orelse return;
    if (seen == wl.keymaps) return;
    seen = wl.keymaps;
    const km = wl.keymap orelse return;
    const s = c.xkb_keymap_get_as_string(km, c.XKB_KEYMAP_FORMAT_TEXT_V1) orelse return;
    defer c.free(s);
    const t = std.mem.span(s);
    if (std.mem.eql(u8, t, text)) return;
    const fd = posix.memfd_create("den-room-keys", std.os.linux.MFD.CLOEXEC) catch return;
    defer posix.close(fd);
    const f: std.fs.File = .{ .handle = fd };
    f.writeAll(t[0 .. t.len + 1]) catch return;
    const fresh = c.xkb_state_new(km) orelse return;
    const copy = gpa.dupe(u8, t) catch return c.xkb_state_unref(fresh);
    if (state) |o| c.xkb_state_unref(o);
    if (text.len > 0) gpa.free(text);
    state = fresh;
    text = copy;
    c.zwp_virtual_keyboard_v1_keymap(k, c.WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1, fd, @intCast(t.len + 1));
    for (down.items) |code| _ = c.xkb_state_update_key(state, code + 8, c.XKB_KEY_DOWN);
}
/// Which of the user's layouts is in use, from 0.
fn layout() u32 {
    return room.st.layout -| 1;
}
fn tellMods(k: *c.zwp_virtual_keyboard_v1) void {
    const get = c.xkb_state_serialize_mods;
    c.zwp_virtual_keyboard_v1_modifiers(k, get(state, c.XKB_STATE_MODS_DEPRESSED), get(state, c.XKB_STATE_MODS_LATCHED), get(state, c.XKB_STATE_MODS_LOCKED), layout());
}
pub fn key(code: u32, press: bool) void {
    const k = keys orelse return;
    // The highest key number there is; more would only be a mistake.
    if (code == 0 or code > 767) return;
    sameKeys();
    if (state == null) return;
    const at = std.mem.indexOfScalar(u32, down.items, code);
    if (press == (at != null)) return;
    if (at) |i| _ = down.swapRemove(i) else down.append(gpa, code) catch return;
    c.zwp_virtual_keyboard_v1_key(k, now(), code, @intFromBool(press));
    _ = c.xkb_state_update_key(state, code + 8, if (press) c.XKB_KEY_DOWN else c.XKB_KEY_UP);
    tellMods(k);
}
/// Presses the key that types this letter, with Shift where it needs that.
pub fn sym(want: u32, press: bool) void {
    sameKeys();
    const km = wl.keymap orelse return;
    var level: u32 = 0;
    while (level < 2) : (level += 1) {
        var code = c.xkb_keymap_min_keycode(km);
        const last = c.xkb_keymap_max_keycode(km);
        while (code <= last) : (code += 1) {
            if (code < 9) continue;
            var syms: [*c]const c.xkb_keysym_t = undefined;
            const n = c.xkb_keymap_key_get_syms_by_level(km, code, layout(), level, &syms);
            if (n != 1 or syms[0] != want) continue;
            if (level == 1 and press) key(c.KEY_LEFTSHIFT, true);
            key(code - 8, press);
            if (level == 1 and !press) key(c.KEY_LEFTSHIFT, false);
            return;
        }
    }
}
/// Moves to a spot of the whole desktop, all screens together.
pub fn moveTo(x: f64, y: f64) void {
    const m = mouse orelse return;
    const b = box() orelse return;
    const part = 64;
    const w: u32 = @intCast(b[2] * part);
    const h: u32 = @intCast(b[3] * part);
    const px = std.math.clamp((x - @as(f64, @floatFromInt(b[0]))) * part, 0, @as(f64, @floatFromInt(w)));
    const py = std.math.clamp((y - @as(f64, @floatFromInt(b[1]))) * part, 0, @as(f64, @floatFromInt(h)));
    c.zwlr_virtual_pointer_v1_motion_absolute(m, now(), @intFromFloat(px), @intFromFloat(py), w, h);
    c.zwlr_virtual_pointer_v1_frame(m);
}
fn box() ?[4]i32 {
    var x0: i32 = std.math.maxInt(i32);
    var y0 = x0;
    var x1: i32 = std.math.minInt(i32);
    var y1 = x1;
    for (room.st.screens.items) |s| if (!s.off) {
        x0 = @min(x0, s.x);
        y0 = @min(y0, s.y);
        x1 = @max(x1, s.x + s.w);
        y1 = @max(y1, s.y + s.h);
    };
    return if (x1 > x0 and y1 > y0) .{ x0, y0, x1 - x0, y1 - y0 } else null;
}
pub fn moveBy(x: f64, y: f64) void {
    const m = mouse orelse return;
    c.zwlr_virtual_pointer_v1_motion(m, now(), fixed(x), fixed(y));
    c.zwlr_virtual_pointer_v1_frame(m);
}
pub fn button(b: u32, press: bool) void {
    const m = mouse orelse return;
    const at = std.mem.indexOfScalar(u32, held.items, b);
    if (press == (at != null)) return;
    if (at) |i| _ = held.swapRemove(i) else held.append(gpa, b) catch return;
    c.zwlr_virtual_pointer_v1_button(m, now(), b, @intFromBool(press));
    c.zwlr_virtual_pointer_v1_frame(m);
}
/// Smooth scrolling, as by a touchpad.
pub fn scroll(x: f64, y: f64, last: bool) void {
    const m = mouse orelse return;
    c.zwlr_virtual_pointer_v1_axis_source(m, c.WL_POINTER_AXIS_SOURCE_FINGER);
    for ([_]f64{ y, x }, 0..) |v, axis| {
        if (v != 0) c.zwlr_virtual_pointer_v1_axis(m, now(), @intCast(axis), fixed(v));
        if (last) c.zwlr_virtual_pointer_v1_axis_stop(m, now(), @intCast(axis));
    }
    c.zwlr_virtual_pointer_v1_frame(m);
}
/// Notches of a wheel. Axis 0 is up and down, 1 is sideways.
pub fn wheel(axis: u32, notches: i32) void {
    const m = mouse orelse return;
    if (axis > 1 or notches == 0) return;
    const n = std.math.clamp(notches, -100, 100);
    c.zwlr_virtual_pointer_v1_axis_source(m, c.WL_POINTER_AXIS_SOURCE_WHEEL);
    c.zwlr_virtual_pointer_v1_axis_discrete(m, now(), axis, fixed(@floatFromInt(n * 15)), n);
    c.zwlr_virtual_pointer_v1_frame(m);
}
