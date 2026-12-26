const std = @import("std");

pub const version = "0.1.20";

pub fn build(b: *std.Build) void {
    // Baseline x86-64 and the C library of Ubuntu 24.04, so one build runs on
    // that, Debian 13 and later.
    const target = b.standardTargetOptions(.{ .default_target = .{ .cpu_arch = .x86_64, .os_tag = .linux, .abi = .gnu, .glibc_version = .{ .major = 2, .minor = 39, .patch = 0 } } });
    const optimize = b.standardOptimizeOption(.{});
    const strip = b.option(bool, "strip", "Leave out debug symbols") orelse false;
    const opts = b.addOptions();
    opts.addOption([]const u8, "version", version);

    const deps = b.addSystemCommand(&.{"vendor/build-wlroots.sh"});
    deps.setCwd(b.path("."));
    const scan = b.addSystemCommand(&.{ "sh", "vendor/protocols.sh" });
    scan.setCwd(b.path("."));
    scan.step.dependOn(&deps.step);
    const gen = scan.addOutputDirectoryArg("protocols");
    scan.addFileInput(b.path("vendor/protocols.sh"));
    for (protocols) |p| scan.addFileInput(b.path(b.fmt("proto/{s}.xml", .{p})));

    const common = b.createModule(.{ .root_source_file = b.path("src/common/common.zig"), .target = target, .optimize = optimize, .link_libc = true });
    common.addCSourceFile(.{ .file = b.path("vendor/stb.c"), .flags = &.{ "-O2", "-fno-sanitize=undefined" } });

    const room = b.createModule(.{ .root_source_file = b.path("src/room/main.zig"), .target = target, .optimize = optimize, .link_libc = true, .strip = strip });
    room.addImport("common", common);
    room.addOptions("options", opts);
    room.addAnonymousImport("shortcuts", .{ .root_source_file = b.path("src/room/shortcuts.conf") });
    system(b, room);
    room.addIncludePath(b.path(".deps/include"));
    room.addIncludePath(b.path(".deps/include/wlroots-0.19"));
    room.addIncludePath(gen.path(b, "server"));
    room.addObjectFile(b.path(".deps/lib/libwlroots-0.19.a"));
    room.addObjectFile(b.path(".deps/lib/libdisplay-info.a"));
    for (room_libs) |n| room.linkSystemLibrary(n, .{ .use_pkg_config = .no });

    const shell = b.createModule(.{ .root_source_file = b.path("src/shell/main.zig"), .target = target, .optimize = optimize, .link_libc = true, .strip = strip });
    shell.addImport("common", common);
    shell.addCSourceFile(.{ .file = b.path("vendor/pictures.c"), .flags = &.{ "-O2", "-fno-sanitize=undefined" } });
    shell.addOptions("options", opts);
    shell.addAnonymousImport("shortcuts", .{ .root_source_file = b.path("src/room/shortcuts.conf") });
    system(b, shell);
    shell.addIncludePath(gen.path(b, "client"));
    for (protocols) |p| shell.addCSourceFile(.{ .file = gen.path(b, b.fmt("client/{s}.c", .{p})), .flags = &.{"-O2"} });
    for ([_][]const u8{ "wayland-client", "xkbcommon" }) |n| shell.linkSystemLibrary(n, .{ .use_pkg_config = .no });

    for ([_]struct { []const u8, *std.Build.Module }{ .{ "den-room", room }, .{ "den-room-shell", shell } }) |e| {
        const exe = b.addExecutable(.{ .name = e[0], .root_module = e[1] });
        exe.pie = true;
        exe.step.dependOn(&deps.step);
        b.installArtifact(exe);
    }

    const run_tests = b.step("test", "Run the tests");
    for ([_]*std.Build.Module{ common, room, shell }) |m| {
        const t = b.addTest(.{ .root_module = m });
        t.step.dependOn(&deps.step);
        run_tests.dependOn(&b.addRunArtifact(t).step);
    }
}

/// Where Debian keeps headers and libraries, since the target is spelled out.
fn system(b: *std.Build, m: *std.Build.Module) void {
    _ = b;
    m.addSystemIncludePath(.{ .cwd_relative = "/usr/include" });
    m.addSystemIncludePath(.{ .cwd_relative = "/usr/include/x86_64-linux-gnu" });
    m.addSystemIncludePath(.{ .cwd_relative = "/usr/include/pixman-1" });
    m.addSystemIncludePath(.{ .cwd_relative = "/usr/include/libdrm" });
    m.addLibraryPath(.{ .cwd_relative = "/usr/lib/x86_64-linux-gnu" });
}

const room_libs = [_][]const u8{
    "wayland-server", "wayland-client", "drm", "xkbcommon", "pixman-1", "EGL", "gbm", "GLESv2", "udev", "seat", "input",
    "xcb", "xcb-composite", "xcb-ewmh", "xcb-icccm", "xcb-render", "xcb-res", "xcb-xfixes", "m", "rt",
};
const protocols = [_][]const u8{
    "xdg-shell", "viewporter", "fractional-scale-v1", "cursor-shape-v1", "tablet-v2", "xdg-activation-v1", "pointer-constraints-unstable-v1",
    "wlr-layer-shell-unstable-v1", "wlr-screencopy-unstable-v1", "wlr-data-control-unstable-v1", "wlr-output-power-management-unstable-v1", "xdg-decoration-unstable-v1",
    "wlr-virtual-pointer-unstable-v1", "virtual-keyboard-unstable-v1",
};
