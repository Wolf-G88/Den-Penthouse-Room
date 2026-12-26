//! The C libraries the window manager talks to.
const std = @import("std");

pub const c = @cImport({
    @cDefine("WLR_USE_UNSTABLE", "1");
    @cDefine("_GNU_SOURCE", "1");
    @cInclude("time.h");
    @cInclude("stdio.h");
    @cInclude("stdlib.h");
    @cInclude("signal.h");
    @cInclude("wayland-server-core.h");
    @cInclude("wlr/backend.h");
    @cInclude("wlr/backend/session.h");
    @cInclude("wlr/backend/libinput.h");
    @cInclude("wlr/backend/multi.h");
    @cInclude("wlr/backend/headless.h");
    @cInclude("libinput.h");
    @cInclude("wlr/render/allocator.h");
    @cInclude("wlr/render/wlr_renderer.h");
    @cInclude("wlr/render/swapchain.h");
    @cInclude("wlr/interfaces/wlr_buffer.h");
    @cInclude("wlr/interfaces/wlr_keyboard.h");
    @cInclude("wlr/types/wlr_buffer.h");
    @cInclude("wlr/types/wlr_compositor.h");
    @cInclude("wlr/types/wlr_cursor.h");
    @cInclude("wlr/types/wlr_cursor_shape_v1.h");
    @cInclude("wlr/types/wlr_data_control_v1.h");
    @cInclude("wlr/types/wlr_data_device.h");
    @cInclude("wlr/types/wlr_export_dmabuf_v1.h");
    @cInclude("wlr/types/wlr_foreign_toplevel_management_v1.h");
    @cInclude("wlr/types/wlr_fractional_scale_v1.h");
    @cInclude("wlr/types/wlr_gamma_control_v1.h");
    @cInclude("wlr/types/wlr_switch.h");
    @cInclude("wlr/types/wlr_idle_inhibit_v1.h");
    @cInclude("wlr/types/wlr_idle_notify_v1.h");
    @cInclude("wlr/types/wlr_input_device.h");
    @cInclude("wlr/types/wlr_keyboard.h");
    @cInclude("wlr/types/wlr_keyboard_group.h");
    @cInclude("wlr/types/wlr_layer_shell_v1.h");
    @cInclude("wlr/types/wlr_output.h");
    @cInclude("wlr/types/wlr_output_layout.h");
    @cInclude("wlr/types/wlr_output_management_v1.h");
    @cInclude("wlr/types/wlr_output_power_management_v1.h");
    @cInclude("wlr/types/wlr_pointer.h");
    @cInclude("wlr/types/wlr_pointer_constraints_v1.h");
    @cInclude("wlr/types/wlr_presentation_time.h");
    @cInclude("wlr/types/wlr_primary_selection.h");
    @cInclude("wlr/types/wlr_primary_selection_v1.h");
    @cInclude("wlr/types/wlr_relative_pointer_v1.h");
    @cInclude("wlr/types/wlr_scene.h");
    @cInclude("wlr/types/wlr_screencopy_v1.h");
    @cInclude("wlr/types/wlr_seat.h");
    @cInclude("wlr/types/wlr_server_decoration.h");
    @cInclude("wlr/types/wlr_session_lock_v1.h");
    @cInclude("wlr/types/wlr_single_pixel_buffer_v1.h");
    @cInclude("wlr/types/wlr_subcompositor.h");
    @cInclude("wlr/types/wlr_touch.h");
    @cInclude("wlr/types/wlr_viewporter.h");
    @cInclude("wlr/types/wlr_virtual_keyboard_v1.h");
    @cInclude("wlr/types/wlr_virtual_pointer_v1.h");
    @cInclude("wlr/types/wlr_xcursor_manager.h");
    @cInclude("wlr/types/wlr_xdg_activation_v1.h");
    @cInclude("wlr/types/wlr_xdg_decoration_v1.h");
    @cInclude("wlr/types/wlr_xdg_output_v1.h");
    @cInclude("wlr/types/wlr_xdg_shell.h");
    @cInclude("wlr/types/wlr_alpha_modifier_v1.h");
    @cInclude("wlr/types/wlr_content_type_v1.h");
    @cInclude("wlr/types/wlr_ext_data_control_v1.h");
    @cInclude("wlr/types/wlr_ext_foreign_toplevel_list_v1.h");
    @cInclude("wlr/types/wlr_ext_image_capture_source_v1.h");
    @cInclude("wlr/interfaces/wlr_ext_image_capture_source_v1.h");
    @cInclude("wlr/render/interface.h");
    @cInclude("ext-image-capture-source-v1-protocol.h");
    @cInclude("ext-image-copy-capture-v1-protocol.h");
    @cInclude("wlr/types/wlr_ext_image_copy_capture_v1.h");
    @cInclude("wlr/types/wlr_linux_dmabuf_v1.h");
    @cInclude("wlr/types/wlr_linux_drm_syncobj_v1.h");
    @cInclude("wlr/types/wlr_shm.h");
    @cInclude("wlr/types/wlr_drm_lease_v1.h");
    @cInclude("wlr/types/wlr_pointer_gestures_v1.h");
    @cInclude("wlr/types/wlr_xdg_foreign_registry.h");
    @cInclude("wlr/types/wlr_xdg_foreign_v1.h");
    @cInclude("wlr/types/wlr_xdg_foreign_v2.h");
    @cInclude("wlr/render/gles2.h");
    @cInclude("wlr/util/log.h");
    @cInclude("wlr/util/transform.h");
    @cInclude("wlr/xwayland.h");
    @cInclude("xcb/xproto.h");
    @cInclude("xkbcommon/xkbcommon.h");
    @cInclude("linux/input-event-codes.h");
    @cInclude("drm_fourcc.h");
});

/// Connects a signal to a method: `hook(view, "l_map", &surface.events.map, View.onMap)`.
/// The listener is the named field of the object, so the object finds itself.
pub fn hook(owner: anytype, comptime field: []const u8, sig: *c.wl_signal, comptime f: anytype) void {
    const T = @typeInfo(@TypeOf(owner)).pointer.child;
    const W = struct {
        fn cb(l: [*c]c.wl_listener, d: ?*anyopaque) callconv(.c) void {
            f(@as(*T, @alignCast(@fieldParentPtr(field, @as(*c.wl_listener, @ptrCast(l))))), d);
        }
    };
    @field(owner, field).notify = W.cb;
    c.wl_signal_add(sig, &@field(owner, field));
}
/// Safe to call for a listener that was never connected (link is zeroed).
pub fn unhook(l: *c.wl_listener) void {
    if (l.link.next == null) return;
    c.wl_list_remove(&l.link);
    l.* = std.mem.zeroes(c.wl_listener);
}
pub fn unhookAll(owner: anytype) void {
    inline for (std.meta.fields(@typeInfo(@TypeOf(owner)).pointer.child)) |f| {
        if (f.type == c.wl_listener) unhook(&@field(owner, f.name));
    }
}
pub fn str(p: [*c]const u8) []const u8 {
    return if (p == null) "" else std.mem.span(p);
}
