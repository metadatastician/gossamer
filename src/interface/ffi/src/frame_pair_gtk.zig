// SPDX-License-Identifier: MPL-2.0
//! An opt-in two-window GTK session. The two handles and their channels stay
//! with their original webviews throughout a clip, merge or split.
const std = @import("std");
const gtk = @import("webview_gtk.zig");
const c = gtk.c;
const Handle = @import("main.zig").GossamerHandle;
const Widget = *c.GtkWidget;
const Pins = @import("shutter_gtk.zig").Pins;
extern fn gossamer_pins_pair(*Pins, *Pins) void;
extern fn gossamer_pins_unpair(*Pins) void;
extern fn gossamer_detach_closing_pane(Widget, Widget) void;
const Point = struct { x: c_int, y: c_int };
const Size = struct { w: c_int, h: c_int };
const Rect = struct { x: c_int, y: c_int, w: c_int, h: c_int };
const Edge = enum {
    left,
    right,
    top,
    bottom,
    fn opposite(e: Edge) Edge {
        return switch (e) {
            .left => .right,
            .right => .left,
            .top => .bottom,
            .bottom => .top,
        };
    }
    fn horizontal(e: Edge) bool {
        return e == .left or e == .right;
    }
};
pub const Intent = enum(c_int) { clip = 3, unclip = 4, merge = 5, split = 6, reset = 7, lock_boundary = 8, unlock_boundary = 9 };
pub const IntentFn = *const fn (?*anyopaque, c_int) callconv(.c) void;

// A plain run owns one frame and discovers other CLI processes on the
// session bus. The explicit paired launcher keeps its Ephapax intent path.
const Endpoint = opaque {};
extern fn gossamer_frame_control_key(window: Widget, keyval: c_uint) c_int;
extern fn gossamer_frame_controls_install(window: Widget, menu_box: Widget, overlay: Widget, boundary_check: Widget) void;
extern fn gossamer_neighbors_new(w: Widget, overlay: Widget, context: *Frame, paint: *const fn (*Frame, c_int, c_int, c_int, c_int, c_int) callconv(.c) void, flags: *const fn (*Frame) callconv(.c) c_uint) ?*Endpoint;
extern fn gossamer_neighbors_free(e: *Endpoint) void;
extern fn gossamer_neighbors_begin_geometry(e: *Endpoint) void;
extern fn gossamer_neighbors_changed(e: *Endpoint) void;
extern fn gossamer_neighbors_pins(e: *Endpoint) c_uint;
extern fn gossamer_neighbors_merged(e: *Endpoint) c_int;
extern fn gossamer_neighbors_pane(e: *Endpoint) ?Widget;
extern fn gossamer_paned_boundary_locked(pane: Widget) c_int;
extern fn gossamer_paned_set_boundary_locked(pane: Widget, locked: c_int) void;
extern fn gossamer_paned_editing(pane: Widget) c_int;
extern fn gossamer_paned_set_editing(pane: Widget, editing: c_int) void;
extern fn gossamer_paned_install_layout(pane: Widget) void;
extern fn gossamer_neighbors_drag(e: *Endpoint, x: c_int, y: c_int, w: c_int, h: c_int, drop: c_int) c_int;
extern fn gossamer_neighbors_action(e: *Endpoint, event: c_int) void;
extern fn gossamer_neighbors_detach(e: *Endpoint) void;
const Joint = struct { leader: *Frame, edge: Edge };
const Drag = struct { root: Point, rect: Rect, size: Size, resize: ?Point };
const labels = [_][*:0]const u8{ "Lock X position", "Lock Y position", "Lock width", "Lock height", "Keep aspect ratio" };

fn connect(w: Widget, name: [*:0]const u8, callback: anytype, frame: *Frame) void {
    _ = c.g_signal_connect_data(w, name, @ptrCast(callback), frame, null, 0);
}
fn bounds(w: Widget) Rect {
    const gdk = c.gtk_widget_get_window(w);
    var x: c_int = 0;
    var y: c_int = 0;
    _ = c.gdk_window_get_origin(gdk, &x, &y);
    return .{ .x = x, .y = y, .w = c.gdk_window_get_width(gdk), .h = c.gdk_window_get_height(gdk) };
}
fn size(w: Widget) Size {
    var s: Size = undefined;
    c.gtk_window_get_size(@ptrCast(w), &s.w, &s.h);
    return s;
}
fn place(w: Widget, x: c_int, y: c_int) void {
    c.gdk_window_move(c.gtk_widget_get_window(w), x, y);
}
fn adopt(child: Widget, into: Widget) void {
    _ = c.g_object_ref(child);
    c.gtk_container_remove(@ptrCast(c.gtk_widget_get_parent(child)), child);
    c.gtk_container_add(@ptrCast(into), child);
    c.g_object_unref(child);
}
fn gap(a: Rect, b: Rect, e: Edge) c_int {
    return switch (e) {
        .right => b.x - a.x - a.w,
        .left => b.x + b.w - a.x,
        .bottom => b.y - a.y - a.h,
        .top => b.y + b.h - a.y,
    };
}
fn overlap(a: Rect, b: Rect, e: Edge) c_int {
    return if (e.horizontal()) @min(a.y + a.h, b.y + b.h) - @max(a.y, b.y) else @min(a.x + a.w, b.x + b.w) - @max(a.x, b.x);
}
// GTK measures the badge after applying its preview style. Anchor the final
// allocation to the shared x coordinate, including when the label changes size.
fn allocateStacked(overlay: Widget, child: Widget, allocation: *c.GtkAllocation, f: *Frame) callconv(.c) c_int {
    if (child != f.seam) return 0;
    const center = f.stack_center orelse return 0;
    var x: c_int = 0;
    var y: c_int = 0;
    _ = c.gtk_widget_translate_coordinates(overlay, f.window(), 0, 0, &x, &y);
    var natural: c.GtkRequisition = undefined;
    c.gtk_widget_get_preferred_size(child, null, &natural);
    const width = c.gtk_widget_get_allocated_width(overlay);
    const height = c.gtk_widget_get_allocated_height(overlay);
    allocation.* = .{
        .x = std.math.clamp(center - x - @divTrunc(natural.width, 2), 0, @max(0, width - natural.width)),
        .y = if (overlay == f.overlay) height - natural.height else 0,
        .width = natural.width,
        .height = natural.height,
    };
    return 1;
}
fn setStackCenter(f: *Frame, center: ?c_int) void {
    if (f.stack_center != center) {
        f.stack_center = center;
        c.gtk_widget_queue_allocate(c.gtk_widget_get_parent(f.seam));
    }
}
/// Place both halves at the same point on their common edge, even when
/// the frames differ in height or their title bars are offset.
fn positionSeam(f: *Frame, edge: Edge, merged: bool) void {
    const seam = f.seam;
    c.gtk_widget_set_margin_top(seam, 0);
    c.gtk_widget_set_margin_start(seam, 0);
    c.gtk_widget_set_halign(seam, switch (edge) {
        .left => c.GTK_ALIGN_START,
        .right => c.GTK_ALIGN_END,
        else => if (merged) c.GTK_ALIGN_CENTER else c.GTK_ALIGN_START,
    });
    c.gtk_widget_set_valign(seam, switch (edge) {
        .top => c.GTK_ALIGN_START,
        .bottom => c.GTK_ALIGN_END,
        else => if (merged) c.GTK_ALIGN_CENTER else c.GTK_ALIGN_START,
    });
    if (!edge.horizontal() and !merged) {
        const a = bounds(f.window());
        const b = bounds(f.peer().window());
        setStackCenter(f, @divFloor(@max(a.x, b.x) + @min(a.x + a.w, b.x + b.w), 2) - a.x);
        return;
    }
    setStackCenter(f, null);
    if (merged) return;
    const a = contentBounds(f);
    const b = contentBounds(f.peer());
    var natural: c.GtkRequisition = undefined;
    c.gtk_widget_get_preferred_size(seam, null, &natural);
    const middle = @divFloor(@max(a.y, b.y) + @min(a.y + a.h, b.y + b.h), 2);
    c.gtk_widget_set_margin_top(seam, std.math.clamp(middle - a.y - @divTrunc(natural.height, 2), 0, @max(0, a.h - natural.height)));
}
fn contentBounds(f: *Frame) Rect {
    var x: c_int = 0;
    var y: c_int = 0;
    _ = c.gtk_widget_translate_coordinates(f.overlay, f.window(), 0, 0, &x, &y);
    return .{ .x = f.last.x + x, .y = f.last.y + y, .w = c.gtk_widget_get_allocated_width(f.overlay), .h = c.gtk_widget_get_allocated_height(f.overlay) };
}

