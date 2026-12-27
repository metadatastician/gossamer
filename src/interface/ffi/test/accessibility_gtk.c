// SPDX-License-Identifier: MPL-2.0
// Exercise the installed C contract against a running WebKit web process.
#include "../../gossamer.h"
#include <webkit2/webkit2.h>

typedef struct {
    unsigned calls;
    GossamerResult status;
    char *json;
} Reply;

static void received(GossamerResult status, const char *json, void *context) {
    Reply *reply = context;
    g_assert_cmpuint(++reply->calls, ==, 1);
    reply->status = status;
    reply->json = g_strdup(json);
}

static void tick(gint64 deadline) {
    g_assert_cmpint(g_get_monotonic_time(), <, deadline);
    g_main_context_iteration(NULL, FALSE);
    g_usleep(1000);
}

static void expect(GossamerHandle pane, const char *script, GossamerResult status, const char *json) {
    Reply reply = {0};
    g_assert_cmpint(gossamer_eval_json(pane, script, received, &reply), ==, GOSSAMER_OK);
    g_assert_cmpuint(reply.calls, ==, 0);
    gint64 deadline = g_get_monotonic_time() + 10 * G_TIME_SPAN_SECOND;
    while (!reply.calls) tick(deadline);
    g_assert_cmpint(reply.status, ==, status);
    g_assert_cmpstr(reply.json, ==, json);
    g_free(reply.json);
}

static void preferences(GossamerHandle pane, int motion, int contrast) {
    gint64 deadline = g_get_monotonic_time() + 10 * G_TIME_SPAN_SECOND;
    while (gossamer_a11y_prefers_reduced_motion(pane) != motion ||
           gossamer_a11y_prefers_high_contrast(pane) != contrast) tick(deadline);
}

static void load(GossamerHandle pane, WebKitWebView *view, const char *html) {
    g_assert_cmpint(gossamer_load_html(pane, html), ==, GOSSAMER_OK);
    gint64 deadline = g_get_monotonic_time() + 10 * G_TIME_SPAN_SECOND;
    while (webkit_web_view_is_loading(view) || gossamer_a11y_prefers_reduced_motion(pane) < 0)
        tick(deadline);
}

