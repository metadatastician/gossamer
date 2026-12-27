// SPDX-License-Identifier: MPL-2.0
// Asynchronous JavaScript results for the WebKitGTK adapter.
const std = @import("std");
const main = @import("main.zig");
const gtk = @import("webview_gtk.zig");
const c = gtk.c;
const allocator = std.heap.c_allocator;

const document_key = "gossamer-document";
const cache_key = "gossamer-media-bits";
const world = "gossamer-accessibility";

// The view owns one cancellable per document. Requests retain that token,
// never a GossamerHandle. A late completion cannot populate a new document.
fn document(view: *c.WebKitWebView) ?*c.GCancellable {
    return @ptrCast(@alignCast(c.g_object_get_data(@ptrCast(view), document_key)));
}

fn retire(data: ?*anyopaque) callconv(.c) void {
    c.g_cancellable_cancel(@ptrCast(@alignCast(data)));
    c.g_object_unref(data);
}

fn reset(view: *c.WebKitWebView) void {
    c.g_object_set_data_full(@ptrCast(view), document_key, c.g_cancellable_new(), &retire);
}

fn destroyed(view: *c.WebKitWebView, _: ?*anyopaque) callconv(.c) void {
    c.g_object_set_data(@ptrCast(view), document_key, null);
}

const Request = struct {
    token: *c.GCancellable,
    callback: main.EvalJsonFn,
    context: ?*anyopaque,
};

pub fn evaluate(view: *c.WebKitWebView, script: [*:0]const u8, realm: ?[*:0]const u8, callback: main.EvalJsonFn, context: ?*anyopaque) main.Result {
    const token = document(view) orelse {
        main.setError("Document has been retired");
        return .already_consumed;
    };
    const request = allocator.create(Request) catch {
        main.setError("Cannot allocate JavaScript request");
        return .out_of_memory;
    };
    _ = c.g_object_ref(token);
    request.* = .{ .token = token, .callback = callback, .context = context };
    c.webkit_web_view_evaluate_javascript(view, script, -1, realm, null, token, &finish, request);
    return .ok;
}

fn finish(source: ?*c.GObject, result: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
    const request: *Request = @ptrCast(@alignCast(data.?));
    defer allocator.destroy(request);
    defer c.g_object_unref(request.token);
    const value = c.webkit_web_view_evaluate_javascript_finish(@ptrCast(source), result, null);
    defer if (value != null) c.g_object_unref(value);
    if (c.g_cancellable_is_cancelled(request.token) != 0)
        return request.callback(.already_consumed, null, request.context);
    if (value == null or c.jsc_value_is_undefined(value) != 0)
        return request.callback(.@"error", null, request.context);
    const json = c.jsc_value_to_json(value, 0) orelse return request.callback(.@"error", null, request.context);
    defer c.g_free(json);
    request.callback(.ok, @ptrCast(json), request.context);
}

// Page scripts cannot replace matchMedia in this isolated world. Messages
// only trigger a fresh read from the main frame, never supply trusted data.
const sample =
    \\(() => {
    \\  if (!globalThis.queries) {
    \\    globalThis.queries = [matchMedia('(prefers-reduced-motion: reduce)'), matchMedia('(prefers-contrast: more)')];
    \\    for (const query of queries) {
    \\      query.addEventListener('change', () => window.webkit.messageHandlers.gossamer_media.postMessage(0));
    \\    }
    \\  }
    \\  return Number(queries[0].matches) | (Number(queries[1].matches) << 1);
    \\})()
;

fn remember(status: main.Result, json: ?[*:0]const u8, token: ?*anyopaque) callconv(.c) void {
    if (status != .ok or json == null) return;
    const bits = json.?[0];
    if (bits < '0' or bits > '3' or json.?[1] != 0) return;
    // Encode plus one so that null unambiguously means no reading yet.
    c.g_object_set_data(@ptrCast(@alignCast(token)), cache_key, @ptrFromInt(bits - '0' + 1));
}

pub fn preferences(view: *c.WebKitWebView) ?u8 {
    const token = document(view) orelse return null;
    const reading = c.g_object_get_data(@ptrCast(token), cache_key) orelse return null;
    return @intCast(@intFromPtr(reading) - 1);
}

fn refresh(view: *c.WebKitWebView) void {
    const token = document(view) orelse return;
    _ = evaluate(view, sample, world, &remember, token);
}

fn changed(_: *c.WebKitUserContentManager, _: *c.WebKitJavascriptResult, view: *c.WebKitWebView) callconv(.c) void {
    refresh(view);
}

fn load(view: *c.WebKitWebView, event: c.WebKitLoadEvent, _: ?*anyopaque) callconv(.c) void {
    if (event == c.WEBKIT_LOAD_COMMITTED) {
        reset(view);
        refresh(view);
    }
}

pub fn attach(view: *c.WebKitWebView) void {
    reset(view);
    _ = c.g_signal_connect_data(view, "destroy", @ptrCast(&destroyed), null, null, 0);
    _ = c.g_signal_connect_data(view, "load-changed", @ptrCast(&load), null, null, 0);
    const manager = c.webkit_web_view_get_user_content_manager(view);
    _ = c.g_signal_connect_object(manager, "script-message-received::gossamer_media", @ptrCast(&changed), view, 0);
    _ = c.webkit_user_content_manager_register_script_message_handler_in_world(manager, "gossamer_media", world);
}
