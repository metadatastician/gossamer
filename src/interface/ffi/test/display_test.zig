// SPDX-License-Identifier: MPL-2.0
// Copyright (c) Jonathan D.A. Jewell <j.d.a.jewell@open.ac.uk>
// Gossamer Display Integration Tests
//
// These tests require a running display server (X11/Wayland) or Xvfb.
// They exercise the real GTK/WebKitGTK code path: webview creation,
// HTML loading, navigation, IPC channel setup, and capability lifecycle.
//
// Run via: xvfb-run -a zig build test-display
// Or with a live display: DISPLAY=:0 zig build test-display
//
// If no display is available, tests skip gracefully with a diagnostic message
// rather than crashing.

const std = @import("std");
const testing = std.testing;

// Import the Gossamer module for pub types (Result, GossamerHandle)
const gossamer = @import("gossamer");
const Result = gossamer.Result;

//==============================================================================
// C ABI Extern Declarations
//==============================================================================
//
// The Gossamer FFI uses `export fn` (not `pub export fn`) for most functions,
// making them C-linkage symbols but not Zig-module-visible. We declare them
// as extern here, mirroring how a C consumer would call libgossamer.

extern fn gossamer_create(
    title: [*:0]const u8,
    width: u32,
    height: u32,
    resizable: u8,
    decorations: u8,
    fullscreen: u8,
) ?*gossamer.GossamerHandle;

extern fn gossamer_create_ex(
    title: [*:0]const u8,
    width: u32,
    height: u32,
    min_width: u32,
    min_height: u32,
    max_width: u32,
    max_height: u32,
    resizable: u8,
    decorations: u8,
    fullscreen: u8,
    visible: u8,
) ?*gossamer.GossamerHandle;

extern fn gossamer_load_html(handle_ptr: u64, html: [*:0]const u8) Result;
extern fn gossamer_navigate(handle_ptr: u64, url: [*:0]const u8) Result;
extern fn gossamer_eval(handle_ptr: u64, js: [*:0]const u8) Result;
extern fn gossamer_theme_custom(handle_ptr: u64, css: [*:0]const u8) Result;
extern fn gossamer_theme_dark(handle_ptr: u64) Result;
extern fn gossamer_set_title(handle_ptr: u64, title: [*:0]const u8) Result;
extern fn gossamer_resize(handle_ptr: u64, width: u32, height: u32) Result;
extern fn gossamer_show(handle_ptr: u64) Result;
extern fn gossamer_hide(handle_ptr: u64) Result;
extern fn gossamer_minimize(handle_ptr: u64) Result;
extern fn gossamer_maximize(handle_ptr: u64) Result;
extern fn gossamer_restore(handle_ptr: u64) Result;
extern fn gossamer_request_close(handle_ptr: u64) Result;
extern fn gossamer_destroy(handle_ptr: u64) void;
extern fn gossamer_run(handle_ptr: u64) void;

extern fn gossamer_channel_open(handle_ptr: u64) u64;
extern fn gossamer_channel_bind(
    channel_ptr: u64,
    name: [*:0]const u8,
    callback: ?*const fn ([*:0]const u8, ?*anyopaque) callconv(.c) [*:0]const u8,
    user_data: ?*anyopaque,
) Result;
extern fn gossamer_channel_close(channel_ptr: u64) void;
extern fn gossamer_async_inflight_count() u32;

extern fn gossamer_last_error() ?[*:0]const u8;
extern fn gossamer_version() [*:0]const u8;
extern fn gossamer_build_info() [*:0]const u8;

// These are pub export fn, so they're accessible via the module too,
// but we declare extern for consistency with the C ABI testing approach.
extern fn gossamer_cap_grant(resource_kind: u32) u64;
extern fn gossamer_cap_check(token: u64) Result;
extern fn gossamer_cap_resource_kind(token: u64) u32;
extern fn gossamer_cap_revoke(token: u64) void;

//==============================================================================
// Display Detection Helper
//==============================================================================

/// Check whether a display server is available by inspecting DISPLAY and
/// WAYLAND_DISPLAY environment variables. Returns false if neither is set,
/// which means GTK will fail to initialise.
fn displayAvailable() bool {
    const display = std.posix.getenv("DISPLAY");
    const wayland = std.posix.getenv("WAYLAND_DISPLAY");
    return (display != null) or (wayland != null);
}

/// Convert a GossamerHandle pointer to its u64 representation for FFI calls.
/// Matches the ptrFromU64/u64FromPtr pattern in main.zig.
fn handleToU64(handle: *gossamer.GossamerHandle) u64 {
    return @intCast(@intFromPtr(handle));
}

extern fn g_main_context_iteration(context: ?*anyopaque, may_block: c_int) c_int;
extern fn webkit_web_view_is_loading(view: *anyopaque) c_int;

const builtin = @import("builtin");
const uses_gtk = switch (builtin.os.tag) {
    .linux => builtin.abi != .android and builtin.abi != .androideabi,
    .freebsd, .openbsd, .netbsd => true,
    else => false,
};

const display_timeout_ns = 30 * std.time.ns_per_s;

fn dispatchDisplayEvents() void {
    if (g_main_context_iteration(null, 0) == 0) std.Thread.sleep(std.time.ns_per_ms);
}

