// SPDX-License-Identifier: MPL-2.0
// Drive the production GTK controls, then inspect the pixels they paint.
#include <gtk/gtk.h>
#include <webkit2/webkit2.h>
#include <stdint.h>
#include <stdio.h>

extern void *gossamer_create(const char *, uint32_t, uint32_t, uint8_t, uint8_t, uint8_t);
extern GtkWidget *gossamer_frame_gtk_widget(uint64_t);
extern int gossamer_load_html(uint64_t, const char *);
extern void gossamer_destroy(uint64_t);
extern void *gossamer_frame_gtk_start(uint64_t, uint64_t, void (*)(void *, int), void *);
extern void gossamer_frame_gtk_retire(void *, uint32_t);
extern void gossamer_frame_gtk_finish(void *);

static void pump(int ms) {
    gint64 until = g_get_monotonic_time() + ms * 1000;
    do {
        g_main_context_iteration(NULL, FALSE);
        g_usleep(1000);
    } while (g_get_monotonic_time() < until);
}
static GtkWidget *find(GtkWidget *root, const char *name) {
    if (!g_strcmp0(atk_object_get_name(gtk_widget_get_accessible(root)), name))
        return root;
    if (!GTK_IS_CONTAINER(root))
        return NULL;
    g_autoptr(GList) children = gtk_container_get_children(GTK_CONTAINER(root));
    for (GList *l = children; l; l = l->next) {
        GtkWidget *found = find(l->data, name);
        if (found)
            return found;
    }
    return NULL;
}
static void action(GtkWidget *window, const char *name) {
    GtkWidget *menu = find(gtk_window_get_titlebar(GTK_WINDOW(window)), "Pins");
    g_assert_nonnull(menu);
    gtk_toggle_button_set_active(GTK_TOGGLE_BUTTON(menu), TRUE);
    GtkWidget *button = find(GTK_WIDGET(gtk_menu_button_get_popover(GTK_MENU_BUTTON(menu))), name);
    g_assert_nonnull(button);
    gtk_button_clicked(GTK_BUTTON(button));
    pump(30);
}
static void button_event(GtkWidget *area, GdkEventType type, double x, double y) {
    GdkEventButton e = {.type = type, .button = 1, .x = x, .y = y};
    gboolean handled = FALSE;
    g_signal_emit_by_name(area,
                          type == GDK_BUTTON_PRESS ? "button-press-event" : "button-release-event",
                          &e, &handled);
    g_assert(handled);
}
static guint rgb(GtkWidget *area, double fx, double fy) {
    int w = gtk_widget_get_allocated_width(area), h = gtk_widget_get_allocated_height(area);
    g_assert(w > 0 && h > 0);
    cairo_surface_t *image = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, w, h);
    cairo_t *cr = cairo_create(image);
    gtk_widget_draw(area, cr);
    cairo_destroy(cr);
    cairo_surface_flush(image);
    const unsigned char *row =
        cairo_image_surface_get_data(image) + (int)(fy * h) * cairo_image_surface_get_stride(image);
    guint color = ((const uint32_t *)row)[(int)(fx * w)] & 0xffffff;
    cairo_surface_destroy(image);
    return color;
}
static void expect_color(GtkWidget *area, double x, guint expected) {
    guint observed = 0;
    for (int i = 0; i < 100; i++) {
        pump(35);
        if (!gtk_widget_get_mapped(area)) continue;
        gtk_container_check_resize(GTK_CONTAINER(gtk_widget_get_toplevel(area)));
        observed = rgb(area, x, .55);
        if (observed == expected)
            return;
    }
    g_error("Expected %06x at %.2f, observed %06x", expected, x, observed);
}
static void shortcut(GtkWidget *window, guint key) {
    g_assert(gtk_accel_groups_activate(G_OBJECT(window), key, GDK_CONTROL_MASK | GDK_SHIFT_MASK));
}
static void ignore_intent(void *context, int intent) {
    (void)context;
    (void)intent;
}
static void cross_pane(void) {
    uint64_t a = (uintptr_t)gossamer_create("Pin source", 550, 400, 1, 1, 0);
    uint64_t b = (uintptr_t)gossamer_create("Pin destination", 390, 340, 1, 1, 0);
    GtkWidget *src = gossamer_frame_gtk_widget(a), *dst = gossamer_frame_gtk_widget(b);
    g_assert_cmpint(gossamer_load_html(a, "<style>body{background:#cc2233}i{position:fixed;"
                                          "inset:0 0 0 50%;background:#2244cc}</style><i></i>"),
                    ==, 0);
    g_assert_cmpint(gossamer_load_html(b, "<body style='background:#775533'>"), ==, 0);
    pump(120);
    void *session = gossamer_frame_gtk_start(a, b, ignore_intent, NULL);
    g_assert_nonnull(session);
    pump(150);
    action(src, "Pin view to other pane");
    GtkWidget *whole = find(dst, "Pinned view");
    g_assert_nonnull(whole);
    g_assert_null(find(src, "Pinned view"));
    expect_color(whole, .25, 0xcc2233);
    expect_color(whole, .75, 0x2244cc);

    action(src, "Pin region to other pane");
    GtkWidget *selector = find(src, "Select pin region");
    g_assert(gtk_widget_get_mapped(selector));
    int w = gtk_widget_get_allocated_width(selector), h = gtk_widget_get_allocated_height(selector);
    button_event(selector, GDK_BUTTON_PRESS, .60 * w, .25 * h);
    button_event(selector, GDK_BUTTON_RELEASE, .85 * w, .75 * h);
    GtkWidget *region = find(dst, "Pinned region");
    g_assert_nonnull(region);
    expect_color(region, .25, 0x2244cc);

    action(dst, "Pin view to other pane");
    GtkWidget *reverse = find(src, "Pinned view");
    g_assert_nonnull(reverse);
    expect_color(reverse, .25, 0x775533);
    action(dst, "Edit pins");
    g_assert(
        !gtk_overlay_get_overlay_pass_through(GTK_OVERLAY(gtk_widget_get_parent(region)), region));
    g_assert(
        gtk_overlay_get_overlay_pass_through(GTK_OVERLAY(gtk_widget_get_parent(reverse)), reverse));

    shortcut(src, GDK_KEY_F11);
    gtk_widget_show_all(dst);
    g_assert(!gtk_widget_get_mapped(whole) && !gtk_widget_get_mapped(region));
    g_assert(gtk_widget_get_mapped(g_object_get_data(G_OBJECT(dst), "gossamer-webview")));
    WebKitWebView *view = g_object_get_data(G_OBJECT(src), "gossamer-webview");
    webkit_web_view_evaluate_javascript(view,
                                        "document.querySelector('i').style.background='#33bb55'",
                                        -1, NULL, NULL, NULL, NULL, NULL);
    pump(120);
    shortcut(dst, GDK_KEY_F12);
    shortcut(dst, GDK_KEY_F12);
    g_assert(!gtk_widget_get_mapped(region) && !gtk_widget_get_mapped(whole));
    shortcut(src, GDK_KEY_F11);
    // A restored pin can only become visible after a fresh source snapshot.
    for (int i = 0; i < 100 && !gtk_widget_get_mapped(region); i++)
        pump(20);
    g_assert(gtk_widget_get_mapped(region));
    expect_color(region, .25, 0x33bb55);
    expect_color(whole, .75, 0x33bb55);
    action(dst, "Remove last pin");
    g_assert_null(find(dst, "Pinned region"));
    expect_color(whole, .75, 0x33bb55);

    // The destination of an unfinished selection can close before it is committed.
    action(dst, "Pin region to other pane");
    g_assert(gtk_widget_get_mapped(find(dst, "Select pin region")));
    gossamer_frame_gtk_retire(session, 0);
    gossamer_destroy(a);
    pump(250);
    g_assert_null(find(dst, "Pinned view"));
    g_assert(!gtk_widget_get_mapped(find(dst, "Select pin region")));
    action(dst, "Pin view");
    expect_color(find(dst, "Pinned view"), .25, 0x775533);
    gossamer_frame_gtk_retire(session, 1);
    gossamer_destroy(b);
    gossamer_frame_gtk_finish(session);
    pump(100);
    puts("PASS cross-pane view and crop, reverse direction, destination editing, source shutter, "
         "selective restore, close and surviving destination");
}
int main(void) {
    uint64_t id = (uintptr_t)gossamer_create("Gossamer live pins", 600, 420, 1, 1, 0);
    g_assert(id);
    GtkWidget *window = gossamer_frame_gtk_widget(id);
    GtkWidget *wk = g_object_get_data(G_OBJECT(window), "gossamer-webview");
    const char *html = "<style>*{margin:0}body{background:#cc2233}i{position:fixed;inset:0 0 0 "
                       "50%;background:#2244cc}</style><i></i>";
    g_assert_cmpint(gossamer_load_html(id, html), ==, 0);
    pump(200);
    action(window, "Pin view");
    GtkWidget *whole = find(window, "Pinned view");
    g_assert_nonnull(whole);
    expect_color(whole, .25, 0xcc2233);
    expect_color(whole, .75, 0x2244cc);
    action(window, "Pin region");
    GtkWidget *selector = find(window, "Select pin region");
    g_assert(gtk_widget_get_mapped(selector));
    int w = gtk_widget_get_allocated_width(selector), h = gtk_widget_get_allocated_height(selector);
    button_event(selector, GDK_BUTTON_PRESS, .60 * w, .25 * h);
    button_event(selector, GDK_BUTTON_RELEASE, .85 * w, .75 * h);
    GtkWidget *region = find(window, "Pinned region");
    g_assert_nonnull(region);
    expect_color(region, .25, 0x2244cc);
    webkit_web_view_evaluate_javascript(WEBKIT_WEB_VIEW(wk),
                                        "document.querySelector('i').style.background='#33bb55'",
                                        -1, NULL, NULL, NULL, NULL, NULL);
    expect_color(region, .25, 0x33bb55);
    expect_color(whole, .75, 0x33bb55);
    g_assert(
        gtk_overlay_get_overlay_pass_through(GTK_OVERLAY(gtk_widget_get_parent(region)), region));
    puts("PASS full view and selected region track changing source pixels without recursive "
         "capture");
    // The region stays in source coordinates after the viewport resizes.
    int old_w, old_h;
    gtk_window_get_size(GTK_WINDOW(window), &old_w, &old_h);
    gtk_window_resize(GTK_WINDOW(window), old_w * 13 / 10, old_h);
    expect_color(region, .05, 0xcc2233);
    expect_color(region, .90, 0x33bb55);
    gtk_window_resize(GTK_WINDOW(window), old_w, old_h);
    expect_color(region, .25, 0x33bb55);
    puts("PASS region stays anchored to its source coordinates across resize");
    // Shutter, mutate behind the cover, engage and release the boss key.
    shortcut(window, GDK_KEY_F11);
    g_assert(!gtk_widget_get_mapped(region) && !gtk_widget_get_mapped(whole));
    g_assert(webkit_web_view_get_is_muted(WEBKIT_WEB_VIEW(wk)));
    webkit_web_view_evaluate_javascript(WEBKIT_WEB_VIEW(wk),
                                        "document.querySelector('i').style.background='#ee9911'",
                                        -1, NULL, NULL, NULL, NULL, NULL);
    pump(200);
    shortcut(window, GDK_KEY_F12);
    shortcut(window, GDK_KEY_F12);
    g_assert(!gtk_widget_get_mapped(region));
    shortcut(window, GDK_KEY_F11);
    // An older green snapshot must never be painted after reopening.
    guint observed = 0;
    for (int i = 0; i < 100; i++) {
        pump(15);
        observed = rgb(region, .25, .55);
        g_assert_cmphex(observed, !=, 0x33bb55);
        if (observed == 0xee9911)
            break;
    }
    g_assert_cmphex(observed, ==, 0xee9911);
    shortcut(window, GDK_KEY_F12);
    g_assert(!gtk_widget_get_mapped(whole) && !gtk_widget_get_mapped(region));
    shortcut(window, GDK_KEY_F12);
    expect_color(whole, .75, 0xee9911);
    puts("PASS manual shutter, boss shutter, selective restore and fresh frame after reopen");
    action(window, "Edit pins");
    g_assert(
        !gtk_overlay_get_overlay_pass_through(GTK_OVERLAY(gtk_widget_get_parent(region)), region));
    GdkEventKey key = {.type = GDK_KEY_PRESS, .keyval = GDK_KEY_Delete};
    gboolean handled = FALSE;
    g_signal_emit_by_name(region, "key-press-event", &key, &handled);
    g_assert(handled && !find(window, "Pinned region"));
    expect_color(whole, .25, 0xcc2233);
    action(window, "Pin region");
    selector = find(window, "Select pin region");
    key.keyval = GDK_KEY_Escape;
    g_signal_emit_by_name(selector, "key-press-event", &key, &handled);
    g_assert(!gtk_widget_get_mapped(selector) && !find(window, "Pinned region"));
    action(window, "Pin region");
    key.keyval = GDK_KEY_Return;
    g_signal_emit_by_name(selector, "key-press-event", &key, &handled);
    g_assert_nonnull(find(window, "Pinned region"));
    action(window, "Remove last pin");
    g_assert(!find(window, "Pinned region") && find(window, "Pinned view"));
    // Allow a request to remain outstanding while the source and its pins retire.
    gossamer_destroy(id);
    pump(250);
    puts("PASS pin removal preserves the source and retiring the source tears down its pins");
    cross_pane();
    return 0;
}
