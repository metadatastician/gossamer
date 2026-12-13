// SPDX-License-Identifier: MPL-2.0
const std = @import("std");
const c = @import("webview_gtk.zig").c;
const Handle = @import("main.zig").GossamerHandle;
const Widget = *c.GtkWidget;

extern fn gossamer_shutter_watch(*Handle, *const fn (*Handle, c_int) callconv(.c) void) ?*anyopaque;
extern fn gossamer_shutter_boss(?*anyopaque) c_int;
extern fn gossamer_shutter_unwatch(?*anyopaque) void;

extern fn gossamer_shutter_keys(Widget, *c.GtkAccelGroup) void;
extern fn gossamer_shutter_first_press(*c.GtkAccelGroup) c_int;

pub const Pins = opaque {};
extern fn gossamer_pins_new(*c.GtkWidget, *c.GtkWidget, [*]const u8) *Pins;
extern fn gossamer_pins_button(*Pins) Widget;
extern fn gossamer_pins_shutter(*Pins, c_int) void;

const Event = enum(usize) { toggle, engage, release };
// Materialized from ephapax/frames/Shutter.eph and checked by the linearity gate.
const transitions = @embedFile("shutter.transitions");

pub const Pane = struct {
    stack: Widget,
    surface: Widget,
    cover: Widget,
    pins: *Pins,
    pin_button: ?Widget = null,
    button: ?Widget = null,
    watch: ?*anyopaque = null,
    state: u8 = 0,
    saved_title: [*c]u8 = null,
    main_was_muted: c_int = 0,
    dock_was_muted: c_int = 0,

    pub fn init(window: Widget, webview: Widget) Pane {
        const stack = c.gtk_stack_new().?;
        const surface = c.gtk_event_box_new().?;
        const cover = c.gtk_label_new("Pane shuttered").?;
        c.gtk_stack_set_transition_type(@ptrCast(stack), c.GTK_STACK_TRANSITION_TYPE_NONE);
        c.gtk_container_add(@ptrCast(surface), webview);
        const overlay = c.gtk_overlay_new().?;
        c.gtk_container_add(@ptrCast(overlay), surface);
        const pins = gossamer_pins_new(overlay, webview, @embedFile("pin-source.transitions").ptr);
        c.gtk_stack_add_named(@ptrCast(stack), overlay, "live");
        c.gtk_stack_add_named(@ptrCast(stack), cover, "closed");
        c.gtk_container_add(@ptrCast(window), stack);
        c.g_object_set_data(@ptrCast(window), "gossamer-webview", webview);
        c.gtk_widget_show_all(stack);
        c.gtk_stack_set_visible_child_name(@ptrCast(stack), "live");
        return .{ .stack = stack, .surface = surface, .cover = cover, .pins = pins };
    }

    pub fn setTitle(p: *Pane, window: Widget, title: [*:0]const u8) void {
        if (p.state == 0) {
            c.gtk_window_set_title(@ptrCast(window), title);
            return;
        }
        const copy = c.g_strdup(title);
        c.g_free(p.saved_title);
        p.saved_title = copy;
    }

    pub fn deinit(p: *Pane) void {
        gossamer_shutter_unwatch(p.watch);
        c.g_free(p.saved_title);
        p.watch = null;
        p.saved_title = null;
    }
};

fn apply(handle: *Handle, event: Event) void {
    const view = &handle.webview;
    const p = &view.shutter;
    const prior = p.state;
    p.state = transitions[@as(usize, prior) * 4 + @intFromEnum(event)] - '0';
    if (p.state == prior) return;
    if (prior == 0) {
        gossamer_pins_shutter(p.pins, 1);
        const wk: *c.WebKitWebView = @ptrCast(view.webview);
        p.main_was_muted = c.webkit_web_view_get_is_muted(wk);
        c.webkit_web_view_set_is_muted(wk, 1);
        if (view.dock_webview) |dock| {
            p.dock_was_muted = c.webkit_web_view_get_is_muted(@ptrCast(dock));
            c.webkit_web_view_set_is_muted(@ptrCast(dock), 1);
        }
        p.saved_title = c.g_strdup(c.gtk_window_get_title(@ptrCast(view.window)));
        c.gtk_window_set_title(@ptrCast(view.window), "Gossamer — shuttered");
        c.gtk_stack_set_visible_child(@ptrCast(p.stack), p.cover);
    } else if (p.state == 0) {
        c.gtk_stack_set_visible_child_name(@ptrCast(p.stack), "live");
        gossamer_pins_shutter(p.pins, 0);
        c.gtk_window_set_title(@ptrCast(view.window), p.saved_title);
        c.g_free(p.saved_title);
        p.saved_title = null;
        c.webkit_web_view_set_is_muted(@ptrCast(view.webview), p.main_was_muted);
        if (view.dock_webview) |dock| c.webkit_web_view_set_is_muted(@ptrCast(dock), p.dock_was_muted);
    }
    if (p.button) |button| {
        const name: [*:0]const u8 = if (p.state == 0) "Shutter pane" else "Open shutter";
        c.atk_object_set_name(c.gtk_widget_get_accessible(button), name);
        c.gtk_widget_set_tooltip_text(button, name);
        c.gtk_widget_set_sensitive(button, @intFromBool(p.state < 2));
    }
}

