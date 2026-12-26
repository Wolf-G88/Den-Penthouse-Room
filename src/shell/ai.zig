//! How much of each AI service is used up. Every service is off until the
//! user turns it on. It is asked through its own program, as the user has it
//! installed and signed in, so no password or sign-in is ever read here.
const std = @import("std");
const look = @import("look.zig");
const run = @import("run.zig");
const wl = @import("wl.zig");
const desk = @import("desk.zig");
const main = @import("main.zig");
const common = @import("common");
const conf = common.conf;
const gfx = common.gfx;
const Paint = wl.Paint;
const gpa = std.heap.c_allocator;

pub const Info = struct {
    key: []const u8,
    name: []const u8,
    program: []const u8,
    /// What starting the sign-in takes.
    sign_in: []const u8,
    /// Shown before the user says yes.
    about: []const u8,
};
pub const list = [_]Info{
    .{ .key = "ai.claude", .name = "Claude", .program = "Claude Code", .sign_in = "claude", .about = "Runs your own Claude Code with its /usage command and reads the 5 hour and weekly limits from its answer. That uses up nothing. It needs Claude Code installed and signed in with your plan; the Claude website alone can't be read." },
    .{ .key = "ai.codex", .name = "ChatGPT Codex", .program = "Codex", .sign_in = "codex login", .about = "Asks your own Codex program for your plan's limits, or for the amount used today when there is no limit. It needs Codex installed and signed in with ChatGPT. Ordinary ChatGPT chats have no way to be read." },
    .{ .key = "ai.copilot", .name = "GitHub Copilot", .program = "GitHub's gh program", .sign_in = "gh auth login -h github.com -s user", .about = "Asks GitHub, through your own gh program, how many AI credits you used this month. GitHub does not say what the limit is. It works for a plan you pay for yourself, not for one from a company." },
};
pub const count = list.len;

const Meter = struct { label: []const u8, used: f32, reset: []const u8 = "" };
const State = enum { waiting, ok, missing, signed_out, no_right, no_plan, old, failed };
const One = struct {
    arena: std.heap.ArenaAllocator = .init(gpa),
    on: bool = false,
    busy: bool = false,
    state: State = .waiting,
    /// When the numbers below were read; 0 for never.
    at: i64 = 0,
    meters: []const Meter = &.{},
    /// Instead of meters: how much was used.
    amount: []const u8 = "",
    amount_of: []const u8 = "",
    /// A limit of its own that is fuller than the ones shown.
    also: []const u8 = "",
};
var all: [count]One = @splat(.{});

pub fn isOn(i: usize) bool {
    const s = &look.cfg.s;
    return ([count]bool{ s.ai_claude, s.ai_codex, s.ai_copilot })[i];
}
pub fn onCount() usize {
    var n: usize = 0;
    for (0..count) |i| n += @intFromBool(isOn(i));
    return n;
}

// When to ask

var every: i32 = 0;
var last: i64 = 0;
var shown = false;
/// The settings may be different now. Asks nothing that was not turned on,
/// and nothing at all while the widget is not on the desktop.
pub fn changed() void {
    const was = shown;
    shown = desk.hasWidget("ai");
    var new = false;
    for (&all, 0..) |*x, i| {
        if (x.on and !isOn(i)) forget(x);
        if (!x.on and isOn(i)) new = true;
        x.on = isOn(i);
    }
    if (!shown or onCount() == 0) {
        run.cancel(due, 0);
        return;
    }
    if (!was) {
        // At login other things come first.
        last = 0;
        run.after(if (every == 0) 6000 else 100, due, 0);
    } else if (new) {
        for (&all, 0..) |*x, i| if (x.on and x.state == .waiting) check(i);
        if (last == 0) last = std.time.milliTimestamp();
        next();
    } else if (every != look.cfg.s.ai_every) next();
    every = look.cfg.s.ai_every;
}
fn next() void {
    const gap = @as(i64, look.cfg.s.ai_every) * 60_000;
    run.after(std.math.clamp(last + gap - std.time.milliTimestamp(), 1000, gap), due, 0);
}
fn due(_: usize) void {
    last = std.time.milliTimestamp();
    for (0..count) |i| if (all[i].on and all[i].state != .old) check(i);
    next();
}
/// The user wants to see it now.
pub fn now(_: usize) void {
    for (&all) |*x| if (x.state == .old) {
        x.state = .waiting;
    };
    due(0);
    desk.redrawAi();
}
/// One check right after it was turned on in the settings window.
pub fn try_(i: usize) void {
    forget(&all[i]);
    all[i].on = true;
    check(i);
}
fn forget(x: *One) void {
    const busy = x.busy;
    x.arena.deinit();
    x.* = .{ .busy = busy };
}