/// The FFI returns as soon as WebKit accepts a load. Drive GTK until that
/// load finishes so successive fixtures do not pile up starting web processes.
fn expectPageLoad(handle: *gossamer.GossamerHandle, result: Result) !void {
    try testing.expectEqual(Result.ok, result);
    if (!uses_gtk) return;

    var timer = try std.time.Timer.start();
    while (webkit_web_view_is_loading(handle.webview.webview) != 0) {
        if (timer.read() >= display_timeout_ns) return error.WebKitLoadTimedOut;
        dispatchDisplayEvents();
    }
}

//==============================================================================
// Webview Creation & Destruction Tests
//==============================================================================

test "display: create webview returns non-null handle" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available (set DISPLAY or WAYLAND_DISPLAY)\n", .{});
        return;
    }

    const handle = gossamer_create("Test Window", 400, 300, 1, 1, 0);
    try testing.expect(handle != null);

    // Clean up without running the event loop
    if (handle) |h| {
        gossamer_destroy(handleToU64(h));
    }
}

test "display: create and immediately destroy is safe" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    const handle = gossamer_create("Destroy Test", 200, 200, 1, 1, 0);
    try testing.expect(handle != null);

    if (handle) |h| {
        const ptr = handleToU64(h);
        gossamer_destroy(ptr);
        // Double-destroy of the same raw pointer would be UB, so we do NOT
        // call destroy again. This test verifies single destroy is safe.
    }
}

//==============================================================================
// HTML Loading Tests
//==============================================================================

test "display: load HTML into webview returns ok" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    const handle = gossamer_create("HTML Test", 400, 300, 1, 1, 0) orelse {
        std.debug.print("SKIP: gossamer_create returned null (display init failed?)\n", .{});
        return;
    };
    const ptr = handleToU64(handle);

    try expectPageLoad(handle, gossamer_load_html(
        ptr,
        "<html><body><h1>Gossamer Display Test</h1></body></html>",
    ));

    gossamer_destroy(ptr);
}

test "display: load empty HTML returns ok" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    const handle = gossamer_create("Empty HTML", 400, 300, 1, 1, 0) orelse {
        std.debug.print("SKIP: gossamer_create returned null\n", .{});
        return;
    };
    const ptr = handleToU64(handle);

    try expectPageLoad(handle, gossamer_load_html(ptr, ""));

    gossamer_destroy(ptr);
}

//==============================================================================
// Navigation Tests
//==============================================================================

test "display: navigate to data URI returns ok" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    const handle = gossamer_create("Navigate Test", 400, 300, 1, 1, 0) orelse {
        std.debug.print("SKIP: gossamer_create returned null\n", .{});
        return;
    };
    const ptr = handleToU64(handle);

    try expectPageLoad(handle, gossamer_navigate(
        ptr,
        "data:text/html,<h1>Hello%20from%20data%20URI</h1>",
    ));

    gossamer_destroy(ptr);
}

test "display: navigate to about:blank returns ok" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    const handle = gossamer_create("Blank Nav", 400, 300, 1, 1, 0) orelse {
        std.debug.print("SKIP: gossamer_create returned null\n", .{});
        return;
    };
    const ptr = handleToU64(handle);

    try expectPageLoad(handle, gossamer_navigate(ptr, "about:blank"));

    gossamer_destroy(ptr);
}

//==============================================================================
// JavaScript Evaluation Tests
//==============================================================================

test "display: eval JavaScript returns ok" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    const handle = gossamer_create("Eval Test", 400, 300, 1, 1, 0) orelse {
        std.debug.print("SKIP: gossamer_create returned null\n", .{});
        return;
    };
    const ptr = handleToU64(handle);

    // Load some content first so the JS context exists
    try expectPageLoad(handle, gossamer_load_html(ptr, "<html><body></body></html>"));

    // Evaluate a simple JS expression
    const result = gossamer_eval(ptr, "document.title = 'Gossamer Test';");
    try testing.expectEqual(Result.ok, result);

    gossamer_destroy(ptr);
}

//==============================================================================
// Window Property Tests
//==============================================================================

test "display: set title on live webview returns ok" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    const handle = gossamer_create("Original Title", 400, 300, 1, 1, 0) orelse {
        std.debug.print("SKIP: gossamer_create returned null\n", .{});
        return;
    };
    const ptr = handleToU64(handle);

    const result = gossamer_set_title(ptr, "Updated Title");
    try testing.expectEqual(Result.ok, result);

    gossamer_destroy(ptr);
}

test "display: resize live webview returns ok" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    const handle = gossamer_create("Resize Test", 400, 300, 1, 1, 0) orelse {
        std.debug.print("SKIP: gossamer_create returned null\n", .{});
        return;
    };
    const ptr = handleToU64(handle);

    const result = gossamer_resize(ptr, 1024, 768);
    try testing.expectEqual(Result.ok, result);

    gossamer_destroy(ptr);
}

