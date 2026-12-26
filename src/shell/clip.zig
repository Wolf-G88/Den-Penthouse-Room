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
/// Pictures and lists of files are kept up to this size.
const max_kept = 32 << 20;
var list: std.ArrayList([]const u8) = .empty;
var dev: ?*c.zwlr_data_control_device_v1 = null;
/// The last copy in every form that is worth keeping, so that it can be
/// offered again once the program it came from is gone.
const Kept = struct { form: usize, data: []const u8 };
var kept: std.ArrayList(Kept) = .empty;
/// Goes up with every copy, so that late answers about an older one are dropped.
var turn: u32 = 0;
const texts = [_][:0]const u8{ "text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "TEXT", "STRING" };
/// Form 0 is text, under any of its names.
const forms = [_][:0]const u8{ texts[0], "text/uri-list", "x-special/gnome-copied-files", "application/x-kde-cutselection", "text/html", "image/png", "image/jpeg" };
const png_form = 5;
var source: ?*c.zwlr_data_control_source_v1 = null;

const Offer = struct { o: *c.zwlr_data_control_offer_v1, mime: ?[:0]const u8 = null, secret: bool = false, has: [forms.len]bool = @splat(false) };
var offers: std.ArrayList(*Offer) = .empty;

const dev_l: c.zwlr_data_control_device_v1_listener = .{ .data_offer = onOffer, .selection = onSelection, .finished = onFinished, .primary_selection = onPrimary };
const offer_l: c.zwlr_data_control_offer_v1_listener = .{ .offer = onMime };
const source_l: c.zwlr_data_control_source_v1_listener = .{ .send = onSend, .cancelled = onCancelled };

/// The settings window only pastes. Giving back what a closed program had
/// copied is the panel's work.
pub var only_read = false;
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
    for (forms[1..], 1..) |f, i| if (std.mem.eql(u8, s, f)) {
        x.has[i] = true;
    };
    for (texts, 0..) |w, i| if (std.mem.eql(u8, s, w)) {
        x.has[0] = true;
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
const Read = struct { fd: i32, form: usize, turn: u32, listed: bool, t: std.ArrayList(u8) = .empty };
fn onSelection(_: ?*anyopaque, _: ?*c.zwlr_data_control_device_v1, o: ?*c.zwlr_data_control_offer_v1) callconv(.c) void {
    if (o == null) {
        // Either the program with the copy closed, or it is about to copy
        // something else: many take the old copy back first. Only when nothing
        // new comes is the old one offered again.
        if (source == null) run.after(400, restore, 0);
        return;
    }
    run.cancel(restore, 0);
    defer dropOffer(o);
    last_secret = true;
    if (source != null) return;
    turn +%= 1;
    forget();
    const x = for (offers.items) |x| {
        if (x.o == o) break x;
    } else return;
    if (x.secret) return;
    last_secret = false;
    for (x.has, 0..) |has, i| {
        // Files are remembered in any case, for pasting on the desktop.
        if (only_read and i > 0) break;
        if (!only_read and !look.cfg.s.clipboard_history and (i < 1 or i > 3)) continue;
        if (!has or (i > png_form and x.has[png_form])) continue;
        fetch(x, i, if (i == 0) x.mime.? else forms[i]);
    }
}
fn restore(_: usize) void {
    if (only_read) return;
    if (source == null and look.cfg.s.clipboard_history and !last_secret) offerKept();
}
fn fetch(x: *Offer, form: usize, mime: [:0]const u8) void {
    const p = posix.pipe2(.{ .CLOEXEC = true, .NONBLOCK = true }) catch return;
    c.zwlr_data_control_offer_v1_receive(x.o, mime, p[1]);
    _ = c.wl_display_flush(wl.display);
    posix.close(p[1]);
    const r = gpa.create(Read) catch return posix.close(p[0]);
    r.* = .{ .fd = p[0], .form = form, .turn = turn, .listed = form == 0 and !x.has[png_form] and !x.has[png_form + 1] };
    run.watch(p[0], onRead, @intFromPtr(r));
}
fn forget() void {
    for (kept.items) |k| gpa.free(k.data);
    kept.clearAndFree(gpa);
}
fn keep(form: usize, d: []const u8) void {
    const copy = gpa.dupe(u8, d) catch return;
    kept.append(gpa, .{ .form = form, .data = copy }) catch gpa.free(copy);
}
var last_secret = false;
fn onRead(ctx: usize) void {
    const r: *Read = @ptrFromInt(ctx);
    var b: [65536]u8 = undefined;
    const n = posix.read(r.fd, &b) catch |e| if (e == error.WouldBlock) return else 0;
    if (n > 0 and r.turn == turn and r.t.items.len + n <= max_kept) return r.t.appendSlice(gpa, b[0..n]) catch {};
    run.unwatch(r.fd);
    posix.close(r.fd);
    if (n == 0 and r.turn == turn and r.t.items.len > 0) {
        keep(r.form, r.t.items);
        if (r.listed and r.t.items.len <= max_size) add(r.t.items);
    }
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
/// The last text that was copied.
pub fn newest() []const u8 {
    for (kept.items) |k| if (k.form == 0) return k.data;
    return if (list.items.len > 0) list.items[0] else "";
}
/// Makes `d` the copied thing.
pub fn give(d: []const u8, kind: enum { text, picture }) void {
    run.cancel(restore, 0);
    turn +%= 1;
    forget();
    keep(if (kind == .picture) png_form else 0, d);
    offerKept();
}
/// Files, in the forms file managers ask for, and as text for the rest.
pub fn giveFiles(text: []const u8, uris: []const u8, gnome: []const u8, cut: bool) void {
    run.cancel(restore, 0);
    turn +%= 1;
    forget();
    keep(0, text);
    keep(1, uris);
    keep(2, gnome);
    keep(3, if (cut) "1" else "0");
    offerKept();
}
/// The copied files as a list of addresses, and whether they are to be moved.
pub fn files() ?struct { list: []const u8, cut: bool } {
    var l: []const u8 = "";
    var cut = false;
    for (kept.items) |k| switch (k.form) {
        1 => l = k.data,
        2 => {
            cut = cut or std.mem.startsWith(u8, k.data, "cut");
            if (l.len == 0) l = k.data;
        },
        3 => cut = cut or std.mem.startsWith(u8, k.data, "1"),
        else => {},
    };
    return if (std.mem.indexOf(u8, l, "file://") == null) null else .{ .list = l, .cut = cut };
}
/// Nothing is copied any more: the files were moved.
pub fn clear() void {
    run.cancel(restore, 0);
    turn +%= 1;
    forget();
    c.zwlr_data_control_device_v1_set_selection(dev orelse return, null);
}
fn offerKept() void {
    if (kept.items.len == 0) return;
    const s = c.zwlr_data_control_manager_v1_create_data_source(wl.data_control orelse return) orelse return;
    _ = c.zwlr_data_control_source_v1_add_listener(s, &source_l, null);
    for (kept.items) |k| {
        if (k.form == 0) {
            for (texts) |t| c.zwlr_data_control_source_v1_offer(s, t);
        } else c.zwlr_data_control_source_v1_offer(s, forms[k.form]);
    }
    source = s;
    c.zwlr_data_control_device_v1_set_selection(dev orelse return, s);
}
fn isText(m: []const u8) bool {
    for (texts) |t| if (std.mem.eql(u8, m, t)) return true;
    return false;
}
fn onSend(_: ?*anyopaque, _: ?*c.zwlr_data_control_source_v1, m: [*c]const u8, fd: i32) callconv(.c) void {
    defer posix.close(fd);
    const want = std.mem.span(m);
    const d = for (kept.items) |k| {
        if (std.mem.eql(u8, want, forms[k.form])) break k.data;
        if (k.form == 0 and isText(want)) break k.data;
    } else return;
    // A helper process writes, so a slow reader can't hold us up.
    const pid = std.c.fork();
    if (pid == 0) {
        if (std.c.fork() != 0) std.c._exit(0);
        var i: usize = 0;
        while (i < d.len) {
            const n = std.c.write(fd, d.ptr + i, d.len - i);
            if (n < 0 and std.c._errno().* == @intFromEnum(posix.E.AGAIN)) {
                var pf = [_]posix.pollfd{.{ .fd = fd, .events = posix.POLL.OUT, .revents = 0 }};
                if ((posix.poll(&pf, 30_000) catch 0) == 0) break;
                continue;
            }
            if (n <= 0) break;
            i += @intCast(n);
        }
        std.c._exit(0);
    }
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
    empty();
    s.redraw();
}
pub fn empty() void {
    for (list.items) |t| gpa.free(t);
    list.clearRetainingCapacity();
}
pub fn held() usize {
    return list.items.len;
}
fn pick(i: usize) void {
    if (i >= list.items.len) return;
    const t = gpa.dupe(u8, list.items[i]) catch return;
    defer gpa.free(t);
    add(t);
    give(t, .text);
    pop.close();
}
