# Ephapax frame session

The guest owns one linear WebKit view and one linear IPC channel per
frame. A GTK close request reports an observation, the guest consumes the
matching channel and view, and the adapter drains callbacks before
destroying the native view. The peer retains its own live IPC channel.

The Ephapax main loop owns the relationship state. GTK emits clip,
unclip, merge and split intents, and applies the guest's accepted changes
through the existing GTK widget effects. The guest changes its state only
after the effect succeeds. The native host handles gesture tracking,
snapping geometry, GTK locking and guard observations, reparenting and
teardown. If a platform action detaches the frames, it reports a reset to
the guest.

In `src/interface/ffi`, build libgossamer with Zig 0.15.2. Then build from
`cli/launcher` with Wasmtime C API 48.0.1 and the Ephapax revision pinned
by the Ephapax Linearity Gate.

```sh
(cd ../../src/interface/ffi && zig build -Doptimize=ReleaseSafe)
EPHAPAX=/path/to/ephapax zig build -Dframe-session=true \
  -Dwasmtime-prefix=/path/to/wasmtime -Doptimize=ReleaseSafe
GDK_BACKEND=x11 zig-out/bin/gossamer-frame-session zig-out/share/gossamer/frame-session.wasm
```

Drag the title toward the peer until the jigsaw preview appears. The seam
menu offers the relevant actions. The native Ctrl+Alt+U, Ctrl+Alt+M and
Ctrl+Alt+S shortcuts dispatch the same intents.

Choose **Edit layout** to show the merged divider. Open **Locks → Lock merge boundary** or press
**Ctrl+Alt+L** to pin the current divider position. Use the same control to
unlock it. Both panes stay interactive. Splitting clears the divider lock.
**Ctrl+Alt+F** hides or restores the title bar and frame while preserving
the live views. The **Restore frame** button also works with the mouse.
**Ctrl+Alt+S** splits the views back into separate windows even with the
divider locked. **Ctrl+Alt+K** checks the clipboard using the
[desktop text linter](../../docs/text-lint.md).

The standalone invocation loads an IPC fixture. The Debian and RPM
entry point `gossamer run --pair` supplies the packaged guest and
`--project` so it reads `gossamer.conf.json` and the configured frontend
from the current directory. Both views get the ordinary Gossamer IPC
bridge. A missing guest or unsupported display fails the pair command.

Idris 2 specifies the slot and event contract in
`src/interface/abi/WindowStateMachine.idr`. Run `scripts/check-eph-linearity.sh`
with the pinned compiler for the ownership checks and emitted guest
verification. The hosted gate also builds libgossamer and the host,
then runs the lifecycle and layout Xvfb regressions. The session uses
consuming operations while the compiler's previously reproduced
borrow-after-consume gap remains open.
