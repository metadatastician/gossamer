// SPDX-License-Identifier: MPL-2.0
// Editor-independent lint host. Providers read the same UTF-8 snapshot on stdin.
#include <gtk/gtk.h>
#include <stdio.h>

#ifndef GOSSAMER_LINT_DATA
#define GOSSAMER_LINT_DATA "/usr/share/gossamer/lint"
#endif

static gchar *read_stdin(gsize *length, GError **error) {
    GString *input = g_string_new(NULL);
    char buffer[8192];
    size_t n;
    while ((n = fread(buffer, 1, sizeof buffer, stdin)) > 0)
        g_string_append_len(input, buffer, n);
    if (ferror(stdin)) {
        g_set_error_literal(error, G_FILE_ERROR, G_FILE_ERROR_FAILED, "Cannot read standard input");
        g_string_free(input, TRUE);
        return NULL;
    }
    *length = input->len;
    return g_string_free(input, FALSE);
}

// Read only explicitly installed executable files in the user's provider directory.
static gboolean add_providers(GTree *providers, GError **error) {
    g_autofree char *path = g_build_filename(g_get_user_config_dir(), "gossamer", "lint.d", NULL);
    g_autoptr(GError) failure = NULL;
    g_autoptr(GDir) dir = g_dir_open(path, 0, &failure);
    if (!dir) {
        if (g_error_matches(failure, G_FILE_ERROR, G_FILE_ERROR_NOENT)) return TRUE;
        g_propagate_error(error, g_steal_pointer(&failure));
        return FALSE;
    }
    const char *name;
    while ((name = g_dir_read_name(dir))) {
        if (name[0] == '.') continue;
        g_autofree char *file = g_build_filename(path, name, NULL);
        if (g_file_test(file, G_FILE_TEST_IS_REGULAR) && g_file_test(file, G_FILE_TEST_IS_EXECUTABLE))
            g_tree_replace(providers, g_strdup(name), g_steal_pointer(&file));
    }
    return TRUE;
}

typedef struct {
    const char *input, *only;
    GString *report;
    int status;
} Run;

static gint by_name(gconstpointer a, gconstpointer b, gpointer unused) {
    (void)unused;
    return g_strcmp0(a, b);
}

static gboolean run_provider(gpointer key, gpointer value, gpointer data) {
    Run *run = data;
    const char *name = key;
    if (run->only && !g_str_equal(run->only, name)) return FALSE;
    g_autoptr(GError) error = NULL;
    g_autoptr(GSubprocess) child = g_subprocess_new(G_SUBPROCESS_FLAGS_STDIN_PIPE |
        G_SUBPROCESS_FLAGS_STDOUT_PIPE | G_SUBPROCESS_FLAGS_STDERR_PIPE, &error, (char *)value, NULL);
    g_autofree char *out = NULL, *err = NULL;
    int status = 2;
    if (child && g_subprocess_communicate_utf8(child, run->input, NULL, &out, &err, &error) &&
        g_subprocess_get_if_exited(child)) {
        status = MIN(g_subprocess_get_exit_status(child), 2);
    }
    if (out && *out) g_string_append_printf(run->report, "[%s]\n%s%s", name, out, g_str_has_suffix(out, "\n") ? "" : "\n");
    if (err && *err) g_string_append_printf(run->report, "[%s] %s%s", name, err, g_str_has_suffix(err, "\n") ? "" : "\n");
    if (error || status == 2)
        g_string_append_printf(run->report, "[%s] Provider failed%s%s\n", name, error ? ": " : ".", error ? error->message : "");
    else if (status == 1 && (!out || !*out))
        g_string_append_printf(run->report, "[%s] Findings reported without diagnostic text.\n", name);
    run->status = MAX(run->status, status);
    return FALSE;
}

