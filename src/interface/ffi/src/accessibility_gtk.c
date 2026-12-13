// SPDX-License-Identifier: MPL-2.0
#include <gtk/gtk.h>
#include <webkit2/webkit2.h>

// A disconnected AT-SPI client can leave the bridge holding an accessible
// after GTK has detached its widget. Retire its weak registrations only after
// GTK has sent the ordinary DEFUNCT notification and cleared the widget.
static void widget_detached(GtkAccessible *accessible, GParamSpec *property, gpointer data) {
    (void)property;
    (void)data;
    if (!gtk_accessible_get_widget(accessible))
        g_object_run_dispose(G_OBJECT(accessible));
}

static void watch_detachment(GtkWidget *widget, gpointer follow_popovers) {
    if (WEBKIT_IS_WEB_VIEW(widget))
        return; // WebKit manages its document accessibility tree.
    AtkObject *accessible = gtk_widget_get_accessible(widget);
    if (GTK_IS_ACCESSIBLE(accessible) && gtk_accessible_get_widget(GTK_ACCESSIBLE(accessible)) == widget)
        g_signal_connect_after(accessible, "notify::widget", G_CALLBACK(widget_detached), NULL);
    // GtkWindow enumerates its popovers, but a detached pane's box does not.
    if (follow_popovers && GTK_IS_MENU_BUTTON(widget)) {
        GtkPopover *popover = gtk_menu_button_get_popover(GTK_MENU_BUTTON(widget));
        if (popover) watch_detachment(GTK_WIDGET(popover), follow_popovers);
    }
    if (GTK_IS_CONTAINER(widget))
        gtk_container_forall(GTK_CONTAINER(widget), watch_detachment, follow_popovers);
}

static void release_content(gpointer content, GClosure *closure) {
    (void)closure;
    g_object_unref(content);
}

// The closing secondary window still owns its WebKit view until destroy.
// Keep the subtree offscreen so the bridge never queues it as newly added.
void gossamer_detach_closing_pane(GtkWidget *window, GtkWidget *content) {
    watch_detachment(content, GINT_TO_POINTER(TRUE));
    g_signal_connect_data(window, "destroy", G_CALLBACK(gtk_widget_destroy), g_object_ref(content),
                          release_content, G_CONNECT_SWAPPED);
    gtk_container_remove(GTK_CONTAINER(gtk_widget_get_parent(content)), content);
}

void gossamer_retire_pane_accessibles(GtkWidget *window) {
    watch_detachment(window, NULL);
}