test "display: create_ex supports launch-time constraints and hidden start" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    const handle = gossamer_create_ex(
        "Constrained",
        640,
        480,
        320,
        240,
        1280,
        960,
        1,
        1,
        0,
        0,
    ) orelse {
        std.debug.print("SKIP: gossamer_create_ex returned null\n", .{});
        return;
    };
    const ptr = handleToU64(handle);

    try expectPageLoad(handle, gossamer_load_html(ptr, "<html><body><h1>Hidden</h1></body></html>"));
    try testing.expectEqual(Result.ok, gossamer_show(ptr));
    try testing.expectEqual(Result.ok, gossamer_hide(ptr));

    gossamer_destroy(ptr);
}

test "display: window state controls return ok" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    const handle = gossamer_create("Window State", 400, 300, 1, 1, 0) orelse {
        std.debug.print("SKIP: gossamer_create returned null\n", .{});
        return;
    };
    const ptr = handleToU64(handle);

    try testing.expectEqual(Result.ok, gossamer_show(ptr));
    try testing.expectEqual(Result.ok, gossamer_hide(ptr));
    try testing.expectEqual(Result.ok, gossamer_show(ptr));
    try testing.expectEqual(Result.ok, gossamer_minimize(ptr));
    try testing.expectEqual(Result.ok, gossamer_restore(ptr));
    try testing.expectEqual(Result.ok, gossamer_maximize(ptr));
    try testing.expectEqual(Result.ok, gossamer_restore(ptr));
    try testing.expectEqual(Result.ok, gossamer_request_close(ptr));
    try testing.expectEqual(Result.already_consumed, gossamer_show(ptr));

    // The handle remains valid for final teardown even after request_close.
    gossamer_destroy(ptr);
}

//==============================================================================
// IPC Channel Tests (with real webview)
//==============================================================================

test "display: channel open on live webview returns non-zero" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    const handle = gossamer_create("IPC Test", 400, 300, 1, 1, 0) orelse {
        std.debug.print("SKIP: gossamer_create returned null\n", .{});
        return;
    };
    const ptr = handleToU64(handle);

    // Load content before opening IPC channel (WebKit needs a page context)
    try expectPageLoad(handle, gossamer_load_html(ptr, "<html><body>IPC Test</body></html>"));

    const channel = gossamer_channel_open(ptr);
    try testing.expect(channel != 0);

    // Clean up channel then webview
    gossamer_channel_close(channel);
    gossamer_destroy(ptr);
}

/// Dummy IPC callback for testing channel_bind. Returns a static JSON response.
fn testIPCCallback(_: [*:0]const u8, _: ?*anyopaque) callconv(.c) [*:0]const u8 {
    return "{\"status\":\"ok\"}";
}

test "display: channel bind registers handler without error" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    const handle = gossamer_create("Bind Test", 400, 300, 1, 1, 0) orelse {
        std.debug.print("SKIP: gossamer_create returned null\n", .{});
        return;
    };
    const ptr = handleToU64(handle);

    try expectPageLoad(handle, gossamer_load_html(ptr, "<html><body>Bind</body></html>"));

    const channel = gossamer_channel_open(ptr);
    try testing.expect(channel != 0);

    // Bind a test command handler
    const bind_result = gossamer_channel_bind(
        channel,
        "test_command",
        &testIPCCallback,
        null,
    );
    try testing.expectEqual(Result.ok, bind_result);

    gossamer_channel_close(channel);
    gossamer_destroy(ptr);
}

//==============================================================================
// Capability Round-Trip Tests (with display context)
//==============================================================================

test "display: capability grant-check-revoke round-trip" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    // Capabilities are global (not tied to a webview handle), but we test
    // them in the display test suite to verify they work when GTK is
    // initialised — catching any unexpected interactions.

    // Grant a FileSystem capability (kind 0)
    const token = gossamer_cap_grant(0);
    try testing.expect(token != 0);

    // Check: should succeed
    const check_result = gossamer_cap_check(token);
    try testing.expectEqual(Result.ok, check_result);

    // Verify resource kind
    const kind = gossamer_cap_resource_kind(token);
    try testing.expectEqual(@as(u32, 0), kind);

    // Revoke
    gossamer_cap_revoke(token);

    // Check after revocation: should be denied
    const denied = gossamer_cap_check(token);
    try testing.expectEqual(Result.capability_denied, denied);
}

test "display: all six capability kinds work with GTK initialised" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    // Create and immediately destroy a webview to force GTK init
    const handle = gossamer_create("Cap Init", 200, 200, 1, 1, 0) orelse {
        std.debug.print("SKIP: gossamer_create returned null\n", .{});
        return;
    };
    gossamer_destroy(handleToU64(handle));

    // Now test all 6 resource kinds (FileSystem, Network, Shell, Clipboard,
    // Notification, Tray) with GTK having been initialised
    var tokens: [6]u64 = undefined;
    for (0..6) |i| {
        tokens[i] = gossamer_cap_grant(@intCast(i));
        try testing.expect(tokens[i] != 0);

        const check = gossamer_cap_check(tokens[i]);
        try testing.expectEqual(Result.ok, check);

        const kind = gossamer_cap_resource_kind(tokens[i]);
        try testing.expectEqual(@as(u32, @intCast(i)), kind);
    }

    // Clean up all tokens
    for (tokens) |t| gossamer_cap_revoke(t);
}

//==============================================================================
// Version & Build Info Tests (with display context)
//==============================================================================

