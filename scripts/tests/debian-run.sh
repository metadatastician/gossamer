#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Run in a disposable X11 session with the Debian package installed.
set -euo pipefail
cd /usr/share/gossamer/examples/hello
openbox >/dev/null 2>&1 &
wm=$!
trap 'kill "$wm" 2>/dev/null || true' EXIT
timeout 10 bash -c 'until wmctrl -m 2>/dev/null | grep -q Openbox; do sleep 0.1; done'

gossamer run &
app=$!
window=$(timeout 25 xdotool search --sync --onlyvisible --pid "$app" --name '^Hello Gossamer$' | head -n 1)
wmctrl -ic "$(printf '0x%x' "$window")"
timeout 15 tail --pid="$app" -f /dev/null
wait "$app"
