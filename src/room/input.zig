//! Mouse, keyboard, focus, and dragging windows around.
const std = @import("std");
const C = @import("c.zig");
const c = C.c;
const hook = C.hook;
const S = @import("server.zig");
const view = @import("view.zig");
const ipc = @import("ipc.zig");
const View = view.View;
const Layer = @import("layer.zig").Layer;
const output = @import("output.zig");
const power = @import("power.zig");
const overview = @import("overview.zig");
const actions = @import("actions.zig");
const keys = @import("keys.zig");
const touch = @import("touch.zig");
const zoom = @import("zoom.zig");
const conf = @import("common").conf;
const gpa = S.gpa;

const zl = std.mem.zeroes(c.wl_listener);
/// wlroots insists that nobody listens any more when it is taken down.
pub fn letGo() void {
    touch.letGo();
    C.unhookAll(&links);
}
var links = struct {
    new: c.wl_listener = zl,
    motion: c.wl_listener = zl,
    motion_abs: c.wl_listener = zl,
    button: c.wl_listener = zl,
    axis: c.wl_listener = zl,
    frame: c.wl_listener = zl,
    set_cursor: c.wl_listener = zl,
    shape: c.wl_listener = zl,
    selection: c.wl_listener = zl,
    copied: c.wl_listener = zl,
    primary: c.wl_listener = zl,
    ask_drag: c.wl_listener = zl,
    drag: c.wl_listener = zl,
    drag_end: c.wl_listener = zl,
    vkbd: c.wl_listener = zl,
    vptr: c.wl_listener = zl,
    constraint: c.wl_listener = zl,
    inhibit: c.wl_listener = zl,
    kfocus: c.wl_listener = zl,
}{};

pub var binds: keys.Keys = undefined;
var relative: *c.wlr_relative_pointer_manager_v1 = undefined;
var constraints: *c.wlr_pointer_constraints_v1 = undefined;
var idle: *c.wlr_idle_notifier_v1 = undefined;
var inhibitors: *c.wlr_idle_inhibit_manager_v1 = undefined;
var idle_timer: *c.wl_event_source = undefined;
/// Every real keyboard feeds this one, so shortcuts and layouts are shared.
var group: *c.wlr_keyboard_group = undefined;
var devices: std.ArrayList(*Device) = .empty;

pub fn init() void {
    binds = keys.load();
    hook(&links, "new", &S.backend.events.new_input, onNew);
    hook(&links, "motion", &S.cursor.events.motion, onMotion);
    hook(&links, "motion_abs", &S.cursor.events.motion_absolute, onMotionAbs);
    hook(&links, "button", &S.cursor.events.button, onButton);
    hook(&links, "axis", &S.cursor.events.axis, onAxis);
    hook(&links, "frame", &S.cursor.events.frame, onFrame);
    hook(&links, "set_cursor", &S.seat.events.request_set_cursor, onSetCursor);
    hook(&links, "selection", &S.seat.events.request_set_selection, onSelection);
    hook(&links, "copied", &S.seat.events.set_selection, onCopied);
    hook(&links, "primary", &S.seat.events.request_set_primary_selection, onPrimary);
    hook(&links, "ask_drag", &S.seat.events.request_start_drag, onAskDrag);
    hook(&links, "drag", &S.seat.events.start_drag, onDrag);
    hook(&links, "kfocus", &S.seat.keyboard_state.events.focus_change, onKeyFocus);
    const sm: *c.wlr_cursor_shape_manager_v1 = c.wlr_cursor_shape_manager_v1_create(S.display, 1);
    hook(&links, "shape", &sm.events.request_set_shape, onShape);
    const vk: *c.wlr_virtual_keyboard_manager_v1 = c.wlr_virtual_keyboard_manager_v1_create(S.display);
    hook(&links, "vkbd", &vk.events.new_virtual_keyboard, onVirtualKeyboard);
    const vp: *c.wlr_virtual_pointer_manager_v1 = c.wlr_virtual_pointer_manager_v1_create(S.display);
    hook(&links, "vptr", &vp.events.new_virtual_pointer, onVirtualPointer);
    relative = c.wlr_relative_pointer_manager_v1_create(S.display);
    constraints = c.wlr_pointer_constraints_v1_create(S.display);
    hook(&links, "constraint", &constraints.events.new_constraint, onConstraint);
    idle = c.wlr_idle_notifier_v1_create(S.display);
    inhibitors = c.wlr_idle_inhibit_v1_create(S.display);
    hook(&links, "inhibit", &inhibitors.events.new_inhibitor, onInhibit);
    idle_timer = c.wl_event_loop_add_timer(S.loop, idleTick, null).?;

    group = c.wlr_keyboard_group_create();
    const kb = &group.keyboard;
    setKeymap(kb);
    main_kb = gpa.create(Keyboard) catch @panic("oom");
    main_kb.* = .{ .kb = kb };
    hook(main_kb, "l_key", &kb.events.key, Keyboard.onKey);
    hook(main_kb, "l_mods", &kb.events.modifiers, Keyboard.onMods);
    c.wlr_seat_set_keyboard(S.seat, kb);
    touch.init();
    caps();
    active();
}
fn caps() void {
    var can: u32 = c.WL_SEAT_CAPABILITY_POINTER | c.WL_SEAT_CAPABILITY_KEYBOARD;
    for (devices.items) |d| if (d.dev.type == c.WLR_INPUT_DEVICE_TOUCH) {
        can |= c.WL_SEAT_CAPABILITY_TOUCH;
    };
    if (S.seat.capabilities != can) c.wlr_seat_set_capabilities(S.seat, can);
}

fn setKeymap(kb: *c.wlr_keyboard) void {
    const s = &S.cfg.s;
    const ctx = c.xkb_context_new(c.XKB_CONTEXT_NO_FLAGS) orelse return;
    defer c.xkb_context_unref(ctx);
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const z = struct {
        fn z(a: std.mem.Allocator, v: []const u8) [*c]const u8 {
            return if (v.len == 0) null else (a.dupeZ(u8, v) catch return null).ptr;
        }
    }.z;
    // Without a choice of its own the room uses the system's (/etc/default/keyboard).
    var lay = s.keyboard_layout;
    var variant = s.keyboard_variant;
    var opts = s.keyboard_options;
    if (lay.len == 0) if (std.fs.cwd().readFileAlloc(ar.allocator(), "/etc/default/keyboard", 4096)) |t| {
        var it = std.mem.splitScalar(u8, t, '\n');
        while (it.next()) |raw| {
            const ln = @import("common").conf.split(raw) orelse continue;
            const v = std.mem.trim(u8, ln.value, "\"'");
            if (std.mem.eql(u8, ln.key, "XKBLAYOUT")) lay = v;
            if (std.mem.eql(u8, ln.key, "XKBVARIANT")) variant = v;
            if (std.mem.eql(u8, ln.key, "XKBOPTIONS") and opts.len == 0) opts = v;
        }
    } else |_| {};
    const names: c.xkb_rule_names = .{ .rules = null, .model = null, .layout = z(ar.allocator(), lay), .variant = z(ar.allocator(), variant), .options = z(ar.allocator(), opts) };
    const map = c.xkb_keymap_new_from_names(ctx, &names, c.XKB_KEYMAP_COMPILE_NO_FLAGS) orelse c.xkb_keymap_new_from_names(ctx, null, c.XKB_KEYMAP_COMPILE_NO_FLAGS) orelse return;
    defer c.xkb_keymap_unref(map);
    if (kb == &group.keyboard) {
        // Which layouts there are, for the sign on the panel.
        gpa.free(layouts);
        layouts = gpa.dupe(u8, if (lay.len == 0) "us" else lay) catch "";
        layout_count = c.xkb_keymap_num_layouts(map);
    }
    _ = c.wlr_keyboard_set_keymap(kb, map);
    c.wlr_keyboard_set_repeat_info(kb, s.keyboard_rate, s.keyboard_delay);
}

