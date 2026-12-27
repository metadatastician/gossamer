// SPDX-License-Identifier: MPL-2.0
// Copyright (c) Jonathan D.A. Jewell <j.d.a.jewell@open.ac.uk>
//
// Gossamer — Theme System Implementation
//
// Provides theme management (light/dark/custom) via CSS injection into webviews.
// Themes are applied by injecting CSS into the document head via JavaScript.
//
// Call theme application on the webview's UI thread, as for gossamer_eval.
//

const std = @import("std");
const main = @import("main.zig");

const Result = main.Result;

// ===========================================================================
// Theme Definitions
// ===========================================================================

/// Built-in theme CSS strings.
const ThemeCSS = struct {
    pub const light: [*:0]const u8 =
        \\:root {
        \\    --bg-primary: #ffffff;
        \\    --bg-secondary: #f5f5f5;
        \\    --bg-tertiary: #e8e8e8;
        \\    --text-primary: #1a1a2e;
        \\    --text-secondary: #4a4a6e;
        \\    --text-tertiary: #8a8aae;
        \\    --border: #d1d1e0;
        \\    --accent: #0066cc;
        \\    --accent-hover: #0052a3;
        \\    --success: #008000;
        \\    --warning: #cc8800;
        \\    --error: #cc0000;
        \\    --code-bg: #f0f0f0;
        \\    --code-border: #cccccc;
        \\}
        \\body {
        \\    background-color: var(--bg-primary);
        \\    color: var(--text-primary);
        \\}
    ;

    pub const dark: [*:0]const u8 =
        \\:root {
        \\    --bg-primary: #1a1a2e;
        \\    --bg-secondary: #16213e;
        \\    --bg-tertiary: #0f3460;
        \\    --text-primary: #e8e8e8;
        \\    --text-secondary: #b8b8c8;
        \\    --text-tertiary: #888898;
        \\    --border: #3a3a5e;
        \\    --accent: #4dabf7;
        \\    --accent-hover: #339af0;
        \\    --success: #50c878;
        \\    --warning: #ffa600;
        \\    --error: #ff6b81;
        \\    --code-bg: #0f3460;
        \\    --code-border: #3a3a5e;
        \\}
        \\body {
        \\    background-color: var(--bg-primary);
        \\    color: var(--text-primary);
        \\}
    ;

    pub const high_contrast: [*:0]const u8 =
        \\:root {
        \\    --bg-primary: #000000;
        \\    --bg-secondary: #000000;
        \\    --bg-tertiary: #000000;
        \\    --text-primary: #ffffff;
        \\    --text-secondary: #ffffff;
        \\    --text-tertiary: #cccccc;
        \\    --border: #ffffff;
        \\    --accent: #ffff00;
        \\    --accent-hover: #cccc00;
        \\    --success: #00ff00;
        \\    --warning: #ffcc00;
        \\    --error: #ff0000;
        \\    --code-bg: #000000;
        \\    --code-border: #ffffff;
        \\}
        \\body {
        \\    background-color: var(--bg-primary);
        \\    color: var(--text-primary);
        \\}
    ;
};

/// Predefined theme identifiers.
/// Explicitly c_int-tagged: this enum crosses the C ABI (gossamer_theme_apply
/// parameter), and a tagless enum is not permitted in an `export fn` signature.
pub const ThemeKind = enum(c_int) { light, dark, high_contrast, custom };

/// Map theme kind to CSS string.
fn themeCSS(kind: ThemeKind, custom_css: ?[*:0]const u8) [*:0]const u8 {
    return switch (kind) {
        .light => ThemeCSS.light,
        .dark => ThemeCSS.dark,
        .high_contrast => ThemeCSS.high_contrast,
        .custom => custom_css orelse ThemeCSS.light,
    };
}

// ===========================================================================
// Theme Application
// ===========================================================================

