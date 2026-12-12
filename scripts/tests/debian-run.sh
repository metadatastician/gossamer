#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Run in a disposable X11 session with the Debian package installed.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
driver=$(mktemp)
trap 'rm -f "$driver"' EXIT
cc "$here/visible-control.c" -o "$driver" $(pkg-config --cflags --libs atspi-2 gobject-2.0)
cd /usr/share/gossamer/examples/hello
unset GOSSAMER_WASM LD_LIBRARY_PATH
export GDK_BACKEND=x11 GTK_MODULES=gail:atk-bridge LIBGL_ALWAYS_SOFTWARE=1
openbox >/dev/null 2>&1 &
wm=$!
app=
cleanup() {
    rm -f "$driver"
    if [[ -n $app ]]; then kill "$app" 2>/dev/null || true; fi
    kill "$wm" 2>/dev/null || true
}
trap cleanup EXIT
timeout 10 bash -c 'until wmctrl -m 2>/dev/null | grep -q Openbox; do sleep 0.1; done'

check_launches() {
    local executable=$1 window launch
    shift
    for launch in 1 2; do
        echo "Launch $launch: gossamer $*"
        /usr/bin/gossamer "$@" &
        app=$!
        window=$(timeout 30 xdotool search --sync --all --onlyvisible --limit 1 --pid "$app" --name '^Hello Gossamer$')
        [[ $(readlink "/proc/$app/exe") == "$executable" ]]
        timeout 60 bash "$here/hello-transmute.sh" "$driver" "$app"
        wmctrl -ic "$(printf '0x%x' "$window")"
        timeout 20 tail --pid="$app" -f /dev/null
        wait "$app"
        app=
        if xdotool search --onlyvisible --name '^Hello Gossamer$' >/dev/null; then
            echo 'Hello window still visible after close' >&2
            return 1
        fi
        echo "Launch $launch closed with exit 0"
    done
}

check_launches /usr/bin/gossamer-desktop run
check_launches /usr/bin/gossamer-launcher /usr/share/gossamer/cli.wasm run