pub const Session = struct {
    intent_callback: IntentFn,
    intent_context: ?*anyopaque = null,
    pending: ?Intent = null,
    style_provider: ?*c.GtkCssProvider = null,
    style_screen: ?*c.GdkScreen = null,
    frames: [2]Frame = undefined,
    preview: ?Joint = null,
    clip: ?Joint = null,
    geometry_driver: ?*Frame = null,
    pane: ?Widget = null,
    host: ?*Frame = null,
    offset: Point = .{ .x = 0, .y = 0 },

    fn notify(s: *Session, event: Intent) void {
        const cb = s.intent_callback;
        if (s.pending == null or event == .reset) {
            s.pending = event;
            cb(s.intent_context, @intFromEnum(event));
        }
    }

    pub fn apply(s: *Session, value: c_int, accepted: bool) bool {
        const event = s.pending orelse return false;
        if (@intFromEnum(event) != value) return false;
        s.pending = null;
        if (!accepted) {
            if (event == .lock_boundary or event == .unlock_boundary) {
                if (s.host) |host| syncBoundaryCheck(host);
            }
            return true;
        }
        switch (event) {
            .clip => {
                const joint = s.preview orelse return false;
                if (!joint.leader.alive()) return false;
                s.link(joint.leader, bounds(joint.leader.window()));
                return s.clip != null;
            },
            .unclip, .split => {
                s.detach();
                return true;
            },
            .merge => return mergeViews(s),
            .lock_boundary, .unlock_boundary => {
                const pane = s.pane orelse return false;
                gossamer_paned_set_boundary_locked(pane, @intFromBool(event == .lock_boundary));
                syncBoundaryCheck(s.host.?);
                return true;
            },
            .reset => return true,
        }
    }

    pub fn retire(s: *Session, index: usize) void {
        if (index >= s.frames.len or s.frames[index].retired) return;
        s.pending = null;
        const f = &s.frames[index];
        gossamer_pins_unpair(f.handle.webview.shutter.pins);
        f.stopTimer();
        f.retired = true;
        s.detach();
        f.handle.webview.frame = null;
    }

    fn releaseStyle(s: *Session) void {
        if (s.style_provider) |style| {
            c.gtk_style_context_remove_provider_for_screen(s.style_screen, @ptrCast(style));
            c.g_object_unref(style);
            s.style_provider = null;
        }
    }

    pub fn dispose(s: *Session) void {
        s.releaseStyle();
        std.heap.c_allocator.destroy(s);
    }

    fn draw(s: *Session) void {
        for (&s.frames) |*f| {
            if (!f.alive()) continue;
            const joint = s.clip orelse s.preview orelse {
                c.gtk_widget_hide(f.seam);
                c.gtk_widget_queue_draw(f.window());
                continue;
            };
            const e = if (joint.leader == f) joint.edge else joint.edge.opposite();
            // The merged seam and its Split menu appear during layout editing.
            const hide_seam = if (s.pane) |pane|
                gossamer_paned_editing(pane) == 0 or e == .left or e == .top
            else
                false;
            if (hide_seam) {
                c.gtk_widget_hide(f.seam);
                c.gtk_widget_queue_draw(f.window());
                continue;
            }
            c.gtk_widget_show(f.seam);
            showReleaseCue(f, s.clip == null, joint.leader == f, e);
            positionSeam(f, e, s.pane != null);
            c.gtk_widget_set_tooltip_text(f.seam, if (s.pane != null) "Split the two windows" else if (s.clip != null) "Clipped seam: Unclip or Merge" else null);
            c.gtk_widget_set_visible(f.unclip, @intFromBool(s.clip != null and s.pane == null));
            c.gtk_widget_set_visible(f.merge, @intFromBool(s.clip != null and s.pane == null));
            const available = !f.anyLock() and !f.peer().anyLock();
            c.gtk_widget_set_sensitive(f.merge, @intFromBool(available));
            c.gtk_widget_set_tooltip_text(f.merge, if (available) "Combine the two live views" else "Release geometry locks before merging");
            c.gtk_widget_set_visible(f.split, @intFromBool(s.pane != null));
            c.gtk_widget_set_sensitive(f.seam, @intFromBool(s.clip != null));
            c.gtk_widget_show(f.seam);
            c.gtk_widget_queue_draw(f.window());
        }
    }
    fn link(s: *Session, f: *Frame, a: Rect) void {
        const j = s.preview orelse return;
        const b = bounds(f.peer().window());
        const d = gap(a, b, j.edge);
        if (!f.canJoin() or @abs(d) > 22 or overlap(a, b, j.edge) < 48) {
            s.preview = null;
            s.draw();
            return;
        }
        var target = a;
        if (j.edge.horizontal()) target.x += d else target.y += d;
        place(f.window(), target.x, target.y);
        s.offset = .{ .x = b.x - target.x, .y = b.y - target.y };
        s.clip = j;
        s.geometry_driver = f;
        s.preview = null;
        f.last = target;
        f.peer().last = b;
        s.draw();
    }
    fn detach(s: *Session) void {
        if (s.pane != null) s.separate();
        s.clip = null;
        s.preview = null;
        s.draw();
    }
    fn separate(s: *Session) void {
        const pane = s.pane orelse return;
        const host = s.host.?;
        const other = host.peer();
        const position = bounds(host.window());
        const dx = position.x - host.saved.x;
        const dy = position.y - host.saved.y;
        if (other.retired) {
            gossamer_detach_closing_pane(other.window(), other.content);
        } else {
            adopt(other.content, other.window());
        }
        // A closing host keeps its own subtree until GTK destroys the window.
        // Reattaching it here would publish controls already due for retirement.
        if (!host.retired) {
            _ = c.g_object_ref(host.content);
            c.gtk_container_remove(@ptrCast(pane), host.content);
            c.gtk_widget_destroy(pane);
            c.gtk_container_add(@ptrCast(host.window()), host.content);
            c.g_object_unref(host.content);
        }
        s.pane = null;
        s.host = null;
        s.clip = null;
        s.preview = null;
        for (&s.frames) |*f| {
            if (f.retired) continue;
            showMergedControls(f, false);
            showPaneControls(f, false);
            c.gtk_widget_show(f.grip);
            c.gtk_widget_show(f.window());
            c.gtk_window_resize(@ptrCast(f.window()), f.saved_size.w, f.saved_size.h);
            f.saved.x += dx;
            f.saved.y += dy;
            place(f.window(), f.saved.x, f.saved.y);
            f.last = f.saved;
        }
        s.draw();
    }
};

