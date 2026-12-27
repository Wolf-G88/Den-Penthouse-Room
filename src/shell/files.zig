//! What the right-click menu does with files on the desktop: cut, copy and
//! paste, new names, opening with another program, and emptying the trash.
const std = @import("std");
const wl = @import("wl.zig");
const c = wl.c;
const look = @import("look.zig");
const pop = @import("pop.zig");
const run = @import("run.zig");
const clip = @import("clip.zig");
const desk = @import("desk.zig");
const apps = @import("apps.zig");
const panel = @import("panel.zig");
const notify = @import("notify.zig");
const common = @import("common");
const gfx = common.gfx;
const Line = @import("save.zig").Line;
const gpa = std.heap.c_allocator;
const linux = std.os.linux;

// Copied files

/// A path as other programs write it: file:///home/a%20b
fn uri(a: std.mem.Allocator, p: []const u8) []const u8 {
    var o: std.ArrayList(u8) = .empty;
    o.appendSlice(a, "file://") catch return "";
    for (p) |ch| if (std.ascii.isAlphanumeric(ch) or std.mem.indexOfScalar(u8, "/-_.~", ch) != null) o.append(a, ch) catch {} else o.print(a, "%{X:0>2}", .{ch}) catch {};
    return o.items;
}
fn fromUri(a: std.mem.Allocator, u: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, u, "file://")) return null;
    const at = std.mem.indexOfScalarPos(u8, u, 7, '/') orelse return null;
    const p = std.Uri.percentDecodeInPlace(a.dupe(u8, u[at..]) catch return null);
    return if (p.len < 2 or std.mem.indexOfScalar(u8, p, 0) != null) null else std.mem.trimRight(u8, p, "/");
}
test "paths to addresses and back" {
    var ar = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    try std.testing.expectEqualStrings("file:///a%20b/%25%C3%BC.txt", uri(a, "/a b/%ü.txt"));
    try std.testing.expectEqualStrings("/a b/%ü.txt", fromUri(a, uri(a, "/a b/%ü.txt")).?);
    try std.testing.expectEqualStrings("/x", fromUri(a, "file://host/x/").?);
    try std.testing.expect(fromUri(a, "https://a/b") == null);
    try std.testing.expect(fromUri(a, "file:///") == null);
}
pub fn copy(p: []const u8, cut: bool) void {
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    const u = uri(a, p);
    clip.giveFiles(p, std.fmt.allocPrint(a, "{s}\r\n", .{u}) catch return, std.fmt.allocPrint(a, "{s}\n{s}", .{ if (cut) "cut" else "copy", u }) catch return, cut);
}
/// Several files, one address to a line.
pub fn uris(a: std.mem.Allocator, l: []const []const u8) []const u8 {
    var o: std.ArrayList(u8) = .empty;
    for (l) |p| o.print(a, "{s}\r\n", .{uri(a, p)}) catch break;
    return o.items;
}
pub fn copyAll(l: []const []const u8, cut: bool) void {
    if (l.len == 1) return copy(l[0], cut);
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    const text = std.mem.join(a, "\n", l) catch return;
    var g: std.ArrayList(u8) = .empty;
    g.appendSlice(a, if (cut) "cut" else "copy") catch return;
    for (l) |p| g.print(a, "\n{s}", .{uri(a, p)}) catch return;
    clip.giveFiles(text, uris(a, l), g.items, cut);
}
/// Dropped on a folder: moved into it, or copied from another disk.
pub fn moveInto(dir: []const u8, l: []const []const u8) void {
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    var cmd: std.ArrayList(u8) = .empty;
    var taken: std.StringHashMapUnmanaged(void) = .empty;
    for (l) |p| {
        if (std.mem.eql(u8, p, dir) or std.mem.eql(u8, std.fs.path.dirname(p) orelse "", dir)) continue;
        const to = freeName(a, dir, std.fs.path.basename(p), &taken) orelse continue;
        cmd.print(a, "mv -n -T -- {s} {s} 2>&1\n", .{ run.quote(a, p), run.quote(a, to) }) catch return;
    }
    if (cmd.items.len > 0) run.ask(cmd.items, "", 0, onMoved);
}
fn onMoved(t: []const u8, _: usize) void {
    if (t.len > 0) notify.say("dialog-error", "Not everything was moved", std.mem.trim(u8, t, "\n "), "");
}
/// Puts the copied files into a folder, under a free name if theirs is taken.
pub fn paste(dir: []const u8) void {
    const got = clip.files() orelse return;
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    var cmd: std.ArrayList(u8) = .empty;
    var taken: std.StringHashMapUnmanaged(void) = .empty;
    var it = std.mem.tokenizeAny(u8, got.list, "\r\n");
    while (it.next()) |u| {
        const p = fromUri(a, u) orelse continue;
        const from = std.fs.path.dirname(p) orelse continue;
        // Moved to where it already is.
        if (got.cut and std.mem.eql(u8, from, dir)) continue;
        const to = freeName(a, dir, std.fs.path.basename(p), &taken) orelse continue;
        cmd.print(a, "{s} {s} {s} 2>&1\n", .{ if (got.cut) "mv -n -T --" else "cp -a -T --", run.quote(a, p), run.quote(a, to) }) catch return;
    }
    if (cmd.items.len > 0) run.ask(cmd.items, "", 0, onPasted);
    if (got.cut) clip.clear();
}
fn onPasted(t: []const u8, _: usize) void {
    if (t.len > 0) notify.say("dialog-error", "Not everything was pasted", std.mem.trim(u8, t, "\n "), "");
}
/// "a.txt", then "a 2.txt" and so on.
fn freeName(a: std.mem.Allocator, dir: []const u8, name: []const u8, taken: *std.StringHashMapUnmanaged(void)) ?[]const u8 {
    const e = stem(name);
    var i: u32 = 1;
    while (i < 1000) : (i += 1) {
        const n = if (i == 1) name else std.fmt.allocPrint(a, "{s} {d}{s}", .{ name[0..e], i, name[e..] }) catch return null;
        const p = std.fs.path.join(a, &.{ dir, n }) catch return null;
        if (there(p) or taken.contains(p)) continue;
        taken.put(a, p, {}) catch {};
        return p;
    }
    return null;
}
/// How much of a name comes before its ending.
fn stem(name: []const u8) usize {
    const e = std.fs.path.extension(name);
    const n = name.len - e.len;
    return if (std.mem.endsWith(u8, name[0..n], ".tar")) n - 4 else n;
}
test stem {
    try std.testing.expectEqual(@as(usize, 1), stem("a.txt"));
    try std.testing.expectEqual(@as(usize, 1), stem("a.tar.gz"));
    try std.testing.expectEqual(@as(usize, 5), stem(".conf"));
    try std.testing.expectEqual(@as(usize, 3), stem("abc"));
}
/// Also true for a link that leads nowhere.
fn there(p: []const u8) bool {
    var b: [std.fs.max_path_bytes]u8 = undefined;
    _ = std.fs.cwd().readLink(p, &b) catch |e| return e != error.FileNotFound;
    return true;
}