/// Where such programs are often installed, though a desktop's own list of
/// places may lack them.
const places =
    \\export LC_ALL=C.UTF-8 NO_COLOR=1
    \\PATH="$PATH:$HOME/.local/bin:$HOME/.claude/local:$HOME/.npm-global/bin:$HOME/.bun/bin:$HOME/.volta/bin:/usr/local/bin:/home/linuxbrew/.linuxbrew/bin:/snap/bin"
    \\for d in "$HOME"/.nvm/versions/node/*/bin; do [ -d "$d" ] && PATH="$PATH:$d"; done
    \\d="${XDG_CACHE_HOME:-$HOME/.cache}/den-room/ai"; mkdir -p "$d" && cd "$d" || exit
    \\
;
/// The sign-in, in a terminal that finds the same programs.
pub fn signIn(i: usize) void {
    const own = look.cfg.s.apps_terminal;
    var b: [2000]u8 = undefined;
    run.spawn(std.fmt.bufPrint(&b,
        \\{s}cd; x='{s}; echo; echo "You can close this window."; exec sh'
        \\for t in {s} foot konsole kitty alacritty xfce4-terminal x-terminal-emulator xterm; do command -v "$t" >/dev/null && exec "$t" -e sh -c "$x"; done
        \\for t in gnome-terminal ptyxis; do command -v "$t" >/dev/null && exec "$t" -- sh -c "$x"; done
    , .{ places, list[i].sign_in, own[0 .. std.mem.indexOfScalar(u8, own, ' ') orelse own.len] }) catch return);
}
// An extra word from a newer or older Claude Code must not end in a question
// to the model, so the answer has to say it came from the command itself.
const ask_claude = places ++
    \\command -v claude >/dev/null || { echo den-missing; exit; }
    \\ask() { timeout -k 5 45 claude -p /usage --output-format json --no-session-persistence --tools "" "$@" </dev/null 2>&1; }
    \\o=$(ask --strict-mcp-config --safe-mode)
    \\case "$o" in *"unknown option"*) case "$(claude --help 2>/dev/null)" in *--no-session-persistence*) o=$(ask --strict-mcp-config --setting-sources user);; *) o=den-old;; esac;; esac
    \\printf '%s\n' "$o"
;
const ask_codex = places ++
    \\command -v codex >/dev/null || { echo den-missing; exit; }
    \\t=$(mktemp -d) || exit; trap 'rm -rf "$t"' EXIT; mkfifo "$t/p" || exit
    \\{ printf '%s\n' '{"id":1,"method":"initialize","params":{"clientInfo":{"name":"den_room","title":"Den Penthouse Room","version":"1"}}}' '{"method":"initialized"}' '{"id":2,"method":"account/rateLimits/read"}' '{"id":3,"method":"account/usage/read"}'; cat "$t/p"; } |
    \\timeout -k 5 45 codex app-server 2>/dev/null |
    \\{ n=0; while [ $n -lt 2 ] && IFS= read -r l; do case "$l" in *'"id":2,'*|*'"id":3,'*|*'"id":2}'*|*'"id":3}'*) printf '%s\n' "$l"; n=$((n+1));; esac; done; : >"$t/p"; }
;
const ask_copilot = places ++
    \\command -v gh >/dev/null || { echo den-missing; exit; }
    \\g() { timeout -k 5 30 gh api -H "Accept: application/vnd.github+json" "$@" 2>&1 </dev/null; }
    \\u=$(g user --jq .login) || { printf '%s\n' "$u"; exit; }
    \\q="year=$(date +%Y)&month=$(date +%-m)"
    \\for k in ai_credit premium_request; do o=$(g "users/$u/settings/billing/$k/usage?$q") && { printf 'den-%s %s\n' $k "$o"; exit; }; done
    \\printf '%s\n' "$o"
;
fn check(i: usize) void {
    if (all[i].busy) return;
    all[i].busy = true;
    run.ask(([count][]const u8{ ask_claude, ask_codex, ask_copilot })[i], "", i, onAnswer);
}
fn onAnswer(t: []const u8, i: usize) void {
    const x = &all[i];
    x.busy = false;
    if (!x.on) return;
    var got: One = .{ .on = true };
    const a = got.arena.allocator();
    got.state = switch (i) {
        0 => readClaude(a, t, &got),
        1 => readCodex(a, t, &got),
        else => readCopilot(a, t, &got),
    };
    if (got.state == .ok) {
        got.at = std.time.milliTimestamp();
        x.arena.deinit();
        x.* = got;
    } else {
        // The last numbers stay, marked with their time.
        x.state = got.state;
        got.arena.deinit();
    }
    if (main.settings_only) @import("set.zig").redraw() else desk.redrawAi();
}

// What they answer

const Value = std.json.Value;
fn json(a: std.mem.Allocator, t: []const u8) ?Value {
    return std.json.parseFromSliceLeaky(Value, a, std.mem.trim(u8, t, " \r\n\t"), .{ .allocate = .alloc_always }) catch null;
}
fn at(v: Value, path: []const []const u8) ?Value {
    var x = v;
    for (path) |k| x = switch (x) {
        .object => |o| o.get(k) orelse return null,
        else => return null,
    };
    return if (x == .null) null else x;
}
fn num(v: ?Value) ?f64 {
    return switch (v orelse return null) {
        .integer => |n| @floatFromInt(n),
        .float => |f| if (std.math.isFinite(f)) f else null,
        .number_string, .string => |s| std.fmt.parseFloat(f64, s) catch null,
        else => null,
    };
}
fn has(t: []const u8, w: []const u8) bool {
    return std.ascii.indexOfIgnoreCase(t, w) != null;
}
fn troubled(t: []const u8) State {
    if (has(t, "den-missing")) return .missing;
    if (has(t, "den-old")) return .old;
    for ([_][]const u8{ "not logged in", "log in", "/login", "gh auth login", "not signed in", "authentication required", "authentication_error", "HTTP 401", "expired", "invalid api key" }) |w| if (has(t, w)) return .signed_out;
    for ([_][]const u8{ "HTTP 403", "HTTP 404", "needs the", "scope" }) |w| if (has(t, w)) return .no_right;
    return .failed;
}

fn readClaude(a: std.mem.Allocator, t: []const u8, o: *One) State {
    // Warnings may stand before the answer.
    const from = std.mem.indexOfScalar(u8, t, '{') orelse return troubled(t);
    const end = std.mem.lastIndexOfScalar(u8, t, '}') orelse return troubled(t);
    if (end < from) return troubled(t);
    const v = json(a, t[from .. end + 1]) orelse return troubled(t);
    const text = switch (at(v, &.{"result"}) orelse return troubled(t)) {
        .string => |s| s,
        else => return .failed,
    };
    // It went to the model: never again, that uses up the very limits.
    if ((num(at(v, &.{"total_cost_usd"})) orelse 0) > 0 or (num(at(v, &.{ "usage", "output_tokens" })) orelse 0) > 0) return .old;
    var m: std.ArrayList(Meter) = .empty;
    var worst: f32 = 0;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        const l = claudeLine(raw) orelse continue;
        const session = has(l.label, "session");
        if (!session and !has(l.label, "week")) continue;
        const whole = session or std.mem.indexOfScalar(u8, l.label, '(') == null or has(l.label, "all models");
        if (whole and m.items.len < 2) {
            var b: [60]u8 = undefined;
            m.append(a, .{ .label = if (session) "5 hours" else "Week", .used = l.used, .reset = a.dupe(u8, tidy(&b, l.reset, today())) catch "" }) catch {};
        } else if (!whole and l.used > worst) {
            worst = l.used;
            const p = std.mem.indexOfScalar(u8, l.label, '(').?;
            o.also = std.fmt.allocPrint(a, "{s} week {d:.0}%", .{ std.mem.trim(u8, l.label[p..], "() "), l.used * 100 }) catch "";
        }
    }
    for (m.items) |x| if (std.mem.eql(u8, x.label, "Week") and x.used >= worst) {
        o.also = "";
    };
    o.meters = m.items;
    if (m.items.len > 0) return .ok;
    if (has(text, "using your subscription")) return .failed;
    const bad = troubled(text);
    return if (bad == .failed) .no_plan else bad;
}
const Line = struct { label: []const u8, used: f32, reset: []const u8 };
/// "Current session: 3% used · 19m of 5h · resets Dec 12, 3:30pm (Europe/Kyiv)"
fn claudeLine(raw: []const u8) ?Line {
    const l = std.mem.trim(u8, raw, " \r\t");
    const p = std.mem.indexOf(u8, l, "% used") orelse return null;
    const c = std.mem.lastIndexOfScalar(u8, l[0..p], ':') orelse return null;
    const n = std.fmt.parseFloat(f32, std.mem.trim(u8, l[c + 1 .. p], " ")) catch return null;
    if (!std.math.isFinite(n) or n < 0) return null;
    const r = if (std.mem.lastIndexOf(u8, l, "resets ")) |i| l[i + 7 ..] else "";
    return .{ .label = l[0..c], .used = n / 100, .reset = r };
}
fn today() []const u8 {
    const S = struct {
        var b: [20]u8 = undefined;
    };
    const t = main.local(std.time.timestamp());
    return main.fmt(&S.b, "%b %-d", &t);
}
/// "Dec 12, 3:30pm (Europe/Kyiv)" as the clock shows it: "3:30 PM" on that
/// day, "Dec 12, 3:30 PM" before it.
fn tidy(b: []u8, r0: []const u8, day: []const u8) []const u8 {
    const r = std.mem.trim(u8, r0[0 .. std.mem.indexOfScalar(u8, r0, '(') orelse r0.len], " .");
    var cut = r.len;
    while (cut > 0 and r[cut - 1] != ' ') cut -= 1;
    const time = r[cut..];
    var date = std.mem.trim(u8, r[0..cut], " ,");
    if (std.mem.endsWith(u8, date, " at")) date = date[0 .. date.len - 3];
    const pm = std.mem.endsWith(u8, time, "pm");
    if (!pm and !std.mem.endsWith(u8, time, "am")) return std.fmt.bufPrint(b, "{s}", .{r[0..@min(r.len, b.len)]}) catch "";
    var parts = std.mem.splitScalar(u8, time[0 .. time.len - 2], ':');
    const h = std.fmt.parseInt(u32, parts.next() orelse "", 10) catch return "";
    const m = std.fmt.parseInt(u32, parts.next() orelse "0", 10) catch 0;
    const sep: []const u8 = if (date.len == 0 or std.mem.eql(u8, date, day)) "" else ", ";
    const d = if (sep.len == 0) "" else date;
    if (look.cfg.s.clock_24h) return std.fmt.bufPrint(b, "{s}{s}{d:0>2}:{d:0>2}", .{ d, sep, h % 12 + @as(u32, if (pm) 12 else 0), m }) catch "";
    return std.fmt.bufPrint(b, "{s}{s}{d}:{d:0>2} {s}", .{ d, sep, h, m, if (pm) "PM" else "AM" }) catch "";
}

fn readCodex(a: std.mem.Allocator, t: []const u8, o: *One) State {
    var state: State = troubled(t);
    var m: std.ArrayList(Meter) = .empty;
    var it = std.mem.splitScalar(u8, t, '\n');
    while (it.next()) |l| {
        const v = json(a, l) orelse continue;
        const id = num(at(v, &.{"id"})) orelse continue;
        const r = at(v, &.{"result"}) orelse continue;
        if (id == 2) {
            state = .ok;
            for ([_][]const u8{ "primary", "secondary" }) |k| {
                const w = at(r, &.{ "rateLimits", k }) orelse continue;
                const used = num(at(w, &.{"usedPercent"})) orelse continue;
                m.append(a, .{ .label = span(a, num(at(w, &.{"windowDurationMins"}))), .used = @floatCast(used / 100), .reset = when(a, num(at(w, &.{"resetsAt"}))) }) catch {};
            }
        }
        if (id == 3) amountToday(a, r, o);
    }
    if (m.items.len == 2 and has(m.items[0].label, "Week")) std.mem.swap(Meter, &m.items[0], &m.items[1]);
    o.meters = m.items;
    if (state == .ok and m.items.len == 0 and o.amount.len == 0) return .no_plan;
    return state;
}
fn span(a: std.mem.Allocator, mins: ?f64) []const u8 {
    const m: i64 = if (mins) |x| @intFromFloat(std.math.clamp(@round(x), 0, 1e6)) else return "Limit";
    if (m >= 40000) return "Month";
    // Some answers are a minute short or over.
    if (m >= 10000) return "Week";
    if (m >= 1430 and m <= 1450) return "Day";
    if (m >= 1440) return std.fmt.allocPrint(a, "{d} days", .{@divTrunc(m + 720, 1440)}) catch "Limit";
    if (m >= 60) return std.fmt.allocPrint(a, "{d} hours", .{@divTrunc(m + 30, 60)}) catch "Limit";
    return std.fmt.allocPrint(a, "{d} min", .{m}) catch "Limit";
}
fn when(a: std.mem.Allocator, sec: ?f64) []const u8 {
    const s: i64 = if (sec) |x| (if (x > 0 and x < 1e11) @intFromFloat(x) else return "") else return "";
    const t = main.local(s);
    const n = main.local(std.time.timestamp());
    const h24 = look.cfg.s.clock_24h;
    var b: [40]u8 = undefined;
    return a.dupe(u8, if (t.tm_yday == n.tm_yday and t.tm_year == n.tm_year) main.fmt(&b, if (h24) "%H:%M" else "%-I:%M %p", &t) else main.fmt(&b, if (h24) "%b %-d, %H:%M" else "%b %-d, %-I:%M %p", &t)) catch "";
}
/// Tokens of the newest day it knows, which must be today to count as such.
fn amountToday(a: std.mem.Allocator, r: Value, o: *One) void {
    const days = switch (at(r, &.{"dailyUsageBuckets"}) orelse return) {
        .array => |x| x.items,
        else => return,
    };
    const n = main.local(std.time.timestamp());
    var b: [20]u8 = undefined;
    const day = main.fmt(&b, "%Y-%m-%d", &n);
    var sum: f64 = 0;
    for (days) |d| {
        const s = at(d, &.{"startDate"}) orelse continue;
        if (s == .string and std.mem.startsWith(u8, s.string, day)) sum += num(at(d, &.{"tokens"})) orelse 0;
    }
    o.amount = short(a, sum);
    o.amount_of = "tokens today";
}
fn short(a: std.mem.Allocator, v: f64) []const u8 {
    return (if (v >= 1e6) std.fmt.allocPrint(a, "{d:.1} M", .{v / 1e6}) else if (v >= 1e4) std.fmt.allocPrint(a, "{d:.0} K", .{v / 1e3}) else if (v == @floor(v)) std.fmt.allocPrint(a, "{d:.0}", .{v}) else std.fmt.allocPrint(a, "{d:.1}", .{v})) catch "";
}

fn readCopilot(a: std.mem.Allocator, t: []const u8, o: *One) State {
    if (!std.mem.startsWith(u8, t, "den-")) return troubled(t);
    if (has(t[0..@min(t.len, 12)], "den-missing")) return .missing;
    const v = json(a, t[std.mem.indexOfScalar(u8, t, ' ') orelse return .failed ..]) orelse return .failed;
    const rows = switch (at(v, &.{"usageItems"}) orelse return .failed) {
        .array => |x| x.items,
        else => return .failed,
    };
    var sum: f64 = 0;
    for (rows) |r| {
        // Other GitHub products can be on the same bill.
        if (at(r, &.{"product"})) |p| if (p == .string and !has(p.string, "copilot")) continue;
        sum += num(at(r, &.{"grossQuantity"})) orelse 0;
    }
    o.amount = short(a, sum);
    o.amount_of = if (std.mem.startsWith(u8, t, "den-ai")) "AI credits this month" else "premium requests this month";
    return .ok;
}

/// One line on how a service is doing.
pub fn says(i: usize) []const u8 {
    const S = struct {
        var b: [160]u8 = undefined;
    };
    const x = &all[i];
    if (x.busy and x.at == 0) return "Checking...";
    const p = list[i].program;
    return (switch (x.state) {
        .waiting => std.fmt.bufPrint(&S.b, "Checking soon", .{}),
        .ok => blk: {
            if (x.meters.len == 0) break :blk std.fmt.bufPrint(&S.b, "{s} {s}", .{ x.amount, x.amount_of });
            const m = x.meters;
            break :blk if (m.len > 1) std.fmt.bufPrint(&S.b, "{s}: {d:.0}%, {s}: {d:.0}%", .{ m[0].label, m[0].used * 100, m[1].label, m[1].used * 100 }) else std.fmt.bufPrint(&S.b, "{s}: {d:.0}%", .{ m[0].label, m[0].used * 100 });
        },
        .missing => std.fmt.bufPrint(&S.b, "{s} is not installed", .{p}),
        .signed_out => std.fmt.bufPrint(&S.b, "{s} is not signed in", .{p}),
        .no_right => std.fmt.bufPrint(&S.b, "GitHub needs your yes: sign in again", .{}),
        .no_plan => if (i == 0) std.fmt.bufPrint(&S.b, "Claude Code has no plan signed in", .{}) else std.fmt.bufPrint(&S.b, "No plan limits to show", .{}),
        .old => std.fmt.bufPrint(&S.b, "{s} is too old, please update it", .{p}),
        .failed => std.fmt.bufPrint(&S.b, "It could not be read", .{}),
    }) catch "";
}
pub fn wantsSignIn(i: usize) bool {
    const s = all[i].state;
    // Signed out, Claude Code tells nothing but costs of zero.
    return all[i].on and (s == .signed_out or s == .no_right or (i == 0 and s == .no_plan));
}

// The widget, 300 wide

fn rowOf(style: conf.Meters) i32 {
    return if (style == .round) 150 else 104;
}
/// Only goes by the settings, so the widget never changes size by itself.
pub fn heightFor(n: usize, style: conf.Meters) i32 {
    return 40 + rowOf(style) * @as(i32, @intCast(@max(1, n))) - 2;
}
pub fn height() i32 {
    return heightFor(onCount(), look.cfg.s.ai_style);
}
pub fn draw(p: *Paint, w: i32, extra: i32) void {
    const th = &look.th;
    const f = look.font();
    var newest: i64 = 0;
    for (all) |x| if (x.on) {
        newest = @max(newest, x.at);
    };
    var b: [80]u8 = undefined;
    desk.title(p, "AI usage", if (newest > 0) main.timeOf(&b, @divTrunc(newest, 1000)) else "", w);
    const n: i32 = @intCast(onCount());
    if (n == 0) {
        _ = p.text(.{ .x = 18, .y = 52, .w = w - 36, .h = 22 }, "No AI may be checked yet.", f, th.text, .{});
        _ = p.text(.{ .x = 18, .y = 76, .w = w - 36, .h = 22 }, "Click to choose which ones.", f, th.dim, .{});
        return;
    }
    const style = look.cfg.s.ai_style;
    const step = rowOf(style) + @divTrunc(extra, n);
    var y: i32 = 40;
    for (&all, 0..) |*x, i| if (x.on) {
        if (y > 40) p.fill(.{ .x = 18, .y = y, .w = w - 36, .h = 1 }, th.line);
        one(p, x, i, .{ .x = 18, .y = y + 4, .w = w - 36, .h = step - 6 }, newest, style);
        y += step;
    };
}
fn one(p: *Paint, x: *const One, i: usize, r: gfx.Rect, newest: i64, style: conf.Meters) void {
    const th = &look.th;
    const f = look.font();
    var b: [80]u8 = undefined;
    _ = p.text(.{ .x = r.x, .y = r.y, .w = 130, .h = 22 }, list[i].name, f, th.text, .{ .bold = true });
    // Numbers that could not be read again are as old as they say.
    const stale = x.at > 0 and x.state != .ok;
    const side = if (stale) std.fmt.bufPrint(&b, "{s} {s}", .{ if (wantsSignIn(i)) @as([]const u8, "signed out since") else "from", main.timeOf(b[40..], @divTrunc(x.at, 1000)) }) catch "" else if (x.at > 0 and newest - x.at > 90_000) main.timeOf(&b, @divTrunc(x.at, 1000)) else x.also;
    _ = p.text(.{ .x = r.x + 110, .y = r.y, .w = r.w - 110, .h = 22 }, side, f - 2, if (stale) th.alert_shine else th.dim, .{ .right = true });
    const y = r.y + 24;
    const h = r.h - 24;
    if (x.at == 0) {
        _ = p.text(.{ .x = r.x, .y = y, .w = r.w, .h = 22 }, says(i), f - 1, th.dim, .{});
        if (wantsSignIn(i)) _ = p.text(.{ .x = r.x, .y = y + 22, .w = r.w, .h = 22 }, "Right-click for the sign-in.", f - 1, th.dim, .{});
        return;
    }
    if (x.meters.len == 0) {
        const my = y + @divTrunc(h - 58, 2);
        _ = p.text(.{ .x = r.x, .y = my, .w = r.w, .h = 36 }, x.amount, f + 13, if (stale) th.dim else th.accent, .{ .center = true, .bold = true });
        _ = p.text(.{ .x = r.x, .y = my + 36, .w = r.w, .h = 20 }, x.amount_of, f - 1, th.dim, .{ .center = true });
        return;
    }
    const n: i32 = @intCast(x.meters.len);
    for (x.meters, 0..) |m, k0| {
        const k: i32 = @intCast(k0);
        const v = @max(0, m.used);
        const col = if (stale) th.dim else look.level(v);
        const pct = std.fmt.bufPrint(&b, "{d:.0}%", .{v * 100}) catch "";
        if (style == .bars) {
            const s = @divTrunc(h, 2);
            const my = y + k * s;
            _ = p.text(.{ .x = r.x, .y = my, .w = 70, .h = 20 }, m.label, f - 1, th.dim, .{});
            _ = p.text(.{ .x = r.x + 60, .y = my, .w = r.w - 104, .h = 20 }, resets(b[20..], m.reset), f - 2, th.dim, .{ .right = true });
            _ = p.text(.{ .x = r.x + r.w - 42, .y = my, .w = 42, .h = 20 }, pct, f - 1, th.text, .{ .right = true, .bold = true });
            look.bar(p, .{ .x = r.x, .y = my + 21, .w = r.w, .h = @max(9, s - 28) }, v, col);
            continue;
        }
        // The last one, the longest limit, is the big one.
        const big = k == n - 1;
        const all_h = @min(h - 38, r.w - 60);
        const d: i32 = if (big) all_h else @divTrunc(all_h * 7, 10);
        const cw = @divTrunc(r.w, n);
        const cx = r.x + k * cw + @divTrunc(cw, 2);
        // Both stand on the same line.
        const cy = y + 2 + all_h - @divTrunc(d, 2);
        look.dial(p, cx, cy, d, v, col);
        _ = p.text(.{ .x = cx - 40, .y = cy - 14, .w = 80, .h = 28 }, pct, if (big) f + 4 else f, th.text, .{ .center = true, .bold = true });
        _ = p.text(.{ .x = cx - @divTrunc(cw, 2), .y = y + all_h + 3, .w = cw, .h = 18 }, m.label, f - 1, th.text, .{ .center = true });
        _ = p.text(.{ .x = cx - @divTrunc(cw, 2), .y = y + all_h + 19, .w = cw, .h = 16 }, if (n == 1) resets(b[20..], m.reset) else m.reset, f - 3, th.dim, .{ .center = true });
    }
}
fn resets(b: []u8, t: []const u8) []const u8 {
    return if (t.len == 0) "" else std.fmt.bufPrint(b, "resets {s}", .{t}) catch "";
}

test "what Claude Code says" {
    var o: One = .{};
    defer o.arena.deinit();
    const a = o.arena.allocator();
    try std.testing.expectEqual(State.ok, readClaude(a,
        \\some warning
        \\{"total_cost_usd":0,"local_command":"usage","usage":{"output_tokens":0},"result":"You are currently using your subscription to power your Claude Code usage\n\nCurrent session: 3% used · 19m of 5h · resets Dec 12, 3:30pm (Europe/Kyiv)\nCurrent week (all models): 45% used · day 3 of 7 · resets Dec 16, 11pm (Europe/Kyiv)\nCurrent week (Fable): 71% used · resets Dec 16, 11pm (Europe/Kyiv)"}
    , &o));
    try std.testing.expectEqual(@as(usize, 2), o.meters.len);
    try std.testing.expectApproxEqAbs(@as(f32, 0.45), o.meters[1].used, 0.001);
    try std.testing.expectEqualStrings("Dec 16, 11:00 PM", o.meters[1].reset);
    try std.testing.expectEqualStrings("Fable week 71%", o.also);
    // The session's line is left out when none is running: no guess of 0%.
    var q: One = .{};
    defer q.arena.deinit();
    try std.testing.expectEqual(State.ok, readClaude(a, "{\"result\":\"Current week (all models): 1% used · resets Nov 4 at 1am (UTC)\"}", &q));
    try std.testing.expectEqual(@as(usize, 1), q.meters.len);
    try std.testing.expectEqualStrings("Nov 4, 1:00 AM", q.meters[0].reset);
    // Without a plan, too old, not signed in, nothing at all.
    try std.testing.expectEqual(State.no_plan, readClaude(a, "{\"result\":\"Estimated cost: $0.0000\"}", &q));
    try std.testing.expectEqual(State.old, readClaude(a, "{\"result\":\"Hi, 5% used\",\"usage\":{\"output_tokens\":12}}", &q));
    try std.testing.expectEqual(State.signed_out, readClaude(a, "{\"result\":\"Not logged in · Please run /login\"}", &q));
    try std.testing.expectEqual(State.missing, readClaude(a, "den-missing\n", &q));
    try std.testing.expectEqual(State.failed, readClaude(a, "", &q));
}
test "times" {
    var b: [60]u8 = undefined;
    try std.testing.expectEqualStrings("3:30 PM", tidy(&b, "Dec 12, 3:30pm (Europe/Kyiv)", "Dec 12"));
    try std.testing.expectEqualStrings("Dec 13, 12:05 AM", tidy(&b, "Dec 13, 12:05am", "Dec 12"));
    try std.testing.expectEqualStrings("8:00 AM", tidy(&b, "8am (UTC)", "Dec 12"));
    try std.testing.expectEqualStrings("in 3 hours", tidy(&b, "in 3 hours", "Dec 12"));
}
test "what Codex says" {
    var o: One = .{};
    defer o.arena.deinit();
    const a = o.arena.allocator();
    try std.testing.expectEqual(State.ok, readCodex(a,
        \\{"id":3,"result":{"dailyUsageBuckets":[],"summary":{}}}
        \\{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":12,"windowDurationMins":300,"resetsAt":1798300000},"secondary":{"usedPercent":88.5,"windowDurationMins":10080,"resetsAt":null}}}}
    , &o));
    try std.testing.expectEqualStrings("5 hours", o.meters[0].label);
    try std.testing.expectEqualStrings("Week", o.meters[1].label);
    try std.testing.expectEqualStrings("", o.meters[1].reset);
    try std.testing.expectEqual(State.ok, readCodex(a, "{\"id\":2,\"result\":{\"rateLimits\":{\"primary\":{\"usedPercent\":5,\"windowDurationMins\":1440},\"secondary\":null}}}", &o));
    try std.testing.expectEqualStrings("Day", o.meters[0].label);
    try std.testing.expectEqual(State.signed_out, readCodex(a, "{\"id\":2,\"error\":{\"code\":-32600,\"message\":\"codex account authentication required to read rate limits\"}}", &o));
}
test "what GitHub says" {
    var o: One = .{};
    defer o.arena.deinit();
    const a = o.arena.allocator();
    try std.testing.expectEqual(State.ok, readCopilot(a, "den-ai_credit {\"usageItems\":[{\"product\":\"Copilot\",\"grossQuantity\":100.5},{\"product\":\"Copilot AI Credits\",\"grossQuantity\":20},{\"product\":\"Actions\",\"grossQuantity\":9}]}", &o));
    try std.testing.expectEqualStrings("120.5", o.amount);
    try std.testing.expectEqual(State.no_right, readCopilot(a, "gh: Not Found (HTTP 404)", &o));
    try std.testing.expectEqual(State.signed_out, readCopilot(a, "To get started with GitHub CLI, please run:  gh auth login", &o));
}
