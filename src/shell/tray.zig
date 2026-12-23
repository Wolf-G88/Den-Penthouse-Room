//! The tray: small icons other programs ask us to show (StatusNotifierItem),
//! with their menus.
const std = @import("std");
const bus = @import("bus.zig");
const wl = @import("wl.zig");
const c = wl.c;
const apps = @import("apps.zig");
const pop = @import("pop.zig");
const panel = @import("panel.zig");
const look = @import("look.zig");
const conf = @import("common").conf;
const gpa = std.heap.c_allocator;

const watcher = "org.kde.StatusNotifierWatcher";
const face = "org.kde.StatusNotifierItem";
const props = "org.freedesktop.DBus.Properties";

pub const Item = struct {
    /// Never reused, so late answers can't reach the wrong item.
    id: usize,
    dest: []const u8,
    path: []const u8,
    icon: []const u8 = "",
    title: []const u8 = "",
    /// The program's own name for it, the same every time.
    name: []const u8 = "",
    menu: []const u8 = "",
    is_menu: bool = false,
    hidden: bool = false,
    px: ?[]u32 = null,
    pw: i32 = 0,
    ph: i32 = 0,

    fn free(t: *Item) void {
        for ([_][]const u8{ t.dest, t.path, t.icon, t.title, t.menu, t.name }) |s| gpa.free(s);
        if (t.px) |p| gpa.free(p);
        gpa.destroy(t);
    }
};
/// Items to show.
pub var items: std.ArrayList(*Item) = .empty;
var all: std.ArrayList(*Item) = .empty;
var ids: usize = 0;

