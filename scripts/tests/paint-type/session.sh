#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail
operation=$1
document=$2
unset LD_LIBRARY_PATH PT_UI_FILE
export GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1 GTK_MODULES=gail:atk-bridge
openbox >/tmp/paint-type-wm.log 2>&1 &
wm=$!
app=
cleanup() {
    if [[ -n $app ]]; then kill "$app" 2>/dev/null || true; fi
    kill "$wm" 2>/dev/null || true
}
trap cleanup EXIT
timeout 12 bash -c 'until wmctrl -m 2>/dev/null | grep -q Openbox; do sleep .15; done'
/inputs/paint-type &
app=$!
window=$(timeout 30 xdotool search --sync --onlyvisible --all --limit 1 --pid "$app" --name '^paint\.type$')
xdotool windowactivate --sync "$window"
# The external application must load the library owned by the installed .deb.
lib=$(readlink -f /usr/lib/libgossamer.so.0)
dpkg-query -S "$lib"
grep -Fq " $lib" "/proc/$app/maps"
ui() { /inputs/paint-controls "$app" "$@"; }
file_action() {
    ui wait "$1"
    # The WebKit prompt may block the accessibility action until it is answered.
    ui click "$1" &
    local action=$!
    sleep 1
    xdotool key ctrl+a
    xdotool type --clearmodifiers "$document"
    xdotool key Return
    wait "$action"
}
ui wait 'Ready - drag on the canvas to paint.'
case "$operation" in
    create)
        test ! -e "$document"
        ui click '+ Layer'
        ui wait 'Layer 2'
        xdotool mousemove --window "$window" 620 350 mousedown 1 sleep .15 \
            mousemove --window "$window" 660 370 sleep .15 \
            mousemove --window "$window" 690 400 mouseup 1
        ui click Undo
        ui wait Undone.
        ui click Redo
        ui wait Redone.
        file_action 'Save .ptype'
        ui wait "Saved $document"
        test -s "$document"
        ;;
    reopen)
        file_action 'Open .ptype'
        ui wait "Opened $document"
        ui wait 'Layer 2'
        ui click '+ Layer'
        ui wait 'Layer 3'
        ;;
    *) exit 2 ;;
esac
wmctrl -ic "$(printf '0x%x' "$window")"
timeout 15 tail --pid="$app" -f /dev/null
wait "$app"
app=
echo "paint.type closed normally after $operation"