static void show_report(const char *report) {
    GtkWidget *dialog = gtk_dialog_new_with_buttons("Gossamer text lint", NULL, 0, "_Close", GTK_RESPONSE_CLOSE, NULL);
    gtk_window_set_default_size(GTK_WINDOW(dialog), 640, 360);
    GtkWidget *scroll = gtk_scrolled_window_new(NULL, NULL);
    GtkWidget *view = gtk_text_view_new();
    atk_object_set_name(gtk_widget_get_accessible(view), "Lint findings");
    gtk_text_view_set_editable(GTK_TEXT_VIEW(view), FALSE);
    gtk_text_view_set_wrap_mode(GTK_TEXT_VIEW(view), GTK_WRAP_WORD_CHAR);
    gtk_text_buffer_set_text(gtk_text_view_get_buffer(GTK_TEXT_VIEW(view)), *report ? report : "No findings.", -1);
    gtk_container_add(GTK_CONTAINER(scroll), view);
    gtk_box_pack_start(GTK_BOX(gtk_dialog_get_content_area(GTK_DIALOG(dialog))), scroll, TRUE, TRUE, 0);
    gtk_widget_show_all(dialog);
    gtk_dialog_run(GTK_DIALOG(dialog));
    gtk_widget_destroy(dialog);
}

int main(int argc, char **argv) {
    gboolean clipboard = FALSE, selection = FALSE, window = FALSE;
    g_autofree char *only = NULL;
    GOptionEntry options[] = {
        {"clipboard", 0, 0, G_OPTION_ARG_NONE, &clipboard, "Check copied text", NULL},
        {"selection", 0, 0, G_OPTION_ARG_NONE, &selection, "Check the primary selection", NULL},
        {"window", 0, 0, G_OPTION_ARG_NONE, &window, "Display results in a window", NULL},
        {"provider", 0, 0, G_OPTION_ARG_STRING, &only, "Run one installed provider", "NAME"},
        {0}
    };
    g_autoptr(GOptionContext) context = g_option_context_new("[FILE|-] — lint UTF-8 text (stdin by default)");
    g_option_context_add_main_entries(context, options, NULL);
    g_autoptr(GError) error = NULL;
    if (!g_option_context_parse(context, &argc, &argv, &error) || argc > 2 ||
        clipboard + selection + (argc == 2) > 1) {
        g_printerr("%s\n", error ? error->message : "Choose exactly one text source.");
        return 2;
    }
    if ((clipboard || selection || window) && !gtk_init_check(NULL, NULL)) {
        g_printerr("No graphical display available.\n");
        return 2;
    }
    g_autofree char *input = NULL;
    gsize length = 0;
    if (clipboard || selection) {
        input = gtk_clipboard_wait_for_text(gtk_clipboard_get(selection ? GDK_SELECTION_PRIMARY : GDK_SELECTION_CLIPBOARD));
        if (input) length = strlen(input);
    } else if (argc == 2 && !g_str_equal(argv[1], "-")) {
        g_file_get_contents(argv[1], &input, &length, &error);
    } else {
        input = read_stdin(&length, &error);
    }
    g_autoptr(GString) report = g_string_new(NULL);
    g_autoptr(GTree) providers = g_tree_new_full(by_name, NULL, g_free, g_free);
    g_tree_insert(providers, g_strdup("vale"), g_build_filename(GOSSAMER_LINT_DATA, "vale-provider", NULL));
    Run run = {input, only, report, 2};
    if (!input || !g_utf8_validate(input, length, NULL)) {
        g_string_append(report, error ? error->message : (input ? "Input must be UTF-8 text without NUL bytes." : "No text available."));
    } else if (!add_providers(providers, &error)) {
        g_string_append(report, error->message);
    } else if (only && !g_tree_lookup(providers, only)) {
        g_string_append_printf(report, "Unknown provider: %s", only);
    } else {
        run.status = 0;
        g_tree_foreach(providers, run_provider, &run);
    }
    if (window) show_report(report->str);
    else if (report->len) fprintf(run.status == 2 ? stderr : stdout, "%s%s", report->str, g_str_has_suffix(report->str, "\n") ? "" : "\n");
    return run.status;
}
