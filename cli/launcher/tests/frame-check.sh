#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail
export LC_ALL=C

mode="${1:?expected lifecycle, layout or package}"
host="${2:?expected launcher path}"
guest="${3:-}"
here="$(cd -- "$(dirname -- "$0")" && pwd)"
work="$(mktemp -d)"
child=""
cleanup() {
    if [[ -n $child ]]; then
        kill "$child" 2>/dev/null || true
        wait "$child" 2>/dev/null || true
    fi
    [[ ! -s $work/stderr ]] || cat "$work/stderr" >&2
    rm -rf -- "$work"
}
trap cleanup EXIT
cc -Wall -Wextra -Werror "$here/frame-close-x11.c" -lX11 -o "$work/close"
if [[ $mode == package ]]; then
    cc "$here/../../../scripts/tests/visible-control.c" -o "$work/visible" $(pkg-config --cflags --libs atspi-2 gobject-2.0)
fi
trace="$work/stderr"
pattern='^Gossamer Ephapax Frame '
if [[ $mode == package ]]; then pattern='^Gossamer Packaged Pair'; fi

start() {
    "$host" "$@" 2>"$trace" &
    child=$!
}

finish() {
    local expected=$1 status=0
    wait "$child" || status=$?
    child=""
    [[ $status == "$expected" ]]
}

expect() {
    local attempts=100
    until "$@"; do
        (( --attempts )) || { printf 'Timed out checking %s\n' "$*" >&2; return 1; }
        sleep .08
    done
}

windows() {
    xdotool search --onlyvisible --all --pid "$child" --name "$pattern" 2>/dev/null || true
}

named() {
    xdotool search --onlyvisible --all --pid "$child" --name "$pattern$1($| \|)" 2>/dev/null
}

mapped() { windows | grep -qx "$1"; }
hidden() { ! mapped "$1"; }
both() { [[ $(windows | wc -l) == 2 ]]; }
capture_pair() {
    mapfile -t ids < <(windows)
    [[ ${#ids[@]} == 2 ]]
}

read_ipc() {
    local title
    title=$(xdotool getwindowname "$1" 2>/dev/null) || return 1
    [[ $title =~ \|\ IPC\ ([a-z0-9]+)\ ([0-9]+)$ ]] || return 1
    printf '%s %s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
}

advances() {
    local identity count
    read -r identity count < <(read_ipc "$1") || return 1
    [[ $identity == "$2" ]] && (( count > $3 ))
}

rect() {
    xwininfo -id "$1" | awk '/Absolute upper-left X:/ {x=$NF} /Absolute upper-left Y:/ {y=$NF} /Width:/ {w=$NF} /Height:/ {h=$NF} END {print x,y,w,h}'
}

drag() {
    local x y w h
    read -r x y w h < <(rect "$1")
    x=$((x+w/2)); y=$((y+25))
    xdotool windowfocus "$1" mousemove "$x" "$y" sleep 0.1 mousedown 1 sleep 0.1 \
        mousemove "$((x+$2))" "$((y+$3))" sleep 0.2 mouseup 1 sleep 0.2
}

key() {
    xdotool windowfocus "$1" key --clearmodifiers "ctrl+alt+$2" sleep 0.2
}

adjoining() {
    local x y w h u v bw bh
    read -r x y w h < <(rect "$first")
    read -r u v bw bh < <(rect "$second")
    if [[ $edge == right || $edge == left ]]; then
        (( x+w == u ))
    else
        (( y+h == v ))
    fi
}

clip() {
    local x y w h u v bw bh dx=0 dy=0
    read -r x y w h < <(rect "$a")
    read -r u v bw bh < <(rect "$b")
    case "$edge" in
        right) dx=$((u-x-w+5));; left) dx=$((u+bw-x-5));;
        bottom) dy=$((v-y-h+5));; top) dy=$((v+bh-y-5));;
    esac
    drag "$a" "$dx" "$dy"
    expect adjoining
}

