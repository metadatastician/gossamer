// SPDX-License-Identifier: MPL-2.0
// Drive the installed Hello window through GTK and WebKit accessibility.
const {Atspi, GLib} = imports.gi;
Atspi.init();
const pid = Number(ARGV[0]);

function find(node, predicate) {
    if (!node) return null;
    if (predicate(node)) return node;
    for (let i = 0; i < node.get_child_count(); i++) {
        const found = find(node.get_child_at_index(i), predicate);
        if (found) return found;
    }
    return null;
}

function waitFor(label, predicate) {
    const deadline = GLib.get_monotonic_time() + 10 * 1000000;
    const desktop = Atspi.get_desktop(0);
    const context = GLib.MainContext.default();
    do {
        while (context.pending()) context.iteration(false);
        for (let i = 0; i < desktop.get_child_count(); i++) {
            const app = desktop.get_child_at_index(i);
            if (app && app.get_process_id() === pid) {
                const found = find(app, predicate);
                if (found) return found;
            }
        }
        GLib.usleep(100000);
    } while (GLib.get_monotonic_time() < deadline);
    throw new Error(`PID ${pid}: timed out waiting for ${label}`);
}

function click(name) {
    const node = waitFor(name, n => n.get_name() === name &&
        n.get_state_set().contains(Atspi.StateType.SHOWING));
    if (!node.do_action(0)) throw new Error(`Could not activate ${name}`);
}

function reply(expected) {
    waitFor(expected, n => n.get_name() === 'Native reply' &&
        n.get_state_set().contains(Atspi.StateType.SHOWING) && n.get_text_iface() &&
        Atspi.Text.prototype.get_text.call(n, 0, -1) === expected);
}

// Hello keeps the same live DOM in both modes. Read the rendered heading's
// family through WebKit to observe the stylesheet change and its reversal.
function headingFont(label, matches) {
    let family;
    waitFor(label, n => {
        if (n.get_role() !== Atspi.Role.HEADING || n.get_name() !== 'Hello Gossamer' ||
            !n.get_state_set().contains(Atspi.StateType.SHOWING)) return false;
        const [attributes] = Atspi.Text.prototype.get_attribute_run.call(n, 0, true);
        family = attributes['family-name'];
        return family && matches(family);
    });
    print(`PID ${pid}: ${label} (${family})`);
    return family;
}

reply('No reply yet.');
const guiFont = headingFont('original GUI', family => !/mono/i.test(family));
click('Transmute');
click('Text (TUI)');
headingFont('rendered TUI', family => /mono/i.test(family));
click('Transmute');
click('Graphical (GUI)');
headingFont('restored GUI', family => family === guiFont);
reply('No reply yet.');
click('Read window mode');
reply('{"ok":true,"mode":"free"}');
print(`PID ${pid}: restored GUI received the native window-mode reply`);
