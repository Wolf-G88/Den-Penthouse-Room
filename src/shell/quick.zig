//! Sound, network, Bluetooth, brightness and battery, behind the panel's
//! icons. Uses the system's own tools, and only when asked.
const std = @import("std");
const wl = @import("wl.zig");
const c = wl.c;
const look = @import("look.zig");
const pop = @import("pop.zig");
const panel = @import("panel.zig");
const run = @import("run.zig");
const room = @import("room.zig");
const sys = @import("sys.zig");
const notify = @import("notify.zig");
const osd = @import("osd.zig");
const gfx = @import("common").gfx;
const Surf = wl.Surf;
const Paint = wl.Paint;
const gpa = std.heap.c_allocator;

pub var volume: f32 = 0;
pub var muted = false;
var mic: f32 = 0;
pub var mic_muted = false;
pub var link: enum { none, wired, wifi } = .none;
pub var bright: f32 = -1;
var bright_name: [64]u8 = undefined;
var bright_len: usize = 0;
var bright_max: u32 = 1;

pub const Kind = enum { sound, network, power };
const W = 360;

pub const Row = struct { a: []const u8 = "", b: []const u8 = "", on: bool = false, lock: bool = false, n: i32 = 0 };
var arena: std.heap.ArenaAllocator = .init(gpa);
pub var sinks: []Row = &.{};
/// Programs that play something right now, each with its own volume.
const Voice = struct { id: u32, name: []const u8 = "", muted: bool = false, v: f32 = 1 };
var voices: []Voice = &.{};
/// What can be recorded with; only read for the right-click menu.
pub var mics: []Row = &.{};
pub var nets: []Row = &.{};
pub var wifi_on = false;
pub var have_wifi = false;
pub var devs: []Row = &.{};
pub var bt_on = false;
pub var have_bt = false;
pub var profile: []const u8 = "";
var busy: []const u8 = "";
var asking: ?usize = null;
var pass: std.ArrayList(u8) = .empty;
pub var tab: enum { wifi, bluetooth } = .wifi;
var scroll: usize = 0;

