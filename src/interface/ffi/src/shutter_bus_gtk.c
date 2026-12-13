// SPDX-License-Identifier: MPL-2.0
// One byte in the user's runtime directory coordinates independently launched
// GTK processes. It survives closing the window which pressed the boss key.
#include <gtk/gtk.h>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

typedef struct {
    GFileMonitor *monitor;
    int fd;
    void (*observe)(void *, int);
    void *view;
} ShutterWatch;

static GList *watches; // GTK main thread only

// Avoid reopening every pane on keyboard autorepeat. A GtkPlug receives
// release events in its own process after its view joins a remote frame.
static gboolean released(GtkWidget *w, GdkEventKey *key, GtkAccelGroup *group) {
    (void)w;
    if (key->keyval == GDK_KEY_F12)
        g_object_set_data(G_OBJECT(group), "gossamer-boss-held", NULL);
    return FALSE;
}
static gboolean focus_left(GtkWidget *w, GdkEventFocus *event, GtkAccelGroup *group) {
    (void)w; (void)event;
    g_object_set_data(G_OBJECT(group), "gossamer-boss-held", NULL);
    return FALSE;
}
int gossamer_shutter_first_press(GtkAccelGroup *group) {
    GdkEvent *event = gtk_get_current_event();
    gboolean press = event && event->type == GDK_KEY_PRESS;
    if (event) gdk_event_free(event);
    if (!press) return TRUE;
    if (g_object_get_data(G_OBJECT(group), "gossamer-boss-held")) return FALSE;
    g_object_set_data(G_OBJECT(group), "gossamer-boss-held", group);
    return TRUE;
}
void gossamer_shutter_keys(GtkWidget *w, GtkAccelGroup *group) {
    g_signal_connect_object(w, "key-release-event", G_CALLBACK(released), group, 0);
    g_signal_connect_object(w, "focus-out-event", G_CALLBACK(focus_left), group, 0);
}

static int read_mode(int fd) {
    char byte = 0;
    ssize_t n = pread(fd, &byte, 1, 0);
    if (n == 0 || (n == 1 && byte == '0')) return 0;
    if (n == 1 && byte == '1') return 1;
    return -1;
}

static void refresh(ShutterWatch *w) {
    w->observe(w->view, read_mode(w->fd) != 0);
}

static void changed(GFileMonitor *monitor, GFile *file, GFile *other,
                    GFileMonitorEvent event, ShutterWatch *w) {
    (void)monitor; (void)file; (void)other; (void)event;
    refresh(w);
}

void *gossamer_shutter_watch(void *view, void (*observe)(void *, int)) {
    g_autofree char *path = g_build_filename(g_get_user_runtime_dir(), "gossamer-boss-v1", NULL);
    int fd = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0600);
    struct stat st;
    if (fd < 0 || fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_uid != geteuid() ||
        (st.st_mode & 077)) {
        if (fd >= 0) close(fd);
        return NULL;
    }
    g_autoptr(GFile) file = g_file_new_for_path(path);
    GFileMonitor *monitor = g_file_monitor_file(file, G_FILE_MONITOR_NONE, NULL, NULL);
    if (!monitor) { close(fd); return NULL; }
    ShutterWatch *w = g_new0(ShutterWatch, 1);
    *w = (ShutterWatch){monitor, fd, observe, view};
    g_file_monitor_set_rate_limit(monitor, 0);
    g_signal_connect(monitor, "changed", G_CALLBACK(changed), w);
    watches = g_list_prepend(watches, w);
    refresh(w);
    return w;
}

int gossamer_shutter_boss(void *watch) {
    ShutterWatch *w = watch;
    if (!w || flock(w->fd, LOCK_EX)) return 0;
    int old = read_mode(w->fd);
    char next = old == 1 ? '0' : '1';
    int ok = pwrite(w->fd, &next, 1, 0) == 1;
    flock(w->fd, LOCK_UN);
    for (GList *link = watches; link; link = link->next) refresh(link->data);
    return ok;
}

void gossamer_shutter_unwatch(void *watch) {
    ShutterWatch *w = watch;
    if (!w) return;
    watches = g_list_remove(watches, w);
    g_signal_handlers_disconnect_by_data(w->monitor, w);
    g_file_monitor_cancel(w->monitor);
    g_object_unref(w->monitor);
    close(w->fd);
    g_free(w);
}
