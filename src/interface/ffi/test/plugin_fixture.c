// SPDX-License-Identifier: MPL-2.0
// Copyright (c) Jonathan D.A. Jewell <j.d.a.jewell@open.ac.uk>
// A foreign consumer of the version-1 vtable prefix through channel_bind_async.
#include <stddef.h>
#include <stdint.h>

typedef const char *(*handler)(const char *, void *);
typedef int (*bind_handler)(uint64_t, const char *, handler, void *);
struct vtable {
    uint32_t version;
    int (*eval)(uint64_t, const char *);
    int (*emit)(uint64_t, const char *, const char *);
    int (*emit_binary)(uint64_t, const char *, const uint8_t *, uint32_t);
    bind_handler channel_bind;
    bind_handler channel_bind_async;
};

static void (*while_running)(void);
static const struct vtable *host;
static uint64_t own_channel;

static const char *reply(const char *payload, void *data) {
    (void)payload;
    (void)data;
    if (while_running) {
        while_running();
        if (host->channel_bind(own_channel, "late.sync", reply, NULL) == 0 ||
            host->channel_bind_async(own_channel, "late.async", reply, NULL) == 0)
            return "late registration accepted";
    }
    return "fixture reply";
}

void gossamer_plugin_init(uint64_t window, uint64_t channel, const struct vtable *api) {
    (void)window;
    host = api;
    own_channel = channel;
    api->channel_bind(channel, "fixture.sync", reply, &while_running);
    api->channel_bind_async(channel, "fixture.async", reply, &while_running);
}
