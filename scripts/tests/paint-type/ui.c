// SPDX-License-Identifier: MPL-2.0
// Find a control or native reply in one paint.type process via the AT-SPI C API.
#include <atspi/atspi.h>
#include <stdio.h>

G_DEFINE_AUTOPTR_CLEANUP_FUNC(AtspiAccessible, g_object_unref)
G_DEFINE_AUTOPTR_CLEANUP_FUNC(AtspiAction, g_object_unref)
G_DEFINE_AUTOPTR_CLEANUP_FUNC(AtspiText, g_object_unref)

static AtspiAccessible *find_control(AtspiAccessible *node, const char *label, gboolean click) {
    g_autofree char *name = atspi_accessible_get_name(node, NULL);
    if (g_strcmp0(name, label) == 0 &&
        (!click || atspi_accessible_get_role(node, NULL) == ATSPI_ROLE_PUSH_BUTTON))
        return g_object_ref(node);

    if (!click) {
        g_autoptr(AtspiText) text = atspi_accessible_get_text_iface(node);
        if (text) {
            g_autofree char *value = atspi_text_get_text(text, 0, -1, NULL);
            if (g_strcmp0(value, label) == 0) return g_object_ref(node);
        }
    }
    int children = atspi_accessible_get_child_count(node, NULL);
    for (int i = 0; i < children; i++) {
        g_autoptr(AtspiAccessible) child = atspi_accessible_get_child_at_index(node, i, NULL);
        if (child) {
            AtspiAccessible *match = find_control(child, label, click);
            if (match) return match;
        }
    }
    return NULL;
}

int main(int argc, char **argv) {
    if (argc != 4) return 2;
    const gboolean click = g_str_equal(argv[2], "click");
    if (!click && !g_str_equal(argv[2], "wait")) return 2;
    const guint64 pid = g_ascii_strtoull(argv[1], NULL, 10);
    if (atspi_init() != 0) return 1;
    g_autoptr(AtspiAccessible) desktop = atspi_get_desktop(0);
    if (!desktop) return 1;
    const gint64 deadline = g_get_monotonic_time() + 20 * G_TIME_SPAN_SECOND;
    do {
        while (g_main_context_iteration(NULL, FALSE)) {}
        int apps = atspi_accessible_get_child_count(desktop, NULL);
        for (int i = 0; i < apps; i++) {
            g_autoptr(AtspiAccessible) app = atspi_accessible_get_child_at_index(desktop, i, NULL);
            if (!app || atspi_accessible_get_process_id(app, NULL) != pid) continue;
            g_autoptr(AtspiAccessible) match = find_control(app, argv[3], click);
            if (!match) continue;
            if (click) {
                g_autoptr(AtspiAction) action = atspi_accessible_get_action_iface(match);
                if (!action || !atspi_action_do_action(action, 0, NULL)) return 1;
            }
            printf("%s: %s\n", argv[2], argv[3]);
            return 0;
        }
        g_usleep(150000);
    } while (g_get_monotonic_time() < deadline);
    fprintf(stderr, "PID %s timed out waiting for %s\n", argv[1], argv[3]);
    return 1;
}