/// Sound level at the start, so the panel's icon is right.
pub fn init() void {
    again(0);
    readLink();
}
/// den-room-levels puts levels back in the first minute after login, so the
/// ones known here are read again until then.
fn again(n: usize) void {
    readSound(false);
    if (n < 12) run.after(6000, again, n + 1);
}
const get_sound =
    \\export LC_ALL=C
    \\if command -v wpctl >/dev/null; then
    \\ wpctl get-volume @DEFAULT_AUDIO_SINK@ 2>/dev/null || echo -; wpctl get-volume @DEFAULT_AUDIO_SOURCE@ 2>/dev/null || echo -
    \\elif command -v pactl >/dev/null; then
    \\ for k in sink:SINK source:SOURCE; do
    \\  v=$(pactl get-${k%:*}-volume @DEFAULT_${k#*:}@ | grep -o '[0-9]*%' | head -1); m=$(pactl get-${k%:*}-mute @DEFAULT_${k#*:}@)
    \\  echo "Volume: ${v:-0%} $(case "$m" in *yes) echo '[MUTED]';; esac)"
    \\ done
    \\else echo -; echo -; fi
    \\
;
const get_sinks =
    \\command -v pactl >/dev/null && { echo "D $(pactl get-default-sink)"; pactl list sinks | sed -n 's/^\tName: /N /p;s/^\tDescription: /T /p'; }
;
const get_voices =
    \\command -v pactl >/dev/null && LC_ALL=C pactl list sink-inputs | sed -n 's/^Sink Input #/I /p;s/^\tMute: /M /p;s/^\tVolume: [^%]* \([0-9]*\)%.*/V \1/p;s/^\t\tapplication.name = "\(.*\)"$/A \1/p'
;
fn readVoices(_: usize) void {
    if (kind != .sound or !pop.isOpen(&do)) return;
    run.ask(get_voices, "", 0, onVoices);
}
fn onVoices(t: []const u8, _: usize) void {
    if (kind != .sound or !pop.isOpen(&do)) return;
    // Come and go while this is open.
    run.after(2000, readVoices, 0);
    // The mouse holds one of them.
    if (std.time.milliTimestamp() - voice_set < 700) return;
    voices = parseVoices(arena.allocator(), t);
    redraw();
}
fn parseVoices(a: std.mem.Allocator, t: []const u8) []Voice {
    var o: std.ArrayList(Voice) = .empty;
    var it = std.mem.tokenizeScalar(u8, t, '\n');
    while (it.next()) |l| {
        if (l.len < 3) continue;
        const v = l[2..];
        if (l[0] == 'I') {
            o.append(a, .{ .id = std.fmt.parseInt(u32, v, 10) catch continue }) catch break;
            continue;
        }
        if (o.items.len == 0) continue;
        const x = &o.items[o.items.len - 1];
        switch (l[0]) {
            'M' => x.muted = std.mem.eql(u8, v, "yes"),
            'V' => x.v = (std.fmt.parseFloat(f32, v) catch 100) / 100,
            'A' => x.name = a.dupe(u8, v) catch "",
            else => {},
        }
    }
    return o.items;
}
test parseVoices {
    var ar = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer ar.deinit();
    const v = parseVoices(ar.allocator(), "I 42\nM no\nV 50\nA Firefox\nI 7\nM yes\nV 100\n");
    try std.testing.expectEqual(@as(usize, 2), v.len);
    try std.testing.expectEqualStrings("Firefox", v[0].name);
    try std.testing.expect(v[0].v == 0.5 and v[1].muted and v[1].id == 7);
}
var voice_set: i64 = 0;
fn putVoice(i: usize) void {
    if (i >= voices.len) return;
    voice_set = std.time.milliTimestamp();
    const x = voices[i];
    cmd("pactl set-sink-input-volume {d} {d}%; pactl set-sink-input-mute {d} {d}", .{ x.id, @as(i32, @intFromFloat(@round(x.v * 100))), x.id, @intFromBool(x.muted) });
}
fn readSound(all: bool) void {
    run.ask(if (all) get_sound ++ get_sinks else get_sound, "", 0, onSound);
}
fn redraw() void {
    panel.redraw();
    if (pop.cur) |s| if (s.o.do == &do) fit(s);
}
fn fit(s: *Surf) void {
    s.redraw();
}
fn onSound(t: []const u8, _: usize) void {
    var it = std.mem.splitScalar(u8, t, '\n');
    for ([_]struct { *f32, *bool }{ .{ &volume, &muted }, .{ &mic, &mic_muted } }) |x| {
        const l = it.next() orelse return redraw();
        var w = std.mem.tokenizeScalar(u8, l, ' ');
        _ = w.next();
        const v = w.next() orelse continue;
        x[0].* = if (std.mem.endsWith(u8, v, "%")) (std.fmt.parseFloat(f32, v[0 .. v.len - 1]) catch 0) / 100 else std.fmt.parseFloat(f32, v) catch 0;
        x[1].* = std.mem.indexOf(u8, l, "MUTED") != null;
    }
    if (it.peek() != null and it.peek().?.len > 0) sinks = rows(it.rest());
    redraw();
}
fn cmd(comptime f: []const u8, args: anytype) void {
    var b: [700]u8 = undefined;
    run.ask(std.fmt.bufPrint(&b, f, args) catch return, "", 0, run.ignore);
}
/// How far the speakers go. More than that, set by another program, stays.
fn most() f32 {
    return @max(volume, if (look.cfg.s.sound_over_100) @as(f32, 1.5) else 1);
}
/// Going past 100% was switched off.
pub fn backTo100() void {
    if (volume <= 1) return;
    volume = 1;
    putSound();
}
/// "up", "down" or "mute", from keys or the wheel.
pub fn volumeAct(how: []const u8) void {
    if (std.mem.eql(u8, how, "mute")) muted = !muted else {
        volume = std.math.clamp(@round((volume + @as(f32, if (std.mem.eql(u8, how, "up")) 0.05 else -0.05)) * 20) / 20, 0, most());
        if (volume > 0) muted = false;
    }
    putSound();
    osd.show(if (muted) .mute else .speaker, if (muted) 0 else volume, most(), "Sound");
    redraw();
}
fn putSound() void {
    const v: i32 = @intFromFloat(@round(volume * 100));
    const m: u8 = if (muted) '1' else '0';
    cmd("if command -v wpctl >/dev/null; then wpctl set-volume @DEFAULT_AUDIO_SINK@ {d}%; wpctl set-mute @DEFAULT_AUDIO_SINK@ {c}; else pactl set-sink-volume @DEFAULT_SINK@ {d}%; pactl set-sink-mute @DEFAULT_SINK@ {c}; fi", .{ v, m, v, m });
}
fn putMic() void {
    const v: i32 = @intFromFloat(@round(mic * 100));
    const m: u8 = if (mic_muted) '1' else '0';
    cmd("if command -v wpctl >/dev/null; then wpctl set-volume @DEFAULT_AUDIO_SOURCE@ {d}%; wpctl set-mute @DEFAULT_AUDIO_SOURCE@ {c}; else pactl set-source-volume @DEFAULT_SOURCE@ {d}%; pactl set-source-mute @DEFAULT_SOURCE@ {c}; fi", .{ v, m, v, m });
}
pub fn micMute() void {
    mic_muted = !mic_muted;
    putMic();
    osd.show(.mic, if (mic_muted) 0 else mic, 1, if (mic_muted) "Microphone off" else "Microphone on");
    redraw();
}

pub fn readLink() void {
    link = .none;
    var d = std.fs.cwd().openDir("/sys/class/net", .{ .iterate = true }) catch return;
    defer d.close();
    var it = d.iterate();
    while (it.next() catch null) |e| {
        if (e.name[0] != 'e' and e.name[0] != 'w') continue;
        var b: [32]u8 = undefined;
        var pb: [100]u8 = undefined;
        const t = d.readFile(std.fmt.bufPrint(&pb, "{s}/operstate", .{e.name}) catch continue, &b) catch continue;
        if (!std.mem.startsWith(u8, t, "up")) continue;
        if (e.name[0] == 'e') link = .wired else if (link == .none) link = .wifi;
    }
}
fn readBright() void {
    bright = -1;
    var d = std.fs.cwd().openDir("/sys/class/backlight", .{ .iterate = true }) catch return;
    defer d.close();
    var it = d.iterate();
    const e = (it.next() catch null) orelse return;
    if (e.name.len > bright_name.len) return;
    @memcpy(bright_name[0..e.name.len], e.name);
    bright_len = e.name.len;
    const num = struct {
        fn f(dir: std.fs.Dir, n: []const u8, k: []const u8) u32 {
            var pb: [100]u8 = undefined;
            var b: [32]u8 = undefined;
            const t = dir.readFile(std.fmt.bufPrint(&pb, "{s}/{s}", .{ n, k }) catch return 0, &b) catch return 0;
            return std.fmt.parseInt(u32, std.mem.trim(u8, t, "\n "), 10) catch 0;
        }
    }.f;
    bright_max = @max(1, num(d, e.name, "max_brightness"));
    bright = @as(f32, @floatFromInt(num(d, e.name, "brightness"))) / @as(f32, @floatFromInt(bright_max));
}
fn putBright() void {
    // Never fully dark: the screen must stay readable.
    bright = std.math.clamp(bright, 0.02, 1);
    cmd("{{ command -v busctl >/dev/null && busctl call org.freedesktop.login1 /org/freedesktop/login1/session/auto org.freedesktop.login1.Session SetBrightness ssu backlight '{0s}' {1d}; }} || echo {1d} >'/sys/class/backlight/{0s}/brightness'", .{ bright_name[0..bright_len], @as(u32, @intFromFloat(bright * @as(f32, @floatFromInt(bright_max)))) });
}
pub fn brightAct(how: []const u8) void {
    readBright();
    if (bright < 0) return;
    bright += if (std.mem.eql(u8, how, "up")) 0.05 else -0.05;
    putBright();
    osd.showIcon(.sun, bright, "Brightness");
}

const get_net =
    \\export LC_ALL=C
    \\command -v nmcli >/dev/null || { echo X; exit; }
    \\echo "W $(nmcli radio wifi)"
    \\nmcli -t -f TYPE,STATE,CONNECTION dev | sed 's/^/D /'
    \\nmcli -t -f IN-USE,SIGNAL,SECURITY,SSID dev wifi list --rescan no 2>/dev/null | sed 's/^/N /'
;
/// The same through the system's own command: see "Wi-Fi without
/// NetworkManager" in README.
const get_own =
    \\export LC_ALL=C
    \\command -v {0s} >/dev/null || {{ echo X; exit; }}
    \\case "$(timeout 5 {1s} status)" in
    \\on*) echo "W enabled"; echo "D wifi:"; timeout 20 {1s} list | sed 's/^/L /';;
    \\off*) echo "W disabled"; echo "D wifi:";;
    \\esac
    \\