/// The keyboard layouts as the user named them, "us,de", and the one in use.
pub var layouts: []const u8 = "";
var layout_count: u32 = 1;
pub fn layoutNow() u32 {
    return group.keyboard.modifiers.group;
}
/// `next`, `previous` or a number from 1.
pub fn nextLayout(arg: []const u8) void {
    if (layout_count < 2) return;
    const at_ = layoutNow() % layout_count;
    const n = std.fmt.parseInt(u32, arg, 10) catch 0;
    useLayout(if (n >= 1 and n <= layout_count) n - 1 else if (std.mem.eql(u8, arg, "previous")) (at_ + layout_count - 1) % layout_count else (at_ + 1) % layout_count);
}
fn useLayout(n: u32) void {
    // One keyboard of the group takes the others along.
    const kb = for (devices.items) |d| {
        if (d.dev.type == c.WLR_INPUT_DEVICE_KEYBOARD) break c.wlr_keyboard_from_input_device(d.dev);
    } else &group.keyboard;
    const m = kb.*.modifiers;
    c.wlr_keyboard_notify_modifiers(kb, m.depressed, m.latched, m.locked, n);
}

pub fn reload() void {
    const was = layoutNow();
    defer if (was > 0 and was < layout_count) useLayout(was);
    var old = binds;
    binds = keys.load();
    old.arena.deinit();
    setKeymap(&group.keyboard);
    for (devices.items) |d| {
        if (d.dev.type == c.WLR_INPUT_DEVICE_KEYBOARD) {
            // Members must match the group's layout, so they join again.
            const kb = c.wlr_keyboard_from_input_device(d.dev);
            c.wlr_keyboard_group_remove_keyboard(group, kb);
            setKeymap(kb);
            _ = c.wlr_keyboard_group_add_keyboard(group, kb);
        } else tune(d.dev);
    }
    active();
}

const Device = struct {
    dev: *c.wlr_input_device,
    l_destroy: c.wl_listener = zl,
    l_switch: c.wl_listener = zl,
    fn onSwitch(_: *Device, data: ?*anyopaque) void {
        const e: *c.wlr_switch_toggle_event = @ptrCast(@alignCast(data));
        if (e.switch_type == c.WLR_SWITCH_TYPE_LID) power.lid(e.switch_state == c.WLR_SWITCH_STATE_ON);
    }
    fn onDestroy(d: *Device, _: ?*anyopaque) void {
        C.unhookAll(d);
        for (devices.items, 0..) |x, i| if (x == d) {
            _ = devices.swapRemove(i);
            break;
        };
        gpa.destroy(d);
        if (!S.quitting) caps();
    }
};
fn onNew(_: *@TypeOf(links), data: ?*anyopaque) void {
    addDevice(@ptrCast(@alignCast(data)));
}
fn addDevice(dev: *c.wlr_input_device) void {
    const d = gpa.create(Device) catch return;
    d.* = .{ .dev = dev };
    devices.append(gpa, d) catch return;
    hook(d, "l_destroy", &dev.events.destroy, Device.onDestroy);
    switch (dev.type) {
        c.WLR_INPUT_DEVICE_KEYBOARD => {
            const kb = c.wlr_keyboard_from_input_device(dev);
            setKeymap(kb);
            _ = c.wlr_keyboard_group_add_keyboard(group, kb);
        },
        c.WLR_INPUT_DEVICE_POINTER, c.WLR_INPUT_DEVICE_TOUCH, c.WLR_INPUT_DEVICE_TABLET => {
            tune(dev);
            c.wlr_cursor_attach_input_device(S.cursor, dev);
            caps();
        },
        c.WLR_INPUT_DEVICE_SWITCH => hook(d, "l_switch", &c.wlr_switch_from_input_device(dev).*.events.toggle, Device.onSwitch),
        else => {},
    }
}
fn tune(dev: *c.wlr_input_device) void {
    if (!c.wlr_input_device_is_libinput(dev)) return;
    const h = c.wlr_libinput_get_device_handle(dev) orelse return;
    const s = &S.cfg.s;
    const pad = c.libinput_device_config_tap_get_finger_count(h) > 0;
    if (pad) {
        _ = c.libinput_device_config_tap_set_enabled(h, if (s.touchpad_tap) c.LIBINPUT_CONFIG_TAP_ENABLED else c.LIBINPUT_CONFIG_TAP_DISABLED);
        _ = c.libinput_device_config_dwt_set_enabled(h, c.LIBINPUT_CONFIG_DWT_ENABLED);
    }
    if (c.libinput_device_config_scroll_has_natural_scroll(h) != 0)
        _ = c.libinput_device_config_scroll_set_natural_scroll_enabled(h, @intFromBool(if (pad) s.touchpad_natural else s.mouse_natural));
    if (c.libinput_device_config_accel_is_available(h) != 0) _ = c.libinput_device_config_accel_set_speed(h, s.mouse_speed);
}

// Keyboard

var main_kb: *Keyboard = undefined;
/// Keys whose press ran a shortcut; their release is ours too.
var eaten: std.ArrayList(u32) = .empty;
var tap_ready = false;