pub fn init() void {
    const l = &bus.session;
    if (!l.up) return;
    if (!(l.b.requestName(watcher) catch false)) return;
    l.b.match("type='signal',interface='" ++ face ++ "'");
    l.b.match("type='signal',sender='org.freedesktop.DBus',member='NameOwnerChanged',arg2=''");
    l.takers.append(gpa, take) catch {};
    l.emit("/StatusNotifierWatcher", watcher, "StatusNotifierHostRegistered", "", "");
}
fn byId(id: usize) ?*Item {
    for (all.items) |t| if (t.id == id) return t;
    return null;
}
fn str(s: []const u8) []const u8 {
    return gpa.dupe(u8, s) catch "";
}
fn refresh() void {
    items.clearRetainingCapacity();
    for (all.items) |t| if (!t.hidden and (t.icon.len > 0 or t.px != null)) items.append(gpa, t) catch {};
    panel.redraw();
}
fn take(l: *bus.Line, m: *const bus.Msg) bool {
    var r: bus.Reader = .{ .d = m.body };
    if (m.kind == 4) {
        if (m.is("org.freedesktop.DBus", "NameOwnerChanged")) {
            const n = r.str() catch return false;
            var i = all.items.len;
            var any = false;
            while (i > 0) {
                i -= 1;
                if (!std.mem.eql(u8, all.items[i].dest, n)) continue;
                const t = all.orderedRemove(i);
                t.free();
                any = true;
            }
            if (any) refresh();
            return false;
        }
        if (!std.mem.eql(u8, m.iface, face)) return false;
        for (all.items) |t| if (std.mem.eql(u8, t.dest, m.sender)) ask(t);
        return true;
    }
    if (!std.mem.eql(u8, m.path, "/StatusNotifierWatcher")) return false;
    if (m.is(watcher, "RegisterStatusNotifierItem")) {
        const s = r.str() catch return false;
        l.b.reply(m, "", "") catch {};
        // Either a path on the caller, or a bus name with the usual path.
        const path = if (std.mem.startsWith(u8, s, "/")) s else "/StatusNotifierItem";
        if (all.items.len > 40) return true;
        for (all.items) |t| if (std.mem.eql(u8, t.dest, m.sender) and std.mem.eql(u8, t.path, path)) return true;
        const t = gpa.create(Item) catch return true;
        ids += 1;
        t.* = .{ .id = ids, .dest = str(m.sender), .path = str(path) };
        all.append(gpa, t) catch {};
        ask(t);
        var w: bus.Writer = .{ .a = gpa };
        defer w.b.deinit(gpa);
        w.str(s);
        l.emit("/StatusNotifierWatcher", watcher, "StatusNotifierItemRegistered", "s", w.b.items);
        return true;
    }
    if (m.is(watcher, "RegisterStatusNotifierHost")) {
        l.b.reply(m, "", "") catch {};
        return true;
    }
    if (m.is(props, "Get") or m.is(props, "GetAll")) {
        _ = r.str() catch return false;
        var w: bus.Writer = .{ .a = gpa };
        defer w.b.deinit(gpa);
        if (std.mem.eql(u8, m.member, "Get")) {
            const k = r.str() catch return false;
            if (!value(&w, k)) return false;
            l.b.reply(m, "v", w.b.items) catch {};
        } else {
            const a = w.begin(8);
            for ([_][]const u8{ "RegisteredStatusNotifierItems", "IsStatusNotifierHostRegistered", "ProtocolVersion" }) |k| {
                w.pad(8);
                w.str(k);
                _ = value(&w, k);
            }
            w.end(a);
            l.b.reply(m, "a{sv}", w.b.items) catch {};
        }
        return true;
    }
    return false;
}
fn value(w: *bus.Writer, k: []const u8) bool {
    if (std.mem.eql(u8, k, "RegisteredStatusNotifierItems")) {
        w.sig("as");
        const a = w.begin(4);
        for (all.items) |t| {
            var b: [300]u8 = undefined;
            w.str(std.fmt.bufPrint(&b, "{s}{s}", .{ t.dest, t.path }) catch continue);
        }
        w.end(a);
    } else if (std.mem.eql(u8, k, "IsStatusNotifierHostRegistered")) {
        w.sig("b");
        w.u32_(1);
    } else if (std.mem.eql(u8, k, "ProtocolVersion")) {
        w.sig("i");
        w.u32_(0);
    } else return false;
    return true;
}
fn ask(t: *Item) void {
    var w: bus.Writer = .{ .a = gpa };
    defer w.b.deinit(gpa);
    w.str(face);
    bus.session.call(t.dest, t.path, props, "GetAll", "s", w.b.items, onProps, t.id);
}
fn onProps(m0: ?*const bus.Msg, id: usize) void {
    const t = byId(id) orelse return;
    const m = m0 orelse return;
    readProps(t, m) catch {};
    remember(nameOf(t));
    refresh();
}
fn readProps(t: *Item, m: *const bus.Msg) !void {
    var r: bus.Reader = .{ .d = m.body };
    const e = try r.array(8);
    var att_icon: []const u8 = "";
    var status: []const u8 = "";
    while (r.i < e) {
        try r.pad(8);
        const k = try r.str();
        const s = try r.sig();
        const eql = std.mem.eql;
        if (eql(u8, s, "s") or eql(u8, s, "o")) {
            const v = try r.str();
            const set = struct {
                fn f(slot: *[]const u8, x: []const u8) void {
                    gpa.free(slot.*);
                    slot.* = str(x);
                }
            }.f;
            if (eql(u8, k, "IconName")) set(&t.icon, v);
            if (eql(u8, k, "AttentionIconName")) att_icon = v;
            if (eql(u8, k, "Title")) set(&t.title, v);
            if (eql(u8, k, "Id")) set(&t.name, v);
            if (eql(u8, k, "Menu")) set(&t.menu, v);
            if (eql(u8, k, "Status")) status = v;
        } else if (eql(u8, s, "b")) {
            const v = try r.boolean();
            if (eql(u8, k, "ItemIsMenu")) t.is_menu = v;
        } else if (eql(u8, s, "a(iiay)") and eql(u8, k, "IconPixmap")) {
            const pe = try r.array(8);
            var best: i32 = 0;
            while (r.i < pe) {
                try r.pad(8);
                const w: i32 = @bitCast(try r.u32_());
                const h: i32 = @bitCast(try r.u32_());
                const be = try r.array(1);
                const d = r.d[r.i..be];
                r.i = be;
                if (w <= 0 or h <= 0 or w > 512 or h > 512 or d.len < @as(usize, @intCast(w * h * 4))) continue;
                // The smallest that still covers the size on the panel.
                if (best >= 32 and (w < 32 or w > best)) continue;
                if (best < 32 and w < best) continue;
                best = w;
                const px = try gpa.alloc(u32, @intCast(w * h));
                for (px, 0..) |*p, i| p.* = std.mem.readInt(u32, d[i * 4 ..][0..4], .big);
                if (t.px) |o| gpa.free(o);
                t.px = px;
                t.pw = w;
                t.ph = h;
            }
        } else _ = try r.skip(s, 0);
    }
    t.hidden = std.mem.eql(u8, status, "Passive");
    if (std.mem.eql(u8, status, "NeedsAttention") and att_icon.len > 0) {
        gpa.free(t.icon);
        t.icon = str(att_icon);
    }
}