test "display: version string is valid with display initialised" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    // Force GTK init via webview creation
    const handle = gossamer_create("Version", 200, 200, 1, 1, 0) orelse {
        std.debug.print("SKIP: gossamer_create returned null\n", .{});
        return;
    };
    gossamer_destroy(handleToU64(handle));

    const ver = gossamer_version();
    const ver_str = std.mem.span(ver);
    try testing.expectEqualStrings("0.3.0", ver_str);
}

test "display: build info contains Gossamer and version" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    const handle = gossamer_create("Build Info", 200, 200, 1, 1, 0) orelse {
        std.debug.print("SKIP: gossamer_create returned null\n", .{});
        return;
    };
    gossamer_destroy(handleToU64(handle));

    const info = gossamer_build_info();
    const info_str = std.mem.span(info);
    try testing.expect(std.mem.indexOf(u8, info_str, "Gossamer") != null);
    try testing.expect(std.mem.indexOf(u8, info_str, "0.3.0") != null);
}

//==============================================================================
// Error Propagation Tests (with display context)
//==============================================================================

test "display: last_error is null after successful webview creation" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    const handle = gossamer_create("Error Test", 400, 300, 1, 1, 0) orelse {
        std.debug.print("SKIP: gossamer_create returned null\n", .{});
        return;
    };
    const ptr = handleToU64(handle);

    // After a successful operation, last_error should be null
    const err = gossamer_last_error();
    try testing.expect(err == null);

    gossamer_destroy(ptr);
}

//==============================================================================
// Async Inflight Counter Tests (with display context)
//==============================================================================

test "display: async inflight count is zero with no async calls" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    const handle = gossamer_create("Async Test", 200, 200, 1, 1, 0) orelse {
        std.debug.print("SKIP: gossamer_create returned null\n", .{});
        return;
    };
    gossamer_destroy(handleToU64(handle));

    const count = gossamer_async_inflight_count();
    try testing.expectEqual(@as(u32, 0), count);
}

//==============================================================================
// Multiple Webview Lifecycle Tests
//==============================================================================

test "display: create multiple webviews sequentially" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    // Create, use, and destroy three webviews in sequence to verify
    // that GTK state is properly cleaned up between instances
    for (0..3) |i| {
        _ = i;
        const handle = gossamer_create("Multi Test", 300, 200, 1, 1, 0) orelse {
            std.debug.print("SKIP: gossamer_create returned null on iteration\n", .{});
            return;
        };
        const ptr = handleToU64(handle);

        try expectPageLoad(handle, gossamer_load_html(ptr, "<html><body>Sequential</body></html>"));
        gossamer_destroy(ptr);
    }
}

test "display: create non-resizable non-decorated webview" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    // Test with different window configuration flags
    const handle = gossamer_create(
        "Kiosk Style",
        800,
        600,
        0, // not resizable
        0, // no decorations
        0, // not fullscreen
    ) orelse {
        std.debug.print("SKIP: gossamer_create returned null\n", .{});
        return;
    };
    const ptr = handleToU64(handle);

    try expectPageLoad(handle, gossamer_load_html(
        ptr,
        "<html><body style='margin:0;background:#111;color:#0f0'><h1>Kiosk</h1></body></html>",
    ));

    gossamer_destroy(ptr);
}

//==============================================================================
// Window Guard Tests
//==============================================================================

extern fn gossamer_guard_set(handle_ptr: u64, mode: c_int) Result;
extern fn gossamer_guard_get(handle_ptr: u64) c_int;
extern fn gossamer_registry_add(handle_ptr: u64) u32;
extern fn gossamer_registry_count() u32;
extern fn gossamer_transmute(handle_ptr: u64, mode: c_int) Result;
extern fn gossamer_transmute_get(handle_ptr: u64) c_int;
extern fn gossamer_activity_set(handle_ptr: u64, level: c_int) Result;
extern fn gossamer_activity_get(handle_ptr: u64) c_int;
extern fn gossamer_raise(handle_ptr: u64) Result;
extern fn gossamer_lower(handle_ptr: u64) Result;

extern fn gtk_widget_get_visible(widget: *anyopaque) c_int;
extern fn gtk_widget_is_sensitive(widget: *anyopaque) c_int;
extern fn gtk_button_clicked(button: *anyopaque) void;

test "display: read-only can be released from the decorated GTK frame" {
    if (!uses_gtk or !displayAvailable()) return error.SkipZigTest;
    const handle = gossamer_create("Read-only recovery", 480, 320, 1, 1, 0) orelse return error.WindowCreationFailed;
    const ptr = handleToU64(handle);
    defer gossamer_destroy(ptr);
    try expectPageLoad(handle, gossamer_load_html(ptr, "<button>Read mode</button>"));
    const release = handle.webview.exit_read_only orelse return error.MissingReleaseButton;
    try testing.expect(gtk_widget_get_visible(release) == 0);
    try testing.expectEqual(Result.ok, gossamer_guard_set(ptr, 2));
    try testing.expect(gtk_widget_get_visible(release) != 0);
    try testing.expect(gtk_widget_is_sensitive(release) != 0);
    try testing.expect(gtk_widget_is_sensitive(handle.webview.webview) == 0);
    gtk_button_clicked(release);
    try testing.expectEqual(@as(c_int, 0), gossamer_guard_get(ptr));
    try testing.expect(gtk_widget_get_visible(release) == 0);
    try testing.expect(gtk_widget_is_sensitive(handle.webview.webview) != 0);
}

