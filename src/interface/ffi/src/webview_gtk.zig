// SPDX-License-Identifier: MPL-2.0
// Copyright (c) Jonathan D.A. Jewell <j.d.a.jewell@open.ac.uk>
//
// Gossamer — WebKitGTK Platform Implementation (Linux)
//
// Provides the platform-specific webview operations for Linux using
// GTK 3 and WebKitGTK. This is the Phase 1 implementation.
//
// Async IPC Architecture (2026-03-23):
//   When a JS __gossamer_invoke() arrives, the IPC handler runs on the GTK
//   main thread. For commands registered with gossamer_channel_bind_async(),
//   the callback is dispatched to a worker thread (std.Thread.spawn).
//   When the worker completes, g_idle_add() posts the response back to the
//   GTK main thread for JS evaluation. This prevents I/O-heavy callbacks
//   (HTTP, file reads, database queries) from blocking the UI event loop.
//
//   Synchronous commands (registered via gossamer_channel_bind) still run
//   inline on the main thread for zero-overhead fast paths.
//
// Dependencies (system packages):
//   Fedora: gtk3-devel webkit2gtk4.1-devel
//   Debian: libgtk-3-dev libwebkit2gtk-4.1-dev
//   Arch:   gtk3 webkit2gtk-4.1
//

const std = @import("std");

// GTK and WebKitGTK C bindings
pub const c = @cImport({
    @cInclude("gtk/gtk.h");
    @cInclude("webkit2/webkit2.h");
});

/// Platform-specific webview state for GTK/WebKitGTK.
/// Stored inside GossamerHandle.webview.
pub const WebviewState = struct {
    /// GTK top-level window
    window: *c.GtkWidget,
    header: ?*c.GtkWidget = null,
    /// WebKitGTK web view widget
    webview: *c.GtkWidget,
    /// The Transmute control and choices retain this view as their target.
    transmute_button: ?*c.GtkWidget = null,
    transmute_choices: ?[frame_modes.len]*c.GtkWidget = null,
    transmute_feedback: ?*c.GtkWidget = null,
    frame: ?*@import("frame_pair_gtk.zig").Frame = null,
    shutter: @import("shutter_gtk.zig").Pane,
    limits: [4]c_int,
    exit_read_only: ?*c.GtkWidget = null,
    /// Whether GTK has been initialised (process-global)
    gtk_initialized: bool,
    /// Horizontal paned container (webview left, groove dock right).
    /// Created on first dock; null until then.
    paned: ?*c.GtkWidget = null,
    /// Groove dock panel (right side of paned). WebKitGTK webview showing
    /// the docked service's UI. Null when no service is docked.
    dock_webview: ?*c.GtkWidget = null,
};

/// Error type for platform operations.
pub const PlatformError = error{
    GtkInitFailed,
    WindowCreateFailed,
    WebviewCreateFailed,
    OperationFailed,
};

/// Create a new GTK window containing a WebKitGTK webview.
///
/// Must be called from the main thread (GTK requirement).
pub fn create(
    title: [*:0]const u8,
    width: u32,
    height: u32,
    min_width: u32,
    min_height: u32,
    max_width: u32,
    max_height: u32,
    resizable: bool,
    decorations: bool,
    fullscreen: bool,
    visible: bool,
) PlatformError!WebviewState {
    // Initialise GTK (safe to call multiple times)
    if (c.gtk_init_check(null, null) == 0) {
        return PlatformError.GtkInitFailed;
    }

    // Create top-level window
    const window = c.gtk_window_new(c.GTK_WINDOW_TOPLEVEL) orelse {
        return PlatformError.WindowCreateFailed;
    };

    // Configure window properties
    c.gtk_window_set_default_size(
        @ptrCast(window),
        @intCast(width),
        @intCast(height),
    );
    c.gtk_window_set_resizable(@ptrCast(window), @intFromBool(resizable));
    c.gtk_window_set_decorated(@ptrCast(window), @intFromBool(decorations));

    var frame_header: ?*c.GtkWidget = null;
    if (decorations) {
        // GTK requires the title bar to be installed before the window is realised.
        const header = c.gtk_header_bar_new();
        c.gtk_header_bar_set_show_close_button(@ptrCast(header), 1);
        c.gtk_header_bar_set_has_subtitle(@ptrCast(header), 0);
        frame_header = header;
        const x11 = c.g_type_from_name("GdkX11Display");
        if (x11 != 0 and c.g_type_check_instance_is_a(@ptrCast(@alignCast(c.gtk_widget_get_display(window))), x11) != 0) {
            // The top seam can span the whole header without displacing title controls.
            const overlay = c.gtk_overlay_new();
            c.gtk_container_add(@ptrCast(overlay), header);
            c.gtk_window_set_titlebar(@ptrCast(window), overlay);
            _ = c.g_object_bind_property(window, "title", header, "title", c.G_BINDING_SYNC_CREATE);
        } else c.gtk_window_set_titlebar(@ptrCast(window), header);
        if (resizable) installResizeHandles(window);
    }

    c.gtk_window_set_title(@ptrCast(window), title);

    if (min_width != 0 or min_height != 0 or max_width != 0 or max_height != 0) {
        var geometry: c.GdkGeometry = std.mem.zeroes(c.GdkGeometry);
        var hints: u32 = 0;

        geometry.min_width = if (min_width != 0) @intCast(min_width) else 0;
        geometry.min_height = if (min_height != 0) @intCast(min_height) else 0;
        geometry.max_width = if (max_width != 0) @intCast(max_width) else std.math.maxInt(c_int);
        geometry.max_height = if (max_height != 0) @intCast(max_height) else std.math.maxInt(c_int);

        if (min_width != 0 or min_height != 0) {
            hints |= @as(u32, @intCast(c.GDK_HINT_MIN_SIZE));
        }
        if (max_width != 0 or max_height != 0) {
            hints |= @as(u32, @intCast(c.GDK_HINT_MAX_SIZE));
        }

        const hint_mask: c.GdkWindowHints = @bitCast(hints);
        c.gtk_window_set_geometry_hints(
            @ptrCast(window),
            null,
            &geometry,
            hint_mask,
        );
    }

    if (fullscreen) {
        c.gtk_window_fullscreen(@ptrCast(window));
    }

    // Create WebKitGTK web view
    const webview = c.webkit_web_view_new() orelse {
        c.gtk_widget_destroy(window);
        return PlatformError.WebviewCreateFailed;
    };

    js_results.attach(@ptrCast(webview));
    const shutter = @import("shutter_gtk.zig").Pane.init(window, webview);
    // attachLifecycle samples the desktop shutter before the first map.
    _ = visible;

    return WebviewState{
        .limits = .{ @intCast(min_width), @intCast(min_height), if (max_width == 0) std.math.maxInt(c_int) else @intCast(max_width), if (max_height == 0) std.math.maxInt(c_int) else @intCast(max_height) },
        .shutter = shutter,
        .window = window,
        .header = frame_header,
        .webview = webview,
        .gtk_initialized = true,
    };
}

