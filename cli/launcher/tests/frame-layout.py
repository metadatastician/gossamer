#!/usr/bin/python3
# SPDX-License-Identifier: MPL-2.0
"""Exercise the compiled Ephapax layout guest through real X11 gestures."""
import re
import subprocess
import sys
import time

# Reuse the WM_DELETE transport and visible-window probes without running
# the lifetime and malformed-guest suite a second time.
import runpy
helpers = runpy.run_path(__file__.replace("frame-layout.py", "frame-session.py"))
close_window = helpers["close_window"]
visible = helpers["visible"]
wait = helpers["await_condition"]
ipc_count = helpers["ipc_count"]
await_visible = helpers["await_visible"]
host, guest, mode = sys.argv[1:]
packaged = mode in ("--packaged", "--live")
live = mode == "--live"
identity = {}


def project_ipc_count(window):
    name = subprocess.check_output(["xdotool", "getwindowname", str(window)], text=True).strip()
    match = re.fullmatch(r"Gossamer Packaged Pair \| IPC ([a-z0-9]+) (\d+)", name)
    if match is None:
        return 0
    nonce, count = match.groups()
    assert identity.setdefault(window, nonce) == nonce, "WebKit document was recreated"
    return int(count)


def project_windows(pid):
    result = subprocess.run(["xdotool", "search", "--onlyvisible", "--all", "--pid", str(pid),
                             "--name", "^Gossamer Packaged Pair"], capture_output=True, text=True)
    return [int(window) for window in result.stdout.split()]


def xdo(*args):
    return subprocess.check_output(["xdotool", *map(str, args)], text=True)


def rect(window):
    info = subprocess.check_output(["xwininfo", "-id", str(window)], text=True)
    return tuple(int(re.search(label + r":\s*(-?\d+)", info)[1]) for label in
                 ("Absolute upper-left X", "Absolute upper-left Y", "Width", "Height"))


