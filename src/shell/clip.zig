//! Copied text: a history kept in memory only, and what was copied stays
//! after the program it came from has closed.
const std = @import("std");
const wl = @import("wl.zig");
const c = wl.c;
const look = @import("look.zig");
const pop = @import("pop.zig");
const panel = @import("panel.zig");
const run = @import("run.zig");
const gfx = @import("common").gfx;
const posix = std.posix;
const gpa = std.heap.c_allocator;

const max = 40;
const max_size = 1 << 20;
var list: std.ArrayList([]const u8) = .empty;
var dev: ?*c.zwlr_data_control_device_v1 = null;
/// What we offer to others when the copy is ours.
var mine: []const u8 = "";
var mine_kind: enum { text, picture } = .text;
var source: ?*c.zwlr_data_control_source_v1 = null;

const Offer = struct { o: *c.zwlr_data_control_offer_v1, mime: ?[:0]const u8 = null, secret: bool = false, picture: bool = false };
var offers: std.ArrayList(*Offer) = .empty;

const dev_l: c.zwlr_data_control_device_v1_listener = .{ .data_offer = onOffer, .selection = onSelection, .finished = onFinished, .primary_selection = onPrimary };
const offer_l: c.zwlr_data_control_offer_v1_listener = .{ .offer = onMime };
const source_l: c.zwlr_data_control_source_v1_listener = .{ .send = onSend, .cancelled = onCancelled };

