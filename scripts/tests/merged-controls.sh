#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail
driver=$1 pid=$2 window=$3
query() { "$driver" "$pid" "$@"; }
key() { xdotool windowfocus "$window" key --clearmodifiers "$1"; }
wait_for() {
    for _ in {1..40}; do if "$@"; then return; fi; sleep .1; done
    echo "Timed out waiting for $*" >&2
    return 1
}
moved() { local p; p=$(query value 'Merged divider') && [[ $p != "$original" ]]; }
wait_for query click 'Edit layout'
wait_for query showing 'Done editing'
wait_for query showing 'Merged divider'
original=$(query value 'Merged divider')
read -r x y width height < <(query rect 'Merged divider')
if [[ $4 == right ]]; then
    px=$((x+original+2)); py=$((y+height/3)); dx=28; dy=0
else
    px=$((x+width/3)); py=$((y+original+2)); dx=0; dy=28
fi
drag_divider() {
    xdotool mousemove "$px" "$py" mousedown 1 sleep .1 mousemove "$((px+dx))" "$((py+dy))" sleep .2 mouseup 1
}
query click Locks
wait_for query click 'Lock merge boundary'
xdotool key Escape
drag_divider
query adjust 'Merged divider'
[[ $(query value 'Merged divider') == "$original" ]]
key ctrl+alt+l
drag_divider
wait_for moved
key ctrl+alt+f
wait_for query showing 'Restore frame'
if query showing Locks; then echo 'Title bar still visible' >&2; exit 1; fi
key ctrl+alt+f
wait_for query showing Locks
key ctrl+alt+f
wait_for query click 'Restore frame'
wait_for query showing Locks
if [[ $4 == right ]]; then
    sample='An external editor copied a a repeated word.'
    printf '%s' "$sample" | xclip -selection clipboard
    key ctrl+alt+k
    lint_window() { xdotool search --onlyvisible --name '^Gossamer text lint$' | head -n 1; }
    wait_for lint_window >/dev/null
    lint_pid=$(xdotool getwindowpid "$(lint_window)")
    findings() { "$driver" "$lint_pid" text 'Lint findings' | grep -F 'Vale.Repetition'; }
    wait_for findings
    [[ $(xclip -selection clipboard -o) == "$sample" ]]
    wait_for "$driver" "$lint_pid" click Close
    echo 'PASS clipboard shortcut, visible Vale finding and original clipboard'
fi
# Leave it locked. The caller immediately splits and checks both original views.
key ctrl+alt+l
echo 'PASS divider lock, unlock, hide frame and restore'