const Keyboard = struct {
    kb: *c.wlr_keyboard,
    l_key: c.wl_listener = zl,
    l_mods: c.wl_listener = zl,
    l_destroy: c.wl_listener = zl,

    fn onKey(k: *Keyboard, d: ?*anyopaque) void {
        const e: *c.wlr_keyboard_key_event = @ptrCast(@alignCast(d));
        const slept = output.asleep or saving;
        active();
        const down = e.state == c.WL_KEYBOARD_KEY_STATE_PRESSED;
        if (!down) {
            for (eaten.items, 0..) |x, i| if (x == e.keycode) {
                _ = eaten.swapRemove(i);
                const tapped = tap_ready and (e.keycode == c.KEY_LEFTMETA or e.keycode == c.KEY_RIGHTMETA);
                tap_ready = false;
                if (tapped and catching) caught(keys.logo, 0) else if (tapped and !S.locked and binds.tap.len > 0) actions.run(binds.tap);
                return;
            };
        }
        stick(k, e.keycode, down);
        if (down and (slept or k.handle(e.keycode))) {
            eaten.append(gpa, e.keycode) catch {};
            return;
        }
        c.wlr_seat_set_keyboard(S.seat, k.kb);
        c.wlr_seat_keyboard_notify_key(S.seat, e.time_msec, e.keycode, e.state);
        if (down) tap_ready = false;
        // Programs should still see Meta itself, but a tap is ours.
        if (down and (e.keycode == c.KEY_LEFTMETA or e.keycode == c.KEY_RIGHTMETA) and c.wlr_keyboard_get_modifiers(k.kb) & (keys.all & ~keys.logo) == 0) tap_ready = true;
        if (!down and tap_ready and (e.keycode == c.KEY_LEFTMETA or e.keycode == c.KEY_RIGHTMETA)) {
            tap_ready = false;
            if (!S.locked and binds.tap.len > 0) actions.run(binds.tap);
        }
    }
    fn handle(k: *Keyboard, code: u32) bool {
        var syms: [*c]const c.xkb_keysym_t = undefined;
        // Switching to a text console always works.
        for (0..@intCast(@max(0, c.xkb_state_key_get_syms(k.kb.xkb_state, code + 8, &syms)))) |i| {
            if (syms[i] >= c.XKB_KEY_XF86Switch_VT_1 and syms[i] <= c.XKB_KEY_XF86Switch_VT_12) {
                if (S.session) |s| _ = c.wlr_session_change_vt(s, syms[i] - c.XKB_KEY_XF86Switch_VT_1 + 1);
                return true;
            }
        }
        if (catching and !S.locked) return k.catchOne(code);
        const held_mods = c.wlr_keyboard_get_modifiers(k.kb) & keys.all;
        for (0..@intCast(@max(0, c.xkb_state_key_get_syms(k.kb.xkb_state, code + 8, &syms)))) |i| {
            // A shortcut of the user's own for that button goes first.
            if (!S.locked and binds.find(held_mods, c.xkb_keysym_to_lower(syms[i])) != null) continue;
            if (power.key(syms[i])) return true;
        }
        if (S.locked) return false;
        const mods = c.wlr_keyboard_get_modifiers(k.kb) & keys.all;
        const lay = c.xkb_state_key_get_layout(k.kb.xkb_state, code + 8);
        const n = c.xkb_keymap_key_get_syms_by_level(k.kb.keymap, code + 8, lay, 0, &syms);
        for (0..@intCast(@max(0, n))) |i| {
            const sym = c.xkb_keysym_to_lower(syms[i]);
            if (overview.active() and overview.key(sym)) return true;
            if (drag != .none and sym == c.XKB_KEY_Escape) {
                endDrag(false);
                return true;
            }
            if (binds.find(mods, sym)) |a| {
                tap_ready = false;
                actions.run(a);
                return true;
            }
        }
        // While choosing a window the keys are ours.
        return overview.active() and mods & ~keys.shift == 0;
    }
    /// The next combination is for Settings and does nothing else.
    fn catchOne(k: *Keyboard, code: u32) bool {
        var syms: [*c]const c.xkb_keysym_t = undefined;
        const lay = c.xkb_state_key_get_layout(k.kb.xkb_state, code + 8);
        if (c.xkb_keymap_key_get_syms_by_level(k.kb.keymap, code + 8, lay, 0, &syms) < 1) return true;
        const sym = syms[0];
        if (sym >= c.XKB_KEY_Shift_L and sym <= c.XKB_KEY_Hyper_R or sym == c.XKB_KEY_ISO_Level3_Shift) {
            tap_ready = sym == c.XKB_KEY_Super_L or sym == c.XKB_KEY_Super_R;
            return tap_ready;
        }
        tap_ready = false;
        const mods = c.wlr_keyboard_get_modifiers(k.kb) & keys.all;
        caught(mods, if (sym == c.XKB_KEY_Escape and mods == 0) 0 else sym);
        return true;
    }
    fn onMods(k: *Keyboard, _: ?*anyopaque) void {
        if (k == main_kb) {
            if (sticky != 0 and k.kb.modifiers.latched & sticky != sticky) {
                const m = k.kb.modifiers;
                return c.wlr_keyboard_notify_modifiers(k.kb, m.depressed, m.latched | sticky, m.locked, m.group);
            }
            if (k.kb.modifiers.group != last_layout) {
                last_layout = k.kb.modifiers.group;
                ipc.changed();
            }
        }
        c.wlr_seat_set_keyboard(S.seat, k.kb);
        c.wlr_seat_keyboard_notify_modifiers(S.seat, &k.kb.modifiers);
        overview.modifiers(c.wlr_keyboard_get_modifiers(k.kb));
    }
    fn onDestroy(k: *Keyboard, _: ?*anyopaque) void {
        C.unhookAll(k);
        if (S.seat.keyboard_state.keyboard == k.kb) c.wlr_seat_set_keyboard(S.seat, &group.keyboard);
        gpa.destroy(k);
    }
};
var last_layout: u32 = 0;

var catching = false;
/// Settings waits for the user to press a shortcut.
pub fn catchKeys(on: bool) void {
    catching = on;
}
fn caught(mods: u32, sym: u32) void {
    catching = false;
    var b: [160]u8 = undefined;
    var w = std.Io.Writer.fixed(&b);
    w.writeAll("do caught ") catch return;
    if (mods != 0 or sym != 0) keys.write(&w, mods, sym) catch return;
    ipc.tell(w.buffered());
}

// Sticky keys: Shift, Ctrl and Alt tapped alone count for the next key. Tapped
// twice they stay until they are tapped again.

var sticky: u32 = 0;
var stays: u32 = 0;
var alone: u32 = 0;
fn stick(k: *Keyboard, code: u32, down: bool) void {
    if (k != main_kb) return;
    if (!S.cfg.s.keyboard_sticky) {
        if (sticky != 0) unstick(sticky);
        return;
    }
    const m: u32 = switch (code) {
        c.KEY_LEFTSHIFT, c.KEY_RIGHTSHIFT => keys.shift,
        c.KEY_LEFTCTRL, c.KEY_RIGHTCTRL => keys.ctrl,
        c.KEY_LEFTALT => keys.alt,
        else => 0,
    };
    if (m == 0) {
        alone = 0;
        // Let go of after the key they were for.
        if (!down) unstick(sticky & ~stays);
        return;
    }
    if (down) {
        alone = m;
        return;
    }
    if (alone != m) return;
    alone = 0;
    if (stays & m != 0) return unstick(m);
    if (sticky & m != 0) {
        stays |= m;
        return;
    }
    sticky |= m;
    run_later = c.wl_event_loop_add_idle(S.loop, latch, null);
}
var run_later: ?*c.wl_event_source = null;
fn latch(_: ?*anyopaque) callconv(.c) void {
    const m = main_kb.kb.modifiers;
    c.wlr_keyboard_notify_modifiers(main_kb.kb, m.depressed, m.latched | sticky, m.locked, m.group);
}
fn unstick(m: u32) void {
    if (m == 0) return;
    sticky &= ~m;
    stays &= ~m;
    const x = main_kb.kb.modifiers;
    c.wlr_keyboard_notify_modifiers(main_kb.kb, x.depressed, x.latched & ~m, x.locked, x.group);
}
fn onVirtualKeyboard(_: *@TypeOf(links), d: ?*anyopaque) void {
    const v: *c.wlr_virtual_keyboard_v1 = @ptrCast(@alignCast(d));
    const k = gpa.create(Keyboard) catch return;
    k.* = .{ .kb = &v.keyboard };
    hook(k, "l_key", &v.keyboard.events.key, Keyboard.onKey);
    hook(k, "l_mods", &v.keyboard.events.modifiers, Keyboard.onMods);
    hook(k, "l_destroy", &v.keyboard.base.events.destroy, Keyboard.onDestroy);
}
fn onVirtualPointer(_: *@TypeOf(links), d: ?*anyopaque) void {
    const e: *c.wlr_virtual_pointer_v1_new_pointer_event = @ptrCast(@alignCast(d));
    addDevice(&e.new_pointer.*.pointer.base);
}

