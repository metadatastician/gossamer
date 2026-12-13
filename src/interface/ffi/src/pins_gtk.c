// SPDX-License-Identifier: MPL-2.0
// A pane borrows pixels from its own WebKit viewport. The overlay is a
// sibling of the live surface, so snapshots never recursively include pins.
#include <gtk/gtk.h>
#include <webkit2/webkit2.h>
#include <math.h>

typedef struct Source Source;

struct Source {
    GtkWidget *overlay, *selector, *menu, *edit, *remove;
    WebKitWebView *view;
    GtkWidget *peer_view, *peer_region;
    Source *peer;
    gboolean selecting_for_peer;
    GList *pins;        // Pins displayed on this pane.
    GList *subscribers; // Pins borrowing this pane's pixels.
    const char *rules;
    unsigned state, timer;
    guint64 generation;
    int width, height, scale;
    GCancellable *pending;
    cairo_surface_t *image;
    GdkRectangle crop;
    double anchor_x, anchor_y;
    gboolean dragging_region, editing;
};

typedef struct {
    Source *source, *destination;
    GtkWidget *area;
    GdkRectangle crop;
    gboolean whole, dragging;
    double x, y, width, root_x, root_y;
} Pin;

typedef struct {
    Source *source;
    guint64 generation;
    int width, height;
} Ticket;

enum Event { SUBSCRIBE, LAST_REMOVED, SHUT, OPEN, RETIRE };
enum { STREAMING = 1, RETIRED = 4 };

static void step(Source *s, enum Event e) { s->state = s->rules[s->state * 6 + e] - '0'; }
static void redraw(Source *s) {
    for (GList *l = s->subscribers; l; l = l->next) {
        Pin *p = l->data;
        if (p->destination != s)
            gtk_widget_set_visible(p->area, s->image != NULL && s->state == STREAMING);
        gtk_widget_queue_draw(p->area);
    }
}
static void invalidate(Source *s) {
    ++s->generation;
    if (s->pending)
        g_cancellable_cancel(s->pending);
    g_clear_pointer(&s->image, cairo_surface_destroy);
    redraw(s);
}
static gboolean streaming(Source *s) {
    return s->state == STREAMING && gtk_widget_get_mapped(GTK_WIDGET(s->view));
}
static void snapshot_ready(GObject *view, GAsyncResult *result, gpointer data) {
    Ticket *ticket = data;
    Source *s = ticket->source;
    g_autoptr(GError) error = NULL;
    cairo_surface_t *image =
        webkit_web_view_get_snapshot_finish(WEBKIT_WEB_VIEW(view), result, &error);
    g_clear_object(&s->pending);
    if (image && streaming(s) && ticket->generation == s->generation &&
        ticket->width == gtk_widget_get_allocated_width(GTK_WIDGET(view)) &&
        ticket->height == gtk_widget_get_allocated_height(GTK_WIDGET(view))) {
        g_clear_pointer(&s->image, cairo_surface_destroy);
        // WebKit can return a device-pixel image with a unit Cairo scale.
        // Store it in GTK viewport coordinates before applying any crop.
        if (cairo_surface_get_type(image) == CAIRO_SURFACE_TYPE_IMAGE)
            cairo_surface_set_device_scale(
                image, (double)cairo_image_surface_get_width(image) / ticket->width,
                (double)cairo_image_surface_get_height(image) / ticket->height);
        s->image = image;
        redraw(s);
    } else if (image)
        cairo_surface_destroy(image);
    g_rc_box_release(s);
    g_free(ticket);
}
static gboolean capture(gpointer data) {
    Source *s = data;
    if (!streaming(s)) {
        s->timer = 0;
        return G_SOURCE_REMOVE;
    }
    if (!s->pending) {
        Ticket *ticket = g_new(Ticket, 1);
        *ticket = (Ticket){g_rc_box_acquire(s), s->generation,
                           gtk_widget_get_allocated_width(GTK_WIDGET(s->view)),
                           gtk_widget_get_allocated_height(GTK_WIDGET(s->view))};
        s->pending = g_cancellable_new();
        webkit_web_view_get_snapshot(s->view, WEBKIT_SNAPSHOT_REGION_VISIBLE,
                                     WEBKIT_SNAPSHOT_OPTIONS_NONE, s->pending, snapshot_ready,
                                     ticket);
    }
    return G_SOURCE_CONTINUE;
}
static void sync_capture(Source *s) {
    if (!streaming(s)) {
        if (s->timer) {
            g_source_remove(s->timer);
            s->timer = 0;
        }
        invalidate(s);
    } else if (!s->timer) {
        s->timer = g_timeout_add(125, capture, s);
        capture(s);
    }
}
static void mapped(GtkWidget *widget, Source *s) {
    (void)widget;
    sync_capture(s);
}
static void allocation_changed(GtkWidget *view, GtkAllocation *a, Source *s) {
    int scale = gtk_widget_get_scale_factor(view);
    if (s->width == a->width && s->height == a->height && s->scale == scale)
        return;
    s->width = a->width;
    s->height = a->height;
    s->scale = scale;
    invalidate(s);
    for (GList *l = s->subscribers; l; l = l->next) {
        Pin *p = l->data;
        if (p->destination != s && p->whole)
            gtk_widget_queue_resize(p->destination->overlay);
    }
}
static void load_changed(WebKitWebView *view, WebKitLoadEvent event, Source *s) {
    (void)view;
    if (event == WEBKIT_LOAD_STARTED || event == WEBKIT_LOAD_COMMITTED)
        invalidate(s);
}