pub const Frame = struct {
    session: *Session,
    index: usize,
    handle: *Handle,
    overlay: Widget = undefined,
    content: Widget = undefined,
    pane_bar: Widget = undefined,
    seam: Widget = undefined,
    icon: Widget = undefined,
    cue_label: Widget = undefined,
    grip: Widget = undefined,
    locks_button: Widget = undefined,
    boundary_check: Widget = undefined,
    layout_button: Widget = undefined,
    merged_locks_visible: bool = false,
    checks: [5]Widget = undefined,
    merge: Widget = undefined,
    split: Widget = undefined,
    unclip: Widget = undefined,
    locks: struct { x: bool = false, y: bool = false, width: bool = false, height: bool = false, aspect: bool = false } = .{},
    pin: Point = .{ .x = 0, .y = 0 },
    fixed: Size = .{ .w = 0, .h = 0 },
    ratio: f64 = 1,
    last: Rect = undefined,
    saved: Rect = undefined,
    saved_size: Size = undefined,
    drag: ?Drag = null,
    timer: c_uint = 0,
    retired: bool = false,
    independent: bool = false,
    endpoint: ?*Endpoint = null,
    remote_edge: ?Edge = null,
    remote_tab: bool = false,
    stack_center: ?c_int = null,
    last_pointer: Point = .{ .x = 0, .y = 0 },
    fn window(f: *Frame) Widget {
        return f.handle.webview.window;
    }
    fn peer(f: *Frame) *Frame {
        return &f.session.frames[1 - f.index];
    }
    fn alive(f: *Frame) bool {
        return !f.retired and f.handle.webview.gtk_initialized;
    }
    fn anyLock(f: *Frame) bool {
        const locks = f.locks;
        return locks.x or locks.y or locks.width or locks.height or locks.aspect;
    }
    fn canJoin(f: *Frame) bool {
        const p = f.peer();
        return p.alive() and f.handle.guard == .free and p.handle.guard == .free and c.gtk_widget_get_mapped(p.window()) != 0 and c.gtk_widget_get_mapped(f.window()) != 0;
    }
    pub fn beginGeometry(f: *Frame) void {
        if (f.endpoint) |e| gossamer_neighbors_begin_geometry(e);
        if (f.session.clip != null) f.session.geometry_driver = f;
    }
    pub fn changed(f: *Frame) void {
        if (f.endpoint) |e| gossamer_neighbors_changed(e);
    }
    fn ownedPane(f: *Frame) ?Widget {
        if (f.endpoint) |endpoint| return gossamer_neighbors_pane(endpoint);
        return if (f.session.host == f) f.session.pane else null;
    }
    pub fn isMerged(f: *Frame) bool {
        return if (f.endpoint) |e| gossamer_neighbors_merged(e) != 0 else f.session.pane != null;
    }
    fn intent(f: *Frame, event: Intent) void {
        if (f.endpoint) |e| gossamer_neighbors_action(e, @intFromEnum(event)) else if (!f.independent) f.session.notify(event);
    }
    pub fn requestClose(f: *const Frame) void {
        f.session.intent_callback(f.session.intent_context, @intCast(f.index + 1));
    }
    pub fn releaseJoint(f: *Frame) void {
        f.drag = null;
        if (f.independent) {
            if (f.endpoint) |e| gossamer_neighbors_detach(e);
            return;
        }
        f.peer().drag = null;
        f.session.detach();
        f.session.notify(.reset);
    }
    fn stopTimer(f: *Frame) void {
        if (f.timer != 0) {
            _ = c.g_source_remove(f.timer);
            f.timer = 0;
        }
        f.drag = null;
    }
    fn previewAt(f: *Frame, a: Rect) c_int {
        const s = f.session;
        const old = s.preview;
        s.preview = null;
        if (f.canJoin()) {
            const b = bounds(f.peer().window());
            var best: u32 = 23;
            for ([_]Edge{ .right, .left, .bottom, .top }) |edge| {
                const d = gap(a, b, edge);
                const dist = @abs(d);
                const same = if (old) |j| j.leader == f and j.edge == edge else false;
                if (dist > (if (same) @as(u32, 22) else 14) or dist >= best or overlap(a, b, edge) < 48) continue;
                if (d != 0 and (if (edge.horizontal()) f.locks.x else f.locks.y)) continue;
                best = dist;
                s.preview = .{ .leader = f, .edge = edge };
            }
        }
        if (s.preview) |joint| {
            if (!joint.edge.horizontal()) return a.y + gap(a, bounds(f.peer().window()), joint.edge);
        }
        return a.y;
    }
    fn translate(f: *Frame, origin: Rect, x: c_int, y: c_int, preview: bool) Rect {
        const paired = f.session.clip != null and f.session.pane == null;
        const p = f.peer();
        const pins = if (f.endpoint) |e| gossamer_neighbors_pins(e) else 0;
        var a = origin;
        a.x = if (f.locks.x) f.pin.x else if (pins & 2 != 0 or (paired and p.locks.x)) origin.x else x;
        a.y = if (f.locks.y) f.pin.y else if (pins & 4 != 0 or (paired and p.locks.y)) origin.y else y;
        // Keep hit testing tied to the pointer. Move the native window once,
        // to the contact position while in range or to the pointer otherwise.
        const local_preview = preview and !f.independent and !paired and f.session.pane == null;
        if (local_preview) a.y = f.previewAt(a);
        if (preview) {
            if (f.endpoint) |ep| a.y = gossamer_neighbors_drag(ep, a.x, a.y, a.w, a.h, 0);
        }
        place(f.window(), a.x, a.y);
        if (paired) {
            const offset = f.session.offset;
            const sign: c_int = if (f.session.clip.?.leader == f) 1 else -1;
            const px = a.x + sign * offset.x;
            const py = a.y + sign * offset.y;
            place(p.window(), px, py);
            p.last = bounds(p.window());
            p.last.x = px;
            p.last.y = py;
        }
        f.last = a;
        if (local_preview) f.session.draw();
        return a;
    }
    pub fn constrain(f: *Frame, proposed: Size) Size {
        const lim = f.handle.webview.limits;
        var w = std.math.clamp(proposed.w, @max(lim[0], 1), lim[2]);
        var h = std.math.clamp(proposed.h, @max(lim[1], 1), lim[3]);
        if (f.locks.aspect) {
            if (f.locks.width) {
                w = f.fixed.w;
                h = @intFromFloat(@round(@as(f64, @floatFromInt(w)) / f.ratio));
            } else if (f.locks.height) {
                h = f.fixed.h;
                w = @intFromFloat(@round(@as(f64, @floatFromInt(h)) * f.ratio));
            } else {
                const cur = if (f.drag) |drag| drag.size else size(f.window());
                const preferred = if (@as(f64, @floatFromInt(@abs(h - cur.h))) * f.ratio > @as(f64, @floatFromInt(@abs(w - cur.w)))) @round(@as(f64, @floatFromInt(h)) * f.ratio) else @as(f64, @floatFromInt(w));
                const lo = @max(@as(f64, @floatFromInt(@max(1, lim[0]))), @ceil(@as(f64, @floatFromInt(@max(1, lim[1]))) * f.ratio));
                const hi = @min(@as(f64, @floatFromInt(lim[2])), @floor(@as(f64, @floatFromInt(lim[3])) * f.ratio));
                w = @intFromFloat(std.math.clamp(preferred, lo, @max(lo, hi)));
                h = @intFromFloat(@round(@as(f64, @floatFromInt(w)) / f.ratio));
            }
        }
        if (f.locks.width) w = f.fixed.w;
        if (f.locks.height) h = f.fixed.h;
        return .{ .w = w, .h = h };
    }
};
fn startDrag(f: *Frame, e: *const c.GdkEventButton, resize: ?Point) void {
    f.beginGeometry();
    f.drag = .{ .root = .{ .x = @intFromFloat(e.x_root), .y = @intFromFloat(e.y_root) }, .rect = bounds(f.window()), .size = size(f.window()), .resize = resize };
    f.last_pointer = f.drag.?.root;
    if (f.timer == 0) f.timer = c.g_timeout_add(16, &trackDrag, f);
}