pub const resize_border_width = 5;

// GTK's client decoration owns the eight hit targets and their sizing
// cursors. Paint the grip marks in that border without adding input widgets.
fn installResizeHandles(window: *c.GtkWidget) void {
    const style = c.gtk_widget_get_style_context(window);
    c.gtk_style_context_add_class(style, "gossamer-resize-handles");
    const provider = c.gtk_css_provider_new();
    const css = std.fmt.comptimePrint(
        "window.gossamer-resize-handles decoration {{ border: {d}px solid alpha(@theme_fg_color, 0.28); }}",
        .{resize_border_width},
    );
    _ = c.gtk_css_provider_load_from_data(provider, css, -1, null);
    c.gtk_style_context_add_provider(style, @ptrCast(provider), c.GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
    c.g_object_unref(provider);

    _ = c.g_signal_connect_data(window, "draw", @ptrCast(&drawResizeHandles), null, null, c.G_CONNECT_AFTER);
}

fn drawResizeHandles(window: *c.GtkWidget, cr: *c.cairo_t, _: ?*anyopaque) callconv(.c) c_int {
    const gtk_window: *c.GtkWindow = @ptrCast(window);
    const surface = c.gtk_widget_get_window(window);
    const state = c.gdk_window_get_state(surface);
    if (c.gtk_window_get_resizable(gtk_window) == 0 or c.gtk_window_get_decorated(gtk_window) == 0 or
        state & (c.GDK_WINDOW_STATE_MAXIMIZED | c.GDK_WINDOW_STATE_FULLSCREEN | c.GDK_WINDOW_STATE_TILED) != 0 or
        c.gtk_cairo_should_draw_window(cr, surface) == 0) return 0;

    const header = c.gtk_window_get_titlebar(gtk_window) orelse return 0;
    const content = c.gtk_bin_get_child(@ptrCast(window)) orelse return 0;
    var top: c_int = 0;
    var left: c_int = 0;
    var content_x: c_int = 0;
    var content_y: c_int = 0;
    if (c.gtk_widget_translate_coordinates(header, window, 0, 0, &left, &top) == 0 or
        c.gtk_widget_translate_coordinates(content, window, 0, 0, &content_x, &content_y) == 0) return 0;

    const right = content_x + c.gtk_widget_get_allocated_width(content);
    const bottom = content_y + c.gtk_widget_get_allocated_height(content);
    if (right - left < 54 or bottom - top < 54) return 0;

    const half_border = @as(f64, resize_border_width) / 2;
    const x0 = @as(f64, @floatFromInt(left)) - half_border;
    const x1 = @as(f64, @floatFromInt(right)) + half_border;
    const y0 = @as(f64, @floatFromInt(top)) - half_border;
    const y1 = @as(f64, @floatFromInt(bottom)) + half_border;
    const mid_x = (x0 + x1) / 2;
    const mid_y = (y0 + y1) / 2;

    const style = c.gtk_widget_get_style_context(window);
    var ink: c.GdkRGBA = undefined;
    c.gtk_style_context_get_color(style, c.gtk_style_context_get_state(style), &ink);
    c.cairo_save(cr);
    c.cairo_set_source_rgba(cr, ink.red, ink.green, ink.blue, 0.85);
    c.cairo_set_line_width(cr, 2);
    c.cairo_set_line_cap(cr, c.CAIRO_LINE_CAP_ROUND);
    for ([_]f64{ y0, y1 }) |y| {
        c.cairo_move_to(cr, mid_x - 9, y);
        c.cairo_line_to(cr, mid_x + 9, y);
        c.cairo_move_to(cr, x0 + 7, y);
        c.cairo_line_to(cr, x0 + 16, y);
        c.cairo_move_to(cr, x1 - 16, y);
        c.cairo_line_to(cr, x1 - 7, y);
    }
    for ([_]f64{ x0, x1 }) |x| {
        c.cairo_move_to(cr, x, mid_y - 9);
        c.cairo_line_to(cr, x, mid_y + 9);
        c.cairo_move_to(cr, x, y0 + 7);
        c.cairo_line_to(cr, x, y0 + 16);
        c.cairo_move_to(cr, x, y1 - 16);
        c.cairo_line_to(cr, x, y1 - 7);
    }
    c.cairo_stroke(cr);
    c.cairo_restore(cr);
    return 0;
}

/// Load HTML content into the webview.
pub fn loadHTML(state: *WebviewState, html: [*:0]const u8) PlatformError!void {
    c.webkit_web_view_load_html(
        @ptrCast(state.webview),
        html,
        null, // base URI
    );
}

/// Navigate to a URL.
pub fn navigate(state: *WebviewState, url: [*:0]const u8) PlatformError!void {
    c.webkit_web_view_load_uri(
        @ptrCast(state.webview),
        url,
    );
}

const js_results = @import("eval_gtk.zig");

pub fn evalJson(state: *WebviewState, js: [*:0]const u8, callback: shell.EvalJsonFn, context: ?*anyopaque) shell.Result {
    return js_results.evaluate(@ptrCast(state.webview), js, null, callback, context);
}

pub fn mediaPreferences(state: *WebviewState) ?u8 {
    return js_results.preferences(@ptrCast(state.webview));
}

/// Evaluate JavaScript in the webview context.
pub fn eval(state: *WebviewState, js: [*:0]const u8) PlatformError!void {
    c.webkit_web_view_run_javascript(
        @ptrCast(state.webview),
        js,
        null, // cancellable
        null, // callback
        null, // user_data
    );
}

/// Set the window title.
pub fn setTitle(state: *WebviewState, title: [*:0]const u8) PlatformError!void {
    state.shutter.setTitle(state.window, title);
}

/// Resize the window.
pub fn resize(state: *WebviewState, width: u32, height: u32) PlatformError!void {
    if (width == 0 or height == 0 or width > std.math.maxInt(c_int) or height > std.math.maxInt(c_int)) return PlatformError.OperationFailed;
    if (state.frame) |frame| {
        const allowed = frame.constrain(.{ .w = @intCast(width), .h = @intCast(height) });
        if (allowed.w != width or allowed.h != height) return PlatformError.OperationFailed;
        frame.beginGeometry();
    }
    c.gtk_window_resize(
        @ptrCast(state.window),
        @intCast(width),
        @intCast(height),
    );
}

/// Show the webview window.
pub fn show(state: *WebviewState) PlatformError!void {
    if (state.frame) |f| if (f.isMerged()) separateFrame(state);
    c.gtk_widget_show_all(state.window);
}

/// Hide the webview window.
pub fn hide(state: *WebviewState) PlatformError!void {
    separateFrame(state);
    c.gtk_widget_hide(state.window);
}

/// Minimize the webview window.
pub fn minimize(state: *WebviewState) PlatformError!void {
    separateFrame(state);
    c.gtk_window_iconify(@ptrCast(state.window));
}

/// Maximize the webview window.
pub fn maximize(state: *WebviewState) PlatformError!void {
    separateFrame(state);
    c.gtk_window_maximize(@ptrCast(state.window));
}

/// Restore the webview window from minimized or maximized state.
pub fn restore(state: *WebviewState) PlatformError!void {
    separateFrame(state);
    c.gtk_window_deiconify(@ptrCast(state.window));
    c.gtk_window_unmaximize(@ptrCast(state.window));
    c.gtk_widget_show_all(state.window);
}

/// Raise the window to the front of the z-order.
pub fn raise(state: *WebviewState) PlatformError!void {
    const gdk_win = c.gtk_widget_get_window(state.window);
    if (gdk_win != null) {
        c.gdk_window_raise(gdk_win);
    }
    // Also present to ensure focus
    c.gtk_window_present(@ptrCast(state.window));
}

/// Lower the window to the back of the z-order.
pub fn lower(state: *WebviewState) PlatformError!void {
    const gdk_win = c.gtk_widget_get_window(state.window);
    if (gdk_win != null) {
        c.gdk_window_lower(gdk_win);
    }
}

/// Move the window to absolute screen coordinates.
pub fn moveTo(state: *WebviewState, x: i32, y: i32) PlatformError!void {
    if (state.frame) |f| f.beginGeometry();
    c.gtk_window_move(@ptrCast(state.window), x, y);
}

/// Request that the GTK window close.
pub fn requestClose(state: *WebviewState) PlatformError!void {
    if (state.gtk_initialized) {
        separateFrame(state);
        c.gtk_widget_destroy(state.window);
        state.gtk_initialized = false;
    }
}

pub fn requestFrameClose(state: *WebviewState) bool {
    const frame = state.frame orelse return false;
    if (frame.independent) return false;
    frame.requestClose();
    return true;
}

pub fn guardChanged(state: *WebviewState) void {
    if (state.frame) |f| f.changed();
}
pub const runIndependent = @import("frame_pair_gtk.zig").runIndependent;

pub const frame_pair = @import("frame_pair_gtk.zig");

pub fn separateFrame(state: *WebviewState) void {
    if (state.frame) |f| f.releaseJoint();
}

fn contentRoot(state: *WebviewState) *c.GtkWidget {
    return state.shutter.surface;
}

/// Run the GTK main event loop. Blocks until the window is closed.
pub fn run(_: *WebviewState) void {
    c.gtk_main();
}

/// Query the screen/monitor dimensions for the window's current display.
/// Returns [width, height]. Falls back to 1920x1080 if detection fails.
pub fn getScreenSize(state: *WebviewState) [2]u32 {
    const gdk_win = c.gtk_widget_get_window(state.window);
    if (gdk_win != null) {
        const display = c.gdk_window_get_display(gdk_win);
        if (display != null) {
            const monitor = c.gdk_display_get_monitor_at_window(display, gdk_win);
            if (monitor != null) {
                var geom: c.GdkRectangle = undefined;
                c.gdk_monitor_get_workarea(monitor, &geom);
                if (geom.width > 0 and geom.height > 0) {
                    return .{ @intCast(geom.width), @intCast(geom.height) };
                }
            }
        }
    }
    return .{ 1920, 1080 };
}

/// Dock a groove service panel on the right side of the window.
/// Creates a GtkPaned (horizontal split) on first call, reparenting the
/// webview into the left pane and creating a new WebKitGTK webview in
/// the right pane that loads the groove service's UI URL.
///
/// side: 0=right, 1=left (right is default)
pub fn dock(state: *WebviewState, url: [*:0]const u8, dock_width: u32) PlatformError!void {
    if (state.dock_webview != null) {
        // Already docked — just navigate the dock webview to the new URL
        const dock_wk: *c.WebKitWebView = @ptrCast(state.dock_webview.?);
        c.webkit_web_view_load_uri(dock_wk, url);
        return;
    }

    // Create the dock webview
    const dock_wv = c.webkit_web_view_new() orelse return PlatformError.WebviewCreateFailed;

    state.shutter.dock_was_muted = 0;
    if (state.shutter.state != 0) c.webkit_web_view_set_is_muted(@ptrCast(dock_wv), 1);

    if (state.paned == null) {
        // First dock: reparent the main webview into a GtkPaned.
        _ = c.g_object_ref(state.webview);
        defer c.g_object_unref(state.webview);
        // 1. Remove webview from window
        c.gtk_container_remove(@ptrCast(contentRoot(state)), state.webview);
        // 2. Create horizontal paned
        const paned = c.gtk_paned_new(c.GTK_ORIENTATION_HORIZONTAL) orelse return PlatformError.OperationFailed;
        // 3. Add main webview to left pane
        c.gtk_paned_pack1(@ptrCast(paned), state.webview, 1, 0);
        // 4. Add dock webview to right pane
        c.gtk_paned_pack2(@ptrCast(paned), dock_wv, 0, 0);
        // 5. Set the divider position (main webview gets most of the space)
        const alloc_w = blk: {
            var alloc: c.GtkAllocation = undefined;
            c.gtk_widget_get_allocation(state.window, &alloc);
            break :blk if (alloc.width > 0) @as(c_int, alloc.width) else 800;
        };
        const pos: c_int = alloc_w - @as(c_int, @intCast(@min(dock_width, @as(u32, @intCast(alloc_w)))));
        c.gtk_paned_set_position(@ptrCast(paned), pos);
        // 6. Add paned to window
        c.gtk_container_add(@ptrCast(contentRoot(state)), paned);
        c.gtk_widget_show_all(paned);
        state.paned = paned;
    } else {
        // Paned already exists (from a previous dock) — just add the new dock webview
        c.gtk_paned_pack2(@ptrCast(state.paned.?), dock_wv, 0, 0);
        c.gtk_widget_show_all(dock_wv);
    }

    // Load the groove service URL into the dock panel
    const dock_wk: *c.WebKitWebView = @ptrCast(dock_wv);
    c.webkit_web_view_load_uri(dock_wk, url);
    state.dock_webview = dock_wv;
}

/// Remove the docked groove panel, restoring the webview to full width.
pub fn undock(state: *WebviewState) void {
    if (state.dock_webview) |dock_wv| {
        c.gtk_widget_destroy(dock_wv);
        state.dock_webview = null;
    }

    if (state.paned) |paned| {
        _ = c.g_object_ref(state.webview);
        defer c.g_object_unref(state.webview);
        // Reparent the main webview back to the window directly
        c.gtk_container_remove(@ptrCast(paned), state.webview);
        c.gtk_container_remove(@ptrCast(contentRoot(state)), paned);
        c.gtk_container_add(@ptrCast(contentRoot(state)), state.webview);
        c.gtk_widget_show_all(state.webview);
        state.paned = null;
    }
}

/// Register a JavaScript snippet as a persistent user script.
/// Unlike eval(), this survives page navigation and load_html() calls.
/// The script is injected at document-end on every page load.
pub fn addUserScript(state: *WebviewState, js: [*:0]const u8) PlatformError!void {
    const webview_wk: *c.WebKitWebView = @ptrCast(state.webview);
    const manager = c.webkit_web_view_get_user_content_manager(webview_wk);
    if (manager == null) return PlatformError.OperationFailed;

    const script = c.webkit_user_script_new(
        js,
        c.WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES,
        c.WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_END,
        null, // allow_list (all URIs)
        null, // block_list (none)
    ) orelse return PlatformError.OperationFailed;

    c.webkit_user_content_manager_add_script(manager, script);
    c.webkit_user_script_unref(script);
}

/// Destroy the webview and its window.
pub fn destroy(state: *WebviewState) void {
    if (state.gtk_initialized) {
        separateFrame(state);
        c.gtk_widget_destroy(state.window);
        state.gtk_initialized = false;
    }
}

const shell = @import("main.zig");
const frame_modes = [_]shell.TransmuteMode{ .cli, .tui, .gui, .panll_attach };

fn drawTransmuteIcon(area: *c.GtkWidget, cr: *c.cairo_t, _: ?*anyopaque) callconv(.c) c_int {
    const style = c.gtk_widget_get_style_context(area);
    var ink: c.GdkRGBA = undefined;
    c.gtk_style_context_get_color(style, c.gtk_widget_get_state_flags(area), &ink);
    c.gdk_cairo_set_source_rgba(cr, &ink);
    const x: f64 = @floatFromInt(c.gtk_widget_get_allocated_width(area) - 16);
    const y: f64 = @floatFromInt(c.gtk_widget_get_allocated_height(area) - 16);
    c.cairo_translate(cr, x / 2, y / 2);
    c.cairo_set_line_width(cr, 1.5);
    c.cairo_set_line_cap(cr, c.CAIRO_LINE_CAP_SQUARE);
    c.cairo_move_to(cr, 6, 2.5);
    c.cairo_line_to(cr, 2.5, 2.5);
    c.cairo_line_to(cr, 2.5, 13.5);
    c.cairo_line_to(cr, 6, 13.5);
    c.cairo_move_to(cr, 9.5, 2.5);
    c.cairo_curve_to(cr, 14.5, 5, 14.5, 11, 9.5, 13.5);
    c.cairo_stroke(cr);
    return 0;
}

fn refreshTransmuteChoices(_: *c.GtkWidget, handle: *GossamerHandle) callconv(.c) void {
    const current = std.meta.intToEnum(shell.TransmuteMode, shell.gossamer_transmute_get(@intFromPtr(handle))) catch null;
    c.gtk_widget_hide(handle.webview.transmute_feedback.?);
    for (handle.webview.transmute_choices.?, frame_modes) |choice, mode| {
        c.gtk_widget_set_sensitive(choice, @intFromBool(current != null));
        c.g_object_set(choice, "active", @as(c_int, @intFromBool(current == mode)), @as(?[*:0]const u8, null));
    }
}

// The chooser selects destinations. The ABI still enforces each individual edge.
fn selectFrameMode(handle: *GossamerHandle, target: shell.TransmuteMode) bool {
    const id = @intFromPtr(handle);
    var current = std.meta.intToEnum(shell.TransmuteMode, shell.gossamer_transmute_get(id)) catch return false;
    const previous = current;
    if (current == target) return true;
    if (current == .panll_attach) {
        if (shell.gossamer_transmute(id, @intFromEnum(shell.TransmuteMode.panll_detach)) != .ok) return false;
        current = .panll_detach;
    }
    if (!shell.validTransition(current, target)) {
        if (shell.gossamer_transmute(id, @intFromEnum(shell.TransmuteMode.gui)) != .ok) return false;
    }
    if (shell.gossamer_transmute(id, @intFromEnum(target)) == .ok) return true;
    if (previous == .cli or previous == .tui) _ = shell.gossamer_transmute(id, @intFromEnum(previous));
    return false;
}

fn chooseTransmuteMode(button: *c.GtkWidget, handle: *GossamerHandle) callconv(.c) void {
    for (handle.webview.transmute_choices.?, frame_modes) |choice, mode| {
        if (button != choice) continue;
        const popover = c.gtk_widget_get_ancestor(button, c.gtk_popover_get_type());
        if (selectFrameMode(handle, mode)) {
            c.gtk_popover_popdown(@ptrCast(popover));
            c.gtk_widget_grab_focus(handle.webview.webview);
        } else {
            refreshTransmuteChoices(popover.?, handle);
            const feedback = handle.webview.transmute_feedback.?;
            c.gtk_label_set_text(@ptrCast(feedback), if (mode == .panll_attach)
                "PanLL did not confirm attachment. Check the local PanLL host on port 8000."
            else
                "Unable to switch this window.");
            c.gtk_widget_show(feedback);
        }
        return;
    }
}

fn addTransmuteControl(header: *c.GtkWidget, handle: *GossamerHandle) void {
    const button = c.gtk_menu_button_new();
    const icon = c.gtk_drawing_area_new();
    c.gtk_widget_set_size_request(icon, 16, 16);
    _ = c.g_signal_connect_data(icon, "draw", @ptrCast(&drawTransmuteIcon), null, null, 0);
    c.gtk_button_set_image(@ptrCast(button), icon);
    c.gtk_button_set_always_show_image(@ptrCast(button), 1);
    c.gtk_widget_set_tooltip_text(button, "Transmute — change window form");
    c.atk_object_set_name(c.gtk_widget_get_accessible(button), "Transmute");

    const popover = c.gtk_popover_new(button);
    const box = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0);
    var choices: [frame_modes.len]*c.GtkWidget = undefined;
    for (&choices, [_][*:0]const u8{ "Command line (CLI)", "Text (TUI)", "Graphical (GUI)", "PanLL" }) |*choice, label| {
        choice.* = c.gtk_model_button_new().?;
        c.g_object_set(choice.*, "text", label, "role", @as(c_int, c.GTK_BUTTON_ROLE_RADIO), @as(?[*:0]const u8, null));
        _ = c.g_signal_connect_data(choice.*, "clicked", @ptrCast(&chooseTransmuteMode), handle, null, 0);
        c.gtk_container_add(@ptrCast(box), choice.*);
    }
    const feedback = c.gtk_label_new(null);
    c.gtk_label_set_line_wrap(@ptrCast(feedback), 1);
    c.gtk_label_set_max_width_chars(@ptrCast(feedback), 32);
    c.gtk_widget_set_no_show_all(feedback, 1);
    c.gtk_container_add(@ptrCast(box), feedback);
    handle.webview.transmute_button = button;
    handle.webview.transmute_feedback = feedback;
    handle.webview.transmute_choices = choices;
    c.gtk_container_add(@ptrCast(popover), box);
    c.gtk_widget_show_all(box);
    _ = c.g_signal_connect_data(popover, "show", @ptrCast(&refreshTransmuteChoices), handle, null, 0);
    c.gtk_menu_button_set_popover(@ptrCast(button), popover);
    c.gtk_header_bar_pack_end(@ptrCast(header), button);
    c.gtk_widget_show_all(button);
}