def drag(window, dx, dy):
    x, y, width, _ = rect(window)
    xdo("windowfocus", window)
    xdo("mousemove", x + width // 2, y + 25)
    time.sleep(.08)
    xdo("mousedown", 1)
    try:
        time.sleep(.08)
        xdo("mousemove", x + width // 2 + dx, y + 25 + dy)
        time.sleep(.18)
    finally:
        xdo("mouseup", 1)
    time.sleep(.16)


def key(window, action):
    if live:
        xdo("key", "--window", window, f"ctrl+alt+{action}")
        time.sleep(.22)
        return
    xdo("windowfocus", window)
    xdo("key", "--clearmodifiers", f"ctrl+alt+{action}")
    time.sleep(.18)


command = [host, "run", "--pair"] if packaged else [host, guest]
with subprocess.Popen(command, stderr=subprocess.PIPE, text=True) as proc:
    try:
        if packaged:
            wait(proc, lambda: len(project_windows(proc.pid)) == 2, "both packaged WebKit windows")
            a, b = sorted(project_windows(proc.pid), key=lambda window: rect(window)[0])
            assert a != b

            def visible(pid, slot):
                window = (a, b)[slot - 1]
                return [window] if window in project_windows(pid) else []

            def ipc_count(window, slot):
                return project_ipc_count(window)
        else:
            a, b = [await_visible(proc, slot) for slot in (1, 2)]
        wait(proc, lambda: ipc_count(a, 1) and ipc_count(b, 2), "both initial WebKit replies")
        key(a, "m")  # Merge is forbidden while independent.
        assert visible(proc.pid, 1) and visible(proc.pid, 2)

        for edge in (("right",) if live else ("right", "left", "bottom", "top")):
            horizontal = edge in ("right", "left")
            first, second = (a, b) if edge in ("right", "bottom") else (b, a)
            for window in (a, b):
                xdo("windowsize", window, 460, 260)
            xdo("windowmove", first, 100, 110)
            xdo("windowmove", second, 650 if horizontal else 100, 110 if horizontal else 500)
            time.sleep(.3)

            def adjoining():
                x, y, w, h = rect(first)
                u, v, _, _ = rect(second)
                return abs((x + w - u) if horizontal else (y + h - v)) <= 1

            def clip():
                x, y, w, h = rect(a)
                u, v, bw, bh = rect(b)
                dx = u - x - w + 5 if edge == "right" else u + bw - x - 5 if edge == "left" else 0
                dy = v - y - h + 5 if edge == "bottom" else v + bh - y - 5 if edge == "top" else 0
                drag(a, dx, dy)
                wait(proc, adjoining, f"{edge} clip")

            clip()
            old = rect(b)
            drag(a, 11, 13)
            if live:
                assert adjoining(), "clipped frames lost their common edge"
            else:
                assert rect(b)[:2] == (old[0] + 11, old[1] + 13)
            key(a, "u")
            old = rect(b)
            dx = -25 if edge == "right" else 25 if edge == "left" else 0
            dy = -25 if edge == "bottom" else 25 if edge == "top" else 0
            drag(a, dx, dy)
            assert rect(b) == old
            assert not adjoining(), "unclip did not allow independent movement"
            clip()
            rectangles = {window: rect(window) for window in (a, b)}
            before_merge = ipc_count(a, 1), ipc_count(b, 2)
            key(first, "m")
            second_id = 1 if second == a else 2
            wait(proc, lambda: not visible(proc.pid, second_id), f"{edge} merge hides peer shell")
            wait(proc, lambda: ipc_count(a, 1) > before_merge[0] and ipc_count(b, 2) > before_merge[1],
                 "fresh IPC replies from both merged views")
            merged = rect(first)
            dx = merged[0] - rectangles[first][0]
            dy = merged[1] - rectangles[first][1]
            restored = {window: (x + dx, y + dy, width, height)
                        for window, (x, y, width, height) in rectangles.items()}
            key(first, "s")
            wait(proc, lambda: bool(visible(proc.pid, second_id)), f"{edge} split remaps peer")
            if not live:
                try:
                    wait(proc, lambda: all(rect(window) == restored[window] for window in (a, b)),
                         f"{edge} split restores rectangles")
                except AssertionError as error:
                    actual = {window: rect(window) for window in (a, b)}
                    raise AssertionError(f"{edge}: clipped {rectangles}, merged {merged}, "
                                         f"expected {restored}, observed {actual}") from error
            else:
                print(f"Live split rectangles expected {list(restored.values())}, "
                      f"observed {[rect(a), rect(b)]}", flush=True)
            counts = ipc_count(a, 1), ipc_count(b, 2)
            wait(proc, lambda: ipc_count(a, 1) > counts[0] and ipc_count(b, 2) > counts[1],
                 "fresh IPC replies on both restored views")
            print(f"PASS {edge} clip, unclip, merge, split", flush=True)

        if not live:
            clip()
            key(first, "m")
            wait(proc, lambda: not visible(proc.pid, second_id), "merged shell hidden before close")
        close_window(first)
        wait(proc, lambda: not visible(proc.pid, 1 if first == a else 2), "first window retired")
        wait(proc, lambda: visible(proc.pid, second_id) == [second], "surviving view is visible")
        last = ipc_count(second, second_id)
        wait(proc, lambda: ipc_count(second, second_id) > last, "fresh IPC after peer close")
        close_window(second)
        _, trace = proc.communicate(timeout=8)
        assert proc.returncode == 0, trace
        assert "layout 5 allow 0 applied 1" in trace, trace
        for event in (3, 4, 5, 6):
            assert trace.count(f"layout {event} allow 1 applied 1") >= (1 if live else 4), trace
        print("PASS guest rejects merge until clipped")
        print("PASS peer close and survivor IPC" if live else
              "PASS merged host close retires its leases and restores the surviving view")
    finally:
        if proc.poll() is None:
            proc.kill()
            _, trace = proc.communicate()
            if live:
                print(trace, file=sys.stderr)