fn press(widget: Widget, e: *c.GdkEventButton, f: *Frame) callconv(.c) c_int {
    if (e.button != 1 or e.type != c.GDK_BUTTON_PRESS or f.handle.guard != .free) return 0;
    const grip = widget == f.grip;
    if (grip and (f.isMerged() or c.gtk_window_get_resizable(@ptrCast(f.window())) == 0)) return 1;
    startDrag(f, e, if (grip) .{ .x = 1, .y = 1 } else null);
    c.gtk_widget_grab_focus(widget);
    return 1;
}

// Use GTK's border hit targets and cursors. XWayland may decline the
// window-manager resize request, so drive the drag through the same path
// that already keeps Gossamer's X11 frame geometry and locks in sync.
fn resizeBorder(window: Widget, event: *const anyopaque, f: *Frame) callconv(.c) c_int {
    if (gdk_event_get_event_type(event) != c.GDK_BUTTON_PRESS or
        gtk_get_event_widget(event) != window or
        gdk_event_get_window(event) == c.gtk_widget_get_window(window)) return 0;
    const e: *const c.GdkEventButton = @ptrCast(@alignCast(event));
    if (e.button != 1 or f.handle.guard != .free or c.gtk_window_get_resizable(@ptrCast(window)) == 0) return 0;

    const r = bounds(window);
    const x = @as(c_int, @intFromFloat(e.x_root)) - r.x;
    const y = @as(c_int, @intFromFloat(e.y_root)) - r.y;
    const border = gtk.resize_border_width;
    const side = edgeDirection(x, r.w, border);
    const end = edgeDirection(y, r.h, border);
    if (side == 0 and end == 0) return 0;

    var corner: c_int = border;
    c.gtk_widget_style_get(window, "decoration-resize-handle", &corner, @as(?*anyopaque, null));
    startDrag(f, e, .{
        .x = if (end != 0) edgeDirection(x, r.w, @min(corner, @divTrunc(r.w, 2))) else side,
        .y = if (side != 0) edgeDirection(y, r.h, @min(corner, @divTrunc(r.h, 2))) else end,
    });
    return 1;
}

fn edgeDirection(position: c_int, extent: c_int, span: c_int) c_int {
    if (position < span) return -1;
    if (position >= extent - span) return 1;
    return 0;
}

fn advance(f: *Frame, rx: f64, ry: f64) Rect {
    const d = f.drag.?;
    const dx = @as(c_int, @intFromFloat(rx)) - d.root.x;
    const dy = @as(c_int, @intFromFloat(ry)) - d.root.y;
    if (d.resize) |direction| {
        const shape = f.constrain(.{ .w = d.size.w + direction.x * dx, .h = d.size.h + direction.y * dy });
        c.gtk_window_resize(@ptrCast(f.window()), shape.w, shape.h);
        const x = if (direction.x < 0 and !f.locks.x) d.rect.x + d.size.w - shape.w else d.rect.x;
        const y = if (direction.y < 0 and !f.locks.y) d.rect.y + d.size.h - shape.h else d.rect.y;
        if (direction.x < 0 or direction.y < 0) place(f.window(), x, y);
        return bounds(f.window());
    }
    return f.translate(d.rect, d.rect.x + dx, d.rect.y + dy, true);
}
// On XWayland the native header and WebKit may own different input windows.
// Sample only during a pressed drag so crossing that boundary or releasing
// outside the original widget still finishes the same gesture.
fn trackDrag(data: ?*anyopaque) callconv(.c) c_int {
    const f: *Frame = @ptrCast(@alignCast(data.?));
    if (f.drag != null and f.alive()) {
        const seat = c.gdk_display_get_default_seat(c.gtk_widget_get_display(f.window()));
        const pointer = c.gdk_seat_get_pointer(seat);
        var x: c_int = 0;
        var y: c_int = 0;
        var mask: c.GdkModifierType = 0;
        _ = c.gdk_window_get_device_position(c.gdk_screen_get_root_window(c.gtk_widget_get_screen(f.window())), pointer, &x, &y, &mask);
        if (mask & c.GDK_BUTTON1_MASK == 0) {
            if (f.drag.?.resize != null) {
                // The pointer can move after the button is released but
                // before XWayland reports it. Keep the last held geometry.
                f.drag = null;
            } else {
                finish(f, @floatFromInt(f.last_pointer.x), @floatFromInt(f.last_pointer.y));
            }
        } else {
            if (f.last_pointer.x != x or f.last_pointer.y != y) {
                f.last_pointer = .{ .x = x, .y = y };
                _ = advance(f, @floatFromInt(x), @floatFromInt(y));
            }
            return 1;
        }
    }
    f.timer = 0;
    return 0;
}
fn motion(_: Widget, e: *c.GdkEventMotion, f: *Frame) callconv(.c) c_int {
    if (f.drag == null or e.state & c.GDK_BUTTON1_MASK == 0) return 0;
    f.last_pointer = .{ .x = @intFromFloat(e.x_root), .y = @intFromFloat(e.y_root) };
    _ = advance(f, e.x_root, e.y_root);
    return 1;
}
fn finish(f: *Frame, rx: f64, ry: f64) void {
    const a = advance(f, rx, ry);
    if (f.endpoint) |e| {
        if (f.drag.?.resize == null) _ = gossamer_neighbors_drag(e, a.x, a.y, a.w, a.h, 1);
    } else if (!f.independent and f.drag.?.resize == null and f.session.clip == null and f.session.preview != null)
        f.session.notify(.clip);
    f.drag = null;
}
fn release(_: Widget, e: *c.GdkEventButton, f: *Frame) callconv(.c) c_int {
    if (e.button != 1 or f.drag == null) return 0;
    finish(f, e.x_root, e.y_root);
    return 1;
}
extern fn gdk_event_get_event_type(event: *const anyopaque) c.GdkEventType;
extern fn gdk_event_get_window(event: *const anyopaque) ?*c.GdkWindow;
extern fn gtk_get_event_widget(event: *const anyopaque) ?*c.GtkWidget;
extern fn gdk_event_get_state(event: *const anyopaque, state: *c.GdkModifierType) c_int;
extern fn gdk_event_get_keyval(event: *const anyopaque, keyval: *c_uint) c_int;
fn key(_: Widget, e: *c.GdkEventKey, f: *Frame) callconv(.c) c_int {
    var keyval: c_uint = 0;
    _ = gdk_event_get_keyval(e, &keyval);
    var modifiers: c.GdkModifierType = 0;
    _ = gdk_event_get_state(e, &modifiers);
    if (modifiers & (c.GDK_CONTROL_MASK | c.GDK_MOD1_MASK) == (c.GDK_CONTROL_MASK | c.GDK_MOD1_MASK)) {
        if (gossamer_frame_control_key(f.window(), keyval) != 0) return 1;
        const intent: Intent = switch (keyval) {
            c.GDK_KEY_u => .unclip,
            c.GDK_KEY_m => .merge,
            c.GDK_KEY_s => .split,
            else => return 0,
        };
        f.intent(intent);
        return 1;
    }
    if (keyval != c.GDK_KEY_Escape or f.drag == null) return 0;
    const d = f.drag.?;
    f.drag = null;
    if (d.resize) |direction| {
        c.gtk_window_resize(@ptrCast(f.window()), d.size.w, d.size.h);
        if (direction.x < 0 or direction.y < 0) place(f.window(), d.rect.x, d.rect.y);
        return 1;
    }
    _ = f.translate(d.rect, d.rect.x, d.rect.y, false);
    if (f.endpoint) |ep| gossamer_neighbors_detach(ep) else {
        f.session.preview = null;
        f.session.draw();
    }
    return 1;
}
fn realizeResizeGrip(grip: Widget, f: *Frame) callconv(.c) void {
    if (c.gtk_window_get_resizable(@ptrCast(f.window())) == 0) return;
    const cursor = c.gdk_cursor_new_from_name(c.gtk_widget_get_display(grip), "se-resize") orelse return;
    defer c.g_object_unref(cursor);
    c.gdk_window_set_cursor(c.gtk_widget_get_window(grip), cursor);
}

