// SPDX-License-Identifier: MPL-2.0
//! Native effects for the Ephapax session. A Wasm store is the lifetime of
//! these two slots. Slots are never reused within that store.
const std = @import("std");
const launcher = @import("main.zig");
const wasm = launcher.c;
const gtk = @cImport({
    @cInclude("gtk/gtk.h");
    @cInclude("webkit2/webkit2.h");
});

const IpcCallback = *const fn ([*:0]const u8, ?*anyopaque) callconv(.c) [*:0]const u8;
extern fn gossamer_create_ex([*:0]const u8, u32, u32, u32, u32, u32, u32, u8, u8, u8, u8) ?*anyopaque;
extern fn gossamer_frame_gtk_widget(u64) ?*gtk.GtkWidget;
extern fn gossamer_frame_gtk_start(u64, u64, *const fn (?*anyopaque, c_int) callconv(.c) void, ?*anyopaque) ?*anyopaque;
extern fn gossamer_frame_gtk_apply(*anyopaque, c_int, u8) u8;
extern fn gossamer_frame_gtk_retire(*anyopaque, u32) void;
extern fn gossamer_frame_gtk_finish(*anyopaque) void;
extern fn gossamer_load_html(u64, [*:0]const u8) c_int;
extern fn gossamer_set_title(u64, [*:0]const u8) c_int;
extern fn gossamer_destroy(u64) void;
extern fn gossamer_channel_open(u64) u64;
extern fn gossamer_channel_bind_async(u64, [*:0]const u8, IpcCallback, ?*anyopaque) c_int;
extern fn gossamer_channel_close_with_cleanup(u64, *const fn (?*anyopaque) callconv(.c) void, ?*anyopaque) void;

const channel_base = 256;
const content =
    \\<input aria-label="State" value=""><script>
    \\let count = 0;
    \\async function ping() {
    \\  try {
    \\    const pong = await gossamer.frame_ping({});
    \\    if (pong === 1 || pong === 2) document.title = "IPC " + pong + " " + ++count;
    \\  } finally { setTimeout(ping, 60); }
    \\}
    \\window.addEventListener("load", ping, { once: true });
    \\</script>
;

const Slot = struct {
    window: ?*gtk.GtkWidget = null,
    view: u64 = 0,
    channel: u64 = 0,
    channel_opened: bool = false,
    slot_id: i32 = 0,
    opened: bool = false,
    closed: bool = false,
};

pub const Host = struct {
    project: ?@import("desktop_cli").PairProject = null,
    slots: [2]Slot = .{ .{}, .{} },
    close_order: [2]i32 = undefined,
    observed: usize = 0,
    delivered: usize = 0,
    outstanding: ?i32 = null,
    native_pair: ?*anyopaque = null,
    intent: ?i32 = null,
    offered: ?i32 = null,

    pub fn drained(host: *const Host) bool {
        for (host.slots) |slot| if (slot.window != null) return false;
        return true;
    }

    pub fn complete(host: *const Host) bool {
        return host.slots[0].channel_opened and host.slots[1].channel_opened and host.drained();
    }

    pub fn cleanUp(host: *Host) void {
        for (&host.slots, 1..) |*slot, id| {
            if (slot.window == null) continue;
            std.debug.print("frame host: rollback {d}\n", .{id});
            host.releaseSlot(slot);
        }
        if (host.native_pair) |native| gossamer_frame_gtk_finish(native);
        host.native_pair = null;
        if (host.project) |project| project.deinit();
        host.project = null;
    }

    fn releaseSlot(host: *Host, slot: *Slot) void {
        if (host.native_pair) |native| gossamer_frame_gtk_retire(native, @intCast(slot.slot_id - 1));
        release(slot);
    }
};

fn channelDrained(data: ?*anyopaque) callconv(.c) void {
    const draining: *std.Thread.ResetEvent = @ptrCast(@alignCast(data.?));
    draining.set();
}