pub fn keyboardTo(s: ?*c.wlr_surface) void {
    if (S.locked) return;
    keyboardForce(s);
}
pub fn keyboardForce(s: ?*c.wlr_surface) void {
    const sf = s orelse return c.wlr_seat_keyboard_notify_clear_focus(S.seat);
    if (S.seat.keyboard_state.focused_surface == sf) return;
    const kb: *c.wlr_keyboard = c.wlr_seat_get_keyboard(S.seat) orelse return c.wlr_seat_keyboard_notify_enter(S.seat, sf, null, 0, null);
    c.wlr_seat_keyboard_notify_enter(S.seat, sf, &kb.keycodes, kb.num_keycodes, &kb.modifiers);
}
fn onKeyFocus(_: *@TypeOf(links), _: ?*anyopaque) void {
    pickConstraint();
}

// Menus and panels with the keyboard

var kb_layer: ?*Layer = null;
pub fn layerHasKeyboard() bool {
    return kb_layer != null;
}
/// A menu that wants the keyboard gets it as soon as it shows.
pub fn layerFocus(y: *Layer) void {
    const k = y.ls.current.keyboard_interactive;
    if (k == c.ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE) return layerGone(y);
    if (k != c.ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_EXCLUSIVE or y.ls.current.layer < c.ZWLR_LAYER_SHELL_V1_LAYER_TOP) return;
    kb_layer = y;
    keyboardTo(y.ls.surface);
}
pub fn layerGone(y: *Layer) void {
    if (kb_layer != y) return;
    kb_layer = null;
    for (S.layers.items) |o| if (o != y and o.ls.surface.*.mapped and o.ls.current.keyboard_interactive == c.ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_EXCLUSIVE and o.ls.current.layer >= c.ZWLR_LAYER_SHELL_V1_LAYER_TOP) return layerFocus(o);
    keyboardTo(if (S.focused) |f| f.surface() else null);
}

// Mouse

const Drag = enum { none, move, resize };
var drag: Drag = .none;
var drag_view: ?*View = null;
var grab_x: f64 = 0;
var grab_y: f64 = 0;
var grab_box: S.Box = undefined;
var grab_edges: u32 = 0;
var drag_far = false;
var snap_to: view.Place = .free;
var snap_hint: ?*c.wlr_scene_rect = null;
var hover: ?*View = null;
var last_press: struct { time: u32 = 0, view: ?*View = null, x: f64 = 0, y: f64 = 0 } = .{};

pub fn dragging(v: *View) bool {
    return drag != .none and drag_view == v;
}
pub fn resizing(v: *View) bool {
    return drag == .resize and drag_view == v;
}
pub fn viewGone(v: *View) void {
    if (drag_view == v) {
        drag = .none;
        drag_view = null;
        hideHint();
    }
    if (hover == v) hover = null;
    if (aside == v) aside = null;
    if (last_press.view == v) last_press.view = null;
    overview.forget(v);
}
pub fn overviewStale() void {
    overview.stale();
}

pub fn startMove(v: *View) void {
    if (v.full or drag != .none or !v.mapped) return;
    drag = .move;
    drag_view = v;
    drag_far = false;
    grab_x = S.cursor.x;
    grab_y = S.cursor.y;
    grab_box = v.box;
    snap_to = .free;
    c.wlr_seat_pointer_notify_clear_focus(S.seat);
}
pub fn startResize(v: *View, edges: u32) void {
    if (v.full or v.place == .max or drag != .none or edges == 0 or !v.mapped) return;
    if (v.place != .free) {
        // Snapped to a side: it goes on from the size it has there.
        const b = v.box;
        v.setPlace(.free);
        v.saved = b;
        v.setBox(b);
    }
    drag = .resize;
    drag_view = v;
    grab_x = S.cursor.x;
    grab_y = S.cursor.y;
    grab_box = v.box;
    grab_edges = edges;
    v.pin_right = if (edges & c.WLR_EDGE_LEFT != 0) v.box.x + v.box.width else null;
    v.pin_bottom = if (edges & c.WLR_EDGE_TOP != 0) v.box.y + v.box.height else null;
    if (v.kind == .xdg) _ = c.wlr_xdg_toplevel_set_resizing(v.kind.xdg, true);
    c.wlr_seat_pointer_notify_clear_focus(S.seat);
}
fn endDrag(keep: bool) void {
    const v = drag_view orelse {
        drag = .none;
        return;
    };
    const was = drag;
    drag = .none;
    drag_view = null;
    hideHint();
    switch (was) {
        .move => {
            if (!keep) {
                v.setBox(grab_box);
            } else if (snap_to != .free) {
                v.saved = grab_box;
                const back = grab_box;
                v.setPlace(snap_to);
                v.saved = back;
            } else if (v.place == .free) {
                v.keepOnScreen();
                v.setBox(v.box);
            }
        },
        .resize => {
            if (!keep) v.setBox(grab_box);
            if (v.kind == .xdg) _ = c.wlr_xdg_toplevel_set_resizing(v.kind.xdg, false);
            // The last size arrives a moment later, so the pins stay until the
            // window is next placed.
        },
        else => {},
    }
    refreshPointer();
}
fn dragTo() void {
    const v = drag_view orelse return;
    const dx: i32 = @intFromFloat(S.cursor.x - grab_x);
    const dy: i32 = @intFromFloat(S.cursor.y - grab_y);
    if (drag == .move) {
        // A shaky click is not a drag.
        if (!drag_far and @abs(dx) < 6 and @abs(dy) < 6) return;
        if (!drag_far) {
            drag_far = true;
            setShape("grabbing");
            if (v.place != .free) {
                // Pulled off its place: back to its own size, under the mouse.
                const part = (grab_x - @as(f64, @floatFromInt(v.box.x))) / @as(f64, @floatFromInt(@max(1, v.box.width)));
                var b = v.smaller(v.saved);
                b.x = @intFromFloat(grab_x - part * @as(f64, @floatFromInt(b.width)));
                b.y = v.box.y;
                v.saved = b;
                v.setPlace(.free);
                grab_box = b;
            }
        }
        var b = v.box;
        b.x = grab_box.x + dx;
        b.y = grab_box.y + dy;
        b.width = if (v.kind == .xdg and v.kind.xdg.scheduled.width > 0) v.kind.xdg.scheduled.width else v.box.width;
        b.height = if (v.kind == .xdg and v.kind.xdg.scheduled.height > 0) v.kind.xdg.scheduled.height else v.box.height;
        v.setBox(b);
        if (S.cfg.s.window_snap) hintSnap();
    } else if (drag == .resize) {
        const lim = view.resizeLimits(v);
        var b = grab_box;
        if (grab_edges & c.WLR_EDGE_LEFT != 0) b.width -= dx else if (grab_edges & c.WLR_EDGE_RIGHT != 0) b.width += dx;
        if (grab_edges & c.WLR_EDGE_TOP != 0) b.height -= dy else if (grab_edges & c.WLR_EDGE_BOTTOM != 0) b.height += dy;
        b.width = std.math.clamp(b.width, lim.w, lim.mw);
        b.height = std.math.clamp(b.height, lim.h, lim.mh);
        if (v.kind == .xdg) {
            // The place follows when the program has drawn the new size.
            _ = c.wlr_xdg_toplevel_set_size(v.kind.xdg, b.width, b.height);
        } else {
            if (v.pin_right) |r| b.x = r - b.width;
            if (v.pin_bottom) |r| b.y = r - b.height;
            v.setBox(b);
        }
    }
}
fn hintSnap() void {
    const o = S.cursorOutput() orelse return;
    const f = o.full;
    const x: i32 = @intFromFloat(S.cursor.x);
    const y: i32 = @intFromFloat(S.cursor.y);
    const near = 6;
    const left = x <= f.x + near;
    const right = x >= f.x + f.width - 1 - near;
    const top = y <= f.y + near;
    const q = @divTrunc(f.height, 5);
    snap_to = if (left or right) (if (y < f.y + q) (if (left) .top_left else .top_right) else if (y > f.y + f.height - q) (if (left) .bottom_left else .bottom_right) else if (left) .left else .right) else if (top) .max else .free;
    if (snap_to == .free) return hideHint();
    const w = o.work;
    var b = w;
    switch (snap_to) {
        .left, .top_left, .bottom_left => b.width = @divTrunc(w.width, 2),
        .right, .top_right, .bottom_right => {
            b.x += @divTrunc(w.width, 2);
            b.width = w.width - @divTrunc(w.width, 2);
        },
        else => {},
    }
    switch (snap_to) {
        .top_left, .top_right => b.height = @divTrunc(w.height, 2),
        .bottom_left, .bottom_right => {
            b.y += @divTrunc(w.height, 2);
            b.height = w.height - @divTrunc(w.height, 2);
        },
        else => {},
    }
    const col = S.rgba(S.th.accent, 0.3);
    const r = snap_hint orelse blk: {
        snap_hint = c.wlr_scene_rect_create(S.tree.popups, 1, 1, &col);
        break :blk snap_hint orelse return;
    };
    c.wlr_scene_rect_set_color(r, &col);
    c.wlr_scene_rect_set_size(r, b.width, b.height);
    c.wlr_scene_node_set_position(&r.node, b.x, b.y);
}
fn hideHint() void {
    if (snap_hint) |r| c.wlr_scene_node_destroy(&r.node);
    snap_hint = null;
}