fn handleDrag(widget: Widget, f: *Frame) void {
    c.gtk_widget_set_can_focus(widget, 1);
    c.gtk_widget_add_events(widget, c.GDK_BUTTON_PRESS_MASK | c.GDK_BUTTON_RELEASE_MASK | c.GDK_POINTER_MOTION_MASK | c.GDK_KEY_PRESS_MASK);
    connect(widget, "button-press-event", &press, f);
    connect(widget, "motion-notify-event", &motion, f);
    connect(widget, "button-release-event", &release, f);
    connect(widget, "key-press-event", &key, f);
}
fn toggle(button: Widget, f: *Frame) callconv(.c) void {
    const p = bounds(f.window());
    const s = size(f.window());
    for (f.checks, 0..) |b, i| if (b == button) {
        const enabled = c.gtk_toggle_button_get_active(@ptrCast(b)) != 0;
        const lock = switch (i) {
            0 => &f.locks.x,
            1 => &f.locks.y,
            2 => &f.locks.width,
            3 => &f.locks.height,
            4 => &f.locks.aspect,
            else => unreachable,
        };
        lock.* = enabled;
        switch (i) {
            0 => f.pin.x = p.x,
            1 => f.pin.y = p.y,
            2 => f.fixed.w = s.w,
            3 => f.fixed.h = s.h,
            4 => f.ratio = @as(f64, @floatFromInt(s.w)) / @as(f64, @floatFromInt(@max(1, s.h))),
            else => unreachable,
        }
        break;
    };
    // constrain() and configure-event enforce locks in client coordinates.
    // GTK geometry hints also include the client-side title bar and borders.
    if (f.independent) f.changed() else f.session.draw();
}
fn showPaneControls(f: *Frame, merged: bool) void {
    const button = f.handle.webview.transmute_button orelse return;
    const parent = c.gtk_widget_get_parent(button);
    if ((parent == f.pane_bar) == merged) return;
    if (c.gtk_menu_button_get_popover(@ptrCast(button))) |popover| c.gtk_popover_popdown(popover);
    for ([_]Widget{ button, f.handle.webview.shutter.button.?, f.handle.webview.shutter.pin_button.? }) |control| {
        _ = c.g_object_ref(control);
        c.gtk_container_remove(@ptrCast(c.gtk_widget_get_parent(control)), control);
        if (merged) {
            c.gtk_box_pack_end(@ptrCast(f.pane_bar), control, 0, 0, 0);
        } else if (control == f.handle.webview.shutter.pin_button.?) {
            c.gtk_header_bar_pack_start(@ptrCast(f.handle.webview.header.?), control);
        } else {
            c.gtk_header_bar_pack_end(@ptrCast(f.handle.webview.header.?), control);
        }
        c.g_object_unref(control);
        c.gtk_widget_show(control);
    }
    c.gtk_widget_set_visible(f.pane_bar, @intFromBool(merged));
}

fn syncBoundaryCheck(f: *Frame) void {
    const pane = f.ownedPane() orelse return;
    c.gtk_toggle_button_set_active(@ptrCast(f.boundary_check), gossamer_paned_boundary_locked(pane));
}

fn toggleBoundary(button: Widget, f: *Frame) callconv(.c) void {
    const pane = f.ownedPane() orelse return;
    const enabled = c.gtk_toggle_button_get_active(@ptrCast(button));
    if (enabled == gossamer_paned_boundary_locked(pane)) return;
    if (f.independent) {
        gossamer_paned_set_boundary_locked(pane, enabled);
        syncBoundaryCheck(f);
    } else {
        f.intent(if (enabled != 0) .lock_boundary else .unlock_boundary);
    }
}

fn toggleLayout(_: Widget, f: *Frame) callconv(.c) void {
    const pane = f.ownedPane() orelse return;
    const editing = gossamer_paned_editing(pane) == 0;
    gossamer_paned_set_editing(pane, @intFromBool(editing));
    c.gtk_button_set_label(@ptrCast(f.layout_button), if (editing) "Done editing" else "Edit layout");
    if (f.independent) {
        c.gtk_widget_set_visible(f.seam, @intFromBool(editing and f.remote_edge != null));
    } else {
        f.session.draw();
    }
}

fn showMergedControls(f: *Frame, merged_host: bool) void {
    if (f.merged_locks_visible == merged_host) return;
    f.merged_locks_visible = merged_host;
    c.gtk_widget_set_visible(f.boundary_check, @intFromBool(merged_host));
    c.gtk_widget_set_visible(f.layout_button, @intFromBool(merged_host));
    c.gtk_button_set_label(@ptrCast(f.layout_button), "Edit layout");
    c.gtk_widget_set_tooltip_text(f.locks_button, if (merged_host) "Lock the merged window or its divider" else null);
    if (merged_host) {
        syncBoundaryCheck(f);
    } else {
        // These locks belong to the merged frame, whose individual views are
        // now being restored at their original sizes.
        for (f.checks) |check| c.gtk_toggle_button_set_active(@ptrCast(check), 0);
        c.gtk_toggle_button_set_active(@ptrCast(f.boundary_check), 0);
    }
}

fn action(button: Widget, f: *Frame) callconv(.c) void {
    c.gtk_popover_popdown(@ptrCast(c.gtk_widget_get_ancestor(button, c.gtk_popover_get_type())));
    f.intent(if (button == f.unclip) .unclip else if (button == f.split) .split else .merge);
}