layout() {
    local a b first second edge x y w h ident_a ident_b count_a count_b old pose_a pose_b
    if [[ $mode == package ]]; then start run --pair; else start "$guest"; fi
    local -a ids
    expect capture_pair
    # Slot one is the frame at the left of the initial placement.
    a=${ids[0]}; b=${ids[1]}
    if (( $(rect "$a" | cut -d' ' -f1) > $(rect "$b" | cut -d' ' -f1) )); then
        a=${ids[1]}; b=${ids[0]}
    fi
    expect read_ipc "$a" >/dev/null
    expect read_ipc "$b" >/dev/null
    key "$a" m
    expect both
    for edge in right left bottom top; do
        first=$a; second=$b
        if [[ $edge == left || $edge == top ]]; then first=$b; second=$a; fi
        xdotool windowsize "$a" 460 260 windowsize "$b" 460 260 windowmove "$first" 100 110
        if [[ $edge == right || $edge == left ]]; then
            xdotool windowmove "$second" 650 110
        else
            xdotool windowmove "$second" 100 500
        fi
        sleep .3
        clip
        read -r x y w h < <(rect "$b")
        drag "$a" 11 13
        [[ $(rect "$b") == "$((x+11)) $((y+13)) $w $h" ]]
        key "$a" u
        old=$(rect "$b")
        case "$edge" in
            right) drag "$a" -25 0;; left) drag "$a" 25 0;;
            bottom) drag "$a" 0 -25;; top) drag "$a" 0 25;;
        esac
        [[ $(rect "$b") == "$old" ]]
        ! adjoining
        clip
        pose_a=$(rect "$a"); pose_b=$(rect "$b")
        read -r ident_a count_a < <(read_ipc "$a")
        read -r ident_b count_b < <(read_ipc "$b")
        key "$first" m
        expect hidden "$second"
        if [[ $mode == package && ( $edge == right || $edge == bottom ) ]]; then
            bash "$here/../../../scripts/tests/merged-controls.sh" "$work/visible" "$child" "$first" "$edge"
        fi
        expect advances "$a" "$ident_a" "$count_a"
        expect advances "$b" "$ident_b" "$count_b"
        read -r ident_a count_a < <(read_ipc "$a")
        read -r ident_b count_b < <(read_ipc "$b")
        key "$first" s
        expect mapped "$second"
        [[ $(rect "$a") == "$pose_a" && $(rect "$b") == "$pose_b" ]]
        expect advances "$a" "$ident_a" "$count_a"
        expect advances "$b" "$ident_b" "$count_b"
        echo "PASS $edge clip, unclip, merge, split, same WebKit documents and IPC"
    done
    clip
    key "$first" m
    expect hidden "$second"
    read -r ident_b count_b < <(read_ipc "$second")
    "$work/close" "$first"
    expect hidden "$first"
    expect mapped "$second"
    if [[ $mode == package ]]; then
        # Ask the restored document for a fresh native reply. A remapped
        # WebKit view may throttle its background heartbeat on bare Xvfb.
        read -r x y w h < <(rect "$second")
        xdotool windowfocus --sync "$second" mousemove "$((x+100))" "$((y+115))" click 1 key F7
        expect named " survivor" | grep -Fxq "$second"
        expect advances "$second" "$ident_b" "$count_b"
        xdotool key F8
        expect hidden "$second"
        echo 'PASS restored project answered survivor IPC and requested close'
    else
        expect advances "$second" "$ident_b" "$count_b"
        "$work/close" "$second"
    fi
    finish 0
    grep -q 'layout 5 allow 0 applied 1' "$trace"
    for event in 3 4 5 6; do
        (( $(grep -c "layout $event allow 1 applied 1" "$trace") >= 4 ))
    done
    echo 'PASS rejects merge before clip and restores survivor after merged host close'
}