test "display: guard set/get cycle — locked blocks close/resize/minimize" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    const handle = gossamer_create("Guard Test", 400, 300, 1, 1, 0) orelse {
        std.debug.print("SKIP: gossamer_create returned null\n", .{});
        return;
    };
    const ptr = handleToU64(handle);
    try expectPageLoad(handle, gossamer_load_html(ptr, "<html><body>Guard</body></html>"));

    // Default is free (0)
    try testing.expectEqual(@as(c_int, 0), gossamer_guard_get(ptr));

    // Set to locked
    try testing.expectEqual(Result.ok, gossamer_guard_set(ptr, 1));
    try testing.expectEqual(@as(c_int, 1), gossamer_guard_get(ptr));

    // Locked: resize should be rejected
    try testing.expectEqual(Result.guard_locked, gossamer_resize(ptr, 500, 400));

    // Locked: close should be rejected
    try testing.expectEqual(Result.guard_locked, gossamer_request_close(ptr));

    // Locked: minimize should be rejected
    try testing.expectEqual(Result.guard_locked, gossamer_minimize(ptr));

    // Unlock
    try testing.expectEqual(Result.ok, gossamer_guard_set(ptr, 0));

    // Now operations work again
    try testing.expectEqual(Result.ok, gossamer_resize(ptr, 500, 400));

    gossamer_destroy(ptr);
}

test "display: transmute gui -> tui -> gui -> cli -> gui round-trip" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    const handle = gossamer_create("Transmute Test", 400, 300, 1, 1, 0) orelse {
        std.debug.print("SKIP: gossamer_create returned null\n", .{});
        return;
    };
    const ptr = handleToU64(handle);
    try expectPageLoad(handle, gossamer_load_html(ptr, "<html><body><h1>Content</h1><p>Test</p></body></html>"));
    _ = gossamer_registry_add(ptr);

    // With B2 fixed, .ok now MEANS the transform JS was submitted
    // successfully — each step below drives the real eval on a live webview.
    try testing.expectEqual(@as(c_int, 0), gossamer_transmute_get(ptr));
    try testing.expectEqual(Result.ok, gossamer_transmute(ptr, 1)); // tui
    try testing.expectEqual(@as(c_int, 1), gossamer_transmute_get(ptr));
    try testing.expectEqual(Result.ok, gossamer_transmute(ptr, 0)); // restore
    try testing.expectEqual(@as(c_int, 0), gossamer_transmute_get(ptr));
    try testing.expectEqual(Result.ok, gossamer_transmute(ptr, 2)); // cli
    try testing.expectEqual(@as(c_int, 2), gossamer_transmute_get(ptr));
    try testing.expectEqual(Result.ok, gossamer_transmute(ptr, 0)); // restore
    try testing.expectEqual(@as(c_int, 0), gossamer_transmute_get(ptr));

    gossamer_destroy(ptr);
}

// Await an actual WebKit -> native call after each rendered transition.
fn expectWebKitReply(expected: []const u8) !void {
    const start = std.time.milliTimestamp();
    while (!capture.fired and std.time.milliTimestamp() - start < 10000) {
        _ = g_main_context_iteration(null, 0);
        std.Thread.sleep(2 * std.time.ns_per_ms);
    }
    if (!capture.fired) {
        std.debug.print("Timed out waiting for WebKit IPC {s}\n", .{expected});
        return error.MissingWebKitReply;
    }
    try testing.expectEqualStrings(expected, capture.buf[0..capture.len]);
    capture = .{};
}

test "display: a long custom theme renders completely and a built-in theme replaces it" {
    if (!uses_gtk or !displayAvailable()) return error.SkipZigTest;
    capture = .{};
    const handle = gossamer_create("Theme replacement", 400, 300, 1, 1, 0) orelse return error.WindowCreateFailed;
    const ptr = handleToU64(handle);
    defer gossamer_destroy(ptr);
    const channel = gossamer_channel_open(ptr);
    try testing.expect(channel != 0);
    defer gossamer_channel_close(channel);
    try testing.expectEqual(Result.ok, gossamer_channel_bind(channel, "observe", &echoCaptureCallback, null));
    try testing.expectEqual(Result.ok, gossamer_load_html(ptr,
        \\<!doctype html><html><body>Theme test<script>
        \\function observeTheme() {
        \\  const styles = document.querySelectorAll('style#gossamer-theme');
        \\  const color = getComputedStyle(document.body).backgroundColor;
        \\  window.__gossamer_invoke('observe', {count: styles.length, color});
        \\}
        \\function ready() {
        \\  if (window.__gossamer_invoke) window.__gossamer_invoke('observe', {ready: true});
        \\  else setTimeout(ready, 10);
        \\}
        \\window.addEventListener('load', ready);
        \\</script></body></html>
    ));
    try expectWebKitReply("{\"ready\":true}");

    const css = "/* Quotes ' \" and a backslash \\ \r\n" ++ ("x" ** 70000) ++ " */\nbody { background-color: #123456; }";
    try testing.expectEqual(Result.ok, gossamer_theme_custom(ptr, css));
    try testing.expectEqual(Result.ok, gossamer_eval(ptr, "observeTheme()"));
    try expectWebKitReply("{\"count\":1,\"color\":\"rgb(18, 52, 86)\"}");

    try testing.expectEqual(Result.invalid_param, gossamer_theme_custom(ptr, "\xff"));
    try testing.expectEqual(Result.ok, gossamer_theme_dark(ptr));
    try testing.expectEqual(Result.ok, gossamer_eval(ptr, "observeTheme()"));
    try expectWebKitReply("{\"count\":1,\"color\":\"rgb(26, 26, 46)\"}");
}