fn mergeViews(s: *Session) bool {
    const j = s.clip orelse return false;
    const f = j.leader;
    if (s.pane != null or !f.canJoin() or f.anyLock() or f.peer().anyLock()) return false;
    const host = if (j.edge == .right or j.edge == .bottom) j.leader else j.leader.peer();
    const other = host.peer();
    const pane = c.gtk_paned_new(if (j.edge.horizontal()) c.GTK_ORIENTATION_HORIZONTAL else c.GTK_ORIENTATION_VERTICAL) orelse return false;
    for (&s.frames) |*fr| {
        fr.saved = bounds(fr.window());
        fr.saved_size = size(fr.window());
        c.gtk_widget_hide(fr.grip);
    }
    gossamer_paned_install_layout(pane);
    adopt(host.content, pane);
    adopt(other.content, pane);
    showPaneControls(host, true);
    showPaneControls(other, true);
    c.gtk_container_add(@ptrCast(host.window()), pane);
    s.pane = pane;
    s.host = host;
    c.gtk_widget_hide(other.window());
    const a = host.saved_size;
    const b = other.saved_size;
    c.gtk_window_resize(@ptrCast(host.window()), if (j.edge.horizontal()) a.w + b.w else @max(a.w, b.w), if (j.edge.horizontal()) @max(a.h, b.h) else a.h + b.h);
    c.gtk_paned_set_position(@ptrCast(pane), if (j.edge.horizontal()) a.w else a.h);
    c.gtk_widget_show(pane);
    showMergedControls(host, true);
    s.draw();
    return true;
}
// Both edges light up only during the snap preview. Keep the instruction
// on the frame being dragged, with its glyph nearest the matching edge.
fn showReleaseCue(f: *Frame, preview: bool, dragging: bool, edge: Edge) void {
    const parent = if (edge == .top) c.gtk_window_get_titlebar(@ptrCast(f.window())) else f.overlay;
    if (c.gtk_widget_get_parent(f.seam) != parent) {
        _ = c.g_object_ref(f.seam);
        c.gtk_container_remove(@ptrCast(c.gtk_widget_get_parent(f.seam)), f.seam);
        c.gtk_overlay_add_overlay(@ptrCast(parent), f.seam);
        c.g_object_unref(f.seam);
    }
    c.gtk_overlay_set_overlay_pass_through(@ptrCast(parent), f.seam, @intFromBool(preview));
    const style = c.gtk_widget_get_style_context(f.seam);
    if (preview) c.gtk_style_context_add_class(style, "gossamer-clip-ready") else c.gtk_style_context_remove_class(style, "gossamer-clip-ready");
    // A clipped top seam remains clickable above the title's drag line.
    if (edge == .top and !preview) c.gtk_style_context_add_class(style, "top-clipped") else c.gtk_style_context_remove_class(style, "top-clipped");
    const icon_size: c_int = if (preview) 32 else if (edge == .top) 16 else 20;
    const stacked = !edge.horizontal() and preview;
    if (stacked) c.gtk_style_context_add_class(style, "stacked") else c.gtk_style_context_remove_class(style, "stacked");
    c.gtk_widget_set_size_request(f.icon, icon_size, if (stacked) 16 else icon_size);
    const box = c.gtk_widget_get_parent(f.icon);
    c.gtk_orientable_set_orientation(@ptrCast(box), if (stacked) c.GTK_ORIENTATION_VERTICAL else c.GTK_ORIENTATION_HORIZONTAL);
    c.gtk_box_set_spacing(@ptrCast(box), if (stacked) 0 else 6);
    c.gtk_widget_set_visible(f.cue_label, @intFromBool(preview and dragging));
    if (preview and dragging) {
        c.gtk_box_reorder_child(@ptrCast(box), f.icon, if (edge == .right or edge == .bottom) 1 else 0);
    }
}
// The title and content stop at the inner edge of GTK's resize border.
fn drawSeamBorder(w: Widget, cr: *c.cairo_t, f: *Frame) callconv(.c) c_int {
    if (c.gtk_widget_get_mapped(f.seam) == 0 or
        c.gtk_style_context_has_class(c.gtk_widget_get_style_context(f.seam), "stacked") == 0 or
        c.gtk_cairo_should_draw_window(cr, c.gtk_widget_get_window(w)) == 0) return 0;
    var x: c_int = 0;
    var y: c_int = 0;
    if (c.gtk_widget_translate_coordinates(f.icon, w, 0, 0, &x, &y) == 0) return 0;
    const top = c.gtk_widget_get_parent(f.seam) == c.gtk_window_get_titlebar(@ptrCast(w));
    const center = x + @divTrunc(c.gtk_widget_get_allocated_width(f.icon), 2);
    const border_y = if (top) 0 else y + c.gtk_widget_get_allocated_height(f.icon);
    const end = if (top) y else c.gtk_widget_get_allocated_height(w);
    const radius: c_int = if (top) 12 else 4;
    c.cairo_set_source_rgb(cr, 0.05, 0.40, 0.33);
    c.cairo_rectangle(cr, @floatFromInt(center - radius), @floatFromInt(border_y), @floatFromInt(2 * radius), @floatFromInt(end - border_y));
    c.cairo_fill(cr);
    return 0;
}
fn jigsaw(icon: Widget, cr: *c.cairo_t, f: *Frame) callconv(.c) c_int {
    const j = f.session.clip orelse f.session.preview;
    const tab = if (f.independent) f.remote_tab else if (j) |joint| joint.leader == f else return 0;
    const edge = if (f.independent) f.remote_edge orelse return 0 else if (tab) j.?.edge else j.?.edge.opposite();
    const width: f64 = @floatFromInt(c.gtk_widget_get_allocated_width(icon));
    const height: f64 = @floatFromInt(c.gtk_widget_get_allocated_height(icon));
    // Draw the same puzzle outline clipped at its waist in each facing window.
    if (!edge.horizontal() and c.gtk_style_context_has_class(c.gtk_widget_get_style_context(f.seam), "stacked") != 0) {
        c.cairo_translate(cr, width / 2, if (edge == .top) 0 else height);
        c.cairo_set_source_rgb(cr, 0.05, 0.40, 0.33);
        c.cairo_move_to(cr, -12, 12);
        c.cairo_line_to(cr, -12, 0);
        c.cairo_line_to(cr, -4, 0);
        c.cairo_curve_to(cr, -4, -3, -8, -5, -7, -9);
        c.cairo_curve_to(cr, -5, -16, 5, -16, 7, -9);
        c.cairo_curve_to(cr, 8, -5, 4, -3, 4, 0);
        c.cairo_line_to(cr, 12, 0);
        c.cairo_line_to(cr, 12, 12);
        c.cairo_close_path(cr);
        c.cairo_fill(cr);
        return 0;
    }
    c.cairo_translate(cr, width / 2, height / 2);
    const scale = @min(width, height) / 20;
    c.cairo_scale(cr, scale, scale);
    c.cairo_rotate(cr, switch (edge) {
        .right => 0,
        .left => std.math.pi,
        .bottom => std.math.pi / 2.0,
        .top => -std.math.pi / 2.0,
    });
    const k: f64 = if (tab) 1 else -1;
    c.cairo_set_source_rgb(cr, 0.05, 0.40, 0.33);
    c.cairo_set_line_width(cr, 2.5);
    c.cairo_move_to(cr, 0, -9);
    c.cairo_line_to(cr, 0, -4);
    c.cairo_curve_to(cr, 9 * k, -8, 9 * k, 8, 0, 4);
    c.cairo_line_to(cr, 0, 9);
    c.cairo_stroke(cr);
    return 0;
}
fn menu(button: Widget) Widget {
    const pop = c.gtk_popover_new(button);
    const box = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 2);
    c.gtk_container_add(@ptrCast(pop), box);
    c.gtk_menu_button_set_popover(@ptrCast(button), pop);
    c.gtk_widget_show(box);
    return box.?;
}
fn install(f: *Frame) void {
    const w = f.window();
    const header = f.handle.webview.header.?;
    const title = c.gtk_event_box_new();
    const label = c.gtk_label_new(null);
    c.gtk_label_set_ellipsize(@ptrCast(label), c.PANGO_ELLIPSIZE_END);
    _ = c.g_object_bind_property(w, "title", label, "label", c.G_BINDING_SYNC_CREATE);
    c.gtk_container_add(@ptrCast(title), label);
    c.gtk_widget_set_tooltip_text(title, "Drag the title toward the other window to clip");
    c.gtk_header_bar_set_custom_title(@ptrCast(header), title);
    handleDrag(title.?, f);
    c.gtk_widget_show_all(title);
    f.locks_button = c.gtk_menu_button_new().?;
    c.gtk_button_set_label(@ptrCast(f.locks_button), "Locks");
    const options = menu(f.locks_button);
    for (labels, 0..) |name, i| {
        const check = c.gtk_check_button_new_with_label(name).?;
        f.checks[i] = check;
        c.gtk_container_add(@ptrCast(options), check);
        connect(check, "toggled", &toggle, f);
    }
    f.boundary_check = c.gtk_check_button_new_with_label("Lock merge boundary").?;
    c.gtk_widget_set_no_show_all(f.boundary_check, 1);
    c.gtk_container_add(@ptrCast(options), f.boundary_check);
    connect(f.boundary_check, "toggled", &toggleBoundary, f);
    c.gtk_widget_show_all(options);
    c.gtk_header_bar_pack_start(@ptrCast(header), f.locks_button);
    c.gtk_widget_show(f.locks_button);
    f.layout_button = c.gtk_button_new_with_label("Edit layout").?;
    c.gtk_widget_set_no_show_all(f.layout_button, 1);
    c.gtk_widget_set_tooltip_text(f.layout_button, "Show the divider and split controls");
    c.gtk_header_bar_pack_start(@ptrCast(header), f.layout_button);
    connect(f.layout_button, "clicked", &toggleLayout, f);
    f.overlay = c.gtk_overlay_new().?;
    adopt(c.gtk_bin_get_child(@ptrCast(w)).?, f.overlay);
    f.content = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
    f.pane_bar = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 6).?;
    c.gtk_widget_set_no_show_all(f.pane_bar, 1);
    const pane_title = c.gtk_label_new(null);
    c.gtk_label_set_xalign(@ptrCast(pane_title), 0);
    c.gtk_label_set_ellipsize(@ptrCast(pane_title), c.PANGO_ELLIPSIZE_END);
    _ = c.g_object_bind_property(w, "title", pane_title, "label", c.G_BINDING_SYNC_CREATE);
    c.gtk_box_pack_start(@ptrCast(f.pane_bar), pane_title, 1, 1, 6);
    c.gtk_widget_show(pane_title);
    c.gtk_box_pack_start(@ptrCast(f.content), f.pane_bar, 0, 0, 0);
    c.gtk_box_pack_start(@ptrCast(f.content), f.overlay, 1, 1, 0);
    c.gtk_container_add(@ptrCast(w), f.content);
    c.gtk_widget_show(f.content);
    f.grip = c.gtk_event_box_new().?;
    c.gtk_container_add(@ptrCast(f.grip), c.gtk_label_new(" ◢ "));
    c.gtk_widget_set_halign(f.grip, c.GTK_ALIGN_END);
    c.gtk_widget_set_valign(f.grip, c.GTK_ALIGN_END);
    c.gtk_widget_set_tooltip_text(f.grip, "Resize window");
    connect(f.grip, "realize", &realizeResizeGrip, f);
    handleDrag(f.grip, f);
    c.gtk_overlay_add_overlay(@ptrCast(f.overlay), f.grip);
    c.gtk_widget_show_all(f.overlay);
    gossamer_frame_controls_install(w, options, f.overlay, f.boundary_check);
    f.seam = c.gtk_menu_button_new().?;
    f.icon = c.gtk_drawing_area_new().?;
    c.gtk_widget_set_size_request(f.icon, 20, 20);
    connect(f.icon, "draw", &jigsaw, f);
    const badge = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 6);
    f.cue_label = c.gtk_label_new("Release to clip").?;
    c.gtk_widget_set_no_show_all(f.cue_label, 1);
    c.gtk_container_add(@ptrCast(badge), f.icon);
    c.gtk_container_add(@ptrCast(badge), f.cue_label);
    c.gtk_container_add(@ptrCast(f.seam), badge);
    c.gtk_widget_show(badge);
    c.atk_object_set_name(c.gtk_widget_get_accessible(f.seam), "Window seam");
    c.gtk_widget_set_no_show_all(f.seam, 1);
    const actions = menu(f.seam);
    f.merge = c.gtk_button_new_with_label("Merge").?;
    f.split = c.gtk_button_new_with_label("Split").?;
    f.unclip = c.gtk_button_new_with_label("Unclip").?;
    for ([_]Widget{ f.unclip, f.merge, f.split }) |b| {
        c.gtk_container_add(@ptrCast(actions), b);
        connect(b, "clicked", &action, f);
    }
    c.gtk_overlay_add_overlay(@ptrCast(f.overlay), f.seam);
    connect(f.overlay, "get-child-position", &allocateStacked, f);
    connect(c.gtk_window_get_titlebar(@ptrCast(w)).?, "get-child-position", &allocateStacked, f);
    c.gtk_widget_show(f.icon);
    _ = c.g_signal_connect_data(w, "draw", @ptrCast(&drawSeamBorder), f, null, c.G_CONNECT_AFTER);
    connect(w, "event", &resizeBorder, f);
    f.handle.webview.frame = f;
    f.last = bounds(w);
}