const Hit = struct { owner: ?*S.Owner = null, node: ?*c.wlr_scene_node = null, surface: ?*c.wlr_surface = null, x: f64 = 0, y: f64 = 0 };
pub fn at(x: f64, y: f64) Hit {
    var h: Hit = .{};
    const root = if (S.locked) &S.tree.lock.node else &S.scene.tree.node;
    const n: *c.wlr_scene_node = c.wlr_scene_node_at(root, x, y, &h.x, &h.y) orelse return h;
    h.node = n;
    h.owner = S.ownerOf(n);
    if (n.type == c.WLR_SCENE_NODE_BUFFER) {
        const b = c.wlr_scene_buffer_from_node(n);
        if (@as(?*c.wlr_scene_surface, @ptrCast(c.wlr_scene_surface_try_from_buffer(b)))) |s| h.surface = s.surface;
    }
    // The line around a window is as good a grip as the space outside it.
    if (h.owner) |o| if (o.* == .view and o.view.isLine(n)) {
        var ex: c_int = 0;
        var ey: c_int = 0;
        _ = c.wlr_scene_node_coords(&o.view.edge.node, &ex, &ey);
        h.node = &o.view.edge.node;
        h.x = x - @as(f64, @floatFromInt(ex));
        h.y = y - @as(f64, @floatFromInt(ey));
    };
    return h;
}
/// Which edges of the frame a spot in the grab area is on.
fn edgesAt(v: *View, x: f64, y: f64) u32 {
    const w: f64 = @floatFromInt(v.edge.width);
    const h: f64 = @floatFromInt(v.edge.height);
    const corner = 20;
    var e: u32 = 0;
    if (x < corner) e |= c.WLR_EDGE_LEFT else if (x > w - corner) e |= c.WLR_EDGE_RIGHT;
    if (y < corner) e |= c.WLR_EDGE_TOP else if (y > h - corner) e |= c.WLR_EDGE_BOTTOM;
    return e;
}
/// The top edge of a window at the top of the screen has nothing above it to
/// take hold of, so the first dots of its title bar do.
fn barEdge(v: *View, h: Hit) bool {
    return v.place != .max and h.y < 4 and v.buttonAt(h.x, h.y) == .none;
}
fn setHover(v: ?*View, b: view.Button) void {
    if (hover) |h| if (h != v and h.hover != .none) {
        h.hover = .none;
        h.redraw();
    };
    hover = v;
    if (v) |n| if (n.hover != b) {
        n.hover = b;
        n.redraw();
    };
}
var shape: []const u8 = "";
fn setShape(name: [:0]const u8) void {
    if (std.mem.eql(u8, shape, name)) return;
    shape = name;
    c.wlr_cursor_set_xcursor(S.cursor, S.xcursor, name);
}
/// The pointer's size or theme changed.
pub fn newCursor() void {
    shape = "";
    c.wlr_cursor_set_xcursor(S.cursor, S.xcursor, "default");
    x11Cursor();
    refreshPointer();
}
pub fn x11Cursor() void {
    const x = S.xwayland orelse return;
    const cur: *c.wlr_xcursor = c.wlr_xcursor_manager_get_xcursor(S.xcursor, "default", 1) orelse return;
    const im: *c.wlr_xcursor_image = cur.images[0];
    c.wlr_xwayland_set_cursor(x, im.buffer, im.width * 4, im.width, im.height, @intCast(im.hotspot_x), @intCast(im.hotspot_y));
}