pub fn nameOf(t: *const Item) []const u8 {
    return if (t.name.len > 0) t.name else t.title;
}
/// Where the user wants this one: its own choice, or where the rest is.
pub fn where(t: *const Item) panel.Where {
    return whereName(nameOf(t));
}
pub fn whereName(n: []const u8) panel.Where {
    const s = &look.cfg.s;
    if (in(s.tray_shown, n)) return .bar;
    if (in(s.tray_hidden, n)) return .hidden;
    if (in(s.tray_off, n)) return .off;
    return panel.whereIs("tray");
}
fn in(list: []const u8, n: []const u8) bool {
    var it = std.mem.tokenizeScalar(u8, list, ';');
    while (it.next()) |x| if (std.mem.eql(u8, std.mem.trim(u8, x, " "), n)) return true;
    return false;
}
pub fn setWhere(n: []const u8, to: panel.Where) void {
    const s = &look.cfg.s;
    for ([_][]const u8{ s.tray_shown, s.tray_hidden, s.tray_off }, [_][]const u8{ "tray.shown", "tray.hidden", "tray.off" }, 0..) |list, k, i| {
        const want = i == @intFromEnum(to);
        if (in(list, n) == want) continue;
        var o: std.ArrayList(u8) = .empty;
        defer o.deinit(gpa);
        var it = std.mem.tokenizeScalar(u8, list, ';');
        while (it.next()) |x| if (!std.mem.eql(u8, std.mem.trim(u8, x, " "), n)) o.print(gpa, "{s}{s}", .{ if (o.items.len > 0) ";" else "", x }) catch {};
        if (want) o.print(gpa, "{s}{s}", .{ if (o.items.len > 0) ";" else "", n }) catch {};
        conf.set("room.conf", k, if (o.items.len > 0) o.items else null) catch {};
    }
}
/// Programs that had an icon before, for the settings window; caller owns it.
pub fn known() []const u8 {
    const t = conf.read(gpa, "layout.conf") orelse return "";
    defer gpa.free(t);
    var it = std.mem.splitScalar(u8, t, '\n');
    while (it.next()) |raw| if (conf.split(raw)) |l| if (std.mem.eql(u8, l.key, "tray")) return gpa.dupe(u8, l.value) catch "";
    return "";
}
fn remember(n: []const u8) void {
    if (n.len == 0 or n.len > 100 or std.mem.indexOfAny(u8, n, ";\n") != null) return;
    const old = known();
    defer gpa.free(old);
    if (in(old, n) or old.len > 4000) return;
    const v = std.fmt.allocPrint(gpa, "{s}{s}{s}", .{ old, if (old.len > 0) ";" else "", n }) catch return;
    defer gpa.free(v);
    conf.set("layout.conf", "tray", v) catch {};
}

pub fn draw(p: *wl.Paint, t: *Item, x: i32, y: i32, size: i32) void {
    const z = p.n(size);
    if (t.icon.len > 0) if (apps.icon(t.icon, z)) |im| return p.cv.image(p.n(x), p.n(y), z, z, im);
    if (t.px) |px| {
        const im = scale(px, t.pw, t.ph, z) orelse return;
        defer gpa.free(im);
        return p.cv.image(p.n(x), p.n(y), z, z, im);
    }
    apps.drawIcon(p, "", t.title, x, y, size);
}
fn scale(px: []const u32, w: i32, h: i32, z: i32) ?[]u32 {
    const b = gpa.alloc(u8, px.len * 4) catch return null;
    defer gpa.free(b);
    for (px, 0..) |v, i| b[i * 4 ..][0..4].* = .{ @truncate(v >> 16), @truncate(v >> 8), @truncate(v), @truncate(v >> 24) };
    return apps.scaled(b.ptr, w, h, z);
}