fn drainChannel(slot: *Slot) void {
    if (slot.channel == 0) return;
    var drained: std.Thread.ResetEvent = .{};
    gossamer_channel_close_with_cleanup(slot.channel, &channelDrained, &drained);
    drained.wait();
    slot.channel = 0;
}

fn release(slot: *Slot) void {
    drainChannel(slot);
    gossamer_destroy(slot.view);
    gtk.g_object_unref(slot.window.?);
    slot.window = null;
    slot.view = 0;
}

fn session(data: ?*anyopaque) *Host {
    const env: *launcher.HostEnv = @ptrCast(@alignCast(data.?));
    return &env.frames;
}

fn trap(message: []const u8) ?*wasm.wasm_trap_t {
    return wasm.wasmtime_trap_new(message.ptr, message.len);
}

fn setInt(result: [*c]wasm.wasmtime_val_t, value: i32) void {
    result[0] = .{ .kind = wasm.WASMTIME_I32, .of = .{ .i32 = value } };
}

fn open(data: ?*anyopaque, _: ?*wasm.wasmtime_caller_t, args: [*c]const wasm.wasmtime_val_t, _: usize, results: [*c]wasm.wasmtime_val_t, _: usize) callconv(.c) ?*wasm.wasm_trap_t {
    const host = session(data);
    const id = args[0].of.i32;
    if (id < 1 or id > host.slots.len) return trap("invalid frame slot");
    const slot = &host.slots[@intCast(id - 1)];
    if (slot.opened) return trap("frame slot already acquired");
    if (gtk.gtk_init_check(null, null) == 0) return trap("GTK display unavailable");
    const title: [*:0]const u8 = if (id == 1) "Gossamer Ephapax Frame 1" else "Gossamer Ephapax Frame 2";
    const view: u64 = if (host.project) |project|
        project.createView(id) catch return trap("project WebKit view acquisition failed")
    else
        @intFromPtr(gossamer_create_ex(title, 360, 220, 0, 0, 0, 0, 1, 1, 0, 1) orelse
            return trap("WebKit view acquisition failed"));
    const window = gossamer_frame_gtk_widget(view) orelse {
        gossamer_destroy(view);
        return trap("GTK toplevel unavailable");
    };
    _ = gtk.g_object_ref(window);
    slot.* = .{ .window = window, .view = view, .opened = true, .slot_id = id };
    // Prevent the default GTK destroy so the guest can drain IPC before
    // retiring the native view. The GTK guard handler still runs first.
    _ = gtk.g_signal_connect_data(window, "delete-event", @ptrCast(&onCloseRequest), host, null, 0);
    std.debug.print("frame host: open {d}\n", .{id});
    setInt(results, id);
    return null;
}

fn onCloseRequest(window: *gtk.GtkWidget, _: ?*anyopaque, data: *anyopaque) callconv(.c) c_int {
    const host: *Host = @ptrCast(@alignCast(data));
    for (&host.slots) |*slot| {
        if (slot.window != window) continue;
        queueClose(host, slot.slot_id);
        break;
    }
    return 1;
}

fn ping(_: [*:0]const u8, data: ?*anyopaque) callconv(.c) [*:0]const u8 {
    const slot: *const Slot = @ptrCast(@alignCast(data.?));
    return if (slot.slot_id == 1) "1" else "2";
}

fn updateTitle(view: *gtk.WebKitWebView, _: *gtk.GParamSpec, data: *anyopaque) callconv(.c) void {
    const slot: *const Slot = @ptrCast(@alignCast(data));
    const response = gtk.webkit_web_view_get_title(view) orelse return;
    var buffer: [96]u8 = undefined;
    const title = std.fmt.bufPrintZ(&buffer, "Gossamer Ephapax Frame {d} | {s}", .{ slot.slot_id, std.mem.span(response) }) catch return;
    _ = gossamer_set_title(slot.view, title.ptr);
}