pub fn now() u32 {
    var t: c.struct_timespec = undefined;
    _ = c.clock_gettime(c.CLOCK_MONOTONIC, &t);
    return @truncate(@as(u64, @intCast(t.tv_sec)) * 1000 + @as(u64, @intCast(t.tv_nsec)) / 1_000_000);
}
/// The scene changed under a resting mouse.
pub fn refreshPointer() void {
    if (drag != .none) return;
    pointAt(now());
}
/// Something is dragged over the panel or a list of it: the shell brings up
/// the window whose button the mouse rests on, so it can be dropped there.
var carried: struct { over: ?*Layer = null, x: f64 = 0, y: f64 = 0 } = .{};
fn carry(h: Hit) void {
    const y: ?*Layer = if (h.owner) |o| (if (o.* == .layer) o.layer else null) else null;
    if (y == null and carried.over == null) return;
    if (y == carried.over and @abs(h.x - carried.x) < 3 and @abs(h.y - carried.y) < 3) return;
    carried = .{ .over = y, .x = h.x, .y = h.y };
    var b: [160]u8 = undefined;
    ipc.tell(if (y) |l| std.fmt.bufPrint(&b, "do carry {s} {d:.0} {d:.0}", .{ C.str(l.ls.namespace), h.x, h.y }) catch return else "do carry");
}
/// An icon from the desktop is held over a window or the panel: the shell
/// turns it into files that can be dropped there.
var icon_out = false;
fn iconOut() void {
    const s = S.seat.pointer_state.focused_surface orelse return;
    const y = for (S.layers.items) |l| {
        if (l.ls.surface == s) break l;
    } else return;
    if (!std.mem.eql(u8, C.str(y.ls.namespace), "den-room-icon")) return;
    const o = at(S.cursor.x, S.cursor.y).owner;
    const over = if (o) |x| (x.* == .view or x.layer.ls.current.layer >= c.ZWLR_LAYER_SHELL_V1_LAYER_TOP) else false;
    if (over and !icon_out) ipc.tell("do icon-out");
    icon_out = over;
}
pub fn layerFreed(y: *Layer) void {
    if (carried.over == y) carried.over = null;
}
fn carryEnd() void {
    if (carried.over == null) return;
    carried = .{};
    ipc.tell("do carry");
}
fn pointAt(time: u32) void {
    if (overview.active()) {
        overview.pointer(S.cursor.x, S.cursor.y);
        c.wlr_seat_pointer_notify_clear_focus(S.seat);
        setHover(null, .none);
        setShape("default");
        return;
    }
    // While a program holds a button (selecting text, dragging a
    // widget), it keeps the mouse. Dragging files between programs is different.
    if (S.seat.pointer_state.button_count > 0 and S.seat.drag == null) {
        const carrying = wlr_xwayland_x11_drag_active();
        const off = if (carrying) stepAside() else 0;
        if (S.seat.pointer_state.focused_surface) |s| if (surfaceSpot(s)) |p| c.wlr_seat_pointer_notify_motion(S.seat, time, S.cursor.x - p[0] - off, S.cursor.y - p[1]);
        if (carrying) x11Drag(time) else iconOut();
        return;
    }
    const h = at(S.cursor.x, S.cursor.y);
    if (S.seat.drag != null) carry(h);
    if (h.surface) |s| {
        setHover(null, .none);
        shape = "";
        c.wlr_seat_pointer_notify_enter(S.seat, s, h.x, h.y);
        c.wlr_seat_pointer_notify_motion(S.seat, time, h.x, h.y);
        return;
    }
    c.wlr_seat_pointer_notify_clear_focus(S.seat);
    if (h.owner) |o| if (o.* == .view) {
        const v = o.view;
        if (h.node == &v.bar.node) {
            setHover(v, v.buttonAt(h.x, h.y));
            return setShape(if (barEdge(v, h)) "n-resize" else "default");
        }
        if (h.node == &v.edge.node) {
            setHover(null, .none);
            const e = edgesAt(v, h.x, h.y);
            return setShape(std.mem.span(@as([*:0]const u8, c.wlr_xcursor_get_resize_name(e))));
        }
    };
    setHover(null, .none);
    setShape("default");
}
// From vendor/x11drag.c.
extern fn wlr_xwayland_x11_drag_active() bool;
extern fn wlr_xwayland_x11_drag_motion(?*c.wlr_surface, bool, f64, f64, u32) void;
extern fn wlr_xwayland_x11_drag_release() void;
/// An X11 program drags something: tell what lies under the mouse.
fn x11Drag(time: u32) void {
    const h = at(S.cursor.x, S.cursor.y);
    carry(h);
    const x11 = if (h.surface) |s| c.wlr_xwayland_surface_try_from_wlr_surface(s) != null else false;
    // The panel and the desktop take nothing.
    const takes = if (h.owner) |o| o.* == .view and !x11 else false;
    wlr_xwayland_x11_drag_motion(if (takes) h.surface else null, x11, h.x, h.y, time);
}
/// Some X11 programs, Den Penthouse among them, take the mouse to be over
/// their own window whenever it is inside its bounds, even where another
/// window lies on top. While it is on such a spot, the program is told that its
/// window is far to the side; on the screen nothing moves. Returns how far.
var aside: ?*View = null;
fn stepAside() f64 {
    const far = 16000;
    const sf = S.seat.pointer_state.focused_surface orelse return 0;
    const v = for (S.views.items) |v| {
        if (v.kind == .x11 and v.surface() == @as(?*c.wlr_surface, @ptrCast(sf))) break v;
    } else return 0;
    const x: i32 = @intFromFloat(S.cursor.x);
    const y: i32 = @intFromFloat(S.cursor.y);
    const b = v.box;
    const inside = x >= b.x and y >= b.y and x < b.x + b.width and y < b.y + b.height;
    const own = if (at(S.cursor.x, S.cursor.y).owner) |o| o.* == .view and o.view == v else false;
    if (!inside or own) {
        stepBack();
        return 0;
    }
    aside = v;
    if (v.kind.x11.x < b.x + far) c.wlr_xwayland_surface_configure(v.kind.x11, @intCast(b.x + far), @intCast(b.y), @intCast(b.width), @intCast(b.height));
    return far;
}
fn stepBack() void {
    const v = aside orelse return;
    aside = null;
    v.setBox(v.box);
}
var press_spot: [2]f64 = .{ 0, 0 };
fn surfaceSpot(s: *c.wlr_surface) ?[2]f64 {
    // Icons and widgets move under the mouse while they are dragged.
    for (S.layers.items) |y| if (y.ls.surface == s) {
        var x: c_int = 0;
        var z: c_int = 0;
        _ = c.wlr_scene_node_coords(&y.scene.tree.*.node, &x, &z);
        return .{ @floatFromInt(x), @floatFromInt(z) };
    };
    return press_spot;
}

