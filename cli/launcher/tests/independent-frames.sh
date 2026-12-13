#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# On a bare, private Xvfb display, add --adjust-moves after the CLI path
# to check clipped resize alignment (using AT-SPI) and adjusted positions.
# Run under a private session bus and X11 display, e.g. dbus-run-session -- xvfb-run -a …
set -euo pipefail
export GDK_BACKEND=x11 LC_ALL=C
host=$(realpath "${1:?path to gossamer CLI}")
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
export XDG_RUNTIME_DIR="$work/runtime"
mkdir -m 700 "$XDG_RUNTIME_DIR"
first= second= wm= resizing=0
cleanup() {
    if (( resizing )); then xdotool mouseup 1 2>/dev/null || true; fi
    for p in "$wm" "$first" "$second"; do
        if [[ -n $p ]]; then
            kill -CONT "$p" 2>/dev/null || true
            kill "$p" 2>/dev/null || true
            wait "$p" 2>/dev/null || true
        fi
    done
    for log in "$work"/{a,b}.log; do
        if [[ -f $log ]]; then cat "$log" >&2 || true; fi
    done
    rm -rf -- "$work"
}
trap cleanup EXIT
for dir in a b; do
    cp -R "$here/../../../tests/fixtures/frame-project" "$work/$dir"
done
cc "$here/frame-close-x11.c" -lX11 -o "$work/close"
if [[ ${2:-} == --adjust-moves ]]; then
    cc "$here/../../../scripts/tests/visible-control.c" -o "$work/control" $(pkg-config --cflags --libs atspi-2 gobject-2.0)
fi
expect() {
    for _ in {1..100}; do if "$@"; then return 0; fi; sleep .08; done
    echo "Timeout waiting for $*" >&2
    return 1
}
find_window() { xdotool search --all --onlyvisible --pid "$1" --name 'Gossamer Packaged Pair.*IPC' 2>/dev/null | head -1; }
rect() { xwininfo -id "$1" | awk '/Absolute upper-left X:/ {x=$NF} /Absolute upper-left Y:/ {y=$NF} /Width:/ {w=$NF} /Height:/ {h=$NF} END {print x,y,w,h}'; }
ipc() { xdotool getwindowname "$1" | awk -F ' IPC ' '{print $2}'; }
alive_view() {
    local id count
    read -r id count <<< "$(ipc "$1")"
    [[ $id == "$2" ]] && (( count > $3 ))
}
mapped() { xwininfo -id "$1" | grep -q 'Map State: IsViewable'; }
hidden() { ! mapped "$1"; }
touching_vertically() {
    local ax ay aw ah bx by bw bh
    read -r ax ay aw ah <<< "$(rect "$1")"
    read -r bx by bw bh <<< "$(rect "$2")"
    (( ay + ah == by || by + bh == ay ))
}
seam_centers_aligned() {
    local a_center b_center
    a_center=$("$work/control" "$first" center-x2 'Window seam') || return 1
    b_center=$("$work/control" "$second" center-x2 'Window seam') || return 1
    (( a_center-b_center <= 2 && b_center-a_center <= 2 ))
}
drag() {
    local x y w h
    read -r x y w h <<< "$(rect "$1")"
    x=$((x+w/2)); y=$((y+24))
    xdotool windowfocus "$1" mousemove "$x" "$y" sleep .1 mousedown 1 sleep .1 \
        mousemove "$((x+$2))" "$((y+$3))" sleep .3
    if [[ -n ${4:-} ]] && ! expect touching_vertically "$1" "$4"; then
        xdotool mouseup 1
        return 1
    fi
    xdotool mouseup 1 sleep .3
}
key() { xdotool windowfocus "$1" key --clearmodifiers "ctrl+alt+$2" sleep .3; }
control_hidden() { ! "$work/control" "$1" rects "$2"; }
position() { [[ $(rect "$1") == "$2 $3 $4 $5" ]]; }
(cd "$work/a" && exec "$host" run) >"$work/a.log" 2>&1 & first=$!
expect find_window "$first" >/dev/null
a=$(find_window "$first")
read -r aid count <<< "$(ipc "$a")"
expect alive_view "$a" "$aid" "$count"
xdotool windowmove "$a" 160 120
sleep .2
read -r x y width height <<< "$(rect "$a")"
px=$((x+3)); py=$((y+3))
resizing=1
xdotool windowfocus "$a" mousemove "$px" "$py" sleep .1 mousedown 1 sleep .1 \
    mousemove "$((px-24))" "$((py-20))"
expect position "$a" "$((x-24))" "$((y-20))" "$((width+24))" "$((height+20))"
held=$(rect "$a")
# Make the released button and subsequent pointer move visible to the same
# poll. The new pointer location must not be applied to the ended resize.
kill -STOP "$first"
xdotool mouseup 1 mousemove "$((x+width/2))" "$((y+height/2))"
resizing=0
kill -CONT "$first"
sleep .2
after=$(rect "$a")
if [[ $after != "$held" ]]; then
    echo "Frame changed after resize release: held $held; after $after" >&2
    exit 1
