#!/usr/bin/python3
# SPDX-License-Identifier: MPL-2.0
"""Black-box checks for the compiled Ephapax guest and GTK host on private X11."""
import ctypes as C
from pathlib import Path
import subprocess
import sys
import tempfile
import time

host, guest, wasmtime_library = sys.argv[1:]
title = "^Gossamer Ephapax Frame "


def bind(library, name, result, *args):
    function = getattr(library, name)
    function.restype, function.argtypes = result, args
    return function


class ClientMessage(C.Structure):
    _fields_ = [
        ("type", C.c_int), ("serial", C.c_ulong), ("send_event", C.c_int),
        ("display", C.c_void_p), ("window", C.c_ulong),
        ("message_type", C.c_ulong), ("format", C.c_int),
        ("data", C.c_long * 5),
    ]


class ByteVector(C.Structure):
    _fields_ = [("size", C.c_size_t), ("data", C.c_void_p)]


def close_window(window):
    x11 = C.CDLL("libX11.so.6")
    ptr, xid = C.c_void_p, C.c_ulong
    display = bind(x11, "XOpenDisplay", ptr, C.c_char_p)(None)
    assert display
    atom = bind(x11, "XInternAtom", xid, ptr, C.c_char_p, C.c_int)
    send = bind(x11, "XSendEvent", C.c_int, ptr, xid, C.c_int, C.c_long, ptr)
    # XSendEvent reads a full XEvent union.
    storage = (C.c_long * 24)()
    event = ClientMessage.from_buffer(storage)
    event.type, event.format = 33, 32  # ClientMessage, data.l is 32-bit on wire.
    event.display = display
    event.window = window
    event.message_type = atom(display, b"WM_PROTOCOLS", 0)
    event.data[0] = atom(display, b"WM_DELETE_WINDOW", 0)
    assert send(display, window, 0, 0, C.byref(storage))
    bind(x11, "XCloseDisplay", C.c_int, ptr)(display)


def visible(pid, slot):
    command = ["xdotool", "search", "--onlyvisible", "--all", "--pid", str(pid),
               "--name", title + str(slot) + r"($| \|)"]
    result = subprocess.run(command, capture_output=True, text=True, check=False)
    return [int(window) for window in result.stdout.split()]


def await_visible(proc, slot):
    deadline = time.monotonic() + 8
    while time.monotonic() < deadline and proc.poll() is None:
        windows = visible(proc.pid, slot)
        if windows:
            assert len(windows) == 1
            return windows[0]
        time.sleep(.02)
    raise AssertionError(f"frame {slot} did not become visible")


def ipc_count(window, slot):
    result = subprocess.run(["xdotool", "getwindowname", str(window)], capture_output=True, text=True)
    title_text = result.stdout.strip().split(" | ")
    if len(title_text) == 2:
        marker, peer, count = title_text[1].split()
        assert marker == "IPC" and int(peer) == slot, title_text
        return int(count)
    return 0


def await_condition(proc, predicate, detail):
    deadline = time.monotonic() + 8
    while proc.poll() is None and time.monotonic() < deadline:
        if predicate():
            return
        time.sleep(.02)
    raise AssertionError(detail)


def run_case(path, close_order=(), ipc=False):
    with subprocess.Popen([host, str(path)], stdout=subprocess.DEVNULL,
                          stderr=subprocess.PIPE, text=True) as proc:
        try:
            if close_order:
                windows = {slot: await_visible(proc, slot) for slot in (1, 2)}
                if ipc:
                    for slot, window in windows.items():
                        await_condition(proc, lambda: ipc_count(window, slot) > 0, f"IPC in frame {slot}")
                for index, slot in enumerate(close_order):
                    assert proc.poll() is None and visible(proc.pid, slot) == [windows[slot]]
                    close_window(windows[slot])
                    if ipc and index == 0:
                        peer = close_order[1]
                        await_condition(proc, lambda: not visible(proc.pid, slot), "first view withdrawn")
                        before = ipc_count(windows[peer], peer)
                        await_condition(proc, lambda: ipc_count(windows[peer], peer) > before,
                                        "fresh IPC reply from surviving view")
            _, trace = proc.communicate(timeout=10)
            for slot in (1, 2):
                assert not visible(proc.pid, slot)
            return proc.returncode, trace
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()