static GdkRectangle viewport(Source *s) {
    GtkWidget *w = GTK_WIDGET(s->view);
    GdkRectangle r = {0, 0, gtk_widget_get_allocated_width(w), gtk_widget_get_allocated_height(w)};
    gtk_widget_translate_coordinates(w, s->overlay, 0, 0, &r.x, &r.y);
    return r;
}
static GdkRectangle sample_rect(Pin *p) {
    GdkRectangle view = viewport(p->source);
    view.x = view.y = 0;
    if (p->whole)
        return view;
    GdkRectangle region = {0};
    gdk_rectangle_intersect(&view, &p->crop, &region);
    return region;
}
static gboolean position(GtkOverlay *overlay, GtkWidget *child, GdkRectangle *out, Source *s) {
    (void)overlay;
    GdkRectangle v = viewport(s);
    if (child == s->selector) {
        *out = v;
        return TRUE;
    }
    Pin *p = g_object_get_data(G_OBJECT(child), "gossamer-pin");
    if (!p)
        return FALSE;
    // Use the selected aspect ratio even when a resize clips part of the crop.
    const double aspect = p->whole ? (double)MAX(1, p->source->width) / MAX(1, p->source->height)
                                   : (double)p->crop.width / p->crop.height;
    int w = CLAMP((int)(v.width * p->width), 1, MAX(1, v.width));
    int h = MAX(1, (int)(w / aspect));
    if (h > v.height) {
        h = MAX(1, v.height);
        w = MAX(1, (int)(h * aspect));
    }
    *out =
        (GdkRectangle){v.x + (int)((v.width - w) * p->x), v.y + (int)((v.height - h) * p->y), w, h};
    return TRUE;
}
static gboolean paint_pin(GtkWidget *area, cairo_t *cr, Pin *p) {
    Source *s = p->source;
    double w = gtk_widget_get_allocated_width(area), h = gtk_widget_get_allocated_height(area);
    cairo_set_source_rgb(cr, .10, .11, .12);
    cairo_paint(cr);
    GdkRectangle clip = sample_rect(p);
    if (s->image && streaming(s) && clip.width && clip.height) {
        const GdkRectangle original = p->whole ? clip : p->crop;
        cairo_save(cr);
        cairo_scale(cr, w / original.width, h / original.height);
        cairo_translate(cr, -original.x, -original.y);
        cairo_rectangle(cr, clip.x, clip.y, clip.width, clip.height);
        cairo_clip(cr);
        cairo_set_source_surface(cr, s->image, 0, 0);
        cairo_paint(cr);
        cairo_restore(cr);
    }
    gboolean editing = p->destination->editing;
    cairo_set_source_rgb(cr, editing ? .1 : .35, editing ? .65 : .35, editing ? .9 : .35);
    cairo_set_line_width(cr, gtk_widget_has_focus(area) ? 4 : 2);
    cairo_rectangle(cr, 1, 1, MAX(0, w - 2), MAX(0, h - 2));
    cairo_stroke(cr);
    return FALSE;
}
static void move_pin(Pin *p, double dx, double dy) {
    GdkRectangle v = viewport(p->destination);
    p->x = CLAMP(p->x + dx / MAX(1, v.width - gtk_widget_get_allocated_width(p->area)), 0., 1.);
    p->y = CLAMP(p->y + dy / MAX(1, v.height - gtk_widget_get_allocated_height(p->area)), 0., 1.);
    gtk_widget_queue_resize(p->destination->overlay);
}
static void zoom_pin(Pin *p, double factor) {
    p->width = CLAMP(p->width * factor, .08, 1.);
    gtk_widget_queue_resize(p->destination->overlay);
}
static gboolean pin_press(GtkWidget *w, GdkEventButton *e, Pin *p) {
    if (!p->destination->editing || e->button != 1)
        return FALSE;
    gtk_widget_grab_focus(w);
    p->dragging = TRUE;
    p->root_x = e->x_root;
    p->root_y = e->y_root;
    return TRUE;
}
static gboolean pin_motion(GtkWidget *w, GdkEventMotion *e, Pin *p) {
    (void)w;
    if (!p->dragging || !(e->state & GDK_BUTTON1_MASK))
        return FALSE;
    move_pin(p, e->x_root - p->root_x, e->y_root - p->root_y);
    p->root_x = e->x_root;
    p->root_y = e->y_root;
    return TRUE;
}
static gboolean pin_release(GtkWidget *w, GdkEventButton *e, Pin *p) {
    (void)w;
    (void)e;
    p->dragging = FALSE;
    return FALSE;
}
static gboolean pin_key(GtkWidget *w, GdkEventKey *e, Pin *p) {
    if (!p->destination->editing)
        return FALSE;
    switch (e->keyval) {
    case GDK_KEY_Left:
        move_pin(p, -8, 0);
        break;
    case GDK_KEY_Right:
        move_pin(p, 8, 0);
        break;
    case GDK_KEY_Up:
        move_pin(p, 0, -8);
        break;
    case GDK_KEY_Down:
        move_pin(p, 0, 8);
        break;
    case GDK_KEY_equal:
    case GDK_KEY_plus:
        zoom_pin(p, 1.2);
        break;
    case GDK_KEY_minus:
        zoom_pin(p, 1. / 1.2);
        break;
    case GDK_KEY_Delete:
        gtk_widget_destroy(w);
        break;
    case GDK_KEY_Escape:
        gtk_toggle_button_set_active(GTK_TOGGLE_BUTTON(p->destination->edit), FALSE);
        break;
    default:
        return FALSE;
    }
    return TRUE;
}
static gboolean pin_scroll(GtkWidget *w, GdkEventScroll *e, Pin *p) {
    (void)w;
    if (!p->destination->editing ||
        (e->direction != GDK_SCROLL_UP && e->direction != GDK_SCROLL_DOWN))
        return FALSE;
    zoom_pin(p, e->direction == GDK_SCROLL_UP ? 1.2 : 1. / 1.2);
    return TRUE;
}
static void pin_input(Pin *p) {
    Source *s = p->destination;
    p->dragging = FALSE;
    gtk_overlay_set_overlay_pass_through(GTK_OVERLAY(s->overlay), p->area, !s->editing);
    if (gtk_widget_get_realized(p->area) && gtk_widget_get_has_window(p->area))
        gdk_window_set_pass_through(gtk_widget_get_window(p->area), !s->editing);
    gtk_widget_set_can_focus(p->area, s->editing);
}
static void pin_realized(GtkWidget *w, Pin *p) {
    (void)w;
    pin_input(p);
}
static void remove_pin(GtkWidget *w, Pin *p) {
    (void)w;
    Source *s = p->source;
    Source *d = p->destination;
    d->pins = g_list_remove(d->pins, p);
    if (!d->pins && d->menu)
        gtk_widget_set_sensitive(d->remove, FALSE);
    s->subscribers = g_list_remove(s->subscribers, p);
    if (!s->subscribers) {
        step(s, LAST_REMOVED);
        sync_capture(s);
    }
}
static void add_pin(Source *s, Source *d, gboolean whole) {
    if (!d || d->state == RETIRED || s->state >= 2)
        return;
    Pin *p = g_new0(Pin, 1);
    p->area = gtk_drawing_area_new();
    p->source = s;
    p->destination = d;
    gtk_widget_set_no_show_all(p->area, TRUE);
    p->whole = whole;
    p->crop = s->crop;
    p->width = .32;
    // Start successive copies in different corners, leaving each reachable.
    const guint corner = g_list_length(d->pins) % 4;
    p->x = corner < 2 ? 1. : 0.;
    p->y = corner % 2 ? 0. : 1.;
    g_object_set_data_full(G_OBJECT(p->area), "gossamer-pin", p, g_free);
    gtk_widget_add_events(p->area, GDK_BUTTON_PRESS_MASK | GDK_BUTTON_RELEASE_MASK |
                                       GDK_POINTER_MOTION_MASK | GDK_SCROLL_MASK);
    atk_object_set_name(gtk_widget_get_accessible(p->area),
                        whole ? "Pinned view" : "Pinned region");
    gtk_widget_set_tooltip_text(
        p->area,
        "Drag or use arrows to move. Scroll or use + and − to resize. Delete removes the pin.");
    g_signal_connect(p->area, "realize", G_CALLBACK(pin_realized), p);
    g_signal_connect(p->area, "draw", G_CALLBACK(paint_pin), p);
    g_signal_connect(p->area, "button-press-event", G_CALLBACK(pin_press), p);
    g_signal_connect(p->area, "button-release-event", G_CALLBACK(pin_release), p);
    g_signal_connect(p->area, "motion-notify-event", G_CALLBACK(pin_motion), p);
    g_signal_connect(p->area, "scroll-event", G_CALLBACK(pin_scroll), p);
    g_signal_connect(p->area, "key-press-event", G_CALLBACK(pin_key), p);
    g_signal_connect(p->area, "destroy", G_CALLBACK(remove_pin), p);
    gtk_overlay_add_overlay(GTK_OVERLAY(d->overlay), p->area);
    pin_input(p);
    d->pins = g_list_append(d->pins, p);
    s->subscribers = g_list_prepend(s->subscribers, p);
    step(s, SUBSCRIBE);
    gtk_widget_set_sensitive(d->remove, TRUE);
    gtk_widget_set_visible(p->area, s == d || s->image != NULL);
    sync_capture(s);
}