/// Apply a theme to a webview by injecting CSS into the document head.
/// Uses JavaScript to create a style element and append it to the head.
///
/// Parameters:
///   handle_ptr - The GossamerHandle pointer (as u64)
///   kind - The predefined theme kind
///   custom_css - Optional custom CSS string (used when kind == .custom)
///
/// Returns:
///   Result.ok on success, error code on failure
pub export fn gossamer_theme_apply(handle_ptr: u64, kind: ThemeKind, custom_css: ?[*:0]const u8) Result {
    if (main.ptrFromU64(handle_ptr) == null) {
        main.setError("Theme apply: null handle");
        return .null_pointer;
    }

    const css = std.mem.span(themeCSS(kind, custom_css));
    if (!std.unicode.utf8ValidateSlice(css)) {
        main.setError("Theme apply: CSS must be valid UTF-8");
        return .invalid_param;
    }

    // JSON encodes the complete stylesheet as a single JavaScript string.
    const allocator = std.heap.c_allocator;
    const js = std.fmt.allocPrintSentinel(allocator,
        \\(function() {{
        \\  const style = document.createElement('style');
        \\  style.id = 'gossamer-theme';
        \\  style.textContent = {f};
        \\  const old = document.getElementById(style.id);
        \\  if (old) old.remove();
        \\  document.head.appendChild(style);
        \\}})();
    , .{std.json.fmt(css, .{})}, 0) catch {
        main.setError("Theme apply: out of memory building stylesheet");
        return .out_of_memory;
    };
    defer allocator.free(js);
    return main.gossamer_eval(handle_ptr, js.ptr);
}

/// Set the theme to light mode.
pub export fn gossamer_theme_light(handle_ptr: u64) Result {
    return gossamer_theme_apply(handle_ptr, .light, null);
}

/// Set the theme to dark mode.
pub export fn gossamer_theme_dark(handle_ptr: u64) Result {
    return gossamer_theme_apply(handle_ptr, .dark, null);
}

/// Set the theme to high contrast mode.
pub export fn gossamer_theme_high_contrast(handle_ptr: u64) Result {
    return gossamer_theme_apply(handle_ptr, .high_contrast, null);
}

/// Set a custom theme via raw CSS string.
pub export fn gossamer_theme_custom(handle_ptr: u64, css: [*:0]const u8) Result {
    return gossamer_theme_apply(handle_ptr, .custom, css);
}

// ===========================================================================
// System Theme Detection (Platform-Specific)
// ===========================================================================

/// Detect the system's preferred color scheme.
/// Returns 1 for dark mode, 0 for light mode, -1 on error/unavailable.
pub export fn gossamer_theme_system_detect() c_int {
    // Platform detection
    const builtin = @import("builtin");

    return if (builtin.abi == .android or builtin.abi == .androideabi)
        -1 // Not available on Android
    else switch (builtin.os.tag) {
        .linux => detectLinuxTheme(),
        .macos => detectMacosTheme(),
        .windows => detectWindowsTheme(),
        else => -1,
    };
}

/// Linux theme detection (read the GTK prefer-dark-theme setting).
/// GtkSettings is a GObject, so the property is read with g_object_get —
/// not g_settings_get_value, which takes a GSettings (different type).
fn detectLinuxTheme() c_int {
    const c = @cImport({
        @cInclude("gtk/gtk.h");
    });

    if (c.gtk_init_check(null, null) != 0) {
        const settings = c.gtk_settings_get_default();
        if (settings != null) {
            var prefer_dark: c.gboolean = 0;
            c.g_object_get(settings, "gtk-application-prefer-dark-theme", &prefer_dark, @as(?*anyopaque, null));
            return if (prefer_dark != 0) 1 else 0;
        }
    }

    return -1;
}

/// macOS theme detection (read AppleInterfaceStyle).
/// Placeholder: needs a CFPreferences query; reported unavailable until then.
fn detectMacosTheme() c_int {
    return -1;
}

/// Windows theme detection (read AppsUseLightTheme from the registry).
/// Placeholder: needs registry access; reported unavailable until then.
fn detectWindowsTheme() c_int {
    return -1;
}