fn observe(handle: *Handle, active: c_int) callconv(.c) void {
    apply(handle, if (active != 0) .engage else .release);
}

fn toggle(_: Widget, handle: *Handle) callconv(.c) void {
    apply(handle, .toggle);
}

fn bossKey(group: *c.GtkAccelGroup, _: ?*c.GObject, _: c_uint, _: c.GdkModifierType, handle: *Handle) callconv(.c) c_int {
    if (gossamer_shutter_first_press(group) == 0) return 1;
    if (gossamer_shutter_boss(handle.webview.shutter.watch) == 0) c.gtk_widget_error_bell(handle.webview.window);
    return 1;
}

fn paneKey(_: ?*c.GtkAccelGroup, window: *c.GObject, _: c_uint, _: c.GdkModifierType, default: *Handle) callconv(.c) c_int {
    var widget = c.gtk_window_get_focus(@ptrCast(window));
    while (widget) |w| : (widget = c.gtk_widget_get_parent(w)) {
        if (c.g_object_get_data(@ptrCast(w), "gossamer-shutter-handle")) |data| {
            apply(@ptrCast(@alignCast(data)), .toggle);
            return 1;
        }
    }
    apply(default, .toggle);
    return 1;
}

pub fn attach(handle: *Handle, shortcuts: *c.GtkAccelGroup) void {
    const view = &handle.webview;
    const p = &view.shutter;
    c.g_object_set_data(@ptrCast(p.stack), "gossamer-shutter-handle", handle);
    if (view.header) |header| {
        const pin_button = gossamer_pins_button(p.pins);
        c.g_object_set_data(@ptrCast(pin_button), "gossamer-shutter-handle", handle);
        c.gtk_header_bar_pack_start(@ptrCast(header), pin_button);
        c.gtk_widget_show(pin_button);
        p.pin_button = pin_button;
        const button = c.gtk_button_new_from_icon_name("view-conceal-symbolic", c.GTK_ICON_SIZE_BUTTON).?;
        c.atk_object_set_name(c.gtk_widget_get_accessible(button), "Shutter pane");
        c.gtk_widget_set_tooltip_text(button, "Shutter pane (Ctrl+Shift+F11). Shutter all panes (Ctrl+Shift+F12)");
        c.gtk_header_bar_pack_end(@ptrCast(header), button);
        _ = c.g_signal_connect_data(button, "clicked", @ptrCast(&toggle), handle, null, 0);
        c.g_object_set_data(@ptrCast(button), "gossamer-shutter-handle", handle);
        p.button = button;
        c.gtk_widget_show(button);
    }
    const mods = c.GDK_CONTROL_MASK | c.GDK_SHIFT_MASK;
    c.gtk_accel_group_connect(shortcuts, c.GDK_KEY_F11, mods, 0, c.g_cclosure_new(@ptrCast(&paneKey), handle, null));
    c.gtk_accel_group_connect(shortcuts, c.GDK_KEY_F12, mods, 0, c.g_cclosure_new(@ptrCast(&bossKey), handle, null));
    c.g_object_set_data(@ptrCast(view.window), "gossamer-frame-shortcuts", shortcuts);
    gossamer_shutter_keys(view.window, shortcuts);
    p.watch = gossamer_shutter_watch(handle, &observe);
    if (p.watch == null) std.log.warn("Cannot monitor desktop boss key in the user runtime directory", .{});
}
