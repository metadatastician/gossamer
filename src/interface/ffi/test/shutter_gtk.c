// SPDX-License-Identifier: MPL-2.0
// Check the mapped widget and actual WebKit mute flag through GTK accelerators.
#include <gtk/gtk.h>
#include <webkit2/webkit2.h>
#include <stdint.h>

extern void *gossamer_create(const char *, uint32_t, uint32_t, uint8_t, uint8_t, uint8_t);
extern GtkWindow *gossamer_frame_gtk_widget(uint64_t);
extern int gossamer_set_title(uint64_t, const char *);
extern int gossamer_groove_dock(uint64_t, const char *, uint32_t);
extern void gossamer_destroy(uint64_t);

typedef struct {
    uint64_t id;
    GtkWindow *window;
    WebKitWebView *view;
} Pane;

static Pane open_pane(const char *title) {
    uint64_t id = (uintptr_t)gossamer_create(title, 450, 280, 1, 1, 0);
    g_assert(id);
    GtkWindow *w = gossamer_frame_gtk_widget(id);
    WebKitWebView *v = g_object_get_data(G_OBJECT(w), "gossamer-webview");
    g_assert(WEBKIT_IS_WEB_VIEW(v));
    return (Pane){id, w, v};
}
static void key(Pane p, guint keyval) {
    g_assert(gtk_accel_groups_activate(G_OBJECT(p.window), keyval, GDK_CONTROL_MASK | GDK_SHIFT_MASK));
}
static void check(Pane p, gboolean covered, gboolean muted) {
    g_assert_cmpint(gtk_widget_get_mapped(GTK_WIDGET(p.view)), ==, !covered);
    g_assert_cmpint(webkit_web_view_get_is_muted(p.view), ==, muted);
    if (covered) g_assert_cmpstr(gtk_window_get_title(p.window), ==, "Gossamer — shuttered");
}

int main(void) {
    Pane a = open_pane("First"), b = open_pane("Second");
    webkit_web_view_set_is_muted(b.view, TRUE);
    key(a, GDK_KEY_F11);
    check(a, TRUE, TRUE);
    check(b, FALSE, TRUE);
    key(b, GDK_KEY_F12);
    check(a, TRUE, TRUE);
    check(b, TRUE, TRUE);
    g_assert_cmpint(gossamer_set_title(a.id, "Updated while closed"), ==, 0);
    Pane late = open_pane("Late");
    check(late, TRUE, TRUE);
    key(late, GDK_KEY_F11);
    check(late, TRUE, TRUE);
    g_assert_cmpint(gossamer_groove_dock(late.id, "about:blank", 120), ==, 0);
    GtkPaned *paned = GTK_PANED(gtk_widget_get_parent(GTK_WIDGET(late.view)));
    WebKitWebView *dock = WEBKIT_WEB_VIEW(gtk_paned_get_child2(paned));
    g_assert(webkit_web_view_get_is_muted(dock));
    g_assert(!gtk_widget_get_mapped(GTK_WIDGET(dock)));
    gossamer_destroy(b.id);
    key(late, GDK_KEY_F12);
    check(a, TRUE, TRUE);
    check(late, FALSE, FALSE);
    g_assert(!webkit_web_view_get_is_muted(dock));
    key(a, GDK_KEY_F11);
    check(a, FALSE, FALSE);
    g_assert_cmpstr(gtk_window_get_title(a.window), ==, "Updated while closed");
    webkit_web_view_set_is_muted(a.view, TRUE);
    key(a, GDK_KEY_F12);
    key(late, GDK_KEY_F12);
    check(a, FALSE, TRUE);
    gossamer_destroy(a.id);
    gossamer_destroy(late.id);
    g_print("PASS mapped WebKit surfaces, mute preservation, late panes and dock, title and selective restore\n");
}
