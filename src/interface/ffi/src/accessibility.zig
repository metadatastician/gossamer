// SPDX-License-Identifier: MPL-2.0
// Copyright (c) Jonathan D.A. Jewell <j.d.a.jewell@open.ac.uk>
//
// Gossamer — Accessibility Support
//
// Provides accessibility features for webview-based applications:
// - Screen reader announcements (via ARIA live regions)
// - High contrast mode detection
// - Keyboard navigation focus management
// - Reduced motion preference detection
//
// Platform-specific implementations use native accessibility APIs where available.
//

const std = @import("std");
const allocator = std.heap.c_allocator;
const main = @import("main.zig");
const Result = main.Result;

// Encode the complete argument as one JSON string. Never trim a UTF-8
// sequence, interpret the caller's text as script, or truncate the program.
fn submit(handle: u64, comptime program: []const u8, argument: ?[*:0]const u8) Result {
    if (handle == 0 or argument == null) {
        main.setError("Expected a webview and accessibility text");
        return .null_pointer;
    }
    const text = std.mem.span(argument.?);
    if (!std.unicode.utf8ValidateSlice(text)) {
        main.setError("Accessibility text must be UTF-8");
        return .invalid_param;
    }
    const js = std.fmt.allocPrintSentinel(allocator, program, .{std.json.fmt(text, .{})}, 0) catch {
        main.setError("Cannot allocate accessibility script");
        return .out_of_memory;
    };
    defer allocator.free(js);
    return main.gossamer_eval(handle, js.ptr);
}

const ensure_region =
    \\const region = document.getElementById('gossamer-a11y-region') || document.createElement('div');
    \\region.id = 'gossamer-a11y-region';
    \\region.setAttribute('role', 'status');
    \\region.setAttribute('aria-atomic', 'true');
    \\if (!region.isConnected) {{
    \\  region.style.cssText = 'position:absolute;width:1px;height:1px;overflow:hidden;clip-path:inset(50%);white-space:nowrap';
    \\  document.body.appendChild(region);
    \\}}
;

fn liveRegion(handle: u64, politeness: ?[*:0]const u8, message: ?[*:0]const u8) Result {
    if (handle == 0 or politeness == null) {
        main.setError("Expected a webview and politeness");
        return .null_pointer;
    }
    const mode = std.mem.span(politeness.?);
    inline for (.{ "polite", "assertive" }) |allowed| {
        if (std.mem.eql(u8, mode, allowed)) {
            const prefix = "(() => {{" ++ ensure_region;
            if (message) |text| {
                return submit(handle, prefix ++ "region.setAttribute('aria-live', '" ++ allowed ++ "');region.textContent = {f};}})()", text);
            }
            return submit(handle, prefix ++ "region.setAttribute('aria-live', {f});}})()", politeness);
        }
    }
    main.setError("Expected polite or assertive");
    return .invalid_param;
}

/// OK means WebKit accepted the script. Speech depends on the assistive client.
pub export fn gossamer_a11y_announce(handle_ptr: u64, message: ?[*:0]const u8, politeness: ?[*:0]const u8) Result {
    if (message == null) {
        main.setError("Expected an announcement");
        return .null_pointer;
    }
    return liveRegion(handle_ptr, politeness, message);
}

pub export fn gossamer_a11y_set_politeness(handle_ptr: u64, politeness: ?[*:0]const u8) Result {
    return liveRegion(handle_ptr, politeness, null);
}

pub export fn gossamer_a11y_focus(handle_ptr: u64, selector: ?[*:0]const u8) Result {
    return submit(handle_ptr, "document.querySelector({f})?.focus()", selector);
}

pub export fn gossamer_a11y_prefers_reduced_motion(handle_ptr: u64) c_int {
    return main.mediaPreference(handle_ptr, 1);
}

pub export fn gossamer_a11y_prefers_high_contrast(handle_ptr: u64) c_int {
    return main.mediaPreference(handle_ptr, 2);
}