int main(void) {
    GossamerHandle pane = gossamer_create("Gossamer accessibility", 480, 320, 1, 1, 0);
    g_assert(pane);
    GtkWindow *window = gossamer_frame_gtk_widget(pane);
    WebKitWebView *view = g_object_get_data(G_OBJECT(window), "gossamer-webview");
    g_assert(WEBKIT_IS_WEB_VIEW(view));
    Reply pending = {0};
    g_assert_cmpint(gossamer_a11y_prefers_reduced_motion(pane), ==, -1);
    g_assert_cmpint(gossamer_a11y_prefers_high_contrast(0), ==, -1);
    g_assert_cmpint(gossamer_eval_json(0, "42", received, &pending), ==, GOSSAMER_NULL_POINTER);
    g_assert_cmpint(gossamer_eval_json(pane, NULL, received, &pending), ==, GOSSAMER_NULL_POINTER);
    g_assert_cmpint(gossamer_eval_json(pane, "42", NULL, NULL), ==, GOSSAMER_NULL_POINTER);
    g_assert_cmpint(gossamer_eval_json(pane, "\xff", received, &pending), ==, GOSSAMER_INVALID_PARAM);
    load(pane, view, "<input id='field'><p>Accessible content</p>");
    expect(pane, "({answer:42})", GOSSAMER_OK, "{\"answer\":42}");
    expect(pane, "null", GOSSAMER_OK, "null");
    expect(pane, "undefined", GOSSAMER_ERROR, NULL);
    expect(pane, "throw Error('expected')", GOSSAMER_ERROR, NULL);
    char *actual = g_strdup_printf("[%d,%d]", gossamer_a11y_prefers_reduced_motion(pane),
                                   gossamer_a11y_prefers_high_contrast(pane));
    expect(pane, "[+matchMedia('(prefers-reduced-motion: reduce)').matches,"
                 "+matchMedia('(prefers-contrast: more)').matches]", GOSSAMER_OK, actual);
    g_print("PASS asynchronous results, failures and WebKit media query parity %s\n", actual);
    g_free(actual);

    g_assert_cmpint(gossamer_a11y_announce(pane, "first", "polite"), ==, GOSSAMER_OK);
    g_assert_cmpint(gossamer_a11y_focus(pane, "input[id=\"field\"]"), ==, GOSSAMER_OK);
    expect(pane, "document.activeElement.id", GOSSAMER_OK, "\"field\"");
    char *padding = g_strnfill(4096, 'x');
    char *message = g_strconcat(padding, "';window.tampered=true;//\n\"\\✓", NULL);
    g_assert_cmpint(gossamer_a11y_announce(pane, message, "assertive"), ==, GOSSAMER_OK);
    g_free(padding);
    g_free(message);
    expect(pane, "(() => {const r=document.getElementById('gossamer-a11y-region');"
                 "return !window.tampered && r.textContent === 'x'.repeat(4096)+\"';window.tampered=true;//\\n\\\"\\\\✓\""
                 "&& r.getAttribute('aria-live')==='assertive' && r.getAttribute('aria-atomic')==='true'"
                 "&& document.querySelectorAll('#gossamer-a11y-region').length===1})()", GOSSAMER_OK, "true");
    g_assert_cmpint(gossamer_a11y_set_politeness(pane, "polite"), ==, GOSSAMER_OK);
    g_assert_cmpint(gossamer_a11y_announce(pane, "bad", "wrong"), ==, GOSSAMER_INVALID_PARAM);
    g_assert_cmpint(gossamer_a11y_announce(pane, "\xff", "polite"), ==, GOSSAMER_INVALID_PARAM);
    g_assert_cmpint(gossamer_a11y_focus(pane, NULL), ==, GOSSAMER_NULL_POINTER);
    expect(pane, "document.getElementById('gossamer-a11y-region').getAttribute('aria-live')",
           GOSSAMER_OK, "\"polite\"");
    g_print("PASS focus, full Unicode announcement, live priority change and invalid inputs\n");

    // A fixture in the private world controls both preferences independently.
    // Main-world content attempts to report the opposite.
    WebKitUserContentManager *manager = webkit_web_view_get_user_content_manager(view);
    WebKitUserScript *fixture = webkit_user_script_new_for_world(
        "globalThis.matchMedia=q=>Object.assign(new EventTarget(),"
        "{matches:q==='(prefers-reduced-motion: reduce)'});",
        WEBKIT_USER_CONTENT_INJECT_TOP_FRAME, WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START,
        "gossamer-accessibility", NULL, NULL);
    webkit_user_content_manager_add_script(manager, fixture);
    webkit_user_script_unref(fixture);
    load(pane, view, "<script>window.matchMedia=q=>({matches:false})</script>");
    preferences(pane, 1, 0);
    expect(pane, "typeof window.webkit?.messageHandlers?.gossamer_media", GOSSAMER_OK, "\"undefined\"");
    webkit_web_view_evaluate_javascript(view,
        "queries[0].matches=false;queries[1].matches=true;queries[1].dispatchEvent(new Event('change'))",
        -1, "gossamer-accessibility", NULL, NULL, NULL, NULL);
    preferences(pane, 0, 1);
    g_print("PASS isolated preference positives and live changes after navigation\n");

    g_assert_cmpuint(pending.calls, ==, 0);
    g_assert_cmpint(gossamer_eval_json(pane, "42", received, &pending), ==, GOSSAMER_OK);
    g_assert_cmpint(gossamer_request_close(pane), ==, GOSSAMER_OK);
    g_assert_cmpint(gossamer_a11y_prefers_high_contrast(pane), ==, -1);
    g_assert_cmpint(gossamer_eval_json(pane, "42", received, &pending), ==, GOSSAMER_ALREADY_CONSUMED);
    gossamer_destroy(pane);
    gint64 deadline = g_get_monotonic_time() + 10 * G_TIME_SPAN_SECOND;
    while (!pending.calls) tick(deadline);
    g_assert_cmpint(pending.status, ==, GOSSAMER_ALREADY_CONSUMED);
    g_assert_null(pending.json);
    g_print("PASS late completion after close and handle destruction\n");
}
