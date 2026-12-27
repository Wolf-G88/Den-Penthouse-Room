//! Programs that ask for the stronger graphics card, on a PC that has two.
const std = @import("std");
const Dir = std.fs.Dir;

/// What the shell sets before such a program. Empty when there is nothing to
/// choose, or the user already chose.
pub fn words(b: []u8) []const u8 {
    for ([_][]const u8{ "DRI_PRIME", "__NV_PRIME_RENDER_OFFLOAD" }) |n| if (std.posix.getenv(n) != null) return "";
    var d = std.fs.cwd().openDir("/sys/class/drm", .{ .iterate = true }) catch return "";
    defer d.close();
    return find(d, b);
}
/// A command, to run on the stronger card where there is one.
pub fn on(a: std.mem.Allocator, cmd: []const u8) []const u8 {
    var b: [200]u8 = undefined;
    const w = words(&b);
    return if (w.len == 0) cmd else std.fmt.allocPrint(a, "export {s}\n{s}", .{ w, cmd }) catch cmd;
}

const Card = struct {
    driver: enum { nvidia, amdgpu, nouveau, i915, xe },
    /// Its place on the bus, such as 0000:01:00.0.
    slot: [12]u8,
    /// The screen comes on with this one.
    main: bool,
    memory: u64,
    /// Intel's own place for the graphics inside the processor.
    fn built_in(k: Card) bool {
        return (k.driver == .i915 or k.driver == .xe) and std.mem.startsWith(u8, &k.slot, "0000:00:");
    }
};
fn read(d: Dir, name: []const u8, file: []const u8, b: []u8) []const u8 {
    var p: [300]u8 = undefined;
    const t = d.readFile(std.fmt.bufPrint(&p, "{s}/device/{s}", .{ name, file }) catch return "", b) catch return "";
    return std.mem.trim(u8, t, " \n");
}
fn link(d: Dir, name: []const u8, what: []const u8, b: []u8) []const u8 {
    var p: [300]u8 = undefined;
    return std.fs.path.basename(d.readLink(std.fmt.bufPrint(&p, "{s}/{s}", .{ name, what }) catch return "", b) catch return "");
}
fn find(d: Dir, out: []u8) []const u8 {
    var l: [8]Card = undefined;
    var n: usize = 0;
    var it = d.iterate();
    while (it.next() catch null) |e| {
        // card1 is a card, card1-eDP-1 a screen on it.
        if (!std.mem.startsWith(u8, e.name, "card") or std.mem.indexOfScalar(u8, e.name, '-') != null or n == l.len) continue;
        var b: [std.fs.max_path_bytes]u8 = undefined;
        const driver = std.meta.stringToEnum(@FieldType(Card, "driver"), link(d, e.name, "device/driver", &b)) orelse continue;
        const slot = link(d, e.name, "device", &b);
        if (slot.len != 12) continue;
        l[n] = .{ .driver = driver, .slot = slot[0..12].*, .main = false, .memory = 0 };
        l[n].main = std.mem.eql(u8, read(d, e.name, "boot_vga", &b), "1");
        l[n].memory = std.fmt.parseInt(u64, read(d, e.name, "mem_info_vram_total", &b), 10) catch 0;
        n += 1;
    }
    const main = for (l[0..n]) |k| {
        if (k.main) break k;
    } else for (l[0..n]) |k| {
        if (k.built_in()) break k;
    } else return "";
    // The other card is only the stronger one when it is sure to be: on many
    // PCs it is the small one inside the processor.
    var best: ?Card = null;
    for (l[0..n]) |k| {
        if (std.mem.eql(u8, &k.slot, &main.slot) or k.built_in()) continue;
        const stronger = main.built_in() or (main.driver == .amdgpu and (k.driver == .nvidia or (k.driver == .amdgpu and k.memory > main.memory)));
        if (stronger and (best == null or k.driver == .nvidia)) best = k;
    }
    const k = best orelse return "";
    if (k.driver == .nvidia) return "__NV_PRIME_RENDER_OFFLOAD=1 __GLX_VENDOR_LIBRARY_NAME=nvidia __VK_LAYER_NV_optimus=NVIDIA_only";
    var s = k.slot;
    for (&s) |*ch| if (ch.* == ':' or ch.* == '.') {
        ch.* = '_';
    };
    return std.fmt.bufPrint(out, "DRI_PRIME=pci-{s}", .{s}) catch "";
}

test find {
    const T = struct { slot: []const u8, driver: []const u8, boot: []const u8 = "0", memory: []const u8 = "" };
    const igpu: T = .{ .slot = "0000:00:02.0", .driver = "i915", .boot = "1" };
    const nv: T = .{ .slot = "0000:01:00.0", .driver = "nvidia" };
    const big: T = .{ .slot = "0000:03:00.0", .driver = "amdgpu", .memory = "8573157376" };
    const small: T = .{ .slot = "0000:0c:00.0", .driver = "amdgpu", .memory = "536870912" };
    const boots = struct {
        fn f(t: T) T {
            var x = t;
            x.boot = "1";
            return x;
        }
    }.f;
    const nvidia = "__NV_PRIME_RENDER_OFFLOAD=1 __GLX_VENDOR_LIBRARY_NAME=nvidia __VK_LAYER_NV_optimus=NVIDIA_only";
    const cases = [_]struct { []const T, []const u8 }{
        .{ &.{}, "" },
        .{ &.{igpu}, "" },
        .{ &.{boots(nv)}, "" },
        .{ &.{boots(big)}, "" },
        .{ &.{ igpu, nv }, nvidia },
        .{ &.{ nv, igpu }, nvidia },
        .{ &.{ boots(small), nv }, nvidia },
        .{ &.{ igpu, big }, "DRI_PRIME=pci-0000_03_00_0" },
        .{ &.{ boots(small), big }, "DRI_PRIME=pci-0000_03_00_0" },
        // The screen is on the strong card already.
        .{ &.{ boots(big), small }, "" },
        .{ &.{ boots(nv), .{ .slot = igpu.slot, .driver = "i915" } }, "" },
        .{ &.{ boots(nv), small }, "" },
        // The card was given to a virtual machine.
        .{ &.{ igpu, .{ .slot = nv.slot, .driver = "vfio-pci" } }, "" },
    };
    for (cases) |k| {
        var tmp = std.testing.tmpDir(.{ .iterate = true });
        defer tmp.cleanup();
        for (k[0], 0..) |x, i| {
            var b: [2][100]u8 = undefined;
            var dev = try tmp.dir.makeOpenPath(try std.fmt.bufPrint(&b[0], "dev/{s}", .{x.slot}), .{});
            defer dev.close();
            try dev.symLink(try std.fmt.bufPrint(&b[1], "../../bus/{s}", .{x.driver}), "driver", .{});
            try dev.writeFile(.{ .sub_path = "boot_vga", .data = if (x.boot[0] == '1') "1\n" else "0\n" });
            if (x.memory.len > 0) try dev.writeFile(.{ .sub_path = "mem_info_vram_total", .data = x.memory });
            var card = try tmp.dir.makeOpenPath(try std.fmt.bufPrint(&b[1], "card{d}", .{i}), .{});
            defer card.close();
            var up: [110]u8 = undefined;
            try card.symLink(try std.fmt.bufPrint(&up, "../{s}", .{b[0][0 .. 4 + x.slot.len]}), "device", .{});
            try tmp.dir.makePath(try std.fmt.bufPrint(&b[1], "card{d}-eDP-1", .{i}));
        }
        var out: [200]u8 = undefined;
        try std.testing.expectEqualStrings(k[1], find(tmp.dir, &out));
    }
}