pub fn init() void {
    const m = wl.data_control orelse return;
    dev = c.zwlr_data_control_manager_v1_get_data_device(m, wl.seat orelse return);
    _ = c.zwlr_data_control_device_v1_add_listener(dev, &dev_l, null);
}
fn onOffer(_: ?*anyopaque, _: ?*c.zwlr_data_control_device_v1, o: ?*c.zwlr_data_control_offer_v1) callconv(.c) void {
    const x = gpa.create(Offer) catch return;
    x.* = .{ .o = o.? };
    offers.append(gpa, x) catch {};
    _ = c.zwlr_data_control_offer_v1_add_listener(o, &offer_l, x);
}
fn onMime(d: ?*anyopaque, _: ?*c.zwlr_data_control_offer_v1, m: [*c]const u8) callconv(.c) void {
    const x: *Offer = @ptrCast(@alignCast(d));
    const s = std.mem.span(m);
    // Password managers ask for their copies not to be kept.
    if (std.mem.eql(u8, s, "x-kde-passwordManagerHint")) x.secret = true;
    if (std.mem.startsWith(u8, s, "image/")) x.picture = true;
    for ([_][:0]const u8{ "text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "TEXT", "STRING" }, 0..) |w, i| if (std.mem.eql(u8, s, w)) {
        if (x.mime == null or i == 0) x.mime = w;
    };
}
fn dropOffer(o: ?*c.zwlr_data_control_offer_v1) void {
    for (offers.items, 0..) |x, i| if (x.o == o) {
        c.zwlr_data_control_offer_v1_destroy(x.o);
        gpa.destroy(x);
        _ = offers.swapRemove(i);
        return;
    };
}
fn onPrimary(_: ?*anyopaque, _: ?*c.zwlr_data_control_device_v1, o: ?*c.zwlr_data_control_offer_v1) callconv(.c) void {
    if (o != null) dropOffer(o);
}
fn onFinished(_: ?*anyopaque, d: ?*c.zwlr_data_control_device_v1) callconv(.c) void {
    c.zwlr_data_control_device_v1_destroy(d);
    dev = null;
}
const Read = struct { fd: i32, t: std.ArrayList(u8) = .empty };
fn onSelection(_: ?*anyopaque, _: ?*c.zwlr_data_control_device_v1, o: ?*c.zwlr_data_control_offer_v1) callconv(.c) void {
    if (o == null) {
        // The program with the copy closed: keep offering the last text.
        if (source == null and look.cfg.s.clipboard_history and list.items.len > 0 and !last_secret) give(list.items[0], .text);
        return;
    }
    defer dropOffer(o);
    last_secret = true;
    if (source != null or !look.cfg.s.clipboard_history) return;
    const x = for (offers.items) |x| {
        if (x.o == o) break x;
    } else return;
    if (x.secret or x.mime == null or x.picture) return;
    last_secret = false;
    const p = posix.pipe2(.{ .CLOEXEC = true, .NONBLOCK = true }) catch return;
    c.zwlr_data_control_offer_v1_receive(x.o, x.mime.?, p[1]);
    _ = c.wl_display_flush(wl.display);
    posix.close(p[1]);
    const r = gpa.create(Read) catch return posix.close(p[0]);
    r.* = .{ .fd = p[0] };
    run.watch(p[0], onRead, @intFromPtr(r));
}
var last_secret = false;
fn onRead(ctx: usize) void {
    const r: *Read = @ptrFromInt(ctx);
    var b: [16384]u8 = undefined;
    const n = posix.read(r.fd, &b) catch |e| if (e == error.WouldBlock) return else 0;
    if (n > 0 and r.t.items.len + n <= max_size) return r.t.appendSlice(gpa, b[0..n]) catch {};
    run.unwatch(r.fd);
    posix.close(r.fd);
    if (n == 0) add(r.t.items);
    r.t.deinit(gpa);
    gpa.destroy(r);
}
fn add(t: []const u8) void {
    if (std.mem.trim(u8, t, " \t\r\n").len == 0) return;
    for (list.items, 0..) |x, i| if (std.mem.eql(u8, x, t)) {
        gpa.free(list.orderedRemove(i));
        break;
    };
    list.insert(gpa, 0, gpa.dupe(u8, t) catch return) catch return;
    if (list.items.len > max) gpa.free(list.pop().?);
}
/// Makes `d` the copied thing.
pub fn give(d: []const u8, kind: @TypeOf(mine_kind)) void {
    const m = wl.data_control orelse return;
    const v = dev orelse return;
    const s = c.zwlr_data_control_manager_v1_create_data_source(m) orelse return;
    const copy = gpa.dupe(u8, d) catch return;
    if (mine.len > 0) gpa.free(mine);
    mine = copy;
    mine_kind = kind;
    _ = c.zwlr_data_control_source_v1_add_listener(s, &source_l, null);
    if (kind == .picture) c.zwlr_data_control_source_v1_offer(s, "image/png") else for ([_][*:0]const u8{ "text/plain;charset=utf-8", "text/plain", "UTF8_STRING", "TEXT", "STRING" }) |t| c.zwlr_data_control_source_v1_offer(s, t);
    source = s;
    c.zwlr_data_control_device_v1_set_selection(v, s);
}
fn onSend(_: ?*anyopaque, _: ?*c.zwlr_data_control_source_v1, _: [*c]const u8, fd: i32) callconv(.c) void {
    // A helper process writes, so a slow reader can't hold us up.
    const pid = std.c.fork();
    if (pid == 0) {
        if (std.c.fork() != 0) std.c._exit(0);
        var i: usize = 0;
        while (i < mine.len) {
            const n = std.c.write(fd, mine.ptr + i, mine.len - i);
            if (n <= 0) break;
            i += @intCast(n);
        }
        std.c._exit(0);
    }
    posix.close(fd);
    if (pid > 0) _ = std.c.waitpid(pid, null, 0);
}
fn onCancelled(_: ?*anyopaque, s: ?*c.zwlr_data_control_source_v1) callconv(.c) void {
    if (source == s) source = null;
    c.zwlr_data_control_source_v1_destroy(s);
}

const W = 400;
var scroll: usize = 0;
const do: wl.Do = .{ .draw = draw, .act = act, .key = key, .wheel = wheel, .closed = pop.gone };
pub fn toggle(s: *wl.Surf, mx: i32) void {
    scroll = 0;
    const at = panel.nextTo(s, mx, W);
    _ = pop.open(.{ .name = "den-room-clip", .do = &do, .w = W, .h = 440, .out = s.o.out }, at[0], at[1]);
}
pub fn openAt(o: *wl.Out, x: i32, y: i32) void {
    scroll = 0;
    _ = pop.open(.{ .name = "den-room-clip", .do = &do, .w = W, .h = 440, .out = o }, x, y);
}
fn key(_: *wl.Surf, k: wl.Key) void {
    if (k.sym == c.XKB_KEY_Escape) return pop.close();
    if (k.text.len == 1 and k.text[0] >= '1' and k.text[0] <= '9') pick(scroll + k.text[0] - '1');
}
fn wheel(s: *wl.Surf, d: f32) void {
    if (d < 0) scroll -|= 1 else scroll = @min(scroll + 1, list.items.len -| 9);
    s.redraw();
}
fn draw(s: *wl.Surf, p: *wl.Paint) void {
    const th = &look.th;
    look.card(p, .{ .w = s.w, .h = s.h }, true);
    _ = p.text(.{ .x = 20, .y = 12, .w = 200, .h = 28 }, "Clipboard", look.font() + 3, th.text, .{ .bold = true });
    if (list.items.len == 0) {
        _ = p.text(.{ .y = 60, .w = s.w, .h = 80 }, if (look.cfg.s.clipboard_history) "Text you copy shows here" else "The history is switched off", look.font(), th.dim, .{ .center = true });
        return;
    }
    const cr: gfx.Rect = .{ .x = s.w - 96, .y = 12, .w = 80, .h = 28 };
    look.button(p, cr, "Clear", .plain, s.hit(cr, 2, 0));
    var y: i32 = 50;
    for (list.items[@min(scroll, list.items.len)..], 0..) |t, i| {
        if (y + 38 > s.h - 10) break;
        const r: gfx.Rect = .{ .x = 10, .y = y, .w = s.w - 20, .h = 38 };
        if (s.hit(r, 1, scroll + i)) look.lit(p, r, false);
        var b: [160]u8 = undefined;
        var n: usize = 0;
        for (std.mem.trimLeft(u8, t, " \t\r\n")) |ch| {
            if (n == b.len) break;
            const x = if (ch < 32) ' ' else ch;
            if (x == ' ' and n > 0 and b[n - 1] == ' ') continue;
            b[n] = x;
            n += 1;
        }
        var nb: [4]u8 = undefined;
        if (i < 9) _ = p.text(.{ .x = 18, .y = y, .w = 20, .h = 38 }, std.fmt.bufPrint(&nb, "{d}", .{i + 1}) catch "", look.font() - 2, th.accent, .{ .bold = true });
        _ = p.text(.{ .x = 40, .y = y, .w = s.w - 60, .h = 38 }, b[0..n], look.font(), th.text, .{});
        y += 42;
    }
}
fn act(s: *wl.Surf, id: u32, i: usize, _: u32) void {
    if (id == 1) return pick(i);
    for (list.items) |t| gpa.free(t);
    list.clearRetainingCapacity();
    s.redraw();
}
fn pick(i: usize) void {
    if (i >= list.items.len) return;
    const t = gpa.dupe(u8, list.items[i]) catch return;
    defer gpa.free(t);
    add(t);
    give(t, .text);
    pop.close();
}
