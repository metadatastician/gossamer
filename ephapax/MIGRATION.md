# Migration plan

## Rule
Current Gossamer keeps working. Each subsystem moves into `ephapax/`
behind a switch, passes the same scenario corpus as the Zig baseline,
then Zig policy is deleted rather than duplicated.

## Slice 1: capabilities
1. Freeze Zig baseline semantics with GOS-CAP-001..010.
2. Land pure Ephapax policy + linear token boundary (this scaffold).
3. Hosting decided (12/12/2026): AOT-compiled Ephapax core for the
   registry/capability logic, plus a narrow JIT seam for utility parts
   only (see HOSTING.md). Acceptance requires a demonstrated call path
   Zig host -> AOT Ephapax core -> Zig native primitive, failing closed
   if the AOT core is unavailable. JIT, if ever enabled, sits behind
   the AOT core and can never mint, grant, revoke or widen authority.
4. Move registry storage (active set, revoked set, limits, counts)
   into Ephapax-owned state. Zig retains token minting/entropy only
   if needed, C ABI entry points during transition, and runtime defence.
5. Run identical scenarios against `zig` and `ephapax-aot` backends,
   and again with JIT enabled if/when a JIT part exists.
6. Remove raw `I64` capability authority from Ephapax-facing consumers.
7. Delete Zig registry/policy after parity; keep runtime checks as
   defence in depth for raw ABI callers.

## Feature switch
Proposed, not yet wired:
- build option: `-Dcapability-backend=zig|ephapax-aot` (default `zig`);
- separate build option: `-Dcapability-jit=off|on` (default `off`);
  `on` is valid only with `ephapax-aot` and is a build error with `zig`;
- runtime override only for tests: `GOSSAMER_CAPABILITY_BACKEND`
  (`zig` or `ephapax-aot`) and `GOSSAMER_CAPABILITY_JIT` (`off`/`on`);
  a release build must not let the environment enable JIT or select a
  backend that was not compiled in;
- unknown/unavailable AOT core, or JIT requested but unavailable, must
  fail closed: never silently fall back to Zig, and never run with JIT
  parts silently dropped while claiming equivalent behaviour;
- CI matrix runs `zig`, `ephapax-aot` (JIT off) and, once a JIT part
  exists, `ephapax-aot` with JIT on, until Zig policy deletion.

## Next subsystems
The [frame lifecycle migration plan](FRAME-LIFECYCLE.md) covers the
GTK frame and CLI entry-point slice. IPC/config/CSP,
Groove/plug-ins/updater/bundler/CLI, and bindings/Android follow. See
[the boundary register](BOUNDARY.md).