fn exitReadOnly(_: *c.GtkWidget, handle: *GossamerHandle) callconv(.c) void {
    if (handle.guard == .read_only) _ = shell.gossamer_guard_set(@intFromPtr(handle), 0);
}

fn onGuardShortcut(_: ?*c.GtkAccelGroup, _: ?*c.GObject, _: c_uint, _: c.GdkModifierType, handle: *GossamerHandle) callconv(.c) c_int {
    if (handle.guard != .read_only) return 0;
    exitReadOnly(handle.webview.window, handle);
    return 1;
}

pub fn setReadOnly(state: *WebviewState, enabled: bool) void {
    if (!state.gtk_initialized) return;
    if (c.gtk_bin_get_child(@ptrCast(contentRoot(state)))) |content|
        c.gtk_widget_set_sensitive(content, @intFromBool(!enabled));
    if (state.exit_read_only) |button| {
        c.gtk_widget_set_visible(button, @intFromBool(enabled));
        if (enabled) c.gtk_widget_grab_focus(button);
    }
}

pub fn attachLifecycle(handle: *GossamerHandle) void {
    if (handle.webview.header) |header| {
        addTransmuteControl(header, handle);
        const button = c.gtk_button_new_with_label("Exit read-only");
        c.gtk_widget_set_tooltip_text(button, "Return to Free mode (Ctrl+Shift+U)");
        c.gtk_widget_set_no_show_all(button, 1);
        c.gtk_header_bar_pack_start(@ptrCast(header), button);
        handle.webview.exit_read_only = button;
        _ = c.g_signal_connect_data(button, "clicked", @ptrCast(&exitReadOnly), handle, null, 0);
    }
    const shortcuts = c.gtk_accel_group_new();
    c.gtk_window_add_accel_group(@ptrCast(handle.webview.window), shortcuts);
    const release = c.g_cclosure_new(@ptrCast(&onGuardShortcut), handle, null);
    c.gtk_accel_group_connect(shortcuts, c.GDK_KEY_u, c.GDK_CONTROL_MASK | c.GDK_SHIFT_MASK, 0, release);
    @import("shutter_gtk.zig").attach(handle, shortcuts.?);
    c.g_object_unref(shortcuts);
    if (handle.visible) c.gtk_widget_show_all(handle.webview.window);
    _ = c.g_signal_connect_data(handle.webview.window, "destroy", @ptrCast(&onWindowDestroy), handle, null, 0);
}