fi
echo 'PASS northwest resize keeps its held geometry after button release'
(cd "$work/b" && exec "$host" run) >"$work/b.log" 2>&1 & second=$!
expect find_window "$second" >/dev/null
b=$(find_window "$second")
[[ $first != "$second" && $a != "$b" ]]
read -r bid count <<< "$(ipc "$b")"
expect alive_view "$b" "$bid" "$count"
shuttered() { [[ $(xdotool getwindowname "$1") == 'Gossamer — shuttered' ]]; }
xdotool windowfocus "$a" key --clearmodifiers ctrl+shift+F11
expect shuttered "$a"
xdotool windowfocus "$b" key --clearmodifiers ctrl+shift+F12
expect shuttered "$b"
# Restore from the other process; its manually closed pane must stay closed.
xdotool windowfocus "$a" key --clearmodifiers ctrl+shift+F12
expect alive_view "$b" "$bid" "$count"
shuttered "$a"
xdotool key --clearmodifiers ctrl+shift+F11
expect alive_view "$a" "$aid" 0
echo 'PASS cross-process boss shutter and selective restore'
for edge in right bottom left top; do
    leading=$a; trailing=$b
    if [[ $edge == left || $edge == top ]]; then leading=$b;trailing=$a;fi
    xdotool windowmove "$leading" 60 60
    read -r _ _ w h <<< "$(rect "$leading")"
    if [[ $edge == right || $edge == left ]]; then
        xdotool windowmove "$trailing" "$((60+w+38))" 60
        dx=34;dy=0
    else
        xdotool windowmove "$trailing" 60 "$((60+h+38))"
        dx=0;dy=34
    fi
    if [[ $leading != "$a" ]]; then dx=$((-dx));dy=$((-dy));fi
    sleep .4
    vertical_peer=
    if (( dy != 0 )); then vertical_peer=$b; fi
    drag "$a" "$dx" "$dy" "$vertical_peer"
    read -r x y bw bh <<< "$(rect "$b")"
    drag "$a" 11 9
    expect position "$b" "$((x+11))" "$((y+9))" "$bw" "$bh"
    if [[ $edge == top && ${2:-} == --adjust-moves ]]; then
        # B is the narrower upper window. Widening it shifts the midpoint
        # of the shared edge while the lower window stays stationary.
        read -r bx by bw bh <<< "$(rect "$b")"
        px=$((bx+bw-3)); py=$((by+bh/2))
        resizing=1
        xdotool windowraise "$b" mousemove "$px" "$py" mousedown 1 sleep .1 mousemove "$((px+12))" "$py"
        expect position "$b" "$bx" "$by" "$((bw+12))" "$bh"
        xdotool mouseup 1
        resizing=0
        expect touching_vertically "$a" "$b"
        expect seam_centers_aligned
        echo 'PASS stacked seam controls align after resize'
    fi
    key "$a" u
    before=$(rect "$b")
    drag "$a" "$((-dx))" "$((-dy))"
    [[ $(rect "$b") == "$before" ]]
    drag "$a" "$dx" "$dy"
    key "$trailing" m
    expect hidden "$trailing"
    if [[ ${2:-} == --adjust-moves ]]; then
        host_pid=$first
        if [[ $leading == "$b" ]]; then host_pid=$second; fi
        expect "$work/control" "$host_pid" rects 'Edit layout' >/dev/null
        expect control_hidden "$host_pid" 'Window seam'
        expect "$work/control" "$host_pid" click 'Edit layout'
        expect "$work/control" "$host_pid" rects 'Window seam' >/dev/null
        expect "$work/control" "$host_pid" click 'Done editing'
        expect control_hidden "$host_pid" 'Window seam'
        echo "PASS $edge standalone merge shows the divider only during layout editing"
    fi
    read -r _ ac <<< "$(ipc "$a")"; read -r _ bc <<< "$(ipc "$b")"
    expect alive_view "$a" "$aid" "$ac";expect alive_view "$b" "$bid" "$bc"
    if [[ ${2:-} == --adjust-moves && ( $edge == right || $edge == bottom ) ]]; then
        bash "$here/../../../scripts/tests/merged-controls.sh" "$work/control" "$host_pid" "$leading" "$edge"
    fi
    key "$leading" s;expect mapped "$trailing"
    echo "PASS $edge from separate launches: move, unclip, merge, IPC and split"
done
# Close the hosting frame while the other project is embedded.
xdotool windowmove "$a" 60 60
read -r _ _ w h <<< "$(rect "$a")"
xdotool windowmove "$b" "$((60+w+38))" 60
sleep .4
drag "$a" 34 0
if [[ ${2:-} == --adjust-moves ]]; then
    cc "$here/frame-adjust-wm.c" -lX11 -o "$work/adjust"
    "$work/adjust" "$a" "$b" >"$work/moves" & wm=$!
    expect grep -q '^ready$' "$work/moves"
    for source in "$a" "$b"; do
        read -r old_ax _ <<< "$(rect "$a")"; read -r old_bx _ <<< "$(rect "$b")"
        drag "$source" 12 0
        first_pose=$(rect "$a"); second_pose=$(rect "$b")
        read -r ax _ <<< "$first_pose"; read -r bx _ <<< "$second_pose"
        # Allow the compositor's one-pixel adjustments on either move.
        (( ax-old_ax >= 10 && ax-old_ax <= 15 && bx-old_bx >= 10 && bx-old_bx <= 15 ))
        count=$(wc -l < "$work/moves")
        sleep .8
        [[ $(rect "$a") == "$first_pose" && $(rect "$b") == "$second_pose" ]]
        [[ $(wc -l < "$work/moves") -eq $count ]]
    done
    kill "$wm"; wait "$wm" || true; wm=
    echo 'PASS adjusted moves from either frame settle after release'
fi
key "$a" m
expect hidden "$b"
"$work/close" "$a"; wait "$first"; first=
expect mapped "$b"
read -r _ count <<< "$(ipc "$b")";expect alive_view "$b" "$bid" "$count"
"$work/close" "$b";wait "$second";second=
echo 'PASS independent close and surviving IPC'
