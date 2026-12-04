<!--
SPDX-License-Identifier: MPL-2.0
Copyright (c) Jonathan D.A. Jewell <j.d.a.jewell@open.ac.uk>
-->
---
title: Getting Started
date: 2026-03-29
---

# Getting Started with Gossamer

## Prerequisites
Install `just` and put Zig 0.15.2 on your PATH.

| Platform | Dependencies |
|----------|-------------|
| Fedora/RHEL | `sudo dnf install gtk3-devel webkit2gtk4.1-devel` + [Zig 0.15.2](https://ziglang.org/download/) |
| Ubuntu/Debian | `sudo apt install libgtk-3-dev libwebkit2gtk-4.1-dev` + [Zig 0.15.2](https://ziglang.org/download/) |
| macOS | Xcode command line tools (WKWebView built-in) + Zig 0.15.2 |
| Windows | WebView2 Runtime (bundled with Edge) + Zig 0.15.2 |

## Build

```bash
git clone https://github.com/metadatastician/gossamer
cd gossamer
just hello
```

The recipe builds the native CLI and opens the Hello Gossamer desktop window.
Click **Read window mode** to see the native reply `{"ok":true,"mode":"free"}`.
Close the window and run `just hello` again to relaunch. On WSLg, use
`GDK_BACKEND=x11 just hello` to select the X11 display.

## Your first application

The desktop example uses two files in `examples/hello/`. Edit `index.html`
to change the page and `gossamer.conf.json` to change the window title or
size. Relaunch from the repository root with the CLI built by `just hello`.

```bash
(cd examples/hello && ../../cli/zig-out/bin/gossamer run)
```

The button calls `await window.gossamer.window_guard_get()`. The native
handler reads the window's current guard mode and returns it to the page.

## Next Steps

- [Architecture](architecture.html) — How the stack works
- [Ephapax Primer](ephapax-primer.html) — Linear types in practice
- [Platform Support](platform-support.html) — OS-specific details