test "display: Transmute restores a live GUI button after each text mode" {
    if (!displayAvailable()) return error.SkipZigTest;
    capture = .{};
    const handle = gossamer_create("Live Transmute", 400, 300, 1, 1, 0) orelse return error.WindowCreateFailed;
    const ptr = handleToU64(handle);
    defer gossamer_destroy(ptr);
    try testing.expect(gossamer_registry_add(ptr) != 0);
    const channel = gossamer_channel_open(ptr);
    try testing.expect(channel != 0);
    defer gossamer_channel_close(channel);
    try testing.expectEqual(Result.ok, gossamer_channel_bind(channel, "observe", &echoCaptureCallback, null));

    const html =
        \\<!doctype html><html><body style="display:flex!important"><button>Hello</button><script>
        \\const button = document.querySelector('button');
        \\let clicks = 0;
        \\button.addEventListener('click', () => window.__gossamer_invoke('observe', {clicks: ++clicks}));
        \\function clickWhenReady() {
        \\    if (window.__gossamer_invoke) button.click();
        \\    else setTimeout(clickWhenReady, 10);
        \\}
        \\window.addEventListener('load', clickWhenReady);
        \\</script></body></html>
    ;
    try testing.expectEqual(Result.ok, gossamer_load_html(ptr, html));
    try expectWebKitReply("{\"clicks\":1}");

    for ([_]c_int{ 1, 2 }, [_][]const u8{ "{\"clicks\":2}", "{\"clicks\":3}" }) |mode, reply| {
        try testing.expectEqual(Result.ok, gossamer_transmute(ptr, mode));
        try testing.expectEqual(Result.ok, gossamer_eval(ptr,
            \\window.__gossamer_invoke('observe', {textVisible:
            \\    !button.getClientRects().length && !!document.querySelector('pre').getClientRects().length});
        ));
        try expectWebKitReply("{\"textVisible\":true}");
        try testing.expectEqual(Result.ok, gossamer_transmute(ptr, 0));
        try testing.expectEqual(Result.ok, gossamer_eval(ptr,
            \\if (getComputedStyle(document.body).display === 'flex' && !document.querySelector('pre'))
            \\    document.querySelector('button').click();
        ));
        try expectWebKitReply(reply);
    }

    // A page can opt into a live TUI after an earlier generated-text round trip.
    try testing.expectEqual(Result.ok, gossamer_eval(ptr,
        \\const sheet = document.createElement('style');
        \\sheet.dataset.gossamerTui = '';
        \\sheet.media = 'not all';
        \\sheet.textContent = ':root { --presentation: text; }';
        \\document.head.append(sheet);
        \\document.body.tabIndex = 7;
        \\button.focus();
    ));
    try testing.expectEqual(Result.ok, gossamer_transmute(ptr, 1));
    try testing.expectEqual(Result.ok, gossamer_eval(ptr,
        \\if (getComputedStyle(document.body).getPropertyValue('--presentation').trim() === 'text'
        \\    && document.activeElement === document.body && button.getClientRects().length)
        \\    document.querySelector('button').click();
    ));
    try expectWebKitReply("{\"clicks\":4}");
    try testing.expectEqual(Result.ok, gossamer_transmute(ptr, 0));
    try testing.expectEqual(Result.ok, gossamer_eval(ptr,
        \\window.__gossamer_invoke('observe', {restored: sheet.media === 'not all'
        \\    && document.body.tabIndex === 7 && document.activeElement === button, clicks});
    ));
    try expectWebKitReply("{\"restored\":true,\"clicks\":4}");
}

test "display: illegal transmute rejected on a real window" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    const handle = gossamer_create("Transmute Illegal", 400, 300, 1, 1, 0) orelse {
        std.debug.print("SKIP: gossamer_create returned null\n", .{});
        return;
    };
    const ptr = handleToU64(handle);
    try expectPageLoad(handle, gossamer_load_html(ptr, "<html><body><h1>Illegal</h1></body></html>"));
    _ = gossamer_registry_add(ptr);

    // tui -> cli is illegal (transform-on-transform, noTuiToCli in the
    // proof): rejected with invalid_param, window stays in tui.
    try testing.expectEqual(Result.ok, gossamer_transmute(ptr, 1)); // tui
    try testing.expectEqual(Result.invalid_param, gossamer_transmute(ptr, 2));
    try testing.expectEqual(@as(c_int, 1), gossamer_transmute_get(ptr));
    try testing.expectEqual(Result.ok, gossamer_transmute(ptr, 0)); // recover

    gossamer_destroy(ptr);
}