extern fn gossamer_retire_pane_accessibles(window: *c.GtkWidget) void;

fn onWindowDestroy(window: *c.GtkWidget, user_data: ?*anyopaque) callconv(.c) void {
    gossamer_retire_pane_accessibles(window);
    // Native window-manager close already destroyed the GTK widget. Record
    // that fact before cleanup(), avoiding a second destroy of freed storage.
    if (user_data) |ptr| {
        const handle: *GossamerHandle = @ptrCast(@alignCast(ptr));
        handle.webview.shutter.deinit();
        handle.webview.gtk_initialized = false;
        handle.closed = true;
        handle.visible = false;
        if (handle.voice_host) |host| host.requestStop();
    }
    if (c.gtk_main_level() > 0) {
        c.gtk_main_quit();
    }
}

/// "delete-event" signal handler — intercepts the window manager X button.
///
/// When the guard mode is `locked` or `read_only`, this returns TRUE (1)
/// which tells GTK to suppress the close entirely. The window stays open.
///
/// When guard mode is `free`, returns FALSE (0) to allow normal close.
///
/// Also emits a JS event so the frontend can show visual feedback
/// (e.g. flash the guard indicator, play a sound, show a toast).
fn onDeleteEvent(_: ?*c.GtkWidget, _: ?*anyopaque, user_data: ?*anyopaque) callconv(.c) c_int {
    const handle: *GossamerHandle = @ptrCast(@alignCast(user_data orelse return 0));

    if (handle.guard == .free) {
        // The guest close interceptor retires its channel and separates
        // the views before destroying the toplevel.
        if (handle.webview.frame) |f| if (f.independent) f.releaseJoint();
        return 0; // Allow close
    }

    // Guard is active — block the close and notify JS
    const main = @import("main.zig");
    main.setError("Window close blocked by guard (mode: locked or read_only)");

    const notify_js = switch (handle.guard) {
        .locked =>
        \\(function(){
        \\  window.__gossamer_emit&&window.__gossamer_emit('guard_blocked',{action:'close',mode:'locked'});
        \\  var el=document.getElementById('guard-indicator');
        \\  if(el){el.style.animation='none';el.offsetHeight;el.style.animation='flash 0.3s ease 3';}
        \\})();
        ,
        .read_only =>
        \\(function(){
        \\  window.__gossamer_emit&&window.__gossamer_emit('guard_blocked',{action:'close',mode:'read_only'});
        \\  var el=document.getElementById('guard-indicator');
        \\  if(el){el.style.animation='none';el.offsetHeight;el.style.animation='flash 0.3s ease 3';}
        \\})();
        ,
        .free => unreachable,
    };

    const webview_wk: *c.WebKitWebView = @ptrCast(handle.webview.webview);
    c.webkit_web_view_run_javascript(webview_wk, notify_js, null, null, null);

    return 1; // Block close
}