;
fn wifi() []const u8 {
    return look.cfg.s.system_wifi;
}
/// How it is, without the networks around, which can take seconds.
const get_own_now =
    \\export LC_ALL=C
    \\command -v {0s} >/dev/null || {{ echo X; exit; }}
    \\case "$(timeout 5 {1s} status)" in on*) echo "W enabled"; echo "D wifi:";; off*) echo "W disabled"; echo "D wifi:";; esac
    \\
;
fn netScript(a: std.mem.Allocator, around: bool) []const u8 {
    const w = wifi();
    if (w.len == 0) return get_net;
    const x = .{ w[0 .. std.mem.indexOfScalar(u8, w, ' ') orelse w.len], w };
    return (if (around) std.fmt.allocPrint(a, get_own, x) else std.fmt.allocPrint(a, get_own_now, x)) catch get_net;
}
var no_nm = false;
pub var wire: []const u8 = "";
fn readNet() void {
    const a = arena.allocator();
    if (wifi().len == 0) return run.ask(get_net, "", 0, onNet);
    run.ask(netScript(a, false), "", 0, onOwn);
}
fn onOwn(t: []const u8, _: usize) void {
    const old = nets;
    onNet(t, 0);
    nets = old;
    if (!have_wifi or !wifi_on) return;
    if (busy.len == 0) busy = "Searching...";
    run.ask(netScript(arena.allocator(), true), "", 0, onAround);
    redraw();
}
fn onAround(t: []const u8, _: usize) void {
    if (std.mem.eql(u8, busy, "Searching...")) busy = "";
    // Would move the line that was just clicked or gets a password.
    if (asking != null or busy.len > 0) return;
    onNet(t, 0);
}
fn onNet(t: []const u8, _: usize) void {
    const a = arena.allocator();
    var o: std.ArrayList(Row) = .empty;
    var it = std.mem.splitScalar(u8, t, '\n');
    no_nm = false;
    have_wifi = false;
    wire = "";
    outer: while (it.next()) |l| {
        if (l.len == 1) no_nm = true;
        if (l.len < 3) continue;
        const v = l[2..];
        switch (l[0]) {
            'W' => wifi_on = std.mem.eql(u8, v, "enabled"),
            'D' => {
                if (std.mem.startsWith(u8, v, "wifi:")) have_wifi = true;
                if (std.mem.startsWith(u8, v, "ethernet:connected:")) wire = a.dupe(u8, v[19..]) catch "";
            },
            'N' => {
                // *:78:WPA2:Name, with \: for a colon in the name.
                var f = std.mem.splitScalar(u8, v, ':');
                const on = std.mem.eql(u8, f.next() orelse "", "*");
                const sig = std.fmt.parseInt(i32, f.next() orelse "0", 10) catch 0;
                const sec = f.next() orelse "";
                const raw = f.rest();
                if (raw.len == 0) continue;
                const name = std.mem.replaceOwned(u8, a, raw, "\\:", ":") catch continue;
                for (o.items) |*x| if (std.mem.eql(u8, x.a, name)) {
                    x.on = x.on or on;
                    x.n = @max(x.n, sig);
                    continue :outer;
                };
                o.append(a, .{ .a = name, .on = on, .n = sig, .lock = sec.len > 0 }) catch {};
            },
            'L' => {
                const r = ownRow(a, v) orelse continue;
                for (o.items) |*x| if (std.mem.eql(u8, x.a, r.a)) {
                    x.on = x.on or r.on;
                    x.n = @max(x.n, r.n);
                    x.lock = x.lock or r.lock;
                    continue :outer;
                };
                o.append(a, r) catch {};
            },
            else => {},
        }
    }
    std.mem.sort(Row, o.items, {}, struct {
        fn lt(_: void, x: Row, y: Row) bool {
            return if (x.on != y.on) x.on else x.n > y.n;
        }
    }.lt);
    nets = o.items;
    readLink();
    if (wifi().len > 0 and link == .wired) wire = "Wired network";
    redraw();
}
/// "*", signal, "lock" or "open", name; with tabs between.
fn ownRow(a: std.mem.Allocator, l: []const u8) ?Row {
    var f = std.mem.splitScalar(u8, l, '\t');
    const on = std.mem.eql(u8, f.first(), "*");
    const sig = std.fmt.parseInt(i32, f.next() orelse return null, 10) catch 0;
    const locked = std.mem.eql(u8, f.next() orelse return null, "lock");
    const name = f.rest();
    if (name.len == 0) return null;
    return .{ .a = a.dupe(u8, name) catch return null, .on = on, .n = std.math.clamp(sig, 0, 100), .lock = locked };
}
test "networks from the system's own command" {
    var ar = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer ar.deinit();
    const r = ownRow(ar.allocator(), "*\t70\tlock\tHome: 5 GHz").?;
    try std.testing.expect(r.on and r.lock and r.n == 70);
    try std.testing.expectEqualStrings("Home: 5 GHz", r.a);
    try std.testing.expect(ownRow(ar.allocator(), "nonsense") == null);
}
const get_bt =
    \\command -v bluetoothctl >/dev/null || exit
    \\s=$(timeout 3 bluetoothctl show) || exit
    \\case "$s" in *"Powered: yes"*) echo "P 1";; *Controller*) echo "P 0";; esac
    \\c=$(timeout 3 bluetoothctl devices Connected)
    \\k=$(timeout 3 bluetoothctl devices Paired)
    \\timeout 3 bluetoothctl devices | while read -r _ m n; do
    \\ case "$c" in *$m*) echo "C $m $n";; *) case "$k" in *$m*) echo "K $m $n";; *) echo "N $m $n";; esac;; esac
    \\done