test "display: detach path restores gui (B1 scenario)" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    const handle = gossamer_create("Transmute Detach", 400, 300, 1, 1, 0) orelse {
        std.debug.print("SKIP: gossamer_create returned null\n", .{});
        return;
    };
    const ptr = handleToU64(handle);
    try expectPageLoad(handle, gossamer_load_html(ptr, "<html><body><h1>Detach</h1></body></html>"));
    _ = gossamer_registry_add(ptr);

    // gui -> tui -> panll_detach -> gui: the exact B1 path. detach inherits
    // tui's live backup (detach notify is best-effort, so .ok even without
    // PanLL); the final gui entry MUST run the restore (guiHasNoBackup) —
    // pre-fix, this left the window stuck rendering the TUI transform.
    try testing.expectEqual(Result.ok, gossamer_transmute(ptr, 1)); // tui
    try testing.expectEqual(Result.ok, gossamer_transmute(ptr, 5)); // detach
    try testing.expectEqual(@as(c_int, 5), gossamer_transmute_get(ptr));
    try testing.expectEqual(Result.ok, gossamer_transmute(ptr, 0)); // gui+restore
    try testing.expectEqual(@as(c_int, 0), gossamer_transmute_get(ptr));

    gossamer_destroy(ptr);
}

test "display: transmute gui -> terminal_export -> gui round-trip" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    const handle = gossamer_create("Transmute Export", 400, 300, 1, 1, 0) orelse {
        std.debug.print("SKIP: gossamer_create returned null\n", .{});
        return;
    };
    const ptr = handleToU64(handle);
    try expectPageLoad(handle, gossamer_load_html(ptr, "<html><body><h1>Export</h1></body></html>"));
    _ = gossamer_registry_add(ptr);

    // terminal_export is a one-shot export (no DOM transform, no backup);
    // ExportToGui is the pure flag reset the proof licenses.
    try testing.expectEqual(Result.ok, gossamer_transmute(ptr, 3)); // export
    try testing.expectEqual(@as(c_int, 3), gossamer_transmute_get(ptr));
    try testing.expectEqual(Result.ok, gossamer_transmute(ptr, 0)); // gui
    try testing.expectEqual(@as(c_int, 0), gossamer_transmute_get(ptr));

    gossamer_destroy(ptr);
}

test "display: activity set/get cycle" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    const handle = gossamer_create("Activity Test", 400, 300, 1, 1, 0) orelse {
        std.debug.print("SKIP: gossamer_create returned null\n", .{});
        return;
    };
    const ptr = handleToU64(handle);
    try expectPageLoad(handle, gossamer_load_html(ptr, "<html><body>Activity</body></html>"));
    _ = gossamer_registry_add(ptr);

    try testing.expectEqual(@as(c_int, 4), gossamer_activity_get(ptr)); // realtime default
    try testing.expectEqual(Result.ok, gossamer_activity_set(ptr, 0)); // pause
    try testing.expectEqual(@as(c_int, 0), gossamer_activity_get(ptr));
    try testing.expectEqual(Result.ok, gossamer_activity_set(ptr, 4)); // back to realtime

    gossamer_destroy(ptr);
}

test "display: raise and lower return ok" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    const handle = gossamer_create("Z-Order Test", 400, 300, 1, 1, 0) orelse {
        std.debug.print("SKIP: gossamer_create returned null\n", .{});
        return;
    };
    const ptr = handleToU64(handle);

    try testing.expectEqual(Result.ok, gossamer_raise(ptr));
    try testing.expectEqual(Result.ok, gossamer_lower(ptr));

    gossamer_destroy(ptr);
}

test "display: IPC bridge survives load_html (user script persistence)" {
    if (!displayAvailable()) {
        std.debug.print("SKIP: no display server available\n", .{});
        return;
    }

    const handle = gossamer_create("Bridge Persist", 400, 300, 1, 1, 0) orelse {
        std.debug.print("SKIP: gossamer_create returned null\n", .{});
        return;
    };
    const ptr = handleToU64(handle);

    const channel = gossamer_channel_open(ptr);
    try testing.expect(channel != 0);

    const bind_result = gossamer_channel_bind(channel, "test_after_load", &testIPCCallback, null);
    try testing.expectEqual(Result.ok, bind_result);

    // Load HTML after channel setup — bridge should persist via user script
    try expectPageLoad(handle, gossamer_load_html(ptr, "<html><body><h1>After Load</h1></body></html>"));

    gossamer_channel_close(channel);
    gossamer_destroy(ptr);
}

//==============================================================================
// IPC Payload Round-Trip (regression guard for the envelope-parsing fix)
//==============================================================================

/// Records the payload the handler actually receives, so the test can assert it
/// survived the envelope round-trip rather than arriving as an empty object
/// (the symptom this fix addresses).
const Capture = struct {
    buf: [512]u8 = undefined,
    len: usize = 0,
    fired: bool = false,
};
var capture: Capture = .{};