def wat(directory, name, body):
    source = f"""(module
      (import "env" "frame_v1_open" (func $open (param i32) (result i32)))
      (import "env" "frame_v1_channel_open" (func $channel (param i32) (result i32)))
      (import "env" "frame_v1_channel_close" (func $drain (param i32)))
      (import "env" "frame_v1_await_close" (func $await (result i32)))
      (import "env" "frame_v1_retire" (func $retire (param i32)))
      (func (export "main") {body}))"""
    return compile_fixture(directory / (name + ".wasm"), source)


def compile_fixture(output, source):
    source = source.encode()
    library = C.CDLL(wasmtime_library)
    compile_wat = bind(library, "wasmtime_wat2wasm", C.c_void_p,
                       C.c_char_p, C.c_size_t, C.POINTER(ByteVector))
    free = bind(library, "wasm_byte_vec_delete", None, C.POINTER(ByteVector))
    data = ByteVector()
    assert not compile_wat(source, len(source), C.byref(data)), output
    try:
        output.write_bytes(C.string_at(data.data, data.size))
        return output
    finally:
        free(C.byref(data))


def main():
    for first, second in ((1, 2), (2, 1)):
        code, trace = run_case(guest, (first, second), ipc=True)
        expected = ["open 1", "open 2", "channel open 1", "channel open 2",
                    f"close {first}", f"channel drained {first}", f"retire {first}",
                    f"close {second}", f"channel drained {second}", f"retire {second}"]
        observed = [line for line in trace.splitlines() if line.startswith("frame host: ")]
        assert code == 0 and observed == ["frame host: " + line for line in expected], trace
        print(f"PASS WebKit IPC before close and after peer retirement, order {first}, {second}")

    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        cases = [
            ("duplicate acquisition", "i32.const 1 call $open drop i32.const 1 call $open drop",
             (), ("slot already acquired", "rollback 1")),
            ("invalid slot", "i32.const 3 call $open drop", (), ("invalid frame slot",)),
            ("premature retirement", "i32.const 1 call $open call $retire",
             (), ("does not match the close event", "rollback 1")),
            ("stale lease", """i32.const 1 call $open drop i32.const 2 call $open drop
                call $await call $retire i32.const 1 call $retire""",
             (1,), ("stale frame lease", "rollback 2")),
            ("different frame lease", """i32.const 1 call $open drop i32.const 2 call $open drop
                call $await drop i32.const 2 call $retire""",
             (1,), ("does not match the close event", "rollback 1", "rollback 2")),
            ("unacknowledged event", """i32.const 1 call $open drop i32.const 2 call $open drop
                call $await drop call $await drop""",
             (1,), ("close must be acknowledged", "rollback 1", "rollback 2")),
            ("guest trap with channels", """i32.const 1 call $open drop i32.const 2 call $open drop
                i32.const 1 call $channel drop i32.const 2 call $channel drop unreachable""",
             (), ("unreachable", "rollback 1", "rollback 2")),
            ("wrong-kind channel", "i32.const 1 call $open call $drain",
             (), ("invalid channel lease", "rollback 1")),
            ("channel before view", "i32.const 1 call $channel drop",
             (), ("channel requires an open view",)),
            ("duplicate channel", """i32.const 1 call $open drop i32.const 1 call $channel drop
                i32.const 1 call $channel drop""", (), ("channel already acquired", "rollback 1")),
            ("retire before channel drain", """i32.const 1 call $open drop i32.const 2 call $open drop
                i32.const 1 call $channel drop call $await call $retire""",
             (1,), ("retirement requires drained IPC", "rollback 1", "rollback 2")),
            ("drain same channel twice", """i32.const 1 call $open drop i32.const 2 call $open drop
                i32.const 1 call $channel drop call $await drop i32.const 257 call $drain
                i32.const 257 call $drain""", (1,), ("stale channel lease", "rollback 1", "rollback 2")),
            ("early return", "i32.const 1 call $open drop",
             (), ("without completing both frame leases", "rollback 1")),
        ]
        for name, body, order, messages in cases:
            code, trace = run_case(wat(tmp, name, body), order)
            assert code == 1 and all(message in trace for message in messages), (name, trace)
            print(f"PASS {name}")
        code, trace = run_case(tmp / "absent.wasm")
        assert code == 1 and "cannot read" in trace and "frame host:" not in trace, trace
        print("PASS missing artifact")
        ambient = compile_fixture(tmp / "ambient.wasm", """(module
          (import "env" "gossamer_groove_discover" (func (result i32)))
          (func (export "main")))""")
        code, trace = run_case(ambient)
        assert code == 1 and "unknown import" in trace and "frame host:" not in trace, trace
        print("PASS ordinary launcher imports unavailable")


if __name__ == "__main__":
    main()