;
fn readBt() void {
    run.ask(get_bt, "", 0, onBt);
}
fn onBt(t: []const u8, _: usize) void {
    const a = arena.allocator();
    var o: std.ArrayList(Row) = .empty;
    have_bt = false;
    for ([_]u8{ 'C', 'K', 'N' }) |want| {
        var it = std.mem.splitScalar(u8, t, '\n');
        while (it.next()) |l| {
            if (l.len < 3) continue;
            if (l[0] == 'P') {
                have_bt = true;
                bt_on = l[2] == '1';
            }
            if (l[0] != want or l.len < 21) continue;
            // Nameless ones show their address again, with dashes: only noise.
            const name = l[20..];
            if (want == 'N' and name.len == 17 and name[2] == '-') continue;
            o.append(a, .{ .a = a.dupe(u8, name) catch break, .b = a.dupe(u8, l[2..19]) catch break, .on = want == 'C', .lock = want == 'N' }) catch {};
        }
    }
    devs = o.items;
    redraw();
}
fn onProfile(t: []const u8, _: usize) void {
    profile = arena.allocator().dupe(u8, std.mem.trim(u8, t, " \n")) catch "";
    redraw();
}
fn done(t: []const u8, _: usize) void {
    busy = "";
    if (std.mem.indexOf(u8, t, "Error") != null or std.mem.indexOf(u8, t, "ailed") != null) {
        var it = std.mem.splitBackwardsScalar(u8, std.mem.trim(u8, t, "\n "), '\n');
        notify.say("network-error", "That did not work", it.first(), "");
    }
    if (kind == .network) {
        readNet();
        readBt();
    }
}
fn job(what: []const u8, input: []const u8, comptime f: []const u8, args: anytype) void {
    var b: [900]u8 = undefined;
    busy = what;
    run.ask(std.fmt.bufPrint(&b, f, args) catch return, input, 0, done);
    redraw();
}

var kind: Kind = .sound;
const do: wl.Do = .{ .draw = draw, .act = act, .slide = slide, .key = key, .wheel = wheel, .closed = pop.gone };
fn startOver() void {
    _ = arena.reset(.retain_capacity);
    sinks = &.{};
    voices = &.{};
    mics = &.{};
    nets = &.{};
    devs = &.{};
    profile = "";
    wire = "";
    address = "";
    helper = "";
    busy = "";
    asking = null;
    scroll = 0;
}

// For the right-click menus: read first, then shown

/// This computer's address in its network.
pub var address: []const u8 = "";
/// A bigger program for the same thing, if one is installed.
pub var helper: []const u8 = "";
const then_sound = get_sound ++ get_sinks ++
    \\
    \\echo ==
    \\command -v pactl >/dev/null && { echo "D $(pactl get-default-source)"; pactl list sources | sed -n 's/^\tName: /N /p;s/^\tDescription: /T /p'; }
    \\echo ==
    \\for h in pavucontrol pavucontrol-qt; do command -v $h && exit; done
    \\command -v kcmshell6 >/dev/null && echo "kcmshell6 kcm_pulseaudio"
;
const then_net =
    \\
    \\echo ==
    \\if command -v bluetoothctl >/dev/null; then
    \\ case "$(timeout 1 bluetoothctl show)" in *"Powered: yes"*) echo "P 1"; timeout 1 bluetoothctl devices Connected | sed 's/^Device /C /';; *Controller*) echo "P 0";; esac
    \\fi
    \\echo ==
    \\ip -4 -o addr show up scope global 2>/dev/null | sed -n 's/.*inet \([0-9.]*\).* \([ew][a-z0-9]*\)\\.*/\1/p' | head -1
    \\echo ==
    \\if command -v nm-connection-editor; then :; elif command -v kcmshell6 >/dev/null; then echo "kcmshell6 kcm_networkmanagement"; fi
