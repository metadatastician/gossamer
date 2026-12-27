#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail
export LC_ALL=C

mode="${1:?expected lifecycle, layout, package, workbench, controls or accessibility}"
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
if [[ $mode == package || $mode == workbench ]]; then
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

gone() { ! xwininfo -id "$1" >/dev/null 2>&1; }

# The two pages have different controls. Check the native response on one
# and a title mutation on the other, including after its companion closes.
hello_reply() {
    [[ $("$work/visible" "$child" text 'Native reply') == '{"ok":true,"mode":"free"}' ]]
}

controls_title() {
    [[ $(xdotool getwindowname "$1") == 'Gossamer v'* ]]
}

workbench() {
    local a b first second edge=right aw ah bw bh survivor launcher entry windows_json
    pattern='^Workbench - '
    # The native and Wasm-backed single-window commands must use page one.
    for launcher in native wasm; do
        if [[ $launcher == wasm ]]; then
            start /usr/share/gossamer/cli.wasm run
        else
            start run
        fi
        expect named Hello >/dev/null
        a=$(named Hello)
        expect "$work/visible" "$child" click 'Read window mode'
        expect hello_reply
        [[ $(windows | wc -l) == 1 ]]
        "$work/close" "$a"
        timeout 20 tail --pid="$child" -f /dev/null
        finish 0
        echo "PASS workbench $launcher single-window launch, reply and close"
    done

    for survivor in hello controls; do
        start run --pair
        expect both
        a=$(named Hello)
        b=$(named Controls)
        read -r _ _ aw ah < <(rect "$a")
        read -r _ _ bw bh < <(rect "$b")
        (( aw < bw && ah < bh ))
        expect "$work/visible" "$child" showing 'Read window mode'
        expect "$work/visible" "$child" showing 'Set Title'
        first=$a
        second=$b
        xdotool windowmove "$a" 60 100 windowmove "$b" "$((60+aw+38))" 100
        sleep .3
        clip
        key "$a" m
        expect hidden "$b"
        if [[ $survivor == controls ]]; then
            expect "$work/visible" "$child" click 'Read window mode'
            expect hello_reply
        fi
        key "$a" s
        expect mapped "$b"
        if [[ $survivor == controls ]]; then
            expect hello_reply
            "$work/close" "$a"
            expect gone "$a"
            expect "$work/visible" "$child" click 'Set Title'
            expect controls_title "$b"
            "$work/close" "$b"
        else
            expect "$work/visible" "$child" click 'Set Title'
            expect controls_title "$b"
            "$work/close" "$b"
            expect gone "$b"
            expect mapped "$a"
            expect "$work/visible" "$child" click 'Read window mode'
            expect hello_reply
            "$work/close" "$a"
        fi
        timeout 20 tail --pid="$child" -f /dev/null
        finish 0
        echo "PASS workbench, distinct sizes, clip, merge, split, $survivor survives and closes"
    done

    # A bad second page must fail before the first frame is acquired.
    mkdir "$work/project"
    cd "$work/project"
    echo '<p>first</p>' > index.html
    ln -s ../outside.html escape.html
    echo '<p>outside</p>' > ../outside.html
    for entry in missing.html ../outside.html escape.html https://example.invalid/page.html; do
        printf '{"build":{"frontendDist":"."},"app":{"windows":[{},{"url":"%s"}]}}\n' "$entry" > gossamer.conf.json
        if timeout 8 "$host" run --pair 2>"$trace"; then return 1; fi
        grep -Eq 'cannot load current project: (InvalidWindowEntry|FileNotFound)' "$trace"
    done
    for windows_json in '[{},{"visible":false}]' '[{},{},{}]' '[{},{"minWidth":500,"maxWidth":400}]'; do
        printf '{"build":{"frontendDist":"."},"app":{"windows":%s}}\n' "$windows_json" > gossamer.conf.json
        if timeout 8 "$host" run --pair 2>"$trace"; then return 1; fi
        grep -Eq 'cannot load current project: (FramePairRequiresVisibleDecoratedWindows|ExpectedTwoProjectWindows|InvalidWindowLimits)' "$trace"
    done
    echo 'PASS workbench rejects missing or out-of-root pages, hidden frames, extra slots and inconsistent limits'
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

control_rects() {
    "$work/control" "$child" rects "$1"
}

click_rect() {
    local x y w h
    read -r x y w h <<< "$1"
    xdotool mousemove "$((x+w/2))" "$((y+h/2))" click 1
}

click_control() {
    local box
    box=$(control_rects "$1") || return 1
    click_rect "$box"
}

boundary() {
    local x y w h
    read -r x y w h < <(control_rects 'Window seam')
    if [[ $edge == bottom ]]; then echo "$((y+h))"; else echo "$((x+w))"; fi
}

drag_boundary() {
    local point=$1 start_x start_y dx=0 dy=0
    if [[ $edge == bottom ]]; then
        start_x=175; start_y=$((point+2)); dy=$2
    else
        start_x=$((point+2)); start_y=185; dx=$2
    fi
    xdotool mousemove "$start_x" "$start_y" sleep .1 mousedown 1 sleep .1 \
        mousemove "$((start_x+dx))" "$((start_y+dy))" sleep .2 mouseup 1 sleep .3
}

change_boundary() {
    local before after
    before=$(boundary)
    drag_boundary "$before" "$1"
    after=$(boundary)
    (( after-before >= 15 || before-after >= 15 ))
}

control_hidden() { ! control_rects "$1" >/dev/null; }

second_pane_start() {
    local column=1
    if [[ $edge == bottom ]]; then column=2; fi
    control_rects 'Pane content marker' | sort -n -k"$column","$column" | tail -1 | cut -d' ' -f"$column"
}

pane_spacing_grew() { (( $(second_pane_start) > $1 )); }

two_view_pins() { [[ $(control_rects 'Pinned view' | wc -l) == 2 ]]; }
pane_markers() { [[ $(control_rects 'Pane content marker' | wc -l) == "$1" ]]; }

other_pane_still_gui() {
    local x y seam coordinate
    pane_markers 1 || return 1
    read -r x y _ < <(control_rects 'Pane content marker')
    seam=$(boundary)
    if [[ $edge == bottom ]]; then coordinate=$y; else coordinate=$x; fi
    if [[ $1 == 1 ]]; then (( coordinate >= seam )); else (( coordinate < seam )); fi
}

choose_form() {
    local position=$1 label=$2 box
    if [[ $edge == bottom ]]; then
        box=$(control_rects Transmute | sort -n -k2,2 | sed -n "${position}p")
    else
        box=$(control_rects Transmute | sort -n -k1,1 | sed -n "${position}p")
    fi
    [[ -n $box ]]
    click_rect "$box"
    expect "$work/control" "$child" click "$label"
    expect control_hidden "$label"
    if [[ $label == 'Text (TUI)' ]]; then
        expect other_pane_still_gui "$position"
    else
        expect pane_markers 2
    fi
}

controls() {
    local a b first second edge before x y w h
    export XDG_RUNTIME_DIR="$work/runtime"
    mkdir -m 700 "$XDG_RUNTIME_DIR"
    cc "$here/../../../scripts/tests/visible-control.c" -o "$work/control" $(pkg-config --cflags --libs atspi-2 gobject-2.0)
    # The project route registers the views for Transmute in the native ABI.
    cp -R "$here/../../../tests/fixtures/frame-project" "$work/project"
    sed -i '/<label>/i<button type="button">Pane content marker</button>' "$work/project/index.html"
    cd "$work/project"
    pattern='^Gossamer Packaged Pair'
    start "$guest" --project
    expect both
    local ids
    mapfile -t ids < <(windows)
    a=${ids[0]}; b=${ids[1]}
    if (( $(rect "$a" | cut -d' ' -f1) > $(rect "$b" | cut -d' ' -f1) )); then
        a=${ids[1]}; b=${ids[0]}
    fi
    first=$a; second=$b
    expect read_ipc "$a" >/dev/null
    expect read_ipc "$b" >/dev/null
    for edge in bottom right; do
        xdotool windowsize "$a" 460 325 windowsize "$b" 460 325 windowmove "$a" 100 110
        if [[ $edge == bottom ]]; then xdotool windowmove "$b" 100 520; else xdotool windowmove "$b" 650 110; fi
        sleep .3
        clip
        expect control_rects 'Window seam' >/dev/null
        control_hidden 'Edit layout'
        key "$a" m
        expect hidden "$b"
        [[ $(control_rects Transmute | wc -l) == 2 ]]
        control_hidden 'Window seam'
        expect pane_markers 2
        # Keep the far pane manually shuttered across a desktop boss cycle.
        local shutter_column=1 far
        [[ $edge != bottom ]] || shutter_column=2
        if [[ $edge == bottom ]]; then
            click_rect "$(control_rects Pins | sort -nk"$shutter_column" | tail -1)"
            expect "$work/control" "$child" click 'Pin view'
            expect control_rects 'Pinned view' >/dev/null
            click_rect "$(control_rects Pins | sort -nk"$shutter_column" | tail -1)"
            expect "$work/control" "$child" click 'Pin view to other pane'
        fi
        expect two_view_pins
        # Focus the far pane's Pins button and shutter it by key.
        # Its pin must disappear while the host pane stays visible.
        far=$(control_rects Pins | sort -nk"$shutter_column" | tail -1)
        expect "$work/control" "$child" focus-rect Pins "$far"
        xdotool key --clearmodifiers ctrl+shift+F11
        expect pane_markers 1
        expect control_hidden 'Pinned view'
        xdotool windowfocus "$a" key --clearmodifiers ctrl+shift+F12
        expect pane_markers 0
        xdotool key --clearmodifiers ctrl+shift+F12
        expect pane_markers 1
        expect control_hidden 'Pinned view'
        expect click_control 'Open shutter'
        expect pane_markers 2
        expect two_view_pins
        echo "PASS $edge merged pane, boss shutter and selective restore of local and cross-pane pins"

        local viewing_start
        viewing_start=$(second_pane_start)
        expect click_control 'Edit layout'
        expect control_rects 'Window seam' >/dev/null
        expect pane_spacing_grew "$viewing_start"
        before=$(boundary)
        expect click_control 'Done editing'
        expect control_hidden 'Window seam'
        drag_boundary "$before" 45
        [[ $(second_pane_start) == "$viewing_start" ]]
        expect click_control 'Edit layout'
        [[ $(boundary) == "$before" ]]
        change_boundary 45
        expect click_control Locks
        expect click_control 'Lock merge boundary'
        expect grep -q 'layout 8 allow 1 applied 1' "$trace"
        xdotool key Escape sleep .3
        before=$(boundary)
        drag_boundary "$before" -45
        [[ $(boundary) == "$before" ]]
        expect click_control 'Done editing'
        expect control_hidden 'Window seam'
        expect click_control 'Edit layout'
        before=$(boundary)
        drag_boundary "$before" -45
        [[ $(boundary) == "$before" ]]
        expect click_control Locks
        expect click_control 'Lock merge boundary'
        expect grep -q 'layout 9 allow 1 applied 1' "$trace"
        xdotool key Escape sleep .3
        change_boundary -45
        choose_form 1 'Text (TUI)'
        change_boundary 45
        choose_form 1 'Graphical (GUI)'
        choose_form 2 'Text (TUI)'
        change_boundary -45
        choose_form 2 'Graphical (GUI)'
        expect click_control Locks
        expect click_control 'Lock width'
        xdotool key Escape sleep .3
        read -r x y w h < <(rect "$a")
        local right=$((x+w-3)) middle=$((y+h/2))
        xdotool mousemove "$right" "$middle" sleep .1 mousedown 1 sleep .1             mousemove "$((right+55))" "$middle" sleep .25 mouseup 1 sleep .35
        [[ $(rect "$a" | cut -d' ' -f3) == "$w" ]]
        expect click_control Locks
        expect click_control 'Lock width'
        xdotool key Escape sleep .3 mousemove "$right" "$middle" sleep .1 mousedown 1 sleep .1             mousemove "$((right+55))" "$middle" sleep .25 mouseup 1 sleep .35
        (( $(rect "$a" | cut -d' ' -f3) >= w+30 ))
        expect click_control 'Window seam'
        expect click_control Split
        expect mapped "$b"
        [[ $(control_rects Transmute | wc -l) == 2 ]]
        control_hidden 'Edit layout'
        expect two_view_pins
        echo "PASS $edge merge hides the divider, edits and locks it, and preserves both pins through split"
    done
    "$work/close" "$a"
    expect hidden "$a"
    "$work/close" "$b"
    finish 0
}

one_pane_control() { [[ $(control_rects Transmute | wc -l) == 1 ]]; }

accessibility() {
    cc -Wall -Wextra -Werror "$here/../../../scripts/tests/visible-control.c" -o "$work/control" \
        $(pkg-config --cflags --libs atspi-2 gobject-2.0)
    export XDG_RUNTIME_DIR="$work/runtime"
    mkdir -m 700 "$XDG_RUNTIME_DIR"
    cd "$here/../../../tests/fixtures/frame-project"
    pattern='^Gossamer Packaged Pair'
    local scenario a b first second edge closing survivor identity count pins
    local -a ids
    for scenario in plain pin-source pin-destination merged-source merged-destination; do
        G_DEBUG=fatal-criticals start "$guest" --project
        expect capture_pair
        a=${ids[0]}; b=${ids[1]}
        if (( $(rect "$a" | cut -d' ' -f1) > $(rect "$b" | cut -d' ' -f1) )); then
            a=${ids[1]}; b=${ids[0]}
        fi
        closing=$a; survivor=$b
        if [[ $scenario == *-destination ]]; then closing=$b; survivor=$a; fi
        expect read_ipc "$survivor" >/dev/null
        if [[ $scenario != plain ]]; then
            pins=$(control_rects Pins | sort -nk1 | head -1)
            click_rect "$pins"
            expect "$work/control" "$child" click 'Pin view to other pane'
            expect control_rects 'Pinned view' >/dev/null
        fi
        read -r identity count < <(read_ipc "$survivor")
        if [[ $scenario == merged-* ]]; then
            edge=right; first=$a; second=$b
            xdotool windowsize "$a" 460 325 windowsize "$b" 460 325 windowmove "$a" 100 110 windowmove "$b" 650 110
            sleep .3
            clip
            key "$a" m
            expect hidden "$b"
        fi
        # Prime the bridge, disconnect the client, then reconnect after the close.
        expect control_rects Transmute >/dev/null
        "$work/close" "$closing"
        expect hidden "$closing"
        expect one_pane_control
        control_hidden 'Pinned view'
        expect "$work/control" "$child" click 'Shutter pane'
        expect "$work/control" "$child" showing 'Pane shuttered'
        expect "$work/control" "$child" click 'Open shutter'
        expect advances "$survivor" "$identity" "$count"
        read -r identity count < <(read_ipc "$survivor")
        expect advances "$survivor" "$identity" "$count"
        "$work/close" "$survivor"
        finish 0
        echo "PASS $scenario close, AT-SPI reconnect, survivor shutter and WebKit IPC"
    done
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
    controls) controls;;
    accessibility) accessibility;;
    layout|package) layout;;
    workbench) workbench;;
    *) exit 2;;
esac
: > "$trace"