// Programs

/// A terminal that starts in a folder.
pub fn terminalIn(dir: []const u8) void {
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    const own = look.cfg.s.apps_terminal;
    run.spawn(std.fmt.allocPrint(a, "cd {s} || exit; {s}", .{ run.quote(a, dir), if (own.len > 0) own else common.conf.any_terminal }) catch return);
}
pub fn hasPenthouse() bool {
    var it = std.mem.tokenizeScalar(u8, look.cfg.s.apps_files, ' ');
    const n = std.fs.path.basename(it.next() orelse return false);
    return std.mem.eql(u8, n, "penthouse") or std.mem.eql(u8, n, "den-penthouse");
}
/// Asks Den Penthouse for its --select or --properties of one file.
pub fn penthouse(what: []const u8, p: []const u8) void {
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    run.spawn(std.fmt.allocPrint(a, "exec {s} --{s} {s}", .{ look.cfg.s.apps_files, what, run.quote(a, p) }) catch return);
}
var with: []const u8 = "";
var with_xy: [2]i32 = .{ 0, 0 };
/// Looks up which programs open this kind of file, then lists them.
pub fn openWith(p: []const u8, xy: [2]i32) void {
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    set(&with, p);
    with_xy = xy;
    const cmd =
        \\f={s}
        \\t=$(LC_ALL=C gio info -a standard::content-type "$f" 2>/dev/null | sed -n 's/.*content-type: //p')
        \\[ -n "$t" ] || t=$(xdg-mime query filetype "$f" 2>/dev/null)
        \\t=${{t%%;*}}
        \\echo "T $t"
        \\d=$(xdg-mime query default "$t" 2>/dev/null)
        \\echo "$d"
        \\case $t in text/plain) u=;; text/*) u=text/plain;; *) u=;; esac
        \\IFS=:
        \\for k in "$t" $u; do
        \\ for i in ${{XDG_DATA_HOME:-$HOME/.local/share}} ${{XDG_DATA_DIRS:-/usr/local/share:/usr/share}}; do
        \\  grep -RlsE --include='*.desktop' "^MimeType=(.*;)?$k(;|\$)" "$i/applications" | while read -r f; do echo "${{f#"$i/applications/"}}" | tr / -; done
        \\ done
        \\done
    ;
    run.ask(std.fmt.allocPrint(a, cmd, .{run.quote(a, p)}) catch return, "", 0, onWith);
}
fn onWith(t: []const u8, _: usize) void {
    apps.load();
    _ = pop.fresh();
    var n: usize = 0;
    var had: std.StaticBitSet(4096) = .initEmpty();
    var it = std.mem.tokenizeScalar(u8, t, '\n');
    with_type.clearRetainingCapacity();
    offered = 0;
    var def = true;
    while (it.next()) |id| if (std.mem.startsWith(u8, id, "T ")) with_type.appendSlice(gpa, id[2..]) catch {} else for (apps.list.items, 0..) |x, i| {
        if (i >= 4096 or had.isSet(i) or !std.mem.endsWith(u8, id, ".desktop") or !std.mem.eql(u8, x.id, id[0 .. id.len - 8])) continue;
        had.set(i);
        if (offered < offer.len) {
            offer[offered] = .{ .app = i, .now = def };
            offered += 1;
        }
        def = false;
        if (n < 15) pop.add(.{ .label = pop.keep().dupe(u8, x.name) catch continue, .go = startWith, .arg = i });
        n += 1;
    };
    if (n == 0) pop.add(.{ .label = "No program here says it opens this" }) else if (with_type.items.len > 0) {
        pop.add(.{ .label = "", .line = true });
        pop.add(.{ .label = "Always open these with", .go = menuAlways, .more = true });
    }
    pop.show(with_xy[0], with_xy[1], false);
}
/// The kind of file the menu is about, and the programs in it.
var with_type: std.ArrayList(u8) = .empty;
var offer: [15]struct { app: usize, now: bool } = undefined;
var offered: usize = 0;
fn menuAlways(_: usize) void {
    _ = pop.fresh();
    for (offer[0..offered]) |o| if (o.app < apps.list.items.len) pop.add(.{ .label = pop.keep().dupe(u8, apps.list.items[o.app].name) catch continue, .ticked = o.now, .go = always, .arg = o.app });
    pop.show(with_xy[0], with_xy[1], false);
}
/// Every program that asks the system what opens a file goes by this.
fn always(i: usize) void {
    if (i >= apps.list.items.len) return;
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    const id = std.fmt.allocPrint(a, "{s}.desktop", .{apps.list.items[i].id}) catch return;
    run.ask(std.fmt.allocPrint(a, "{{ gio mime {s} {s} || xdg-mime default {s} {s}; }} >/dev/null 2>&1 && echo ok", .{ run.quote(a, with_type.items), run.quote(a, id), run.quote(a, id), run.quote(a, with_type.items) }) catch return, "", i, onAlways);
}
fn onAlways(t: []const u8, i: usize) void {
    if (!std.mem.startsWith(u8, t, "ok")) return notify.say("dialog-error", "The choice was not saved", "The system's list of programs could not be written.", "");
    startWith(i);
}
fn startWith(i: usize) void {
    if (i >= apps.list.items.len) return;
    const x = &apps.list.items[i];
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    // gio puts the file where the program wants it; without gio, at the end.
    const cmd =
        \\f={s}
        \\IFS=:
        \\for i in ${{XDG_DATA_HOME:-$HOME/.local/share}} ${{XDG_DATA_DIRS:-/usr/local/share:/usr/share}}; do
        \\ d=$i/applications/{s}.desktop
        \\ [ -f "$d" ] && command -v gio >/dev/null && exec gio launch "$d" "$f"
        \\done
        \\unset IFS
        \\exec {s}{s} "$f"
    ;
    run.startOn(std.fmt.allocPrint(a, cmd, .{ run.quote(a, with), run.quote(a, x.id), if (x.term) "${TERMINAL:-x-terminal-emulator} -e " else "", x.exec }) catch return, x.name, x.strong);
}
/// What a program offers besides opening, such as a private window. The
/// memory is the menu's own.
pub const Extra = struct {
    name: []const u8,
    exec: []const u8,
    strong: bool = false,
    pub fn open(e: Extra) void {
        var ar = std.heap.ArenaAllocator.init(gpa);
        defer ar.deinit();
        run.spawn(if (e.strong) common.gpu.on(ar.allocator(), e.exec) else e.exec);
    }
};
pub fn extras(a: std.mem.Allocator, t: []const u8) []Extra {
    var o: std.ArrayList(Extra) = .empty;
    var names: []const u8 = "";
    var it = std.mem.splitScalar(u8, t, '\n');
    var part: enum { main, extra, other } = .other;
    while (it.next()) |raw| {
        const l = std.mem.trim(u8, raw, " \r\t");
        if (l.len > 0 and l[0] == '[') {
            part = .other;
            if (std.mem.eql(u8, l, "[Desktop Entry]")) part = .main;
            if (std.mem.startsWith(u8, l, "[Desktop Action ") and l[l.len - 1] == ']') {
                var n = std.mem.tokenizeScalar(u8, names, ';');
                while (n.next()) |x| if (std.mem.eql(u8, x, l[16 .. l.len - 1])) {
                    o.append(a, .{ .name = "", .exec = "" }) catch return &.{};
                    part = .extra;
                    break;
                };
            }
            continue;
        }
        const kv = common.conf.split(l) orelse continue;
        if (part == .main and std.mem.eql(u8, kv.key, "Actions")) names = kv.value;
        if (part != .extra) continue;
        const e = &o.items[o.items.len - 1];
        if (std.mem.eql(u8, kv.key, "Name")) e.name = kv.value;
        if (std.mem.eql(u8, kv.key, "Exec")) e.exec = apps.clean(a, kv.value);
    }
    const strong = if (apps.parse(a, "", t)) |x| x.strong else false;
    var n: usize = 0;
    for (o.items) |e| if (e.name.len > 0 and e.exec.len > 0 and n < 10) {
        o.items[n] = e;
        o.items[n].strong = strong;
        n += 1;
    };
    return o.items[0..n];
}
test extras {
    var ar = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer ar.deinit();
    const l = extras(ar.allocator(), "[Desktop Entry]\nName=B\nActions=new;gone;\n[Desktop Action new]\nName=New window\nName[de]=Neu\nExec=b --new %U\n[Desktop Action old]\nName=Old\nExec=b\n");
    try std.testing.expectEqual(@as(usize, 1), l.len);
    try std.testing.expectEqualStrings("New window", l[0].name);
    try std.testing.expectEqualStrings("b --new", l[0].exec);
    try std.testing.expect(!l[0].strong);
    try std.testing.expect(extras(ar.allocator(), "[Desktop Entry]\nName=B\nExec=b\nPrefersNonDefaultGPU=true\nActions=new;\n[Desktop Action new]\nName=New\nExec=b --new\n")[0].strong);
}

// The trash

/// Trash folders by the common rules: the one at home, and one on each drive.
fn trashes(a: std.mem.Allocator) []const []const u8 {
    var o: std.ArrayList([]const u8) = .empty;
    const data = std.posix.getenv("XDG_DATA_HOME") orelse "";
    const home = std.posix.getenv("HOME") orelse "";
    if (data.len > 1 and data[0] == '/') {
        o.append(a, std.fs.path.join(a, &.{ data, "Trash" }) catch return &.{}) catch {};
    } else if (home.len > 1 and home[0] == '/') o.append(a, std.fs.path.join(a, &.{ home, ".local/share/Trash" }) catch return &.{}) catch {};
    const t = std.fs.cwd().readFileAlloc(a, "/proc/self/mounts", 1 << 20) catch return o.items;
    var it = std.mem.splitScalar(u8, t, '\n');
    while (it.next()) |l| {
        // Network drives could keep us waiting.
        if (!std.mem.startsWith(u8, l, "/dev/")) continue;
        var f = std.mem.splitScalar(u8, l, ' ');
        _ = f.next();
        const top = plain(a, f.next() orelse continue);
        const p = std.fmt.allocPrint(a, "{s}/.Trash-{d}", .{ if (top.len == 1) "" else top, linux.getuid() }) catch continue;
        const known = for (o.items) |x| {
            if (std.mem.eql(u8, x, p)) break true;
        } else false;
        if (!known and mine(p)) o.append(a, p) catch {};
    }
    return o.items;
}
/// A real folder of this user, not a link to somewhere else.
fn mine(p: []const u8) bool {
    var b: [std.fs.max_path_bytes:0]u8 = undefined;
    if (p.len >= b.len) return false;
    @memcpy(b[0..p.len], p);
    b[p.len] = 0;
    var s: linux.Stat = undefined;
    if (linux.E.init(linux.lstat(&b, &s)) != .SUCCESS) return false;
    return s.mode & linux.S.IFMT == linux.S.IFDIR and s.uid == linux.getuid();
}
/// Mount points write a space as \040.
fn plain(a: std.mem.Allocator, s: []const u8) []const u8 {
    var o: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] == '\\' and i + 3 < s.len) if (std.fmt.parseInt(u8, s[i + 1 .. i + 4], 8)) |v| {
            o.append(a, v) catch {};
            i += 3;
            continue;
        } else |_| {};
        o.append(a, s[i]) catch {};
    }
    return o.items;
}
test plain {
    var ar = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer ar.deinit();
    try std.testing.expectEqualStrings("/media/My Disk", plain(ar.allocator(), "/media/My\\040Disk"));
}
pub fn trashed() usize {
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    var n: usize = 0;
    for (trashes(a)) |r| {
        const p = std.fs.path.join(a, &.{ r, "files" }) catch continue;
        var d = std.fs.cwd().openDir(p, .{ .iterate = true, .no_follow = true }) catch continue;
        defer d.close();
        var it = d.iterate();
        while (it.next() catch null) |_| n += 1;
    }
    return n;
}
fn empty() void {
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    var cmd: std.ArrayList(u8) = .empty;
    cmd.appendSlice(a, "exec 2>&1\n") catch return;
    for (trashes(a)) |r| for ([_][]const u8{ "files", "info" }) |sub| {
        const q = run.quote(a, std.fs.path.join(a, &.{ r, sub }) catch continue);
        // Folders that were write-protected can't be emptied before that is undone.
        cmd.print(a, "d={s}; if [ -d \"$d\" ] && [ ! -L \"$d\" ]; then find \"$d\" -xdev -mindepth 1 -type d ! -perm -700 -exec chmod u+rwx {{}} \\;; find \"$d\" -xdev -mindepth 1 -delete; fi\n", .{q}) catch return;
    };
    run.ask(cmd.items, "", 0, onEmptied);
}
fn onEmptied(t: []const u8, _: usize) void {
    if (t.len > 0) notify.say("dialog-error", "The trash could not be emptied completely", std.mem.trim(u8, t, "\n "), "") else notify.say("user-trash", "The trash is empty", "", "");
}
pub fn toTrash(p: []const u8) void {
    allToTrash(&.{p});
}
pub fn allToTrash(l: []const []const u8) void {
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    var cmd: std.ArrayList(u8) = .empty;
    cmd.appendSlice(a, "gio trash --") catch return;
    for (l) |p| cmd.print(a, " {s}", .{run.quote(a, p)}) catch return;
    cmd.appendSlice(a, " 2>&1") catch return;
    run.ask(cmd.items, "", 0, onTrash);
}
fn onTrash(t: []const u8, _: usize) void {
    if (t.len > 0) notify.say("user-trash", "It was not moved to the trash", std.mem.trim(u8, t, "\n "), "");
}

// The question before emptying, and the window for a new name

const W = 420;
const H = 168;
const sure_do: wl.Do = .{ .draw = drawSure, .act = actSure, .key = keySure, .closed = pop.gone };
const Question = struct { sign: ?look.Sign = null, title: []const u8, lines: [2][]const u8, no: []const u8, yes: []const u8, go: *const fn () void };
var question: Question = undefined;
var said: [2][160]u8 = undefined;
/// Starts on the button that keeps everything.
var yes = false;
pub fn askEmpty() void {
    const count = trashed();
    if (count == 0) return;
    sure(.{ .title = "Empty the trash?", .lines = .{ if (count == 1) "One thing in it will be deleted for good." else std.fmt.bufPrint(&said[0], "{d} things in it will be deleted for good.", .{count}) catch "", "This can't be undone." }, .no = "Keep them", .yes = "Empty trash", .go = empty });
}
/// Asks before something that can't be undone.
pub fn sure(q: Question) void {
    question = q;
    for (&question.lines, &said) |*l, *b| {
        const n = @min(l.len, b.len);
        std.mem.copyForwards(u8, b[0..n], l.*[0..n]);
        l.* = b[0..n];
    }
    yes = false;
    const o = panel.outHere() orelse return;
    const z = desk.sizeOf(o);
    const k = wl.zoom("den-room-ask");
    _ = pop.open(.{ .name = "den-room-ask", .do = &sure_do, .w = W, .h = H, .out = o }, @divTrunc(z[0] - wl.times(W, k), 2), @divTrunc(z[1] - wl.times(H, k), 2));
}
fn drawSure(s: *wl.Surf, p: *wl.Paint) void {
    const th = &look.th;
    look.card(p, .{ .w = s.w, .h = s.h }, true);
    if (question.sign) |g| look.sign(p, g, 22, 24, 34, th.alert_shine) else p.icon(.trash, 22, 24, 34, th.alert_shine);
    _ = p.text(.{ .x = 74, .y = 16, .w = s.w - 90, .h = 28 }, question.title, look.font() + 3, th.text, .{ .bold = true });
    _ = p.text(.{ .x = 74, .y = 48, .w = s.w - 90, .h = 24 }, question.lines[0], look.font(), th.text, .{});
    _ = p.text(.{ .x = 74, .y = 72, .w = s.w - 90, .h = 24 }, question.lines[1], look.font(), th.dim, .{});
    const no: gfx.Rect = .{ .x = s.w - 292, .y = s.h - 52, .w = 130, .h = 36 };
    const go: gfx.Rect = .{ .x = s.w - 152, .y = s.h - 52, .w = 132, .h = 36 };
    const over_no = s.hit(no, 1, 0);
    const over_go = s.hit(go, 2, 0);
    if (over_no) yes = false;
    if (over_go) yes = true;
    for ([_]gfx.Rect{ no, go }, [_]bool{ !yes, yes }) |r, on| if (on) p.round(r.inset(-3), 9, th.accent);
    look.button(p, no, question.no, .plain, over_no);
    look.button(p, go, question.yes, .danger, over_go);
}
fn actSure(_: *wl.Surf, id: u32, _: usize, _: u32) void {
    pop.close();
    if (id == 2) question.go();
}
fn keySure(s: *wl.Surf, k: wl.Key) void {
    switch (k.sym) {
        c.XKB_KEY_Escape => return pop.close(),
        c.XKB_KEY_Left, c.XKB_KEY_Right, c.XKB_KEY_Tab => yes = !yes,
        c.XKB_KEY_Return, c.XKB_KEY_KP_Enter => return actSure(s, if (yes) 2 else 1, 0, 0),
        else => {},
    }
    s.redraw();
}

const name_do: wl.Do = .{ .draw = drawName, .act = actName, .key = keyName, .closed = pop.gone };
var old: []const u8 = "";
var line: Line = .{};
/// The name is written inside the file, as programs on the desktop have it.
var inside = false;
var why: []const u8 = "";
fn set(v: *[]const u8, s: []const u8) void {
    const n = gpa.dupe(u8, s) catch return;
    if (v.len > 0) gpa.free(v.*);
    v.* = n;
}
pub fn rename(p: []const u8, shown: []const u8, in: bool, xy: [2]i32) void {
    set(&old, p);
    inside = in;
    why = "";
    line.set(shown);
    line.all = true;
    // Typing leaves the ending alone, unless it is marked too.
    line.tail = if (in) 0 else shown.len - stem(shown);
    _ = pop.open(.{ .name = "den-room-name", .do = &name_do, .w = W, .h = 148 }, xy[0], xy[1]);
}
fn drawName(s: *wl.Surf, p: *wl.Paint) void {
    const th = &look.th;
    const fs = look.font();
    look.card(p, .{ .w = s.w, .h = s.h }, true);
    _ = p.text(.{ .x = 18, .y = 10, .w = s.w - 36, .h = 26 }, if (why.len > 0) why else "New name", fs, if (why.len > 0) th.alert_shine else th.dim, .{});
    const r: gfx.Rect = .{ .x = 18, .y = 42, .w = s.w - 36, .h = 36 };
    p.round(r, 6, th.accent);
    p.round(r.inset(1), 5, gfx.mix(th.surface, th.raised, 60));
    {
        const was = p.cv.push(p.r(r.inset(2)));
        defer p.cv.clip = was;
        const t = line.t.items;
        const upto = p.width(t[0..line.at], fs, false);
        const x = r.x + 10 - if (line.all) 0 else @max(0, upto - (r.w - 24));
        const marked = if (line.all) t[0 .. t.len - line.tail] else "";
        if (marked.len > 0) p.fill(.{ .x = x - 2, .y = r.y + 6, .w = p.width(marked, fs, false) + 4, .h = r.h - 12 }, th.accent_deep);
        const w = p.text(.{ .x = x, .y = r.y, .w = 8000, .h = r.h }, marked, fs, th.accent_text, .{});
        _ = p.text(.{ .x = x + w, .y = r.y, .w = 8000, .h = r.h }, t[marked.len..], fs, th.text, .{});
        if (!line.all) p.fill(.{ .x = x + upto, .y = r.y + 7, .w = 2, .h = r.h - 14 }, th.accent);
    }
    const no: gfx.Rect = .{ .x = s.w - 230, .y = s.h - 50, .w = 100, .h = 34 };
    const go: gfx.Rect = .{ .x = s.w - 120, .y = s.h - 50, .w = 102, .h = 34 };
    look.button(p, no, "Cancel", .plain, s.hit(no, 1, 0));
    look.button(p, go, "Rename", .main, s.hit(go, 2, 0));
}
fn actName(s: *wl.Surf, id: u32, _: usize, _: u32) void {
    if (id == 1) return pop.close();
    if (save()) return pop.close();
    s.redraw();
}
fn keyName(s: *wl.Surf, k: wl.Key) void {
    switch (k.sym) {
        c.XKB_KEY_Escape => return pop.close(),
        c.XKB_KEY_Return, c.XKB_KEY_KP_Enter => return actName(s, 2, 0, 0),
        else => if (line.key(k)) {
            why = "";
        },
    }
    s.redraw();
}
fn save() bool {
    const n = std.mem.trim(u8, line.t.items, " ");
    why = "Type a name first";
    if (n.len == 0) return false;
    var ar = std.heap.ArenaAllocator.init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    if (inside) {
        why = "This one can't be changed";
        const t = std.fs.cwd().readFileAlloc(a, old, 256 << 10) catch return false;
        const o = renamed(a, t, n) orelse return false;
        const st = std.fs.cwd().statFile(old) catch return false;
        var at = std.fs.cwd().atomicFile(old, .{ .mode = st.mode & 0o777, .write_buffer = &.{} }) catch return false;
        defer at.deinit();
        at.file_writer.file.writeAll(o) catch return false;
        at.renameIntoPlace() catch return false;
        return true;
    }
    if (std.mem.eql(u8, n, std.fs.path.basename(old))) return true;
    why = "A name can't have / in it";
    if (std.mem.indexOfScalar(u8, n, '/') != null or std.mem.eql(u8, n, ".") or std.mem.eql(u8, n, "..")) return false;
    why = "That name is too long";
    if (n.len > 255) return false;
    const to = std.fs.path.joinZ(a, &.{ std.fs.path.dirname(old) orelse return false, n }) catch return false;
    const from = a.dupeZ(u8, old) catch return false;
    why = "That name is taken";
    if (there(to)) return false;
    why = "It could not be renamed";
    std.fs.cwd().renameZ(from, to) catch return false;
    desk.follow(old, to);
    return true;
}
/// A program's file with another name in it. Its names in other languages go,
/// or they would show instead elsewhere.
fn renamed(a: std.mem.Allocator, t: []const u8, n: []const u8) ?[]const u8 {
    var o: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, std.mem.trimRight(u8, t, "\n"), '\n');
    var in = false;
    var done = false;
    while (it.next()) |l| {
        const s = std.mem.trim(u8, l, " \r\t");
        if (s.len > 0 and s[0] == '[') in = std.mem.eql(u8, s, "[Desktop Entry]");
        if (in and std.mem.startsWith(u8, s, "Name[")) continue;
        if (in and std.mem.startsWith(u8, s, "Name") and std.mem.startsWith(u8, std.mem.trimLeft(u8, s[4..], " "), "=")) {
            if (!done) o.print(a, "Name={s}\n", .{n}) catch return null;
            done = true;
            continue;
        }
        o.print(a, "{s}\n", .{l}) catch return null;
    }
    return if (done) o.items else null;
}
test renamed {
    var ar = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer ar.deinit();
    try std.testing.expectEqualStrings("[Desktop Entry]\nName=New\nExec=a\n[Desktop Action x]\nName=X\n", renamed(ar.allocator(), "[Desktop Entry]\nName=Old\nName[de]=Alt\nExec=a\n[Desktop Action x]\nName=X\n", "New").?);
}