fn moved(time: u32, dev: ?*c.wlr_input_device, dx: f64, dy: f64, ux: f64, uy: f64) void {
    active();
    c.wlr_relative_pointer_manager_v1_send_relative_motion(relative, S.seat, @as(u64, time) * 1000, dx, dy, ux, uy);
    if (held) |k| {
        if (k.type == c.WLR_POINTER_CONSTRAINT_V1_LOCKED) return;
        const h = at(S.cursor.x + dx, S.cursor.y + dy);
        if (h.surface != @as(?*c.wlr_surface, @ptrCast(k.surface))) return;
    }
    c.wlr_cursor_move(S.cursor, dev, dx, dy);
    afterMove(time);
}
/// For a finger that is used as the mouse.
pub fn goTo(time: u32, x: f64, y: f64) void {
    c.wlr_cursor_warp_closest(S.cursor, null, x, y);
    afterMove(time);
}
pub fn click(time: u32, button: u32, down: bool) void {
    var e = std.mem.zeroes(c.wlr_pointer_button_event);
    e.time_msec = time;
    e.button = button;
    e.state = if (down) c.WL_POINTER_BUTTON_STATE_PRESSED else c.WL_POINTER_BUTTON_STATE_RELEASED;
    onButton(&links, &e);
    c.wlr_seat_pointer_notify_frame(S.seat);
}
/// A window is being dragged.
pub fn busy() bool {
    return drag != .none and drag_far;
}
/// Something was touched. True when that only woke the screen.
pub fn wake() bool {
    const dark = output.asleep or saving;
    active();
    return dark;
}
fn afterMove(time: u32) void {
    if (zoom.active()) zoom.follow();
    output.twins();
    if (drag_icon) |t| c.wlr_scene_node_set_position(&t.node, @intFromFloat(S.cursor.x), @intFromFloat(S.cursor.y));
    if (drag != .none) return dragTo();
    pointAt(time);
}
fn onMotion(_: *@TypeOf(links), d: ?*anyopaque) void {
    const e: *c.wlr_pointer_motion_event = @ptrCast(@alignCast(d));
    moved(e.time_msec, &e.pointer.*.base, e.delta_x, e.delta_y, e.unaccel_dx, e.unaccel_dy);
}
fn onMotionAbs(_: *@TypeOf(links), d: ?*anyopaque) void {
    const e: *c.wlr_pointer_motion_absolute_event = @ptrCast(@alignCast(d));
    var x: f64 = 0;
    var y: f64 = 0;
    c.wlr_cursor_absolute_to_layout_coords(S.cursor, &e.pointer.*.base, e.x, e.y, &x, &y);
    moved(e.time_msec, &e.pointer.*.base, x - S.cursor.x, y - S.cursor.y, x - S.cursor.x, y - S.cursor.y);
}
var woke_with: u32 = 0;
fn onButton(_: *@TypeOf(links), d: ?*anyopaque) void {
    const e: *c.wlr_pointer_button_event = @ptrCast(@alignCast(d));
    const slept = output.asleep or saving;
    active();
    tap_ready = false;
    // The click that ends the screensaver does nothing else.
    if (slept and e.state == c.WL_POINTER_BUTTON_STATE_PRESSED) {
        woke_with = e.button;
        return;
    }
    if (woke_with == e.button and e.state == c.WL_POINTER_BUTTON_STATE_RELEASED) {
        woke_with = 0;
        return;
    }
    if (e.state == c.WL_POINTER_BUTTON_STATE_RELEASED) {
        if (drag != .none) return endDrag(true);
        if (overview.active()) return overview.release();
        _ = c.wlr_seat_pointer_notify_button(S.seat, e.time_msec, e.button, e.state);
        if (S.seat.pointer_state.button_count == 0) {
            icon_out = false;
            wlr_xwayland_x11_drag_release();
            stepBack();
            carryEnd();
            pointAt(e.time_msec);
        }
        return;
    }
    if (overview.active()) return overview.press(S.cursor.x, S.cursor.y, e.button == c.BTN_MIDDLE);
    const h = at(S.cursor.x, S.cursor.y);
    press_spot = .{ S.cursor.x - h.x, S.cursor.y - h.y };
    if (h.owner) |o| switch (o.*) {
        .layer => |y| {
            if (y.ls.current.keyboard_interactive == c.ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_ON_DEMAND) keyboardTo(y.ls.surface);
            // Icons come and go, so the desktop under them takes the keys.
            if (std.mem.eql(u8, C.str(y.ls.namespace), "den-room-icon")) for (S.layers.items) |w| {
                if (w.ls.output == y.ls.output and w.ls.surface.*.mapped and std.mem.eql(u8, C.str(w.ls.namespace), "den-room-wall")) keyboardTo(w.ls.surface);
            };
        },
        .view => |v| if (!v.loose()) {
            const mods = c.wlr_keyboard_get_modifiers(c.wlr_seat_get_keyboard(S.seat)) & keys.all;
            view.focus(v, true);
            v.ping();
            keyboardTo(if (kb_layer == null) v.surface() else kb_layer.?.ls.surface);
            // Meta and the mouse work anywhere on a window.
            if (mods == keys.logo and e.button == c.BTN_LEFT) return startMove(v);
            if (mods == keys.logo and e.button == c.BTN_RIGHT) {
                var ed: u32 = if (S.cursor.x < @as(f64, @floatFromInt(v.box.x)) + @as(f64, @floatFromInt(v.box.width)) / 2) c.WLR_EDGE_LEFT else c.WLR_EDGE_RIGHT;
                ed |= if (S.cursor.y < @as(f64, @floatFromInt(v.box.y)) + @as(f64, @floatFromInt(v.box.height)) / 2) c.WLR_EDGE_TOP else c.WLR_EDGE_BOTTOM;
                return startResize(v, ed);
            }
            if (h.node == &v.edge.node) {
                if (e.button == c.BTN_LEFT) startResize(v, edgesAt(v, h.x, h.y));
                return;
            }
            if (h.node == &v.bar.node) return barPress(v, e, h);
        },
    };
    _ = c.wlr_seat_pointer_notify_button(S.seat, e.time_msec, e.button, e.state);
}
fn barPress(v: *View, e: *c.wlr_pointer_button_event, h: Hit) void {
    if (e.button == c.BTN_MIDDLE) return v.setMinimized(true);
    if (e.button == c.BTN_RIGHT) {
        var b: [40]u8 = undefined;
        return ipc.tell(std.fmt.bufPrint(&b, "do window-menu {d}", .{v.id}) catch return);
    }
    if (e.button != c.BTN_LEFT) return;
    switch (v.buttonAt(h.x, h.y)) {
        .minimize => return v.setMinimized(true),
        .maximize => return v.toggleMax(),
        .close => return v.close(),
        .none => {},
    }
    if (barEdge(v, h)) return startResize(v, c.WLR_EDGE_TOP);
    const p = last_press;
    last_press = .{ .time = e.time_msec, .view = v, .x = S.cursor.x, .y = S.cursor.y };
    if (p.view == v and e.time_msec -% p.time < 450 and @abs(p.x - S.cursor.x) < 6 and @abs(p.y - S.cursor.y) < 6) {
        last_press.view = null;
        return v.toggleMax();
    }
    startMove(v);
}
var wheel: f64 = 0;
fn onAxis(_: *@TypeOf(links), d: ?*anyopaque) void {
    const e: *c.wlr_pointer_axis_event = @ptrCast(@alignCast(d));
    active();
    if (overview.active()) return;
    // Ctrl and the wheel over the desktop itself resize its icons.
    if (e.orientation == c.WL_POINTER_AXIS_VERTICAL_SCROLL and c.wlr_keyboard_get_modifiers(c.wlr_seat_get_keyboard(S.seat)) & keys.all == c.WLR_MODIFIER_CTRL) {
        const h = at(S.cursor.x, S.cursor.y);
        if (h.owner) |o| if (o.* == .layer and o.layer.ls.current.layer <= c.ZWLR_LAYER_SHELL_V1_LAYER_BOTTOM) {
            // Touchpads send many small steps.
            if (wheel * e.delta < 0) wheel = 0;
            wheel += e.delta;
            if (@abs(wheel) < 15) return;
            ipc.tell(if (wheel < 0) "do icon-size up" else "do icon-size down");
            wheel = 0;
            return;
        };
    }
    c.wlr_seat_pointer_notify_axis(S.seat, e.time_msec, e.orientation, e.delta, e.delta_discrete, e.source, e.relative_direction);
}
fn onFrame(_: *@TypeOf(links), _: ?*anyopaque) void {
    c.wlr_seat_pointer_notify_frame(S.seat);
}
fn onSetCursor(_: *@TypeOf(links), d: ?*anyopaque) void {
    const e: *c.wlr_seat_pointer_request_set_cursor_event = @ptrCast(@alignCast(d));
    if (S.seat.pointer_state.focused_client != e.seat_client or drag != .none) return;
    shape = "";
    c.wlr_cursor_set_surface(S.cursor, e.surface, e.hotspot_x, e.hotspot_y);
}
fn onShape(_: *@TypeOf(links), d: ?*anyopaque) void {
    const e: *c.wlr_cursor_shape_manager_v1_request_set_shape_event = @ptrCast(@alignCast(d));
    if (S.seat.pointer_state.focused_client != e.seat_client or drag != .none) return;
    shape = "";
    c.wlr_cursor_set_xcursor(S.cursor, S.xcursor, c.wlr_cursor_shape_v1_name(e.shape));
}