fn echoCaptureCallback(payload: [*:0]const u8, _: ?*anyopaque) callconv(.c) [*:0]const u8 {
    const slice = std.mem.span(payload);
    const n = @min(slice.len, capture.buf.len);
    @memcpy(capture.buf[0..n], slice[0..n]);
    capture.len = n;
    capture.fired = true;
    return "{\"ok\":true}";
}

test "display: structured IPC payload round-trips to the handler intact" {
    if (!uses_gtk or !displayAvailable()) return error.SkipZigTest;

    capture = .{};
    const handle = gossamer_create("IPC Payload", 400, 300, 1, 1, 0) orelse return error.WindowCreationFailed;
    const ptr = handleToU64(handle);
    defer gossamer_destroy(ptr);

    // Open the channel and bind BEFORE loading the page, so the bridge user
    // script is present when the page's own script runs.
    const channel = gossamer_channel_open(ptr);
    try testing.expect(channel != 0);
    defer gossamer_channel_close(channel);

    const bind_result = gossamer_channel_bind(channel, "echo", &echoCaptureCallback, null);
    try testing.expectEqual(Result.ok, bind_result);

    // The page invokes "echo" with a structured payload as soon as the bridge
    // is available, retrying briefly in case injection lags the load event.
    const html =
        \\<!doctype html><html><body><script>
        \\window.addEventListener('load', function () {
        \\  function tryInvoke(n) {
        \\    if (typeof window.__gossamer_invoke === 'function') {
        \\      window.__gossamer_invoke('echo', { from: 'page' });
        \\    } else if (n > 0) {
        \\      setTimeout(function () { tryInvoke(n - 1); }, 10);
        \\    }
        \\  }
        \\  tryInvoke(200);
        \\});
        \\</script></body></html>
    ;
    try testing.expectEqual(Result.ok, gossamer_load_html(ptr, html));

    // WebKit may still be starting after earlier display fixtures have closed.
    // Keep dispatching ready sources, and fail if the page never reaches IPC.
    var timer = try std.time.Timer.start();
    while (!capture.fired) {
        if (timer.read() >= display_timeout_ns) return error.IPCPayloadTimedOut;
        dispatchDisplayEvents();
    }

    const payload = try std.json.parseFromSlice(struct { from: []const u8 }, testing.allocator, capture.buf[0..capture.len], .{});
    defer payload.deinit();
    try testing.expectEqualStrings("page", payload.value.from);
}

test "display: registered plugin rejects new calls and stays loaded through its last callback" {
    if (@import("builtin").os.tag != .linux or @import("builtin").abi == .android or @import("builtin").abi == .androideabi) return error.SkipZigTest;
    if (!displayAvailable()) return error.SkipZigTest;

    const Probe = struct {
        const c = @cImport({
            @cDefine("_GNU_SOURCE", "1");
            @cInclude("dlfcn.h");
        });
        const path = @import("plugin_fixture").path ++ "";
        var id: u32 = 0;
        var binding: gossamer.BindingEntry = undefined;
        var refused: bool = false;

        fn resident() bool {
            const lib = c.dlopen(path, c.RTLD_NOW | c.RTLD_NOLOAD) orelse return false;
            _ = c.dlclose(lib); // The probe must never keep the fixture loaded.
            return true;
        }

        fn unloadDuringCallback() callconv(.c) void {
            gossamer.plugin.gossamer_plugin_unload(id);
            gossamer.plugin.gossamer_plugin_unload(id);
            // Fail here before returning to fixture code if it was closed too soon.
            if (!resident()) @panic("plugin closed during its callback");
            refused = !binding.beginCall();
            if (!refused) binding.endCall();
        }
    };
    const handle = gossamer_create("Plugin unload", 200, 200, 1, 1, 0) orelse return error.WindowCreationFailed;
    defer gossamer_destroy(handleToU64(handle));

    Probe.id = gossamer.plugin.gossamer_plugin_load(handleToU64(handle), Probe.path);
    try testing.expect(Probe.id != 0);
    defer gossamer.plugin.gossamer_plugin_unload(Probe.id);
    const sync_binding = handle.bindings.get("fixture.sync") orelse return error.MissingSyncBinding;
    Probe.binding = handle.bindings.get("fixture.async") orelse return error.MissingAsyncBinding;
    try testing.expectEqual(Probe.id, sync_binding.plugin_id);
    try testing.expectEqual(Probe.id, Probe.binding.plugin_id);
    try testing.expect(Probe.binding.run_async);

    const hook: *?*const fn () callconv(.c) void = @ptrCast(@alignCast(Probe.binding.user_data.?));
    hook.* = Probe.unloadDuringCallback;
    try testing.expect(Probe.binding.beginCall());
    {
        defer Probe.binding.endCall();
        const reply = Probe.binding.callback("{}", Probe.binding.user_data);
        try testing.expectEqualStrings("fixture reply", std.mem.span(reply));
        try testing.expect(Probe.refused);
        try testing.expect(!handle.bindings.contains("late.sync"));
        try testing.expect(!handle.bindings.contains("late.async"));
        try testing.expect(!gossamer.plugin.isPluginLoaded(Probe.id));
        try testing.expect(Probe.resident());
    }
    try testing.expect(!Probe.resident());
    try testing.expect(!sync_binding.beginCall());
}
