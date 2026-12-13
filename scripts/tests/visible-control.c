// SPDX-License-Identifier: MPL-2.0
// Query a showing GTK or WebKit accessible in a specific application process.
#include <atspi/atspi.h>
#include <stdio.h>

G_DEFINE_AUTOPTR_CLEANUP_FUNC(AtspiAccessible, g_object_unref)
G_DEFINE_AUTOPTR_CLEANUP_FUNC(AtspiStateSet, g_object_unref)
G_DEFINE_AUTOPTR_CLEANUP_FUNC(AtspiAction, g_object_unref)
G_DEFINE_AUTOPTR_CLEANUP_FUNC(AtspiText, g_object_unref)
G_DEFINE_AUTOPTR_CLEANUP_FUNC(AtspiComponent, g_object_unref)

static gboolean matches_visible(AtspiAccessible *node, const char *name, gboolean heading) {
    g_autofree char *label = atspi_accessible_get_name(node, NULL);
    if (g_strcmp0(name, label) != 0 ||
        (heading && atspi_accessible_get_role(node, NULL) != ATSPI_ROLE_HEADING)) return FALSE;
    g_autoptr(AtspiStateSet) states = atspi_accessible_get_state_set(node);
    return states && atspi_state_set_contains(states, ATSPI_STATE_SHOWING);
}

static AtspiAccessible *find_visible(AtspiAccessible *node, const char *name, gboolean heading) {
    if (matches_visible(node, name, heading)) return g_object_ref(node);
    int children = atspi_accessible_get_child_count(node, NULL);
    for (int i = 0; i < children; i++) {
        g_autoptr(AtspiAccessible) child = atspi_accessible_get_child_at_index(node, i, NULL);
        if (!child) continue;
        AtspiAccessible *found = find_visible(child, name, heading);
        if (found) return found;
    }
    return NULL;
}

static gboolean print_rects(AtspiAccessible *node, const char *name, const char *focus_rect) {
    gboolean found = FALSE;
    if (matches_visible(node, name, FALSE)) {
        g_autoptr(AtspiComponent) component = atspi_accessible_get_component_iface(node);
        g_autofree AtspiRect *r = component ? atspi_component_get_extents(component, ATSPI_COORD_TYPE_SCREEN, NULL) : NULL;
        if (r && r->width > 0 && r->height > 0) {
            g_autofree char *box = g_strdup_printf("%d %d %d %d", r->x, r->y, r->width, r->height);
            if (focus_rect) {
                if (g_str_equal(focus_rect, box)) return atspi_component_grab_focus(component, NULL);
            } else {
                puts(box);
                found = TRUE;
            }
        }
    }
    int children = atspi_accessible_get_child_count(node, NULL);
    for (int i = 0; i < children; i++) {
        g_autoptr(AtspiAccessible) child = atspi_accessible_get_child_at_index(node, i, NULL);
        if (child && print_rects(child, name, focus_rect)) found = TRUE;
    }
    return found;
}

static gboolean query(AtspiAccessible *node, const char *operation) {
    if (g_str_equal(operation, "showing")) return TRUE;
    if (g_str_equal(operation, "value") || g_str_equal(operation, "adjust")) {
        AtspiValue *value = atspi_accessible_get_value_iface(node);
        if (!value) return FALSE;
        double pos = atspi_value_get_current_value(value, NULL);
        gboolean ok = TRUE;
        if (g_str_equal(operation, "adjust")) {
            double max = atspi_value_get_maximum_value(value, NULL);
            ok = atspi_value_set_current_value(value, pos + (pos + 25 <= max ? 25 : -25), NULL);
        } else printf("%.0f\n", pos);
        g_object_unref(value);
        return ok;
    }
    if (g_str_equal(operation, "click")) {
        g_autoptr(AtspiAction) action = atspi_accessible_get_action_iface(node);
        return action && atspi_action_do_action(action, 0, NULL);
    }
    if (g_str_equal(operation, "center-x2") || g_str_equal(operation, "rect")) {
        g_autoptr(AtspiComponent) component = atspi_accessible_get_component_iface(node);
        g_autofree AtspiRect *r = component ? atspi_component_get_extents(component, ATSPI_COORD_TYPE_SCREEN, NULL) : NULL;
        if (!r || r->width <= 0) return FALSE;
        if (g_str_equal(operation, "rect")) {
            printf("%d %d %d %d\n", r->x, r->y, r->width, r->height);
            return TRUE;
        }
        // Keep half-pixel centres exact for odd-sized controls.
        printf("%d\n", 2 * r->x + r->width);
        return TRUE;
    }
    g_autoptr(AtspiText) text = atspi_accessible_get_text_iface(node);
    if (!text) return FALSE;
    if (g_str_equal(operation, "heading-font")) {
        int start, end;
        g_autoptr(GHashTable) attrs = atspi_text_get_attribute_run(text, 0, TRUE, &start, &end, NULL);
        const char *font = attrs ? g_hash_table_lookup(attrs, "family-name") : NULL;
        if (!font || !*font) return FALSE;
        puts(font);
        return TRUE;
    }
    if (g_str_equal(operation, "text")) {
        g_autofree char *value = atspi_text_get_text(text, 0, -1, NULL);
        if (!value) return FALSE;
        puts(value);
        return TRUE;
    }
    return FALSE;
}

int main(int argc, char **argv) {
    if ((argc != 4 && !(argc == 5 && g_str_equal(argv[2], "focus-rect"))) || atspi_init() != 0) return 1;
    const guint64 pid = g_ascii_strtoull(argv[1], NULL, 10);
    g_autoptr(AtspiAccessible) desktop = atspi_get_desktop(0);
    if (!desktop || !pid) return 1;
    int apps = atspi_accessible_get_child_count(desktop, NULL);
    for (int i = 0; i < apps; i++) {
        g_autoptr(AtspiAccessible) app = atspi_accessible_get_child_at_index(desktop, i, NULL);
        if (!app || atspi_accessible_get_process_id(app, NULL) != pid) continue;
        if (g_str_equal(argv[2], "focus-rect") && argc == 5) return print_rects(app, argv[3], argv[4]) ? 0 : 1;
        if (g_str_equal(argv[2], "rects")) return print_rects(app, argv[3], NULL) ? 0 : 1;
        g_autoptr(AtspiAccessible) node = find_visible(app, argv[3], g_str_equal(argv[2], "heading-font"));
        if (node) return query(node, argv[2]) ? 0 : 1;
    }
    return 1;
}