//==============================================================================
// IPC Message Handler — Async-Capable Dispatch
//==============================================================================

/// Opaque reference to GossamerHandle from main.zig.
/// We store this as userdata in the signal handler.
const GossamerHandle = @import("main.zig").GossamerHandle;
const BindingEntry = @import("main.zig").BindingEntry;
const async_ipc = @import("main.zig").async_ipc;
const ipc = @import("ipc.zig");

/// Register the WebKitGTK script message handler for IPC dispatch.
///
/// Sets up a `gossamer_ipc` message handler on the WebKitUserContentManager.
/// When JavaScript calls `window.webkit.messageHandlers.gossamer_ipc.postMessage(msg)`,
/// the handler parses the JSON `{id, name, payload}`, looks up the command name
/// in the parent handle's bindings map, and either:
///   - (sync)  invokes the callback inline and sends the response immediately
///   - (async) spawns a worker thread, invokes the callback off the GTK thread,
///             then posts the response back via g_idle_add for JS evaluation
pub fn registerIPCHandler(state: *WebviewState, handle: *GossamerHandle) PlatformError!void {
    // Get the user content manager from the webview
    const webview_wk: *c.WebKitWebView = @ptrCast(state.webview);
    const manager = c.webkit_web_view_get_user_content_manager(webview_wk);
    if (manager == null) {
        return PlatformError.OperationFailed;
    }

    // Register the script message handler name
    _ = c.webkit_user_content_manager_register_script_message_handler(
        manager,
        "gossamer_ipc",
    );

    // Connect the signal, passing the GossamerHandle as userdata
    _ = c.g_signal_connect_data(
        manager,
        "script-message-received::gossamer_ipc",
        @ptrCast(&onIPCMessage),
        handle,
        null,
        0,
    );

    // Install the delete-event guard handler on the GTK window.
    // This intercepts the window manager's X button click. When the guard
    // mode is locked or read_only, the handler returns TRUE to block close.
    // The GossamerHandle pointer is passed as userdata.
    _ = c.g_signal_connect_data(
        state.window,
        "delete-event",
        @ptrCast(&onDeleteEvent),
        handle,
        null,
        0,
    );
}

