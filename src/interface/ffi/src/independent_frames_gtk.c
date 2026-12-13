// SPDX-License-Identifier: MPL-2.0
// Desktop-only GTK peer transport. Each CLI process keeps its own webview,
// project directory, channel, guard and capabilities. The session bus carries
// frame geometry and layout intents; GtkSocket/GtkPlug carry the live widget.
#include <gtk/gtkx.h>
#include <gdk/gdkx.h>
#include <math.h>
#include <string.h>

// Both peers must understand the geometry handoff before sharing a seam.
#define INTERFACE "dev.gossamer.Frames2"
#define OBJECT "/dev/gossamer/Frames2"
#define WIRE "(su(iiii)uuu)"
enum Message {
    HELLO,
    HERE,
    PREVIEW,
    CLEAR,
    OFFER,
    ACCEPT,
    DROP,
    MOVE,
    MERGE,
    EMBED,
    EMBEDDED,
    SPLIT,
    GONE,
    DRIVE,
    TOGGLE_DIVIDER,
    TOGGLE_FRAME,
    MESSAGE_COUNT
};
enum Edge { LEFT, RIGHT, TOP, BOTTOM };
enum Phase { IDLE, AIM, CUE, OFFERED, CLIPPED, HOSTING, EMBEDDED_GUEST };
enum Flags { AVAILABLE = 1, PIN_X = 2, PIN_Y = 4, LOCKED_SHAPE = 8, BUSY = 16 };
typedef struct {
    int x, y, w, h;
} Rect;
typedef struct {
    Rect rect;
    unsigned flags, xid;
} Neighbor;
typedef struct _Endpoint Endpoint;
typedef void (*Paint)(void *, int edge, int phase, int tab, int can_merge, int center);
typedef unsigned (*FlagsFn)(void *);
struct _Endpoint {
    GtkWidget *window, *overlay, *pane, *socket, *plug;
    GDBusConnection *bus;
    GHashTable *neighbors;
    char *partner;
    const char *display;
    guint signals, owners, timeout, advertise_idle;
    enum Phase phase;
    enum Edge edge;
    gboolean tab, changing, closing;
    Rect saved, peer_saved, last, offered;
    gboolean drives_geometry;
    int client_w, client_h, offset_x, offset_y;
    void *context;
    Paint paint;
    FlagsFn flags;
};

extern int gossamer_frame_control_key(GtkWidget *window, guint key);