fn reconcile(f: *Frame) void {
    const s = f.session;
    if (!f.alive() or c.gtk_widget_get_mapped(f.window()) == 0) return;
    var a = bounds(f.window());
    const previous = f.last;
    if (std.meta.eql(a, previous)) return;
    const peer = f.peer();
    // The WM also sends changes from border drags and native window commands.
    if (f.locks.x) a.x = f.pin.x;
    if (f.locks.y) a.y = f.pin.y;
    if (f.locks.width or f.locks.height or f.locks.aspect) {
        const actual = size(f.window());
        const requested = f.constrain(actual);
        if (!std.meta.eql(actual, requested)) c.gtk_window_resize(@ptrCast(f.window()), requested.w, requested.h);
    }
    if (if (s.pane == null) s.clip else null) |j| sync_peer: {
        if (!f.canJoin()) {
            s.detach();
            s.notify(.reset);
            return;
        }
        if (peer.drag != null and peer.drag.?.resize == null) return;
        if (a.w != previous.w or a.h != previous.h) s.geometry_driver = f;
        if (s.geometry_driver != f) break :sync_peer;
        const edge = if (j.leader == f) j.edge else j.edge.opposite();
        const b = bounds(peer.window());
        const sign: c_int = if (j.leader == f) 1 else -1;
        // Keep the tangential offset; use the actual resized edge for the normal.
        var px = a.x + sign * s.offset.x;
        var py = a.y + sign * s.offset.y;
        switch (edge) {
            .left => px = a.x - b.w,
            .right => px = a.x + a.w,
            .top => py = a.y - b.h,
            .bottom => py = a.y + a.h,
        }
        if (peer.locks.x) {
            a.x += peer.pin.x - px;
            px = peer.pin.x;
        }
        if (peer.locks.y) {
            a.y += peer.pin.y - py;
            py = peer.pin.y;
        }
        if ((f.locks.x and a.x != f.pin.x) or (f.locks.y and a.y != f.pin.y)) {
            // Resizing into a fixed peer would break the seam. Restore the old size.
            const actual = size(f.window());
            c.gtk_window_resize(@ptrCast(f.window()), @max(1, actual.w + previous.w - a.w), @max(1, actual.h + previous.h - a.h));
            place(f.window(), previous.x, previous.y);
            return;
        }
        if (px != b.x or py != b.y) place(peer.window(), px, py);
        peer.last = b;
        peer.last.x = px;
        peer.last.y = py;
        s.offset = .{ .x = sign * (px - a.x), .y = sign * (py - a.y) };
    }
    const actual = bounds(f.window());
    if (a.x != actual.x or a.y != actual.y) place(f.window(), a.x, a.y);
    f.last = a;
}
fn configured(_: Widget, _: *c.GdkEventConfigure, f: *Frame) callconv(.c) c_int {
    reconcile(f);
    f.changed();
    return 0;
}
fn installStyle(s: *Session, w: Widget) void {
    const style = c.gtk_css_provider_new();
    const css =
        \\window.gossamer-frame-pair, window.gossamer-frame-pair decoration { box-shadow: none; margin: 0; padding: 0; }
        \\paned.gossamer-layout-view { -GtkPaned-handle-size: 0; }
        \\paned.gossamer-layout-view > separator {
        \\  min-width: 0; min-height: 0; margin: 0; padding: 0; border: 0;
        \\  background: none; box-shadow: none;
        \\}
        \\button.top-clipped { min-height: 0; padding: 0 10px; border-width: 0 1px 1px; }
        \\button.gossamer-clip-ready:disabled {
        \\  background-image: none; background-color: #ffe17a; color: #18252a;
        \\  border: 2px solid #18252a; border-radius: 8px; padding: 4px 8px;
        \\  opacity: 1; box-shadow: none; text-shadow: none; font-weight: bold;
        \\}
        \\button.gossamer-clip-ready.stacked:disabled {
        \\  min-height: 0; padding: 0 8px; border-width: 0 1px; border-radius: 0;
        \\}
        \\button.gossamer-clip-ready:disabled label { color: #18252a; opacity: 1; }
    ;
    _ = c.gtk_css_provider_load_from_data(style, css, -1, null);
    const display_screen = c.gtk_widget_get_screen(w);
    c.gtk_style_context_add_provider_for_screen(display_screen, @ptrCast(style), c.GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
    s.style_provider = style;
    s.style_screen = display_screen;
}

fn installSession(s: *Session, a: *Handle, b: *Handle) bool {
    for ([_]*Handle{ a, b }) |h| {
        const w = h.webview.window;
        if (c.gtk_window_get_titlebar(@ptrCast(w)) == null or c.gtk_widget_get_mapped(w) == 0) return false;
        const display = c.gtk_widget_get_display(w);
        // Independent top-level placement needs X11 coordinates.
        const x11 = c.g_type_from_name("GdkX11Display");
        if (x11 == 0 or c.g_type_check_instance_is_a(@ptrCast(@alignCast(display)), x11) == 0) return false;
    }
    s.frames = .{ .{ .session = s, .index = 0, .handle = a }, .{ .session = s, .index = 1, .handle = b } };
    installStyle(s, a.webview.window);
    for (&s.frames) |*f| {
        c.gtk_style_context_add_class(c.gtk_widget_get_style_context(f.window()), "gossamer-frame-pair");
        install(f);
    }
    gossamer_pins_pair(a.webview.shutter.pins, b.webview.shutter.pins);
    // Preserve each project's requested size when both windows fit. Leave a
    // 34px drag gap and shrink the wider frame first on smaller displays.
    const screen = gtk.getScreenSize(&a.webview);
    const available: c_int = @intCast(@max(480, screen[0] -| 50));
    const max_height: c_int = @intCast(@max(180, screen[1] -| 150));
    var sizes = [_]Size{ size(a.webview.window), size(b.webview.window) };
    const half = @divTrunc(available, 2);
    sizes[0].w = @min(sizes[0].w, @max(half, available - sizes[1].w));
    sizes[1].w = @min(sizes[1].w, available - sizes[0].w);
    for (&s.frames, sizes, 0..) |*f, shape, i| {
        c.gtk_window_resize(@ptrCast(f.window()), shape.w, @min(max_height, shape.h));
        place(f.window(), if (i == 0) 8 else sizes[0].w + 42, if (i == 0) 60 else 90);
        connect(f.window(), "configure-event", &configured, f);
        connect(f.window(), "key-press-event", &key, f);
    }
    return true;
}

pub fn start(a: *Handle, b: *Handle, cb: IntentFn, context: ?*anyopaque) ?*Session {
    const s = std.heap.c_allocator.create(Session) catch return null;
    s.* = .{ .intent_callback = cb, .intent_context = context };
    if (installSession(s, a, b)) return s;
    s.dispose();
    return null;
}

fn ownFlags(f: *Frame) callconv(.c) c_uint {
    var flags: c_uint = if (f.handle.guard == .free and f.alive()) 1 else 0;
    if (f.locks.x) flags |= 2;
    if (f.locks.y) flags |= 4;
    if (f.anyLock()) flags |= 8;
    return flags;
}

fn paintNeighbor(f: *Frame, edge: c_int, phase: c_int, tab: c_int, can_merge: c_int, center: c_int) callconv(.c) void {
    if (!f.alive()) return;
    f.remote_edge = if (edge >= 0) @enumFromInt(@as(u2, @intCast(edge))) else null;
    f.remote_tab = tab != 0;
    const merged_host = f.ownedPane() != null;
    showMergedControls(f, merged_host);
    showPaneControls(f, phase == 3);
    c.gtk_widget_set_sensitive(f.locks_button, @intFromBool(phase != 3 or merged_host));
    c.gtk_widget_set_visible(f.grip, @intFromBool(phase != 3));
    const e = f.remote_edge orelse {
        c.gtk_widget_hide(f.seam);
        c.gtk_widget_queue_draw(f.window());
        return;
    };
    showReleaseCue(f, phase == 1, f.remote_tab, e);
    const editing = if (f.ownedPane()) |pane| gossamer_paned_editing(pane) != 0 else false;
    c.gtk_widget_set_visible(f.seam, @intFromBool(phase != 3 or editing));
    c.gtk_widget_set_margin_start(f.seam, 0);
    c.gtk_widget_set_margin_top(f.seam, 0);
    c.gtk_widget_set_halign(f.seam, if (e == .right) c.GTK_ALIGN_END else if (!e.horizontal() and phase == 3) c.GTK_ALIGN_CENTER else c.GTK_ALIGN_START);
    c.gtk_widget_set_valign(f.seam, if (e == .bottom) c.GTK_ALIGN_END else if (e.horizontal() and phase == 3) c.GTK_ALIGN_CENTER else c.GTK_ALIGN_START);
    setStackCenter(f, if (!e.horizontal() and phase != 3) center else null);
    if (e.horizontal() and phase != 3) {
        var x: c_int = 0;
        var y: c_int = 0;
        _ = c.gtk_widget_translate_coordinates(c.gtk_widget_get_parent(f.seam), f.window(), 0, 0, &x, &y);
        var natural: c.GtkRequisition = undefined;
        c.gtk_widget_get_preferred_size(f.seam, null, &natural);
        c.gtk_widget_set_margin_top(f.seam, @max(0, center - y - @divTrunc(natural.height, 2)));
    }
    c.gtk_widget_set_visible(f.merge, @intFromBool(phase == 2));
    c.gtk_widget_set_sensitive(f.merge, can_merge);
    c.gtk_widget_set_visible(f.unclip, @intFromBool(phase == 2));
    c.gtk_widget_set_visible(f.split, @intFromBool(phase == 3));
    c.gtk_widget_set_sensitive(f.seam, @intFromBool(phase >= 2));
    c.gtk_widget_set_tooltip_text(f.seam, if (phase == 1) null else if (phase == 2) "Clipped seam: Unclip or Merge" else "Split the two windows");
    c.gtk_widget_queue_draw(f.window());
}

fn unusedIntent(_: ?*anyopaque, _: c_int) callconv(.c) void {
    unreachable;
}

pub fn runIndependent(handle: *Handle) void {
    const state = &handle.webview;
    const w = state.window;
    const display = c.gtk_widget_get_display(w);
    const x11 = c.g_type_from_name("GdkX11Display");
    if (c.gtk_window_get_titlebar(@ptrCast(w)) == null or c.gtk_widget_get_mapped(w) == 0 or x11 == 0 or c.g_type_check_instance_is_a(@ptrCast(@alignCast(display)), x11) == 0) {
        gtk.run(state);
        return;
    }
    var session: Session = .{ .intent_callback = &unusedIntent };
    session.frames = .{ .{ .session = &session, .index = 0, .handle = handle, .independent = true }, .{ .session = &session, .index = 1, .handle = handle, .retired = true } };
    const f = &session.frames[0];
    installStyle(&session, w);
    defer session.releaseStyle();
    c.gtk_style_context_add_class(c.gtk_widget_get_style_context(w), "gossamer-frame-pair");
    install(f);
    f.endpoint = gossamer_neighbors_new(w, f.content, f, &paintNeighbor, &ownFlags);
    connect(w, "configure-event", &configured, f);
    connect(w, "key-press-event", &key, f);
    gtk.run(state);
    // Widget signal closures borrow f until GTK destroys the toplevel.
    if (state.gtk_initialized) gtk.destroy(state);
    f.stopTimer();
    if (f.endpoint) |ep| gossamer_neighbors_free(ep);
    state.frame = null;
}
