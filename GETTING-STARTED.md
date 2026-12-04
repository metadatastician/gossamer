<!--
SPDX-License-Identifier: MPL-2.0
Copyright (c) Jonathan D.A. Jewell <j.d.a.jewell@open.ac.uk>
-->
# Getting Started with Gossamer

## Core Technologies

- **Ephapax** — Linear type compiler ensuring resource safety at compile time
- **Zig FFI** — High-performance C ABI implementation via libgossamer
- **Idris2** — Formal verification layer for ABI correctness proofs

## Launch the desktop example

From a Linux desktop or WSLg session, put Zig 0.15.2 and `just` on your PATH.
On Debian, install the native build dependencies with
`sudo apt install pkg-config libgtk-3-dev libwebkit2gtk-4.1-dev`.

```bash
just hello
```

The recipe builds the native CLI and opens **Hello Gossamer**. Click **Read
window mode**. The page displays the native reply `{"ok":true,"mode":"free"}`.
Close the window using its title bar and run the command again to relaunch.
On WSLg, `GDK_BACKEND=x11 just hello` selects the X11 display.

The example consists of `examples/hello/gossamer.conf.json` and
`examples/hello/index.html`. To launch the existing build directly, run
`(cd examples/hello && ../../cli/zig-out/bin/gossamer run)` from the repository
root. Ephapax and Idris2 are needed for their respective development checks.

## Configuration Files

- **gossamer-abi.ipkg** — Idris2 formal ABI for the webview shell (groove-agnostic)
- **gossamer-groove.ipkg** — Idris2 proofs for the Groove protocol (depends on gossamer-abi)
- **gossamer-abi-tests.ipkg** — the ABI test runner
- **flake.nix** — Nix development environment (fallback to guix.scm)
- **guix.scm** — Primary Guix package definition for reproducible dev env
- **gossamer.conf.json** — Runtime config: window size, IPC protocol, CSP, capabilities, sandbox

## Top 5 Files to Read First

1. **README.md** — Project philosophy and overview
2. **Justfile** — Build recipes and development workflow
3. **src/interface/ffi/src/main.zig** — FFI implementation (libgossamer)
4. **src/core/Shell.eph** — Main application module (linear types)
5. **examples/hello/index.html** — Desktop example and native IPC request

## Key Commands

| Task | Command |
|------|---------|
| Build FFI + CLI + type-check | `just build` |
| Run conformance tests | `just test-conformance` |
| Type-check Ephapax code | `just check` |
| Install the Ephapax/Wasm launcher to ~/.local/bin | `just install` |
| View all available recipes | `just` |
| Auto-heal missing dependencies | `just heal` |

## Troubleshooting

**GTK3/WebKit2 not found:**
```bash
sudo dnf install gtk3-devel webkit2gtk4.1-devel
```

**Linear type error on handle:**
Every webview/channel handle must be explicitly consumed. If you see "resource leaked", ensure all handles returned by `gossamer_*` functions are passed to a destructor.

**Ephapax compiler not found:**
```bash
cd ~/Documents/hyperpolymath-repos/ephapax && cargo build -p ephapax-cli
```

Run `just help-me` for more troubleshooting steps.