var menu_at: [2]i32 = .{ 0, 0 };
pub fn press(i: usize, b: u32, x: i32, y: i32) void {
    if (i >= items.items.len) return;
    const t = items.items[i];
    menu_at = .{ x, y };
    if (b == c.BTN_RIGHT or t.is_menu) {
        if (t.menu.len > 1) return askMenu(t, 0);
        return call(t, "ContextMenu");
    }
    call(t, if (b == c.BTN_MIDDLE) "SecondaryActivate" else "Activate");
}
fn call(t: *Item, what: []const u8) void {
    var w: bus.Writer = .{ .a = gpa };
    defer w.b.deinit(gpa);
    w.u32_(@bitCast(menu_at[0]));
    w.u32_(@bitCast(menu_at[1]));
    bus.session.call(t.dest, t.path, face, what, "ii", w.b.items, if (std.mem.eql(u8, what, "Activate")) onActivate else null, t.id);
}
/// Some programs have no left click, only a menu.
fn onActivate(m: ?*const bus.Msg, id: usize) void {
    if (m != null) return;
    const t = byId(id) orelse return;
    if (t.menu.len > 1) askMenu(t, 0);
}
var menu_of: usize = 0;
fn askMenu(t: *Item, parent: i32) void {
    menu_of = t.id;
    var w: bus.Writer = .{ .a = gpa };
    defer w.b.deinit(gpa);
    w.u32_(@bitCast(parent));
    bus.session.call(t.dest, t.menu, "com.canonical.dbusmenu", "AboutToShow", "i", w.b.items, null, 0);
    w.u32_(1);
    const a = w.begin(4);
    w.end(a);
    bus.session.call(t.dest, t.menu, "com.canonical.dbusmenu", "GetLayout", "iias", w.b.items, onLayout, t.id);
}
fn onLayout(m0: ?*const bus.Msg, id: usize) void {
    if (byId(id) == null) return;
    const m = m0 orelse return;
    _ = pop.fresh();
    readMenu(m) catch {};
    pop.show(menu_at[0], menu_at[1], !panel.top());
}
fn readMenu(m: *const bus.Msg) !void {
    var r: bus.Reader = .{ .d = m.body };
    _ = try r.u32_();
    try r.pad(8);
    _ = try r.u32_();
    _ = try r.skip("a{sv}", 0);
    const e = try r.array(1);
    const a = pop.keep();
    while (r.i < e) {
        if (!std.mem.eql(u8, try r.sig(), "(ia{sv}av)")) return;
        try r.pad(8);
        const id = try r.u32_();
        var it: pop.Item = .{ .label = "", .go = choose, .arg = id };
        var shown = true;
        var check = false;
        var on = false;
        const pe = try r.array(8);
        while (r.i < pe) {
            try r.pad(8);
            const k = try r.str();
            const s = try r.sig();
            const eql = std.mem.eql;
            if (eql(u8, s, "s")) {
                const v = try r.str();
                if (eql(u8, k, "label")) {
                    // A single _ only marks a letter to press.
                    var o: std.ArrayList(u8) = .empty;
                    var i: usize = 0;
                    while (i < v.len) : (i += 1) {
                        if (v[i] == '_') {
                            if (i + 1 >= v.len or v[i + 1] != '_') continue;
                            i += 1;
                        }
                        try o.append(a, v[i]);
                    }
                    it.label = o.items;
                }
                if (eql(u8, k, "type")) it.line = eql(u8, v, "separator");
                if (eql(u8, k, "toggle-type")) check = v.len > 0;
                if (eql(u8, k, "children-display") and eql(u8, v, "submenu")) {
                    it.more = true;
                    it.go = deeper;
                }
            } else if (eql(u8, s, "b")) {
                const v = try r.boolean();
                if (eql(u8, k, "visible")) shown = v;
                if (eql(u8, k, "enabled") and !v) it.go = null;
            } else if (eql(u8, s, "i")) {
                const v = try r.u32_();
                if (eql(u8, k, "toggle-state")) on = v == 1;
            } else _ = try r.skip(s, 0);
        }
        _ = try r.skip("av", 0);
        if (check) it.ticked = on;
        if (shown and (it.line or it.label.len > 0)) pop.add(it);
    }
}
fn deeper(id: usize) void {
    if (byId(menu_of)) |t| askMenu(t, @bitCast(@as(u32, @intCast(id))));
}
fn choose(id: usize) void {
    const t = byId(menu_of) orelse return;
    var w: bus.Writer = .{ .a = gpa };
    defer w.b.deinit(gpa);
    w.u32_(@intCast(id));
    w.str("clicked");
    w.sig("i");
    w.u32_(0);
    w.u32_(@truncate(@as(u64, @intCast(std.time.timestamp()))));
    bus.session.call(t.dest, t.menu, "com.canonical.dbusmenu", "Event", "isvu", w.b.items, null, 0);
}