/// Context passed to a worker thread for async IPC dispatch.
/// Heap-allocated, owned by the worker thread. Freed after the
/// g_idle_add callback delivers the response to the GTK main thread.
const AsyncIPCContext = struct {
    /// Owning allocator (for self-cleanup)
    allocator: std.mem.Allocator,
    /// Initialized in place before spawn. Only the GTK thread delivers replies.
    reply_view: c.GWeakRef = undefined,
    /// Call ID from JavaScript (heap-duped, owned)
    id: []u8,
    /// Null-terminated payload string (heap-duped, owned)
    payload_z: [:0]u8,
    /// The callback to invoke
    callback: @import("main.zig").BindingCallback,
    /// User data to pass to the callback
    user_data: ?*anyopaque,
    channel: ?*@import("main.zig").ChannelHandle,
    /// Inflight slot index for cleanup after completion
    inflight_slot: usize,
    /// Heap-copied response from the callback (allocated by worker, freed by idle callback)
    response: ?[]u8 = null,
    /// Error message if something went wrong (set by worker)
    err_msg: ?[]const u8 = null,
};

/// IPC message signal handler.
///
/// Called by WebKitGTK when JavaScript posts a message via
/// `window.webkit.messageHandlers.gossamer_ipc.postMessage(msg)`.
///
/// The message is a JSON string: `{"id":"abc","name":"load_level","payload":"{...}"}`
/// We parse it, dispatch to the bound callback (sync or async), and send
/// the response back.
fn onIPCMessage(
    _: ?*anyopaque, // WebKitUserContentManager (unused)
    result: ?*c.WebKitJavascriptResult,
    user_data: ?*anyopaque,
) callconv(.c) void {
    const handle: *GossamerHandle = @ptrCast(@alignCast(user_data orelse return));
    const js_result = result orelse return;
    var reply_view: c.GWeakRef = undefined;
    c.g_weak_ref_init(&reply_view, handle.webview.webview);
    defer c.g_weak_ref_clear(&reply_view);

    // Extract the message string from the JavaScript result
    const js_value = c.webkit_javascript_result_get_js_value(js_result);
    if (js_value == null) return;

    const msg_raw = c.jsc_value_to_string(js_value);
    if (msg_raw == null) return;
    defer c.g_free(msg_raw);

    const msg: [*:0]const u8 = msg_raw;
    const msg_slice = std.mem.span(msg);

    const allocator = std.heap.c_allocator;

    //## Parse the outer IPC envelope with a real JSON parser.
    // The payload field is itself a JSON string (the bridge double-encodes it);
    // std.json unescapes it, yielding the genuine inner JSON for the handler,
    // and reads the numeric `binary` flag.
    var parsed = ipc.parseEnvelope(allocator, msg_slice) catch {
        // No id is reliably recoverable from a malformed envelope; drop it.
        return;
    };
    defer parsed.deinit();

    const id = parsed.value.id;
    const name = parsed.value.name;
    if (name.len == 0) {
        sendIPCError(&reply_view, id, "Missing 'name' field in IPC message");
        return;
    }
    const payload_raw = parsed.value.payload;
    const is_binary = parsed.value.binary != 0;

    // If binary flag is set, payload is base64-encoded.
    // Decode it before passing to the handler.
    var decoded_buf: ?[]u8 = null;
    defer if (decoded_buf) |buf| allocator.free(buf);

    const payload = blk: {
        if (is_binary and payload_raw.len > 0) {
            const decoded = std.base64.standard.Decoder.calcSizeForSlice(payload_raw) catch {
                sendIPCError(&reply_view, id, "Invalid base64 in binary IPC payload");
                return;
            };
            const buf = allocator.alloc(u8, decoded) catch {
                sendIPCError(&reply_view, id, "Out of memory decoding binary payload");
                return;
            };
            std.base64.standard.Decoder.decode(buf, payload_raw) catch {
                allocator.free(buf);
                sendIPCError(&reply_view, id, "Base64 decode error in binary payload");
                return;
            };
            decoded_buf = buf;
            break :blk buf;
        }
        break :blk payload_raw;
    };

    // Look up the binding by name
    const entry: BindingEntry = handle.bindings.get(name) orelse {
        sendIPCError(&reply_view, id, "No handler bound for command");
        return;
    };

    if (!entry.beginCall()) {
        sendIPCError(&reply_view, id, entry.unavailableMessage());
        return;
    }
    var worker_owns_call = false;
    defer if (!worker_owns_call) entry.endCall();

    // ─── Async dispatch path ───
    // If the binding is marked async, spawn a worker thread so the
    // GTK event loop is not blocked by I/O-heavy callbacks.
    if (entry.run_async) {
        // Try to acquire an inflight slot (bounded at MAX_INFLIGHT_ASYNC)
        const slot = async_ipc.acquireSlot() orelse {
            sendIPCError(&reply_view, id, "Too many inflight async IPC calls (max 256)");
            return;
        };

        // Heap-allocate context for the worker thread
        const ctx = allocator.create(AsyncIPCContext) catch {
            async_ipc.releaseSlot(slot);
            sendIPCError(&reply_view, id, "Out of memory allocating async context");
            return;
        };

        // Duplicate id and payload — the original slices reference GLib memory
        // that will be freed when this signal handler returns.
        const id_duped = allocator.dupe(u8, id) catch {
            allocator.destroy(ctx);
            async_ipc.releaseSlot(slot);
            sendIPCError(&reply_view, id, "Out of memory");
            return;
        };
        const payload_duped = allocator.dupeZ(u8, payload) catch {
            allocator.free(id_duped);
            allocator.destroy(ctx);
            async_ipc.releaseSlot(slot);
            sendIPCError(&reply_view, id, "Out of memory");
            return;
        };

        ctx.* = .{
            .allocator = allocator,
            .id = id_duped,
            .payload_z = payload_duped,
            .callback = entry.callback,
            .user_data = entry.user_data,
            .inflight_slot = slot,
            .channel = entry.channel,
        };

        c.g_weak_ref_init(&ctx.reply_view, handle.webview.webview);

        // Spawn worker thread — the callback runs off the GTK main thread.
        // detach() so the OS reclaims the thread stack when the worker exits;
        // we never join (response arrives via g_idle_add instead).
        const t = std.Thread.spawn(.{}, asyncWorkerFn, .{ctx}) catch {
            c.g_weak_ref_clear(&ctx.reply_view);
            allocator.free(payload_duped);
            allocator.free(id_duped);
            allocator.destroy(ctx);
            async_ipc.releaseSlot(slot);
            sendIPCError(&reply_view, id, "Failed to spawn worker thread");
            return;
        };
        worker_owns_call = true;
        t.detach();

        // The worker thread owns ctx from here. Response will arrive via
        // g_idle_add when the callback completes.
        return;
    }

    // ─── Synchronous dispatch path (original behaviour) ───
    // Fast commands run inline on the GTK main thread.
    const payload_z = allocator.dupeZ(u8, payload) catch {
        sendIPCError(&reply_view, id, "Out of memory");
        return;
    };
    defer allocator.free(payload_z);

    // Invoke the callback with user data.
    // Guard against null returns: std.mem.span on a null sentinel pointer is UB.
    const response_ptr = entry.callback(payload_z, entry.user_data);
    if (@intFromPtr(response_ptr) == 0) {
        sendIPCError(&reply_view, id, "Sync callback returned null");
        return;
    }
    const response = std.mem.span(response_ptr);

    // Send the response back to JavaScript
    sendIPCResponse(&reply_view, id, response);
}

