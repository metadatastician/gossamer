#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail
driver=${1:?path to compiled visible-control}
pid=${2:?Hello PID}

wait_for() {
    local deadline=$((SECONDS+10))
    until "$@"; do
        if (( SECONDS >= deadline )); then
            echo "PID $pid timed out waiting for $*" >&2
            return 1
        fi
        sleep .1
    done
}

click() { "$driver" "$pid" click "$1"; }
reply() {
    local value
    value=$("$driver" "$pid" text 'Native reply') && [[ $value == "$1" ]]
}
heading() {
    family=$("$driver" "$pid" heading-font 'Hello Gossamer') || return 1
    case "$1" in
        gui) [[ ${family,,} != *mono* ]];;
        tui) [[ ${family,,} == *mono* ]];;
        restored) [[ $family == "$gui_font" ]];;
    esac
}

wait_for reply 'No reply yet.'
wait_for heading gui
gui_font=$family
wait_for click Transmute
wait_for click 'Text (TUI)'
wait_for heading tui
echo "PID $pid rendered TUI ($family)"
wait_for click Transmute
wait_for click 'Graphical (GUI)'
wait_for heading restored
echo "PID $pid restored GUI ($family)"
wait_for reply 'No reply yet.'
wait_for click 'Read window mode'
wait_for reply '{"ok":true,"mode":"free"}'
echo "PID $pid restored GUI received the native window-mode reply"