;
var turn: usize = 0;
var show: ?*const fn () void = null;
/// Reads how things are and then calls `f`. Something that hangs does not
/// keep the menu away: it opens with what is known.
pub fn readFor(k: Kind, f: *const fn () void) void {
    kind = k;
    startOver();
    have_wifi = false;
    have_bt = false;
    turn +%= 1;
    show = f;
    switch (k) {
        .sound => run.ask(then_sound, "", turn, onSoundFor),
        .network => run.ask(std.mem.concat(arena.allocator(), u8, &.{ netScript(arena.allocator(), false), then_net }) catch return, "", turn, onNetFor),
        .power => {
            sys.slow();
            readBright();
            run.ask("command -v powerprofilesctl >/dev/null && timeout 2 powerprofilesctl get", "", turn, onPowerFor);
        },
    }
    run.after(1200, onSlow, 0);
}
/// Something else was opened meanwhile.
pub fn forgetFor() void {
    show = null;
    run.cancel(onSlow, 0);
}
fn onSlow(_: usize) void {
    const f = show orelse return;
    show = null;
    turn +%= 1;
    f();
}
fn known(t: usize) bool {
    if (t != turn or show == null) return false;
    run.cancel(onSlow, 0);
    return true;
}
fn finish() void {
    const f = show orelse return;
    show = null;
    f();
}
fn onSoundFor(t: []const u8, n: usize) void {
    if (!known(n)) return;
    var it = std.mem.splitSequence(u8, t, "==\n");
    onSound(it.next() orelse "", 0);
    var all: std.ArrayList(Row) = .empty;
    // A speaker's own echo is not a microphone.
    for (rows(it.next() orelse "")) |r| if (!std.mem.endsWith(u8, r.b, ".monitor")) all.append(arena.allocator(), r) catch {};
    mics = all.items;
    helper = word(it.next());
    finish();
}
fn onNetFor(t: []const u8, n: usize) void {
    if (!known(n)) return;
    var it = std.mem.splitSequence(u8, t, "==\n");
    onNet(it.next() orelse "", 0);
    onBt(it.next() orelse "", 0);
    address = word(it.next());
    helper = word(it.next());
    if (look.cfg.s.system_network.len > 0) helper = look.cfg.s.system_network;
    finish();
}
fn onPowerFor(t: []const u8, n: usize) void {
    if (!known(n)) return;
    onProfile(t, 0);
    finish();
}
fn word(t: ?[]const u8) []const u8 {
    return arena.allocator().dupe(u8, std.mem.trim(u8, t orelse "", " \n")) catch "";
}
/// Sound devices as pactl lists them, the one in use marked.
fn rows(t: []const u8) []Row {
    const a = arena.allocator();
    var o: std.ArrayList(Row) = .empty;
    var def: []const u8 = "";
    var it = std.mem.splitScalar(u8, t, '\n');
    while (it.next()) |l| {
        if (l.len < 3) continue;
        const v = a.dupe(u8, l[2..]) catch break;
        switch (l[0]) {
            'D' => def = v,
            'N' => o.append(a, .{ .b = v, .on = std.mem.eql(u8, v, def) }) catch {},
            'T' => if (o.items.len > 0) {
                o.items[o.items.len - 1].a = v;
            },
            else => {},
        }
    }
    return o.items;
}
pub fn pickSink(i: usize) void {
    if (i >= sinks.len) return;
    for (sinks, 0..) |*r, k| r.on = i == k;
    cmd("pactl set-default-sink {s}", .{run.quote(arena.allocator(), sinks[i].b)});
    run.after(300, rereadSound, 0);
}
pub fn pickMic(i: usize) void {
    if (i >= mics.len) return;
    cmd("pactl set-default-source {s}", .{run.quote(arena.allocator(), mics[i].b)});
    run.after(300, rereadSound, 0);
}
pub fn setProfile(i: usize) void {
    profile = profiles[i][0];
    cmd("powerprofilesctl set {s}", .{profile});
}
pub const profiles = [_][2][]const u8{ .{ "power-saver", "Saver" }, .{ "balanced", "Balanced" }, .{ "performance", "Fast" } };
pub fn flipWifi(_: usize) void {
    const to = if (wifi_on) "off" else "on";
    if (wifi().len > 0) return ownJob("One moment...", "", 20, to);
    job("One moment...", "", "nmcli radio wifi {s}; sleep 2", .{to});
}
pub fn flipBt(_: usize) void {
    job("One moment...", "", "bluetoothctl power {s}; sleep 1", .{if (bt_on) "off" else "on"});
}
/// Everything that sends, off or on again.
pub fn flight(_: usize) void {
    const to = if (wifi_on or bt_on) "off" else "on";
    if (wifi().len > 0) return job("One moment...", "", "{s} {s}; bluetoothctl power {s}; sleep 2", .{ wifi(), to, to });
    job("One moment...", "", "nmcli radio wifi {s}; bluetoothctl power {s}; sleep 2", .{ to, to });
}
/// Has the system's own command do something and shows what went wrong.
fn ownJob(what: []const u8, input: []const u8, secs: u32, words: []const u8) void {
    job(what, input, "export LC_ALL=C; o=$(timeout {d} {s} {s} 2>&1) || echo \"Error: ${{o:-no answer}}\"", .{ secs, wifi(), words });
}
pub fn dropNet(i: usize) void {
    if (wifi().len > 0) return ownJob("Disconnecting...", "", 20, "disconnect");
    if (i < nets.len) job("Disconnecting...", "", "LC_ALL=C nmcli con down id {s} 2>&1", .{run.quote(arena.allocator(), nets[i].a)});
}
pub fn dropDev(i: usize) void {
    if (i < devs.len) job("Disconnecting...", "", "bluetoothctl disconnect {s} >/dev/null", .{devs[i].b});
}
pub fn toggle(k: Kind, s: *Surf, mx: i32) void {
    if (pop.isOpen(&do) and kind == k) return pop.close();
    if (pop.isOpen(&do)) pop.close();
    kind = k;
    startOver();
    switch (k) {
        .sound => {
            readSound(true);
            run.after(50, readVoices, 0);
        },
        .network => {
            readNet();
            readBt();
        },
        .power => {
            sys.slow();
            readBright();
            run.ask("command -v powerprofilesctl >/dev/null && powerprofilesctl get", "", 0, onProfile);
        },
    }
    const at = panel.nextTo(s, mx, W);
    _ = pop.open(.{ .name = "den-room-quick", .do = &do, .w = W, .h = switch (k) {
        .sound => 450,
        .network => 470,
        .power => 280,
    }, .out = s.o.out }, at[0], at[1]);
}
fn key(s: *Surf, k: wl.Key) void {
    if (k.sym == c.XKB_KEY_Escape) {
        if (asking == null) return pop.close();
        asking = null;
    } else if (asking) |i| switch (k.sym) {
        c.XKB_KEY_BackSpace => while (pass.pop()) |ch| {
            if (ch & 0xc0 != 0x80) break;
        },
        c.XKB_KEY_Return, c.XKB_KEY_KP_Enter => join(i),
        else => pass.appendSlice(gpa, k.text) catch {},
    };
    s.redraw();
}
fn wheel(s: *Surf, d: f32) void {
    if (d < 0) scroll -|= 1 else scroll += 1;
    s.redraw();
}
fn head(p: *Paint, y: i32, t: []const u8) void {
    _ = p.text(.{ .x = 20, .y = y, .w = 240, .h = 28 }, t, look.font() + 2, look.th.text, .{ .bold = true });
}
fn sliderRow(s: *Surf, p: *Paint, y: i32, id: u32, v: f32, top: f32, off: bool) void {
    const r: gfx.Rect = .{ .x = 56, .y = y + 12, .w = s.w - 126, .h = 12 };
    look.soundBar(p, r, v, top, if (off) look.th.dim else look.th.accent);
    const x = r.x + @as(i32, @intFromFloat(@as(f32, @floatFromInt(r.w)) * std.math.clamp(v / top, 0, 1)));
    p.round(.{ .x = x - 4, .y = y + 7, .w = 8, .h = 22 }, 3, look.th.text);
    s.slider(.{ .x = r.x, .y = y, .w = r.w, .h = 36 }, id, 0);
    var b: [8]u8 = undefined;
    _ = p.text(.{ .x = s.w - 64, .y = y, .w = 46, .h = 36 }, std.fmt.bufPrint(&b, "{d:.0}%", .{v * 100}) catch "", look.font(), look.th.dim, .{ .right = true });
}
fn iconButton(s: *Surf, p: *Paint, x: i32, y: i32, g: look.Sign, id: u32, off: bool) void {
    const r: gfx.Rect = .{ .x = x, .y = y, .w = 36, .h = 36 };
    if (s.hit(r, id, 0)) look.lit(p, r, false);
    look.sign(p, g, x + 7, y + 7, 22, if (off) look.th.dim else look.th.accent);
}
fn draw(s: *Surf, p: *Paint) void {
    const th = &look.th;
    look.card(p, .{ .w = s.w, .h = s.h }, true);
    switch (kind) {
        .sound => {
            head(p, 12, "Sound");
            iconButton(s, p, 14, 44, if (muted) .mute else .speaker, 1, muted);
            sliderRow(s, p, 44, 2, volume, most(), muted);
            iconButton(s, p, 14, 86, .mic, 3, mic_muted);
            sliderRow(s, p, 86, 4, mic, 1, mic_muted);
            _ = p.text(.{ .x = 20, .y = 128, .w = s.w - 100, .h = 34 }, "Go past 100%", look.font(), th.text, .{});
            look.knob(p, .{ .x = s.w - 70, .y = 132, .w = 52, .h = 26 }, look.cfg.s.sound_over_100, s.hit(.{ .x = 14, .y = 128, .w = s.w - 28, .h = 34 }, 6, 0));
            _ = p.text(.{ .x = 20, .y = 170, .w = 200, .h = 24 }, "Play through", look.font() - 1, th.accent, .{ .bold = true });
            if (sinks.len == 0) _ = p.text(.{ .x = 20, .y = 196, .w = s.w - 40, .h = 30 }, "No sound device was found", look.font(), th.dim, .{});
            var y: i32 = 196;
            const extra: usize = if (voices.len > 0) voices.len + 1 else 0;
            const fits: usize = @intCast(@max(1, @divTrunc(s.h - y - 10, 38)));
            scroll = @min(scroll, (sinks.len + extra) -| fits);
            for (scroll..sinks.len + extra) |i| {
                if (y + 34 > s.h - 8) break;
                if (i < sinks.len) row(s, p, y, 5, i, sinks[i].a, null, sinks[i].on, "") else if (i == sinks.len) {
                    _ = p.text(.{ .x = 20, .y = y + 8, .w = 200, .h = 24 }, "Programs", look.font() - 1, th.accent, .{ .bold = true });
                } else {
                    const k = i - sinks.len - 1;
                    const x = voices[k];
                    const left: gfx.Rect = .{ .x = 12, .y = y, .w = 130, .h = 36 };
                    if (s.hit(left, 8, k)) look.lit(p, left, false);
                    look.sign(p, if (x.muted) .mute else .speaker, 18, y + 9, 18, if (x.muted) th.dim else th.accent);
                    _ = p.text(.{ .x = 42, .y = y, .w = 98, .h = 36 }, if (x.name.len > 0) x.name else "A program", look.font() - 1, th.text, .{});
                    const b: gfx.Rect = .{ .x = 150, .y = y + 12, .w = s.w - 220, .h = 12 };
                    const top = @max(1, x.v);
                    look.soundBar(p, b, x.v, top, if (x.muted) th.dim else th.accent);
                    p.round(.{ .x = b.x + @as(i32, @intFromFloat(@as(f32, @floatFromInt(b.w)) * std.math.clamp(x.v / top, 0, 1))) - 4, .y = y + 7, .w = 8, .h = 22 }, 3, th.text);
                    s.slider(.{ .x = b.x, .y = y, .w = b.w, .h = 36 }, 7, k);
                    var pb: [8]u8 = undefined;
                    _ = p.text(.{ .x = s.w - 64, .y = y, .w = 46, .h = 36 }, std.fmt.bufPrint(&pb, "{d:.0}%", .{x.v * 100}) catch "", look.font(), th.dim, .{ .right = true });
                }
                y += 38;
            }
        },
        .network => {
            const half = @divTrunc(s.w - 42, 2);
            for ([_]struct { look.Sign, []const u8, bool, u32 }{ .{ .wifi, "Network", tab == .wifi, 10 }, .{ .bluetooth, "Bluetooth", tab == .bluetooth, 11 } }, 0..) |t, i| notify.tile(s, p, .{ .x = 16 + @as(i32, @intCast(i)) * (half + 10), .y = 14, .w = half, .h = 38 }, t[0], t[1], t[2], t[3]);
            const wf = tab == .wifi;
            var y: i32 = 62;
            if (wf and wire.len > 0) {
                row(s, p, y, 0, 0, wire, .wired, true, "Cable");
                y += 40;
            }
            const have = if (wf) have_wifi else have_bt;
            const on = if (wf) wifi_on else bt_on;
            if (!have) {
                _ = p.text(.{ .x = 20, .y = y, .w = s.w - 40, .h = 40 }, if (wf) (if (no_nm) (if (wifi().len > 0) "The command for Wi-Fi was not found" else "NetworkManager is not installed") else "There is no Wi-Fi adapter") else "There is no Bluetooth adapter", look.font(), th.dim, .{});
                if (wf and look.cfg.s.system_network.len > 0) {
                    const r: gfx.Rect = .{ .x = 16, .y = y + 46, .w = 200, .h = 32 };
                    look.button(p, r, "Open network settings", .main, s.hit(r, 17, 0));
                }
                return;
            }
            const sw: gfx.Rect = .{ .x = 16, .y = y, .w = 120, .h = 30 };
            look.button(p, sw, if (on) "Turn off" else "Turn on", if (on) .plain else .main, s.hit(sw, 12, 0));
            if (on) {
                const sc: gfx.Rect = .{ .x = 146, .y = y, .w = 120, .h = 30 };
                look.button(p, sc, "Search", .plain, s.hit(sc, 13, 0));
            }
            y += 38;
            if (busy.len > 0) {
                _ = p.text(.{ .x = 20, .y = y, .w = s.w - 40, .h = 24 }, busy, look.font() - 1, th.accent, .{});
                y += 26;
            }
            if (!on) return;
            const list = if (wf) nets else devs;
            const fits: usize = @intCast(@max(1, @divTrunc(s.h - y - 12, 38)));
            scroll = @min(scroll, list.len -| fits);
            for (list[scroll..], scroll..) |r, i| {
                if (y + 36 > s.h - 8) break;
                if (wf and asking == i) {
                    p.round(.{ .x = 12, .y = y, .w = s.w - 24, .h = 34 }, 6, th.accent);
                    p.round(.{ .x = 13, .y = y + 1, .w = s.w - 26, .h = 32 }, 5, th.surface);
                    var dots: [64 * 3]u8 = undefined;
                    var n: usize = 0;
                    const k = @min(std.unicode.utf8CountCodepoints(pass.items) catch pass.items.len, 32);
                    for (0..k) |_| {
                        @memcpy(dots[n..][0..3], "•");
                        n += 3;
                    }
                    _ = p.text(.{ .x = 24, .y = y, .w = s.w - 130, .h = 34 }, if (k == 0) "Password, then Enter" else dots[0..n], look.font(), if (k == 0) th.dim else th.text, .{});
                    const jr: gfx.Rect = .{ .x = s.w - 96, .y = y + 3, .w = 80, .h = 28 };
                    look.button(p, jr, "Connect", .main, s.hit(jr, 16, i));
                } else {
                    var b: [16]u8 = undefined;
                    row(s, p, y, if (wf) 14 else 15, i, r.a, if (wf) .wifi else .bluetooth, r.on, if (wf) std.fmt.bufPrint(&b, "{d}%", .{r.n}) catch "" else if (r.on) "Connected" else if (r.lock) "New" else "");
                }
                y += 38;
            }
        },
        .power => {
            head(p, 12, "Power");
            var b: [80]u8 = undefined;
            if (sys.battery) |t| {
                _ = p.text(.{ .x = 20, .y = 44, .w = s.w - 40, .h = 24 }, std.fmt.bufPrint(&b, "Battery {d}%, {s}", .{ t.pct, if (t.charging) "plugged in" else "in use" }) catch "", look.font(), th.text, .{});
                look.bar(p, .{ .x = 20, .y = 72, .w = s.w - 40, .h = 12 }, @as(f32, @floatFromInt(t.pct)) / 100, if (t.pct <= 15) th.alert_shine else th.accent);
            }
            if (bright >= 0) {
                p.icon(.sun, 21, 103, 22, th.accent);
                sliderRow(s, p, 96, 20, bright, 1, false);
            }
            if (profile.len > 0) for (profiles, 0..) |x, i| {
                const w = @divTrunc(s.w - 52, 3);
                const r: gfx.Rect = .{ .x = 16 + @as(i32, @intCast(i)) * (w + 10), .y = 144, .w = w, .h = 34 };
                look.button(p, r, x[1], if (std.mem.eql(u8, profile, x[0])) .main else .plain, s.hit(r, 21, i));
            };
            const w = @divTrunc(s.w - 42, 2);
            notify.tile(s, p, .{ .x = 16, .y = 192, .w = w, .h = 40 }, .moon, "Night light", room.st.night, 22);
            notify.tile(s, p, .{ .x = 26 + w, .y = 192, .w = w, .h = 40 }, .power, "Shut down...", false, 23);
        },
    }
}
fn row(s: *Surf, p: *Paint, y: i32, id: u32, i: usize, label: []const u8, g: ?look.Sign, on: bool, note: []const u8) void {
    const r: gfx.Rect = .{ .x = 12, .y = y, .w = s.w - 24, .h = 34 };
    const hot = id != 0 and s.hit(r, id, i);
    if (on or hot) look.lit(p, r, on);
    const col = if (on) look.th.accent_text else look.th.text;
    if (g) |x| look.sign(p, x, r.x + 8, y + 7, 20, col);
    _ = p.text(.{ .x = r.x + @as(i32, if (g != null) 38 else 12), .y = y, .w = r.w - 130, .h = 34 }, label, look.font(), col, .{ .bold = on });
    _ = p.text(.{ .x = r.x + r.w - 90, .y = y, .w = 80, .h = 34 }, note, look.font() - 2, if (on) col else look.th.dim, .{ .right = true });
}
fn slide(_: *Surf, id: u32, arg: usize, v: f32) void {
    switch (id) {
        7 => if (arg < voices.len) {
            voices[arg].v = v;
            voices[arg].muted = false;
            voice_set = std.time.milliTimestamp();
            run.cancel(putVoice, arg);
            run.after(40, putVoice, arg);
        },
        2 => {
            // Easy to stop at exactly 100%.
            const to = v * most();
            volume = if (@abs(to - 1) < 0.02) 1 else to;
            muted = false;
            run.after(40, laterSound, 0);
        },
        4 => {
            mic = v;
            mic_muted = false;
            run.after(40, laterSound, 1);
        },
        20 => {
            bright = v;
            run.after(40, laterSound, 2);
        },
        else => {},
    }
}
fn laterSound(w: usize) void {
    switch (w) {
        0 => putSound(),
        1 => putMic(),
        else => putBright(),
    }
    panel.redraw();
}
/// Joins a network. The password goes in through a pipe, not on a command line.
fn join(i: usize) void {
    if (i >= nets.len) return;
    const q = run.quote(arena.allocator(), nets[i].a);
    pass.append(gpa, '\n') catch {};
    if (wifi().len > 0) ownJob("Connecting...", pass.items, 60, std.mem.concat(arena.allocator(), u8, &.{ "connect ", q }) catch return) else job("Connecting...", pass.items, "export LC_ALL=C; nmcli --ask dev wifi connect {s} 2>&1", .{q});
    @memset(pass.items, 0);
    pass.clearRetainingCapacity();
    asking = null;
}
fn onKnown(t: []const u8, i: usize) void {
    // Known networks connect without asking for the password again.
    if (std.mem.startsWith(u8, t, "ok")) {
        busy = "";
        return readNet();
    }
    busy = "";
    if (i < nets.len and nets[i].lock) asking = i else if (i < nets.len) return join(i);
    redraw();
}
fn act(s: *Surf, id: u32, arg: usize, _: u32) void {
    const a = arena.allocator();
    switch (id) {
        1 => {
            muted = !muted;
            putSound();
            panel.redraw();
        },
        3 => {
            mic_muted = !mic_muted;
            putMic();
        },
        5 => pickSink(arg),
        8 => if (arg < voices.len) {
            voices[arg].muted = !voices[arg].muted;
            putVoice(arg);
        },
        6 => @import("main.zig").save("sound.over_100", if (look.cfg.s.sound_over_100) "no" else "yes"),
        10 => tab = .wifi,
        11 => tab = .bluetooth,
        12 => if (tab == .wifi) flipWifi(0) else flipBt(0),
        13 => if (tab == .wifi and wifi().len > 0) ownJob("Searching...", "", 30, "scan") else if (tab == .wifi) job("Searching...", "", "nmcli dev wifi list --rescan yes >/dev/null", .{}) else job("Searching for 8 seconds...", "", "bluetoothctl --timeout 8 scan on >/dev/null", .{}),
        14 => if (arg < nets.len) {
            const q = run.quote(a, nets[arg].a);
            if (nets[arg].on) return dropNet(arg);
            pass.clearRetainingCapacity();
            busy = "Connecting...";
            var b: [600]u8 = undefined;
            const line = if (wifi().len > 0) std.fmt.bufPrint(&b, "timeout 60 {s} known {s} >/dev/null 2>&1 && echo ok", .{ wifi(), q }) else std.fmt.bufPrint(&b, "nmcli con up id {s} >/dev/null 2>&1 && echo ok", .{q});
            run.ask(line catch return, "", arg, onKnown);
        },
        15 => if (arg < devs.len) {
            const m = devs[arg].b;
            if (devs[arg].on) dropDev(arg) else if (devs[arg].lock) job("Pairing...", "yes\n", "bluetoothctl --timeout 25 pair {s} >/dev/null; bluetoothctl trust {s} >/dev/null; bluetoothctl connect {s}", .{ m, m, m }) else job("Connecting...", "", "bluetoothctl connect {s}", .{m});
        },
        16 => join(arg),
        17 => {
            pop.close();
            return run.start(look.cfg.s.system_network, "");
        },
        21 => setProfile(arg),
        22 => room.send("do night", .{}),
        23 => return @import("power.zig").open(),
        else => {},
    }
    s.redraw();
}
fn rereadSound(_: usize) void {
    readSound(false);
}
