// SPDX-License-Identifier: MPL-2.0
// Check the screen coordinates of the two visible GTK seam controls.
const {Atspi, GLib} = imports.gi;
Atspi.init();
const pids = ARGV.map(Number);
function center(node) {
    if (node.get_name() === 'Window seam' && node.get_state_set().contains(Atspi.StateType.SHOWING)) {
        const r = Atspi.Component.prototype.get_extents.call(node, Atspi.CoordType.SCREEN);
        if (r.width > 0) return r.x + r.width / 2;
    }
    for (let i = 0; i < node.get_child_count(); i++) {
        const child = node.get_child_at_index(i);
        const x = child && center(child);
        if (x != null) return x;
    }
    return null;
}
const desktop = Atspi.get_desktop(0);
const centers = new Map();
const deadline = GLib.get_monotonic_time() + 3000000;
do {
    while (GLib.MainContext.default().iteration(false)) {}
    centers.clear();
    for (let i = 0; i < desktop.get_child_count(); i++) {
        const app = desktop.get_child_at_index(i);
        if (app && pids.includes(app.get_process_id())) centers.set(app.get_process_id(), center(app));
    }
    const [a, b] = pids.map(pid => centers.get(pid));
    if (a != null && b != null && Math.abs(a - b) <= 1) {
        print('PASS stacked seam controls align after resize');
        imports.system.exit(0);
    }
    GLib.usleep(80000);
} while (GLib.get_monotonic_time() < deadline);
throw new Error('Seam centres after resize: ' + pids.map(pid => centers.get(pid)));