/// Worker function that runs on a spawned thread for async IPC dispatch.
/// Invokes the registered callback, then schedules response delivery
/// on the GTK main thread via g_idle_add. Copies the borrowed callback response
/// before the worker exits. Null responses and copy-allocation failures are
/// reported by the idle callback as JavaScript errors.
fn asyncWorkerFn(ctx: *AsyncIPCContext) void {
    // Cleanup does not depend on the UI loop delivering the response.
    const channel = ctx.channel;
    defer if (channel) |ch| ch.endCall();
    // Invoke the callback — this can block (I/O, HTTP, DB queries, etc.)
    // without affecting the GTK event loop.
    const response_ptr = ctx.callback(ctx.payload_z, ctx.user_data);

    // Guard against null returns from C callbacks.
    // std.mem.span on a null sentinel pointer is UB; leave ctx.response as
    // null and let asyncIdleCallback send the error instead.
    // Copy the response slice on the worker thread before returning so
    // thread-local callback buffers (e.g. shellExecHandler / Rust trampoline)
    // remain valid until asyncIdleCallback runs on the GTK main thread.
    if (@intFromPtr(response_ptr) != 0) {
        ctx.response = ctx.allocator.dupe(u8, std.mem.span(response_ptr)) catch blk: {
            ctx.err_msg = "Out of memory copying async response";
            break :blk null;
        };
    }

    // Schedule response delivery on the GTK main thread.
    // g_idle_add is thread-safe and will call asyncIdleCallback
    // during the next idle iteration of the GLib main loop.
    _ = c.g_idle_add(&asyncIdleCallback, ctx);
}