static gboolean horizontal(enum Edge e) { return e == LEFT || e == RIGHT; }
static enum Edge opposite(enum Edge e) { return (enum Edge)(e ^ 1); }
static gboolean joined(Endpoint *s) { return s->phase >= CLIPPED; }
static gboolean merged(Endpoint *s) { return s->phase == HOSTING || s->phase == EMBEDDED_GUEST; }
static Rect bounds(Endpoint *s) {
    GdkWindow *g = gtk_widget_get_window(s->window);
    Rect r = {0};
    if (g) {
        gdk_window_get_origin(g, &r.x, &r.y);
        r.w = gdk_window_get_width(g);
        r.h = gdk_window_get_height(g);
    }
    return r;
}
static guint flags(Endpoint *s) {
    guint f = s->flags(s->context);
    if (!gtk_widget_get_mapped(s->window) || gtk_window_is_maximized(GTK_WINDOW(s->window)))
        f &= ~AVAILABLE;
    return f | (joined(s) ? BUSY : 0);
}
// Match D-Bus's authenticated unique sender to the X11 widget that opted
// in on this display. A session-bus name alone cannot supply an embed XID.
static GdkAtom marker(gboolean socket) {
    return gdk_atom_intern_static_string(socket ? "_GOSSAMER_FRAME_SOCKET_V1"
                                                : "_GOSSAMER_FRAME_WINDOW_V1");
}
static void mark(Endpoint *s, GtkWidget *widget, gboolean socket) {
    const gchar *name = g_dbus_connection_get_unique_name(s->bus);
    gdk_property_change(gtk_widget_get_window(widget), marker(socket), GDK_TARGET_STRING, 8,
                        GDK_PROP_MODE_REPLACE, (const guchar *)name, strlen(name));
    gdk_display_flush(gtk_widget_get_display(widget));
}
static gboolean belongs(Endpoint *s, guint xid, const char *name, gboolean socket) {
    if (!xid)
        return FALSE;
    GdkDisplay *display = gtk_widget_get_display(s->window);
    gdk_x11_display_error_trap_push(display);
    GdkWindow *w = gdk_x11_window_foreign_new_for_display(display, xid);
    guchar *value = NULL;
    gint format = 0, length = 0;
    gboolean ok = w &&
                  gdk_property_get(w, marker(socket), GDK_TARGET_STRING, 0, 256, FALSE, NULL,
                                   &format, &length, &value) &&
                  format == 8 && length == (gint)strlen(name) && memcmp(value, name, length) == 0;
    if (w)
        g_object_unref(w);
    g_free(value);
    int error = gdk_x11_display_error_trap_pop(display);
    return ok && !error;
}
static void send_msg(Endpoint *s, const char *to, enum Message op, Rect r, enum Edge edge,
                     guint socket) {
    if (!s->bus)
        return;
    if (op == HELLO || op == HERE)
        socket = (guint)gdk_x11_window_get_xid(gtk_widget_get_window(s->window));
    int scale = op == GONE ? 1 : gtk_widget_get_scale_factor(s->window);
    g_dbus_connection_emit_signal(s->bus, to, OBJECT, INTERFACE, "Frame",
                                  g_variant_new(WIRE, s->display, (guint)op, r.x * scale,
                                                r.y * scale, r.w * scale, r.h * scale, (guint)edge,
                                                op == GONE ? 0u : flags(s), socket),
                                  NULL);
}
static void tell(Endpoint *s, enum Message op) {
    if (s->partner)
        send_msg(s, s->partner, op, bounds(s), s->edge, 0);
}
static void advertise(Endpoint *s) { send_msg(s, NULL, HERE, bounds(s), s->edge, 0); }
static Neighbor *peer(Endpoint *s) {
    return s->partner ? g_hash_table_lookup(s->neighbors, s->partner) : NULL;
}
static int gap(Rect a, Rect b, enum Edge e) {
    switch (e) {
    case LEFT:
        return b.x + b.w - a.x;
    case RIGHT:
        return b.x - a.x - a.w;
    case TOP:
        return b.y + b.h - a.y;
    default:
        return b.y - a.y - a.h;
    }
}
static int overlap(Rect a, Rect b, enum Edge e) {
    return horizontal(e) ? MIN(a.y + a.h, b.y + b.h) - MAX(a.y, b.y)
                         : MIN(a.x + a.w, b.x + b.w) - MAX(a.x, b.x);
}
static gboolean fits(Rect a, Rect b, enum Edge e, int tolerance) {
    return ABS(gap(a, b, e)) <= tolerance && overlap(a, b, e) >= 48;
}
static void paint_at(Endpoint *s, Rect a) {
    Neighbor *p = peer(s);
    if (!p || s->phase == IDLE || s->phase == EMBEDDED_GUEST) {
        s->paint(s->context, -1, s->phase == EMBEDDED_GUEST ? 3 : 0, 0, 0, 0);
        return;
    }
    Rect b = p->rect;
    int center = horizontal(s->edge) ? (MAX(a.y, b.y) + MIN(a.y + a.h, b.y + b.h)) / 2 - a.y
                                     : (MAX(a.x, b.x) + MIN(a.x + a.w, b.x + b.w)) / 2 - a.x;
    int mode = merged(s) ? 3 : (s->phase == CLIPPED ? 2 : 1);
    s->paint(s->context, s->edge, mode, s->tab, !((flags(s) | p->flags) & LOCKED_SHAPE), center);
}
static void paint(Endpoint *s) { paint_at(s, bounds(s)); }
static void place(Endpoint *s, int x, int y) {
    GdkWindow *w = gtk_widget_get_window(s->window);
    if (w)
        gdk_window_move(w, x, y);
}
static void adopt(GtkWidget *child, GtkWidget *container) {
    g_object_ref(child);
    gtk_container_remove(GTK_CONTAINER(gtk_widget_get_parent(child)), child);
    gtk_container_add(GTK_CONTAINER(container), child);
    g_object_unref(child);
}
int gossamer_paned_editing(GtkWidget *pane) {
    return g_object_get_data(G_OBJECT(pane), "gossamer-editing-layout") != NULL;
}
int gossamer_paned_boundary_locked(GtkWidget *pane) {
    return g_object_get_data(G_OBJECT(pane), "gossamer-locked-boundary") != NULL;
}
static gboolean can_move_handle(GtkWidget *pane) {
    return gossamer_paned_editing(pane) && !gossamer_paned_boundary_locked(pane);
}
static gboolean stop_handle_move(GtkPaned *pane, GtkScrollType scroll, gpointer data) {
    (void)scroll;
    (void)data;
    if (can_move_handle(GTK_WIDGET(pane)))
        return FALSE;
    g_signal_stop_emission_by_name(pane, "move-handle");
    return TRUE;
}
static void update_handle_input(GtkWidget *pane) {
    gboolean movable = can_move_handle(pane);
    GdkWindow *handle = gtk_paned_get_handle_window(GTK_PANED(pane));
    if (handle)
        gdk_window_set_pass_through(handle, !movable);
    gtk_widget_set_can_focus(pane, movable);
}
static void realize_handle(GtkWidget *pane, gpointer data) {
    (void)data;
    update_handle_input(pane);
}
void gossamer_paned_set_editing(GtkWidget *pane, int editing) {
    GtkStyleContext *style = gtk_widget_get_style_context(pane);
    g_object_set_data(G_OBJECT(pane), "gossamer-editing-layout", GINT_TO_POINTER(!!editing));
    if (editing)
        gtk_style_context_remove_class(style, "gossamer-layout-view");
    else
        gtk_style_context_add_class(style, "gossamer-layout-view");
    update_handle_input(pane);
}
static void keep_locked_position(GtkPaned *pane, GParamSpec *spec, gpointer data) {
    (void)spec;
    (void)data;
    int *saved = g_object_get_data(G_OBJECT(pane), "gossamer-locked-boundary");
    if (!saved) return;
    int min, max;
    g_object_get(pane, "min-position", &min, "max-position", &max, NULL);
    int position = CLAMP(*saved, min, max);
    if (gtk_paned_get_position(pane) != position)
        gtk_paned_set_position(pane, position);
}
void gossamer_paned_install_layout(GtkWidget *pane) {
    atk_object_set_name(gtk_widget_get_accessible(pane), "Merged divider");
    g_signal_connect(pane, "notify::position", G_CALLBACK(keep_locked_position), NULL);
    gtk_paned_set_wide_handle(GTK_PANED(pane), TRUE);
    g_signal_connect_after(pane, "realize", G_CALLBACK(realize_handle), NULL);
    g_signal_connect(pane, "move-handle", G_CALLBACK(stop_handle_move), NULL);
    gossamer_paned_set_editing(pane, FALSE);
}
void gossamer_paned_set_boundary_locked(GtkWidget *pane, int locked) {
    if (!!locked == gossamer_paned_boundary_locked(pane)) return;
    int *saved = NULL;
    if (locked) {
        saved = g_new(int, 1);
        *saved = gtk_paned_get_position(GTK_PANED(pane));
    }
    g_object_set_data_full(G_OBJECT(pane), "gossamer-locked-boundary", saved, g_free);
    update_handle_input(pane);
}
GtkWidget *gossamer_neighbors_pane(Endpoint *s) {
    return s->pane;
}
static void cancel_timeout(Endpoint *s) {
    if (s->timeout) {
        g_source_remove(s->timeout);
        s->timeout = 0;
    }
}
static void forget(Endpoint *s) {
    cancel_timeout(s);
    g_clear_pointer(&s->partner, g_free);
    s->phase = IDLE;
    s->drives_geometry = FALSE;
}
static void restore(Endpoint *s) {
    if (s->changing)
        return;
    s->changing = TRUE;
    if (s->pane) {
        Rect current = bounds(s);
        GtkWidget *pane = s->pane;
        s->pane = NULL;
        s->socket = NULL;
        g_object_ref(s->overlay);
        gtk_container_remove(GTK_CONTAINER(pane), s->overlay);
        gtk_widget_destroy(pane);
        gtk_container_add(GTK_CONTAINER(s->window), s->overlay);
        g_object_unref(s->overlay);
        gtk_window_resize(GTK_WINDOW(s->window), s->client_w, s->client_h);
        place(s, current.x, current.y);
    }
    if (s->plug) {
        GtkWidget *plug = s->plug;
        s->plug = NULL;
        adopt(s->overlay, s->window);
        gtk_widget_destroy(plug);
        gtk_widget_show(s->window);
        gtk_window_resize(GTK_WINDOW(s->window), s->client_w, s->client_h);
        place(s, s->saved.x, s->saved.y);
    }
    forget(s);
    s->changing = FALSE;
    paint(s);
    advertise(s);
}
void gossamer_neighbors_detach(Endpoint *s) {
    if (!s || s->changing || s->phase == IDLE)
        return;
    if (s->phase == HOSTING) {
        Rect r = bounds(s);
        Rect guest = s->peer_saved;
        guest.x += r.x - s->saved.x;
        guest.y += r.y - s->saved.y;
        send_msg(s, s->partner, SPLIT, guest, s->edge, 0);
    } else
        tell(s, DROP);
    restore(s);
}
static gboolean expired(gpointer data) {
    Endpoint *s = data;
    s->timeout = 0;
    gossamer_neighbors_detach(s);
    return G_SOURCE_REMOVE;
}
static void deadline(Endpoint *s) {
    cancel_timeout(s);
    s->timeout = g_timeout_add_seconds(3, expired, s);
}
static gboolean plug_lost(GtkWidget *w, GdkEvent *e, Endpoint *s) {
    (void)e;
    if (w == s->plug && !s->changing)
        gossamer_neighbors_detach(s);
    return TRUE;
}
static gboolean socket_lost(GtkSocket *socket, Endpoint *s) {
    if (GTK_WIDGET(socket) == s->socket && !s->changing)
        gossamer_neighbors_detach(s);
    return TRUE;
}
static void host_merge(Endpoint *s) {
    Neighbor *p = peer(s);
    if (!p || s->phase != CLIPPED || ((p->flags | flags(s)) & LOCKED_SHAPE))
        return;
    // The left/top window hosts the divider, regardless of which seam was used.
    if (s->edge == LEFT || s->edge == TOP) {
        tell(s, MERGE);
        return;
    }
    s->saved = bounds(s);
    s->peer_saved = p->rect;
    gtk_window_get_size(GTK_WINDOW(s->window), &s->client_w, &s->client_h);
    s->phase = HOSTING;
    s->changing = TRUE;
    gboolean h = horizontal(s->edge);
    s->pane = gtk_paned_new(h ? GTK_ORIENTATION_HORIZONTAL : GTK_ORIENTATION_VERTICAL);
    gossamer_paned_install_layout(s->pane);
    adopt(s->overlay, s->pane);
    s->socket = gtk_socket_new();
    gtk_paned_pack2(GTK_PANED(s->pane), s->socket, TRUE, TRUE);
    gtk_container_add(GTK_CONTAINER(s->window), s->pane);
    gtk_widget_show(s->pane);
    gtk_widget_show(s->socket);
    g_signal_connect(s->socket, "plug-removed", G_CALLBACK(socket_lost), s);
    gtk_window_resize(GTK_WINDOW(s->window), h ? s->client_w + p->rect.w : s->client_w,
                      h ? s->client_h : s->client_h + p->rect.h);
    gtk_paned_set_position(GTK_PANED(s->pane), h ? s->client_w : s->client_h);
    s->changing = FALSE;
    mark(s, s->socket, TRUE);
    send_msg(s, s->partner, EMBED, s->saved, s->edge,
             (guint)gtk_socket_get_id(GTK_SOCKET(s->socket)));
    deadline(s);
    paint(s);
}
static gboolean plug_key(GtkWidget *widget, GdkEventKey *event, Endpoint *s) {
    (void)widget;
    if ((event->state & (GDK_CONTROL_MASK | GDK_MOD1_MASK)) != (GDK_CONTROL_MASK | GDK_MOD1_MASK))
        return FALSE;
    switch (event->keyval) {
    case GDK_KEY_k: return gossamer_frame_control_key(s->window, GDK_KEY_k);
    case GDK_KEY_s: gossamer_neighbors_detach(s); break;
    case GDK_KEY_l: tell(s, TOGGLE_DIVIDER); break;
    case GDK_KEY_f: tell(s, TOGGLE_FRAME); break;
    default: return FALSE;
    }
    return TRUE;
}
extern void gossamer_shutter_keys(GtkWidget *, GtkAccelGroup *);
static void guest_merge(Endpoint *s, guint xid) {
    if (s->phase != CLIPPED || !xid || (flags(s) & LOCKED_SHAPE)) {
        tell(s, DROP);
        restore(s);
        return;
    }
    s->changing = TRUE;
    s->saved = bounds(s);
    gtk_window_get_size(GTK_WINDOW(s->window), &s->client_w, &s->client_h);
    s->plug = gtk_plug_new(xid);
    GtkAccelGroup *shortcuts = g_object_get_data(G_OBJECT(s->window), "gossamer-frame-shortcuts");
    if (shortcuts) {
        gtk_window_add_accel_group(GTK_WINDOW(s->plug), shortcuts);
        gossamer_shutter_keys(s->plug, shortcuts);
    }
    g_signal_connect(s->plug, "delete-event", G_CALLBACK(plug_lost), s);
    g_signal_connect(s->plug, "key-press-event", G_CALLBACK(plug_key), s);
    adopt(s->overlay, s->plug);
    gtk_widget_show(s->plug);
    s->phase = EMBEDDED_GUEST;
    gtk_widget_hide(s->window);
    s->changing = FALSE;
    tell(s, EMBEDDED);
    paint(s);
}
static void choose(Endpoint *s, const char *name, enum Edge e, enum Phase phase, gboolean tab) {
    if (g_strcmp0(s->partner, name) != 0) {
        g_free(s->partner);
        s->partner = g_strdup(name);
    }
    s->edge = e;
    s->phase = phase;
    s->tab = tab;
}
static void on_signal(GDBusConnection *bus, const gchar *sender, const gchar *path,
                      const gchar *iface, const gchar *signal, GVariant *value, gpointer data) {
    (void)path;
    (void)iface;
    (void)signal;
    Endpoint *s = data;
    if (s->closing || !sender || !strcmp(sender, g_dbus_connection_get_unique_name(bus)) ||
        !g_variant_is_of_type(value, G_VARIANT_TYPE(WIRE)))
        return;
    const char *display;
    guint op, edge, f, xid;
    Rect r;
    g_variant_get(value, "(&su(iiii)uuu)", &display, &op, &r.x, &r.y, &r.w, &r.h, &edge, &f, &xid);
    if (strcmp(display, s->display) || edge > BOTTOM || op >= MESSAGE_COUNT)
        return;
    // Only bounded desktop geometry crosses the wire. Ignore malformed offers.
    if (r.x < -1000000 || r.x > 1000000 || r.y < -1000000 || r.y > 1000000 || r.w < 0 ||
        r.w > 1000000 || r.h < 0 || r.h > 1000000)
        return;
    const int scale = gtk_widget_get_scale_factor(s->window);
    r = (Rect){r.x / scale, r.y / scale, r.w / scale, r.h / scale};
    gboolean match = g_strcmp0(sender, s->partner) == 0;
    Neighbor *p = g_hash_table_lookup(s->neighbors, sender);
    if (op == GONE) {
        if (match)
            restore(s);
        g_hash_table_remove(s->neighbors, sender);
        return;
    }
    if (op == HERE || op == HELLO) {
        if ((!p || p->xid != xid) && !belongs(s, xid, sender, FALSE))
            return;
        if (!p) {
            p = g_new0(Neighbor, 1);
            g_hash_table_insert(s->neighbors, g_strdup(sender), p);
        }
        p->xid = xid;
        p->rect = r;
        p->flags = f;
        if (op == HELLO)
            send_msg(s, sender, HERE, bounds(s), s->edge, 0);
        if (match)
            paint(s);
        return;
    }
    if (!p)
        return;
    Rect a = bounds(s);
    if (op == PREVIEW || op == OFFER) {
        if (!(flags(s) & AVAILABLE) || !(f & AVAILABLE) ||
            (s->phase != IDLE && !(match && s->phase == CUE)) || !fits(r, a, edge, 24)) {
            send_msg(s, sender, CLEAR, a, edge, 0);
            return;
        }
        choose(s, sender, opposite(edge), op == OFFER ? CLIPPED : CUE, FALSE);
        if (op == OFFER) {
            s->drives_geometry = FALSE;
            s->last = a;
            s->offset_x = r.x - a.x;
            s->offset_y = r.y - a.y;
            send_msg(s, sender, ACCEPT, a, s->edge, 0);
            advertise(s);
        }
        paint(s);
        return;
    }
    if (!match)
        return;
    switch (op) {
    case CLEAR:
        if (!joined(s))
            restore(s);
        break;
    case DROP:
    case SPLIT:
        if (op == SPLIT && s->phase == EMBEDDED_GUEST)
            s->saved = r;
        restore(s);
        break;
    case ACCEPT:
        if (s->phase == OFFERED) {
            cancel_timeout(s);
            s->phase = CLIPPED;
            s->last = a;
            // Use the same pair of rectangles that the accepting frame used,
            // even if the WM has already adjusted our top-level position.
            s->offset_x = r.x - s->offered.x;
            s->offset_y = r.y - s->offered.y;
            s->drives_geometry = TRUE;
            advertise(s);
            paint(s);
        }
        break;
    case TOGGLE_DIVIDER:
    case TOGGLE_FRAME:
        if (s->phase == HOSTING) gossamer_frame_control_key(s->window, op == TOGGLE_FRAME ? GDK_KEY_f : GDK_KEY_l);
        break;
    case DRIVE:
        if (s->phase == CLIPPED)
            s->drives_geometry = FALSE;
        break;
    case MOVE:
        if (s->phase == CLIPPED && !s->drives_geometry) {
            guint lock = flags(s);
            int x = (lock & PIN_X) ? a.x : r.x;
            int y = (lock & PIN_Y) ? a.y : r.y;
            if (x != a.x || y != a.y)
                place(s, x, y);
        }
        break;
    case MERGE:
        if (s->edge == RIGHT || s->edge == BOTTOM)
            host_merge(s);
        break;
    case EMBED:
        if (s->phase == CLIPPED && (s->edge == LEFT || s->edge == TOP) &&
            belongs(s, xid, sender, TRUE))
            guest_merge(s, xid);
        break;
    case EMBEDDED:
        if (s->phase == HOSTING)
            cancel_timeout(s);
        break;
    default:
        break;
    }
}
static void owner_changed(GDBusConnection *bus, const gchar *sender, const gchar *path,
                          const gchar *iface, const gchar *signal, GVariant *value, gpointer data) {
    (void)bus;
    (void)sender;
    (void)path;
    (void)iface;
    (void)signal;
    Endpoint *s = data;
    const char *name, *old, *next;
    g_variant_get(value, "(&s&s&s)", &name, &old, &next);
    if (*next || !g_hash_table_contains(s->neighbors, name))
        return;
    if (g_strcmp0(name, s->partner) == 0)
        restore(s);
    g_hash_table_remove(s->neighbors, name);
}
// The follower advertises its actual position, including WM corrections.
// Only the frame receiving a local geometry gesture/command drives the seam.
void gossamer_neighbors_begin_geometry(Endpoint *s) {
    if (s->phase == CLIPPED && !s->drives_geometry) {
        s->drives_geometry = TRUE;
        s->last = bounds(s);
        tell(s, DRIVE);
    }
}
static gboolean broadcast_geometry(gpointer data) {
    Endpoint *s = data;
    s->advertise_idle = 0;
    if (s->closing || s->changing)
        return G_SOURCE_REMOVE;
    Rect a = bounds(s);
    Neighbor *p = peer(s);
    // MOVE only places a window. A real resize (including a WM border drag)
    // can therefore take control even when it starts on the follower.
    gboolean resized = a.w != s->last.w || a.h != s->last.h;
    gboolean changed = resized || a.x != s->last.x || a.y != s->last.y;
    if (resized)
        gossamer_neighbors_begin_geometry(s);
    if (s->phase == CLIPPED && p && s->drives_geometry && changed) {
        Rect b = p->rect;
        b.x = a.x + s->offset_x;
        b.y = a.y + s->offset_y;
        if (s->edge == RIGHT)
            b.x = a.x + a.w;
        if (s->edge == BOTTOM)
            b.y = a.y + a.h;
        if (s->edge == LEFT)
            b.x = a.x - b.w;
        if (s->edge == TOP)
            b.y = a.y - b.h;
        send_msg(s, s->partner, MOVE, b, s->edge, 0);
    }
    // A resize can change the midpoint of the shared edge even when the
    // companion stays put and has no new geometry to advertise.
    if (s->phase == CLIPPED && changed)
        paint_at(s, a);
    s->last = a;
    advertise(s);
    return G_SOURCE_REMOVE;
}
void gossamer_neighbors_changed(Endpoint *s) {
    if (!s->closing && !s->advertise_idle)
        s->advertise_idle = g_idle_add(broadcast_geometry, s);
}
static void mapped(GtkWidget *w, Endpoint *s) {
    (void)w;
    gossamer_neighbors_changed(s);
}
unsigned gossamer_neighbors_pins(Endpoint *s) {
    Neighbor *p = peer(s);
    return s->phase == CLIPPED && p ? p->flags & (PIN_X | PIN_Y) : 0;
}
int gossamer_neighbors_merged(Endpoint *s) { return merged(s); }
int gossamer_neighbors_drag(Endpoint *s, int x, int y, int w, int h, gboolean drop) {
    if (joined(s) || s->phase == OFFERED)
        return y;
    Rect a = {x, y, w, h};
    const char *best = NULL;
    enum Edge edge = LEFT;
    int distance = 23;
    GHashTableIter it;
    gpointer k, v;
    g_hash_table_iter_init(&it, s->neighbors);
    while (g_hash_table_iter_next(&it, &k, &v)) {
        Neighbor *p = v;
        if (!(p->flags & AVAILABLE) || (p->flags & BUSY))
            continue;
        for (enum Edge e = LEFT; e <= BOTTOM; e++) {
            int d = ABS(gap(a, p->rect, e));
            gboolean prior = g_strcmp0(s->partner, k) == 0 && s->edge == e;
            if (d >= distance || !fits(a, p->rect, e, prior ? 22 : 14))
                continue;
            if (d && (flags(s) & (horizontal(e) ? PIN_X : PIN_Y)))
                continue;
            best = k;
            edge = e;
            distance = d;
        }
    }
    if (s->partner && g_strcmp0(s->partner, best) != 0) {
        tell(s, CLEAR);
        forget(s);
    }
    if (best) {
        choose(s, best, edge, AIM, TRUE);
        if (drop || !horizontal(edge)) {
            Rect b = peer(s)->rect;
            if (horizontal(edge))
                a.x += gap(a, b, edge);
            else
                a.y += gap(a, b, edge);
        }
        if (drop) {
            place(s, a.x, a.y);
            s->offered = a;
            s->phase = OFFERED;
            send_msg(s, best, OFFER, a, edge, 0);
            deadline(s);
        } else
            send_msg(s, best, PREVIEW, a, edge, 0);
    }
    paint_at(s, a);
    return a.y;
}
void gossamer_neighbors_action(Endpoint *s, int intent) {
    if (intent == 5)
        host_merge(s);
    else if ((intent == 4 && s->phase == CLIPPED) || (intent == 6 && merged(s)) || intent == 7)
        gossamer_neighbors_detach(s);
}
Endpoint *gossamer_neighbors_new(GtkWidget *window, GtkWidget *overlay, void *context,
                                 Paint paint_cb, FlagsFn flags_cb) {
    if (!GDK_IS_X11_DISPLAY(gtk_widget_get_display(window)))
        return NULL;
    GDBusConnection *bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (!bus)
        return NULL;
    Endpoint *s = g_new0(Endpoint, 1);
    s->window = g_object_ref(window);
    s->overlay = overlay;
    s->context = context;
    s->paint = paint_cb;
    s->flags = flags_cb;
    s->display = gdk_display_get_name(gtk_widget_get_display(window));
    s->bus = bus;
    s->neighbors = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, g_free);
    s->signals = g_dbus_connection_signal_subscribe(bus, NULL, INTERFACE, "Frame", OBJECT, NULL, 0,
                                                    on_signal, s, NULL);
    s->owners = g_dbus_connection_signal_subscribe(
        bus, "org.freedesktop.DBus", "org.freedesktop.DBus", "NameOwnerChanged",
        "/org/freedesktop/DBus", NULL, 0, owner_changed, s, NULL);
    g_signal_connect(window, "map", G_CALLBACK(mapped), s);
    g_signal_connect(window, "unmap", G_CALLBACK(mapped), s);
    mark(s, window, FALSE);
    s->last = bounds(s);
    send_msg(s, NULL, HELLO, s->last, LEFT, 0);
    return s;
}
void gossamer_neighbors_free(Endpoint *s) {
    s->closing = TRUE;
    send_msg(s, NULL, GONE, (Rect){0}, LEFT, 0);
    g_dbus_connection_signal_unsubscribe(s->bus, s->signals);
    g_dbus_connection_signal_unsubscribe(s->bus, s->owners);
    if (s->advertise_idle)
        g_source_remove(s->advertise_idle);
    cancel_timeout(s);
    g_hash_table_unref(s->neighbors);
    g_free(s->partner);
    g_signal_handlers_disconnect_by_data(s->window, s);
    g_object_unref(s->window);
    g_object_unref(s->bus);
    g_free(s);
}