static void end_selection(Source *s) {
    s->dragging_region = FALSE;
    gtk_widget_hide(s->selector);
}
static gboolean paint_selection(GtkWidget *w, cairo_t *cr, Source *s) {
    (void)w;
    GdkRectangle r = s->crop;
    cairo_set_source_rgba(cr, 0, 0, 0, .32);
    cairo_paint(cr);
    cairo_set_source_rgb(cr, 1, 1, 1);
    cairo_set_line_width(cr, 2);
    cairo_rectangle(cr, r.x + 1, r.y + 1, MAX(0, r.width - 2), MAX(0, r.height - 2));
    cairo_stroke(cr);
    PangoLayout *hint = gtk_widget_create_pango_layout(
        w, "Drag a region or use arrows. Shift+arrows resize. Enter pins. Esc cancels.");
    pango_layout_set_width(hint, MAX(1, gtk_widget_get_allocated_width(w) - 20) * PANGO_SCALE);
    int width, height;
    pango_layout_get_pixel_size(hint, &width, &height);
    cairo_set_source_rgba(cr, 0, 0, 0, .85);
    cairo_rectangle(cr, 0, 0, width + 16, height + 12);
    cairo_fill(cr);
    cairo_set_source_rgb(cr, 1, 1, 1);
    cairo_move_to(cr, 8, 6);
    pango_cairo_show_layout(cr, hint);
    g_object_unref(hint);
    return FALSE;
}
static void region_to(Source *s, double x, double y) {
    GdkRectangle v = viewport(s);
    int x1 = CLAMP((int)s->anchor_x, 0, v.width), y1 = CLAMP((int)s->anchor_y, 0, v.height);
    int x2 = CLAMP((int)x, 0, v.width), y2 = CLAMP((int)y, 0, v.height);
    s->crop = (GdkRectangle){MIN(x1, x2), MIN(y1, y2), abs(x2 - x1), abs(y2 - y1)};
    gtk_widget_queue_draw(s->selector);
}
static gboolean select_press(GtkWidget *w, GdkEventButton *e, Source *s) {
    if (e->button != 1)
        return FALSE;
    gtk_widget_grab_focus(w);
    s->anchor_x = e->x;
    s->anchor_y = e->y;
    s->dragging_region = TRUE;
    region_to(s, e->x, e->y);
    return TRUE;
}
static gboolean select_motion(GtkWidget *w, GdkEventMotion *e, Source *s) {
    (void)w;
    if (!s->dragging_region)
        return FALSE;
    region_to(s, e->x, e->y);
    return TRUE;
}
static void commit_region(Source *s) {
    if (s->crop.width > 1 && s->crop.height > 1) {
        end_selection(s);
        add_pin(s, s->selecting_for_peer ? s->peer : s, FALSE);
    }
}
static gboolean select_release(GtkWidget *w, GdkEventButton *e, Source *s) {
    (void)w;
    if (!s->dragging_region || e->button != 1)
        return FALSE;
    region_to(s, e->x, e->y);
    s->dragging_region = FALSE;
    commit_region(s);
    return TRUE;
}
static gboolean select_key(GtkWidget *w, GdkEventKey *e, Source *s) {
    GdkRectangle v = viewport(s), *r = &s->crop;
    int dx = 0, dy = 0;
    switch (e->keyval) {
    case GDK_KEY_Left:
        dx = -8;
        break;
    case GDK_KEY_Right:
        dx = 8;
        break;
    case GDK_KEY_Up:
        dy = -8;
        break;
    case GDK_KEY_Down:
        dy = 8;
        break;
    case GDK_KEY_Escape:
        end_selection(s);
        return TRUE;
    case GDK_KEY_Return:
    case GDK_KEY_KP_Enter:
        commit_region(s);
        return TRUE;
    default:
        return FALSE;
    }
    if (e->state & GDK_SHIFT_MASK) {
        r->width = CLAMP(r->width + dx, 1, MAX(1, v.width - r->x));
        r->height = CLAMP(r->height + dy, 1, MAX(1, v.height - r->y));
    } else {
        r->x = CLAMP(r->x + dx, 0, MAX(0, v.width - r->width));
        r->y = CLAMP(r->y + dy, 0, MAX(0, v.height - r->height));
    }
    gtk_widget_queue_draw(w);
    return TRUE;
}
static void popdown(Source *s) {
    gtk_popover_popdown(gtk_menu_button_get_popover(GTK_MENU_BUTTON(s->menu)));
}
static void pin_view(GtkButton *b, Source *s) {
    popdown(s);
    end_selection(s);
    add_pin(s, GTK_WIDGET(b) == s->peer_view ? s->peer : s, TRUE);
}
static void pin_region(GtkButton *b, Source *s) {
    s->selecting_for_peer = GTK_WIDGET(b) == s->peer_region;
    popdown(s);
    if (s->state >= 2)
        return;
    GdkRectangle v = viewport(s);
    s->crop = (GdkRectangle){v.width / 4, v.height / 4, MAX(1, v.width / 2), MAX(1, v.height / 2)};
    s->dragging_region = FALSE;
    gtk_overlay_reorder_overlay(GTK_OVERLAY(s->overlay), s->selector, -1);
    gtk_widget_show(s->selector);
    gtk_widget_grab_focus(s->selector);
}
static void edit_pins(GtkToggleButton *button, Source *s) {
    s->editing = gtk_toggle_button_get_active(button);
    for (GList *l = s->pins; l; l = l->next)
        pin_input(l->data);
    redraw(s);
    popdown(s);
    if (s->editing && s->pins)
        gtk_widget_grab_focus(((Pin *)s->pins->data)->area);
}
void gossamer_pins_shutter(Source *s, int closed) {
    if (s->state == RETIRED)
        return;
    step(s, closed ? SHUT : OPEN);
    if (closed) {
        end_selection(s);
        if (s->menu)
            popdown(s);
    }
    if (s->menu)
        gtk_widget_set_sensitive(s->menu, !closed);
    sync_capture(s);
}
static void set_peer(Source *s, Source *peer) {
    s->peer = peer;
    if (s->menu) {
        gtk_widget_set_visible(s->peer_view, peer != NULL);
        gtk_widget_set_visible(s->peer_region, peer != NULL);
    }
    if (!peer && s->selecting_for_peer) {
        end_selection(s);
        s->selecting_for_peer = FALSE;
    }
}
void gossamer_pins_pair(Source *a, Source *b) {
    set_peer(a, b);
    set_peer(b, a);
}
void gossamer_pins_unpair(Source *s) {
    Source *peer = s->peer;
    if (!peer)
        return;
    set_peer(s, NULL);
    set_peer(peer, NULL);
    // Disconnect both directions before either overlay or its controls retire.
    for (GList *l = s->subscribers, *next; l; l = next) {
        Pin *p = l->data;
        next = l->next;
        if (p->destination == peer)
            gtk_widget_destroy(p->area);
    }
    for (GList *l = s->pins, *next; l; l = next) {
        Pin *p = l->data;
        next = l->next;
        if (p->source == peer)
            gtk_widget_destroy(p->area);
    }
}
static void retire(GtkWidget *overlay, Source *s) {
    (void)overlay;
    if (s->state == RETIRED)
        return;
    gossamer_pins_unpair(s);
    step(s, RETIRE);
    sync_capture(s);
    g_signal_handlers_disconnect_by_data(s->view, s);
    g_clear_object(&s->view);
    if (s->menu)
        gtk_widget_set_sensitive(s->menu, FALSE);
}
static void remove_last(GtkButton *button, Source *s) {
    (void)button;
    popdown(s);
    GList *last = g_list_last(s->pins);
    if (last)
        gtk_widget_destroy(((Pin *)last->data)->area);
}
static void menu_destroy(GtkWidget *widget, Source *s) {
    (void)widget;
    s->menu = NULL;
}
GtkWidget *gossamer_pins_button(Source *s) {
    s->menu = gtk_menu_button_new();
    gtk_button_set_image(GTK_BUTTON(s->menu),
                         gtk_image_new_from_icon_name("view-pin-symbolic", GTK_ICON_SIZE_BUTTON));
    atk_object_set_name(gtk_widget_get_accessible(s->menu), "Pins");
    gtk_widget_set_tooltip_text(s->menu, "Pin a view or region");
    GtkWidget *pop = gtk_popover_new(s->menu);
    GtkWidget *box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 2);
    gtk_container_add(GTK_CONTAINER(pop), box);
    gtk_menu_button_set_popover(GTK_MENU_BUTTON(s->menu), pop);
    GtkWidget *view = gtk_button_new_with_label("Pin view");
    GtkWidget *region = gtk_button_new_with_label("Pin region");
    s->peer_view = gtk_button_new_with_label("Pin view to other pane");
    s->peer_region = gtk_button_new_with_label("Pin region to other pane");
    gtk_widget_set_no_show_all(s->peer_view, TRUE);
    gtk_widget_set_no_show_all(s->peer_region, TRUE);
    s->edit = gtk_check_button_new_with_label("Edit pins");
    s->remove = gtk_button_new_with_label("Remove last pin");
    gtk_widget_set_sensitive(s->remove, FALSE);
    gtk_container_add(GTK_CONTAINER(box), view);
    gtk_container_add(GTK_CONTAINER(box), region);
    gtk_container_add(GTK_CONTAINER(box), s->peer_view);
    gtk_container_add(GTK_CONTAINER(box), s->peer_region);
    gtk_container_add(GTK_CONTAINER(box), s->edit);
    gtk_container_add(GTK_CONTAINER(box), s->remove);
    g_signal_connect(s->remove, "clicked", G_CALLBACK(remove_last), s);
    g_signal_connect(view, "clicked", G_CALLBACK(pin_view), s);
    g_signal_connect(region, "clicked", G_CALLBACK(pin_region), s);
    g_signal_connect(s->peer_view, "clicked", G_CALLBACK(pin_view), s);
    g_signal_connect(s->peer_region, "clicked", G_CALLBACK(pin_region), s);
    g_signal_connect(s->edit, "toggled", G_CALLBACK(edit_pins), s);
    g_signal_connect(s->menu, "destroy", G_CALLBACK(menu_destroy), s);
    g_object_set_data_full(G_OBJECT(s->menu), "pin-source", g_rc_box_acquire(s), g_rc_box_release);
    gtk_widget_show_all(box);
    return s->menu;
}
Source *gossamer_pins_new(GtkWidget *overlay, WebKitWebView *view, const char *rules) {
    Source *s = g_rc_box_new0(Source);
    s->overlay = overlay;
    s->view = g_object_ref(view);
    s->rules = rules;
    s->selector = gtk_drawing_area_new();
    gtk_widget_set_no_show_all(s->selector, TRUE);
    gtk_widget_set_can_focus(s->selector, TRUE);
    atk_object_set_name(gtk_widget_get_accessible(s->selector), "Select pin region");
    gtk_widget_add_events(s->selector, GDK_BUTTON_PRESS_MASK | GDK_BUTTON_RELEASE_MASK |
                                           GDK_POINTER_MOTION_MASK);
    gtk_overlay_add_overlay(GTK_OVERLAY(overlay), s->selector);
    g_signal_connect(s->selector, "draw", G_CALLBACK(paint_selection), s);
    g_signal_connect(s->selector, "button-press-event", G_CALLBACK(select_press), s);
    g_signal_connect(s->selector, "motion-notify-event", G_CALLBACK(select_motion), s);
    g_signal_connect(s->selector, "button-release-event", G_CALLBACK(select_release), s);
    g_signal_connect(s->selector, "key-press-event", G_CALLBACK(select_key), s);
    g_signal_connect(overlay, "get-child-position", G_CALLBACK(position), s);
    g_signal_connect(overlay, "destroy", G_CALLBACK(retire), s);
    g_signal_connect(view, "size-allocate", G_CALLBACK(allocation_changed), s);
    g_signal_connect(view, "map", G_CALLBACK(mapped), s);
    g_signal_connect(view, "unmap", G_CALLBACK(mapped), s);
    g_signal_connect(view, "load-changed", G_CALLBACK(load_changed), s);
    g_object_set_data_full(G_OBJECT(overlay), "pin-source", s, g_rc_box_release);
    return s;
}
