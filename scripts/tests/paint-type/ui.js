// SPDX-License-Identifier: MPL-2.0
// Wait for a native reply or activate a control in one paint.type process.
const {Atspi, GLib} = imports.gi;
const [pid, operation, label] = ARGV;
Atspi.init();

function find(node) {
    if (!node) return null;
    if (operation === 'click') {
        if (node.get_role() === Atspi.Role.PUSH_BUTTON && node.get_name() === label)
            return node;
    } else if (node.get_name() === label || (node.get_text_iface() &&
               Atspi.Text.prototype.get_text.call(node, 0, -1) === label)) {
        return node;
    }

    for (let i = 0; i < node.get_child_count(); i++) {
        const match = find(node.get_child_at_index(i));
        if (match) return match;
    }
    return null;
}

function waitForControl() {
    const desktop = Atspi.get_desktop(0);
    const context = GLib.MainContext.default();
    const deadline = GLib.get_monotonic_time() + 20 * 1000000;
    do {
        while (context.pending()) context.iteration(false);
        for (let i = 0; i < desktop.get_child_count(); i++) {
            const app = desktop.get_child_at_index(i);
            if (app && app.get_process_id() === Number(pid)) {
                const match = find(app);
                if (match) return match;
            }
        }
        GLib.usleep(150000);
    } while (GLib.get_monotonic_time() < deadline);
    throw new Error(`PID ${pid} timed out waiting for ${label}`);
}

const control = waitForControl();
if (operation === 'click' && !control.do_action(0))
    throw new Error(`Could not activate ${label}`);
print(`${operation}: ${label}`);