fn openChannel(data: ?*anyopaque, _: ?*wasm.wasmtime_caller_t, args: [*c]const wasm.wasmtime_val_t, _: usize, results: [*c]wasm.wasmtime_val_t, _: usize) callconv(.c) ?*wasm.wasm_trap_t {
    const host = session(data);
    const id = args[0].of.i32;
    if (id < 1 or id > host.slots.len) return trap("invalid channel slot");
    const slot = &host.slots[@intCast(id - 1)];
    if (slot.view == 0 or slot.closed) return trap("channel requires an open view");
    if (slot.channel_opened) return trap("channel already acquired");
    slot.channel = gossamer_channel_open(slot.view);
    if (slot.channel == 0) return trap("IPC channel acquisition failed");
    slot.channel_opened = true;
    if (host.project) |project| {
        project.configureView(slot.slot_id, slot.view, slot.channel) catch return trap("project WebKit load failed");
    } else {
        if (gossamer_channel_bind_async(slot.channel, "frame_ping", &ping, slot) != 0)
            return trap("IPC channel binding failed");
        const webview = gtk.g_object_get_data(@ptrCast(slot.window.?), "gossamer-webview") orelse return trap("WebKit widget unavailable");
        _ = gtk.g_signal_connect_data(webview, "notify::title", @ptrCast(&updateTitle), slot, null, 0);
        if (gossamer_load_html(slot.view, content) != 0) return trap("WebKit load failed");
    }
    std.debug.print("frame host: channel open {d}\n", .{id});
    setInt(results, channel_base + id);
    return null;
}

fn closeChannel(data: ?*anyopaque, _: ?*wasm.wasmtime_caller_t, args: [*c]const wasm.wasmtime_val_t, _: usize, _: [*c]wasm.wasmtime_val_t, _: usize) callconv(.c) ?*wasm.wasm_trap_t {
    const host = session(data);
    const token = args[0].of.i32;
    if (token <= channel_base or token > channel_base + host.slots.len) return trap("invalid channel lease");
    const id = token - channel_base;
    const slot = &host.slots[@intCast(id - 1)];
    if (slot.channel == 0) return trap("stale channel lease");
    if (host.outstanding != id) return trap("channel lease does not match the close event");
    drainChannel(slot);
    std.debug.print("frame host: channel drained {d}\n", .{id});
    return null;
}

fn queueClose(host: *Host, id: i32) void {
    const slot = &host.slots[@intCast(id - 1)];
    if (slot.closed) return;
    slot.closed = true;
    host.close_order[host.observed] = id;
    host.observed += 1;
}

fn onIntent(data: ?*anyopaque, intent: c_int) callconv(.c) void {
    const host: *Host = @ptrCast(@alignCast(data.?));
    if (intent == 1 or intent == 2) {
        queueClose(host, intent);
    } else {
        host.intent = intent;
    }
}

fn activate(data: ?*anyopaque, _: ?*wasm.wasmtime_caller_t, _: [*c]const wasm.wasmtime_val_t, _: usize, _: [*c]wasm.wasmtime_val_t, _: usize) callconv(.c) ?*wasm.wasm_trap_t {
    const host = session(data);
    if (host.native_pair != null or host.slots[0].channel == 0 or host.slots[1].channel == 0)
        return trap("pair effects require two live channel leases");
    host.native_pair = gossamer_frame_gtk_start(host.slots[0].view, host.slots[1].view, &onIntent, host) orelse
        return trap("pair effects require two visible decorated GTK/X11 views");
    return null;
}

fn nextLayoutEvent(data: ?*anyopaque, _: ?*wasm.wasmtime_caller_t, _: [*c]const wasm.wasmtime_val_t, _: usize, results: [*c]wasm.wasmtime_val_t, _: usize) callconv(.c) ?*wasm.wasm_trap_t {
    const host = session(data);
    if (host.native_pair == null or host.offered != null or host.outstanding != null or host.drained())
        return trap("layout event requested outside an idle pair");
    while (host.delivered == host.observed and host.intent == null) _ = gtk.g_main_context_iteration(null, 1);
    if (host.delivered != host.observed) {
        const id = offerClose(host);
        setInt(results, id);
    } else {
        const event = host.intent.?;
        host.intent = null;
        host.offered = event;
        setInt(results, event);
    }
    return null;
}

