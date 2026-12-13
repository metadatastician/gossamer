// SPDX-License-Identifier: MPL-2.0
#include <gtk/gtk.h>

// The same controls attach to the visible toplevel for local and XEmbed pairs.
typedef struct {
    GtkWidget *window, *divider, *restore;
} FrameControls;

static void toggle_frame(GtkButton *button, FrameControls *c) {
    (void)button;
    GtkWindow *window = GTK_WINDOW(c->window);
    gboolean hide = gtk_window_get_decorated(window);
    gtk_window_set_decorated(window, !hide);
    gtk_widget_set_visible(c->restore, hide);
}

static void lint_clipboard(GtkButton *button, FrameControls *c) {
    (void)button;
    char *args[] = {"gossamer-lint", "--clipboard", "--window", NULL};
    g_autoptr(GError) error = NULL;
    if (!g_spawn_async(NULL, args, NULL, G_SPAWN_SEARCH_PATH, NULL, NULL, NULL, &error)) {
        GtkWidget *dialog = gtk_message_dialog_new(GTK_WINDOW(c->window), GTK_DIALOG_DESTROY_WITH_PARENT,
            GTK_MESSAGE_ERROR, GTK_BUTTONS_CLOSE, "%s", error->message);
        g_signal_connect_swapped(dialog, "response", G_CALLBACK(gtk_widget_destroy), dialog);
        gtk_widget_show(dialog);
    }
}

void gossamer_frame_controls_install(GtkWidget *window, GtkWidget *box, GtkWidget *overlay, GtkWidget *boundary_check) {
    FrameControls *c = g_new0(FrameControls, 1);
    g_object_set_data_full(G_OBJECT(window), "gossamer-frame-controls", c, g_free);
    c->window = window;
    c->divider = boundary_check;
    gtk_widget_set_tooltip_text(c->divider, "Lock or unlock the divider (Ctrl+Alt+L)");

    GtkWidget *frame = gtk_button_new_with_label("Hide window frame");
    gtk_widget_set_tooltip_text(frame, "Hide or restore the window frame (Ctrl+Alt+F)");
    gtk_box_pack_start(GTK_BOX(box), frame, FALSE, FALSE, 0);
    g_signal_connect(frame, "clicked", G_CALLBACK(toggle_frame), c);
    GtkWidget *lint = gtk_button_new_with_label("Lint clipboard");
    gtk_widget_set_tooltip_text(lint, "Check copied text (Ctrl+Alt+K)");
    gtk_box_pack_start(GTK_BOX(box), lint, FALSE, FALSE, 0);
    g_signal_connect(lint, "clicked", G_CALLBACK(lint_clipboard), c);
    gtk_widget_show_all(box);

    c->restore = gtk_button_new_with_label("Restore frame");
    gtk_widget_set_halign(c->restore, GTK_ALIGN_END);
    gtk_widget_set_valign(c->restore, GTK_ALIGN_START);
    gtk_widget_set_no_show_all(c->restore, TRUE);
    gtk_overlay_add_overlay(GTK_OVERLAY(overlay), c->restore);
    g_signal_connect(c->restore, "clicked", G_CALLBACK(toggle_frame), c);
}

// GtkWindow receives frame shortcuts before forwarding ordinary keys to WebKit.
int gossamer_frame_control_key(GtkWidget *window, guint key) {
    FrameControls *c = g_object_get_data(G_OBJECT(window), "gossamer-frame-controls");
    if (!c) return FALSE;
    if (key == GDK_KEY_k) {
        lint_clipboard(NULL, c);
        return TRUE;
    }
    if (key == GDK_KEY_f) {
        toggle_frame(NULL, c);
        return TRUE;
    }
    if (key == GDK_KEY_l && gtk_widget_get_visible(c->divider)) {
        gtk_button_clicked(GTK_BUTTON(c->divider));
        return TRUE;
    }
    return FALSE;
}