negative() {
    local label=$1 body=$2 message=$3 first=${4:-} cleanup_message=${5:-} first_window
    cat > "$work/control.wat" <<WAT
(module
 (import "env" "frame_v1_open" (func \$open (param i32) (result i32)))
 (import "env" "frame_v1_channel_open" (func \$channel (param i32) (result i32)))
 (import "env" "frame_v1_channel_close" (func \$drain (param i32)))
 (import "env" "frame_v1_await_close" (func \$await (result i32)))
 (import "env" "frame_v1_retire" (func \$retire (param i32)))
 (func (export "main") $body))
WAT
    wat2wasm "$work/control.wat" -o "$work/control.wasm"
    start "$work/control.wasm"
    if [[ -n $first ]]; then
        expect both
        first_window=$(named "$first")
        "$work/close" "$first_window"
    fi
    finish 1
    grep -Fq "$message" "$trace"
    if [[ -n $cleanup_message ]]; then grep -Fq "$cleanup_message" "$trace"; fi
    echo "PASS $label"
}

lifecycle() {
    local first second a b ident count
    for first in 1 2; do
        second=$((3-first))
        start "$guest"
        expect both
        a=$(named "$first"); b=$(named "$second")
        expect read_ipc "$a" >/dev/null
        expect read_ipc "$b" >/dev/null
        "$work/close" "$a"
        expect hidden "$a"
        read -r ident count < <(read_ipc "$b")
        expect advances "$b" "$ident" "$count"
        "$work/close" "$b"
        finish 0
        awk -v first="$first" -v second="$second" '
          $3 == "channel" && $4 == "drained" { drains[++nd] = $5 }
          $3 == "retire" { if (drains[++nr] != $4) exit 1; order[nr] = $4 }
          END { if (nd != 2 || nr != 2 || order[1] != first || order[2] != second) exit 1 }
        ' "$trace"
        echo "PASS close order $first $second with survivor IPC"
    done
    local view='i32.const 1 call $open'
    local pair="$view drop "'i32.const 2 call $open drop'
    local channel='i32.const 1 call $channel'
    negative 'duplicate view' "$view drop $view drop" 'slot already acquired' '' 'rollback 1'
    negative 'invalid slot' 'i32.const 3 call $open drop' 'invalid frame slot'
    negative 'premature retirement' "$view "'call $retire' 'does not match the close event'
    negative 'stale lease' "$pair "'call $await call $retire i32.const 1 call $retire' 'stale frame lease' 1
    negative 'different lease' "$pair "'call $await drop i32.const 2 call $retire' 'does not match the close event' 1
    negative 'undrained event' "$pair "'call $await drop call $await drop' 'close must be acknowledged' 1
    negative 'guest trap' "$pair $channel drop unreachable" 'unreachable' '' 'rollback 1'
    negative 'wrong-kind channel' "$view "'call $drain' 'invalid channel lease'
    negative 'channel before view' "$channel drop" 'channel requires an open view'
    negative 'duplicate channel' "$view drop $channel drop $channel drop" 'channel already acquired'
    negative 'retire before IPC drainage' "$pair $channel drop "'call $await call $retire' 'retirement requires drained IPC' 1
    negative 'double drainage' "$pair $channel drop "'call $await drop i32.const 257 call $drain i32.const 257 call $drain' 'stale channel lease' 1
    negative 'early return' "$view drop" 'without completing both frame leases' '' 'rollback 1'
    start "$work/absent.wasm"
    finish 1
    grep -Fq 'cannot read' "$trace"
    echo 'PASS missing artifact'
    printf '%s\n' '(module (import "env" "gossamer_groove_discover" (func (result i32))) (func (export "main")))' > "$work/control.wat"
    wat2wasm "$work/control.wat" -o "$work/control.wasm"
    start "$work/control.wasm"
    finish 1
    grep -Fq 'unknown import' "$trace"
    echo 'PASS restricted imports'
}

case "$mode" in
    lifecycle) lifecycle;;
    layout|package) layout;;
    *) exit 2;;
esac
: > "$trace"