// Copy, paste, drag and drop between programs

fn onSelection(_: *@TypeOf(links), d: ?*anyopaque) void {
    const e: *c.wlr_seat_request_set_selection_event = @ptrCast(@alignCast(d));
    // A number made this very moment is not from a click or key.
    if (e.serial != c.wl_display_get_serial(S.display)) copy_serial = e.serial;
    c.wlr_seat_set_selection(S.seat, e.source, e.serial);
}
/// wlroots refuses a copy that belongs to an older click or key than the last
/// one. Copies by the shell and by X11 programs get a brand new number there,
/// which would make it refuse a program that copies a moment after its click.
var copy_serial: u32 = 0;
fn onCopied(_: *@TypeOf(links), _: ?*anyopaque) void {
    S.seat.selection_serial = copy_serial;
}
fn onPrimary(_: *@TypeOf(links), d: ?*anyopaque) void {
    const e: *c.wlr_seat_request_set_primary_selection_event = @ptrCast(@alignCast(d));
    c.wlr_seat_set_primary_selection(S.seat, e.source, e.serial);
}
fn onAskDrag(_: *@TypeOf(links), d: ?*anyopaque) void {
    const e: *c.wlr_seat_request_start_drag_event = @ptrCast(@alignCast(d));
    if (c.wlr_seat_validate_pointer_grab_serial(S.seat, e.origin, e.serial)) {
        c.wlr_seat_start_pointer_drag(S.seat, e.drag, e.serial);
    } else c.wlr_data_source_destroy(e.drag.*.source);
}
var drag_icon: ?*c.wlr_scene_tree = null;
fn onDrag(_: *@TypeOf(links), d: ?*anyopaque) void {
    const g: *c.wlr_drag = @ptrCast(@alignCast(d));
    hook(&links, "drag_end", &g.events.destroy, onDragEnd);
    if (g.icon == null) return;
    drag_icon = c.wlr_scene_drag_icon_create(S.tree.drag, g.icon);
    if (drag_icon) |t| c.wlr_scene_node_set_position(&t.node, @intFromFloat(S.cursor.x), @intFromFloat(S.cursor.y));
}
fn onDragEnd(_: *@TypeOf(links), _: ?*anyopaque) void {
    C.unhook(&links.drag_end);
    carryEnd();
    drag_icon = null;
    if (S.focused) |f| if (kb_layer == null) {
        c.wlr_seat_keyboard_notify_clear_focus(S.seat);
        keyboardTo(f.surface());
    };
    refreshPointer();
}

// Games that hold the mouse

const Held = struct {
    k: *c.wlr_pointer_constraint_v1,
    l_destroy: c.wl_listener = zl,
    fn onDestroy(h: *Held, _: ?*anyopaque) void {
        if (held == h.k) held = null;
        C.unhookAll(h);
        gpa.destroy(h);
    }
};
var held: ?*c.wlr_pointer_constraint_v1 = null;
fn onConstraint(_: *@TypeOf(links), d: ?*anyopaque) void {
    const k: *c.wlr_pointer_constraint_v1 = @ptrCast(@alignCast(d));
    const h = gpa.create(Held) catch return;
    h.* = .{ .k = k };
    hook(h, "l_destroy", &k.events.destroy, Held.onDestroy);
    pickConstraint();
}
fn pickConstraint() void {
    const s = S.seat.keyboard_state.focused_surface;
    const want: ?*c.wlr_pointer_constraint_v1 = if (s == null) null else @ptrCast(c.wlr_pointer_constraints_v1_constraint_for_surface(constraints, s, S.seat));
    if (want == held) return;
    const old = held;
    held = want;
    if (old) |o| c.wlr_pointer_constraint_v1_send_deactivated(o);
    if (want) |w| c.wlr_pointer_constraint_v1_send_activated(w);
}

// Idle

const Inhibitor = struct {
    l_destroy: c.wl_listener = zl,
    fn onDestroy(h: *Inhibitor, _: ?*anyopaque) void {
        C.unhookAll(h);
        gpa.destroy(h);
        inhibited -= 1;
        c.wlr_idle_notifier_v1_set_inhibited(idle, inhibited > 0);
        active();
    }
};
var inhibited: usize = 0;
fn onInhibit(_: *@TypeOf(links), d: ?*anyopaque) void {
    const i: *c.wlr_idle_inhibitor_v1 = @ptrCast(@alignCast(d));
    const h = gpa.create(Inhibitor) catch return;
    h.* = .{};
    hook(h, "l_destroy", &i.events.destroy, Inhibitor.onDestroy);
    inhibited += 1;
    c.wlr_idle_notifier_v1_set_inhibited(idle, true);
}
fn active() void {
    power.alive();
    c.wlr_idle_notifier_v1_notify_activity(idle, S.seat);
    if (output.asleep) output.sleep(false);
    if (saving) saverOff();
    stage = 0;
    since = std.time.milliTimestamp();
    idleNext();
}
/// Nobody was here since then, and how much of what follows is done.
var since: i64 = 0;
var stage: u32 = 0;
fn stages() [3]i32 {
    const s = &S.cfg.s;
    return .{ s.saver_after, s.lock_after, s.screen_off };
}
fn idleNext() void {
    var next: i32 = 0;
    for (stages(), 0..) |m, i| if (m > 0 and stage & @as(u32, 1) << @intCast(i) == 0) {
        next = if (next == 0) m else @min(next, m);
    };
    const wait = since + @as(i64, next) * 60_000 - std.time.milliTimestamp();
    _ = c.wl_event_source_timer_update(idle_timer, if (next == 0) 0 else @intCast(std.math.clamp(wait, 1, 86_400_000)));
}
fn idleTick(_: ?*anyopaque) callconv(.c) c_int {
    if (inhibited > 0) {
        // A film is running: the time starts when it ends.
        since = std.time.milliTimestamp();
        stage = 0;
        idleNext();
        return 0;
    }
    const gone = std.time.milliTimestamp() - since;
    for (stages(), 0..) |m, i| {
        const bit = @as(u32, 1) << @intCast(i);
        if (m <= 0 or stage & bit != 0 or gone + 500 < @as(i64, m) * 60_000) continue;
        stage |= bit;
        switch (i) {
            0 => saverOn(),
            1 => @import("lock.zig").ask(),
            else => {
                saverOff();
                output.sleep(true);
            },
        }
    }
    idleNext();
    return 0;
}

/// The shell shows a moving picture until something is touched.
var saving = false;
pub fn saverOn() void {
    if (saving or S.locked or output.asleep) return;
    overview.close();
    saving = true;
    ipc.tell("do saver on");
    c.wlr_seat_pointer_notify_clear_focus(S.seat);
    shape = "";
    c.wlr_cursor_unset_image(S.cursor);
}
pub fn saverOff() void {
    if (!saving) return;
    saving = false;
    ipc.tell("do saver off");
    c.wlr_cursor_set_xcursor(S.cursor, S.xcursor, "default");
    refreshPointer();
}
