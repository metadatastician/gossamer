// SPDX-License-Identifier: MPL-2.0
// Private Xvfb fixture. Forward configure requests, adjusting the two test
// windows' requested x coordinates as a compositor is permitted to do.
#include <X11/Xlib.h>
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv) {
    if (argc != 3) return 2;
    Window a = strtoul(argv[1], NULL, 0), b = strtoul(argv[2], NULL, 0);
    Display *display = XOpenDisplay(NULL);
    if (!display) return 1;
    XSelectInput(display, DefaultRootWindow(display), SubstructureRedirectMask);
    XSync(display, False);
    puts("ready");
    fflush(stdout);
    for (;;) {
        XEvent event;
        XNextEvent(display, &event);
        if (event.type == MapRequest) XMapWindow(display, event.xmaprequest.window);
        if (event.type != ConfigureRequest) continue;
        XConfigureRequestEvent *r = &event.xconfigurerequest;
        XWindowChanges changes = {
            .x = r->x, .y = r->y, .width = r->width, .height = r->height,
            .border_width = r->border_width, .sibling = r->above, .stack_mode = r->detail
        };
        if ((r->window == a || r->window == b) && (r->value_mask & CWX)) {
            changes.x++;
            printf("%lu %d %d\n", r->window, r->x, changes.x);
            fflush(stdout);
        }
        XConfigureWindow(display, r->window, r->value_mask, &changes);
    }
}