/// GLib idle callback — runs on the GTK main thread.
/// Delivers the async IPC response to JavaScript and cleans up.
///
/// Returns G_SOURCE_REMOVE (0) so GLib removes the idle source after
/// a single invocation.
fn asyncIdleCallback(user_data: ?*anyopaque) callconv(.c) c_int {
    const ctx: *AsyncIPCContext = @ptrCast(@alignCast(user_data orelse return 0));
    const allocator = ctx.allocator;

    // A disposed webview drops the reply. The inflight slot and buffers
    // are released in either case.
    if (ctx.err_msg) |err_msg| {
        sendIPCError(&ctx.reply_view, ctx.id, err_msg);
    } else if (ctx.response) |response| {
        sendIPCResponse(&ctx.reply_view, ctx.id, response);
    } else {
        sendIPCError(&ctx.reply_view, ctx.id, "Async callback returned null");
    }

    c.g_weak_ref_clear(&ctx.reply_view);
    async_ipc.releaseSlot(ctx.inflight_slot);

    // Clean up heap-allocated context
    if (ctx.response) |resp| allocator.free(resp);
    allocator.free(ctx.payload_z);
    allocator.free(ctx.id);
    allocator.destroy(ctx);

    // G_SOURCE_REMOVE — do not call again
    return 0;
}

/// Both inline handlers and queued workers can outlive the destination widget.
/// Acquire a strong reference only for evaluation on the GTK thread.
fn evalIPCReply(view: *c.GWeakRef, js: [*:0]const u8) bool {
    const object = c.g_weak_ref_get(view) orelse return false;
    defer c.g_object_unref(object);
    // Both registrations initialize the weak reference with the originating WebKitWebView.
    c.webkit_web_view_run_javascript(@ptrCast(@alignCast(object)), js, null, null, null);
    return true;
}

/// Send a success response back to the JavaScript IPC bridge.
/// response must contain JSON text; the bridge parses it, resolves the callback
/// identified by id, and removes it. Allocation/evaluation errors are ignored.
fn sendIPCResponse(view: *c.GWeakRef, id: []const u8, response: []const u8) void {
    const allocator = std.heap.c_allocator;

    // Build JS: window.__gossamer_callbacks["id"].resolve(JSON.parse("response"));
    // We need to escape the response and id for embedding in a JS string
    const escaped_id = escapeForJS(allocator, id) catch return;
    defer allocator.free(escaped_id);
    const escaped = escapeForJS(allocator, response) catch return;
    defer allocator.free(escaped);

    const js = std.fmt.allocPrintSentinel(
        allocator,
        "if (window.__gossamer_callbacks[\"{s}\"]) {{ window.__gossamer_callbacks[\"{s}\"].resolve(JSON.parse(\"{s}\")); delete window.__gossamer_callbacks[\"{s}\"]; }}",
        .{ escaped_id, escaped_id, escaped, escaped_id },
        0,
    ) catch return;
    defer allocator.free(js);

    _ = evalIPCReply(view, js);
}

/// Send an error response back to the JavaScript IPC bridge.
/// Reject the callback identified by id with the supplied message and remove it.
/// Allocation/evaluation errors are ignored.
fn sendIPCError(view: *c.GWeakRef, id: []const u8, msg: []const u8) void {
    const allocator = std.heap.c_allocator;
    const escaped_id = escapeForJS(allocator, id) catch return;
    defer allocator.free(escaped_id);
    const escaped_msg = escapeForJS(allocator, msg) catch return;
    defer allocator.free(escaped_msg);
    const js = std.fmt.allocPrintSentinel(
        allocator,
        "if (window.__gossamer_callbacks[\"{s}\"]) {{ window.__gossamer_callbacks[\"{s}\"].reject(new Error(\"{s}\")); delete window.__gossamer_callbacks[\"{s}\"]; }}",
        .{ escaped_id, escaped_id, escaped_msg, escaped_id },
        0,
    ) catch return;
    defer allocator.free(js);

    _ = evalIPCReply(view, js);
}

/// Escape a string for embedding inside a JavaScript double-quoted string.
/// Handles all control characters (0x00-0x1F) via \uXXXX escapes to ensure
/// binary payloads don't corrupt the JS string.
fn escapeForJS(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    var result = std.ArrayListUnmanaged(u8){};
    errdefer result.deinit(allocator);

    for (input) |ch| {
        switch (ch) {
            '"' => try result.appendSlice(allocator, "\\\""),
            '\\' => try result.appendSlice(allocator, "\\\\"),
            '\n' => try result.appendSlice(allocator, "\\n"),
            '\r' => try result.appendSlice(allocator, "\\r"),
            '\t' => try result.appendSlice(allocator, "\\t"),
            0x00...0x08, 0x0B, 0x0C, 0x0E...0x1F => {
                // Escape other control characters as \u00XX
                var escape_buf: [6]u8 = undefined;
                _ = std.fmt.bufPrint(&escape_buf, "\\u{X:0>4}", .{ch}) catch unreachable;
                try result.appendSlice(allocator, &escape_buf);
            },
            else => try result.append(allocator, ch),
        }
    }

    return result.toOwnedSlice(allocator);
}

test "IPC replies expire when the originating GTK window is destroyed" {
    if (c.gtk_init_check(null, null) == 0) return error.SkipZigTest;
    var state = try create("Reply lifetime", 200, 200, 0, 0, 0, 0, true, true, false, false);
    defer destroy(&state);

    // Keep the widget allocation alive to distinguish disposal from finalization.
    const held = c.g_object_ref(state.webview);
    defer c.g_object_unref(held);
    var view: c.GWeakRef = undefined;
    c.g_weak_ref_init(&view, state.webview);
    defer c.g_weak_ref_clear(&view);

    try std.testing.expect(evalIPCReply(&view, "void 0"));
    try requestClose(&state);
    try std.testing.expect(!evalIPCReply(&view, "void 0"));
}