fn acknowledgeLayout(data: ?*anyopaque, _: ?*wasm.wasmtime_caller_t, args: [*c]const wasm.wasmtime_val_t, _: usize, results: [*c]wasm.wasmtime_val_t, _: usize) callconv(.c) ?*wasm.wasm_trap_t {
    const host = session(data);
    const native = host.native_pair orelse return trap("frame effects unavailable");
    const event = args[0].of.i32;
    const allowed = args[1].of.i32;
    if (host.offered != event or allowed < 0 or allowed > 1) return trap("layout acknowledgement does not match offered event");
    host.offered = null;
    const applied = gossamer_frame_gtk_apply(native, event, @intCast(allowed));
    std.debug.print("frame host: layout {d} allow {d} applied {d}\n", .{ event, allowed, applied });
    setInt(results, applied);
    return null;
}

fn offerClose(host: *Host) i32 {
    const id = host.close_order[host.delivered];
    host.delivered += 1;
    host.outstanding = id;
    std.debug.print("frame host: close {d}\n", .{id});
    return id;
}

fn awaitClose(data: ?*anyopaque, _: ?*wasm.wasmtime_caller_t, _: [*c]const wasm.wasmtime_val_t, _: usize, results: [*c]wasm.wasmtime_val_t, _: usize) callconv(.c) ?*wasm.wasm_trap_t {
    const host = session(data);
    if (!host.slots[0].opened or !host.slots[1].opened or host.drained())
        return trap("await requires a live frame session");
    if (host.outstanding != null) return trap("frame close must be acknowledged");
    while (host.delivered == host.observed) _ = gtk.g_main_context_iteration(null, 1);
    setInt(results, offerClose(host));
    return null;
}

fn retire(data: ?*anyopaque, _: ?*wasm.wasmtime_caller_t, args: [*c]const wasm.wasmtime_val_t, _: usize, _: [*c]wasm.wasmtime_val_t, _: usize) callconv(.c) ?*wasm.wasm_trap_t {
    const host = session(data);
    const id = args[0].of.i32;
    if (id < 1 or id > host.slots.len) return trap("invalid frame lease");
    const slot = &host.slots[@intCast(id - 1)];
    if (slot.window == null) return trap("stale frame lease");
    if (host.outstanding != id or !slot.closed) return trap("frame lease does not match the close event");
    if (slot.channel != 0) return trap("retirement requires drained IPC");
    host.releaseSlot(slot);
    host.outstanding = null;
    std.debug.print("frame host: retire {d}\n", .{id});
    return null;
}

pub const imports = [_]launcher.ImportSpec{
    .{ .name = "frame_v2_activate", .params = &.{}, .results = &.{}, .callback = &activate },
    .{ .name = "frame_v2_next", .params = &.{}, .results = &.{wasm.WASM_I32}, .callback = &nextLayoutEvent },
    .{ .name = "frame_v2_ack", .params = &.{ wasm.WASM_I32, wasm.WASM_I32 }, .results = &.{wasm.WASM_I32}, .callback = &acknowledgeLayout },
    .{ .name = "frame_v1_open", .params = &.{wasm.WASM_I32}, .results = &.{wasm.WASM_I32}, .callback = &open },
    .{ .name = "frame_v1_channel_open", .params = &.{wasm.WASM_I32}, .results = &.{wasm.WASM_I32}, .callback = &openChannel },
    .{ .name = "frame_v1_channel_close", .params = &.{wasm.WASM_I32}, .results = &.{}, .callback = &closeChannel },
    .{ .name = "frame_v1_await_close", .params = &.{}, .results = &.{wasm.WASM_I32}, .callback = &awaitClose },
    .{ .name = "frame_v1_retire", .params = &.{wasm.WASM_I32}, .results = &.{}, .callback = &retire },
};
