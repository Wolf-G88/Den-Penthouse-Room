//! Shared by the window manager and the shell.
pub const conf = @import("conf.zig");
pub const theme = @import("theme.zig");
pub const gfx = @import("gfx.zig");
pub const text = @import("text.zig");
pub const dbus = @import("dbus.zig");
pub const supply = @import("supply.zig");
pub const corners = @import("corners.zig");
pub const gpu = @import("gpu.zig");
pub const have = @import("have.zig");
test {
    @import("std").testing.refAllDecls(@This());
}
