# Hosting decision: AOT core, JIT seam

Decided 12/12/2026: most of Gossamer's core logic is ahead-of-time
compiled; some parts may make more sense just-in-time for utility.
For capabilities that means an AOT Ephapax core with a narrow,
policy-gated JIT seam. This document specifies the boundary; it does
not claim either part is implemented or hosted yet.

## AOT core responsibilities

The AOT-compiled Ephapax core is the sole owner of:

- capability registry storage: active set, revoked set, live count,
  maximum, peak/drift occupancy;
- every policy decision: grant, check (exact kind), resource-kind,
  revoke, set-max (including shrink refusal), invalid/forged/stale/
  copied-token denial;
- linear `CapToken` discipline: grant mints, check/kind borrow,
  revoke consumes; no consumer receives copyable raw authority;
- admission of any JIT part: whether it may load, what it may call,
  which already-granted capabilities it may borrow, and when it is
  invalidated;
- fail-closed behaviour when the core, a token, or a JIT unit is
  missing, corrupt, stale or version-mismatched.

## ABI / host boundary

- Zig remains the thin native edge: process/host lifecycle, loading
  the AOT artefact, transitional C ABI entry points
  (`gossamer_cap_*`), token minting/entropy only if Ephapax cannot
  mint unforgeable IDs itself, native effects (filesystem, shell,
  clipboard, dialog, Groove, plug-ins) after an AOT-core Allow, and
  runtime defence checks for raw ABI callers.
- Idris 2 owns the ABI/proof contract: handle lifecycle, kind codes,
  result codes, registry laws, and the AOT/JIT admission contract.
  A model proof is not an implementation proof; conformance is shown
  only by executed GOS-CAP scenarios against each backend.
- The host must verify AOT artefact identity/version before first
  grant. Missing, corrupt or mismatched artefact: fail closed
  (GOS-CAP-011). Never silently fall back to the Zig registry while
  claiming Ephapax enforcement.
- Strings, buffers and callbacks cross the boundary as bounded,
  owned-or-borrowed values with explicit lifetimes; no callback may
  retain a `CapToken` beyond the borrow that authorised it.

## JIT seam responsibilities

JIT is for utility, not authority. Candidate uses, only where AOT is
genuinely awkward: dynamically loaded plug-in/panel logic, generated
adapters, hot configuration interpretation, user-supplied automation.
The capability registry and policy are never JIT parts.

A JIT part may:

- run checked Ephapax (or Ephapax-checked) code admitted by the AOT
  core, borrowing already-granted capabilities for a bounded call;
- request operations through the same AOT-core decision functions as
  any other caller;
- be cached, versioned and invalidated by the AOT core.

A JIT part may not:

- mint, grant, revoke, copy, resurrect or widen a capability, change
  set-max, or alter registry/policy state directly;
- receive raw token values, raw pointers/handles, or ambient native
  authority; every native effect still needs an AOT-core Allow for
  the exact kind;
- bypass linearity: linear values borrowed by JIT code must be
  consumed or returned within the admitted call, and leak/double-use
  must be rejected before execution, not merely detected afterwards;
- survive revocation or policy change: units are keyed by policy
  version and the capabilities they borrowed, and are invalidated on
  revoke, set-max change or policy-version bump (GOS-CAP-013);
- exceed declared resource bounds: compile time, cache size, peak
  live tokens and drift are receipted (GOS-CAP-010/014); unbounded
  JIT cache growth is a defect, not a tuning detail.

When JIT is allowed: only behind `-Dcapability-jit=on` with
`-Dcapability-backend=ephapax-aot`, only for parts named in an
admission list, and only after GOS-CAP-012..014 pass with JIT on.
Default is off. Enabling JIT must not change GOS-CAP-001..010 results.

## Feature switch

- `-Dcapability-backend=zig|ephapax-aot`, default `zig` until parity.
- `-Dcapability-jit=off|on`, default `off`; `on` with `zig` is a
  build error, not a warning.
- Test-only runtime overrides: `GOSSAMER_CAPABILITY_BACKEND`,
  `GOSSAMER_CAPABILITY_JIT`. Release builds must not let the
  environment enable JIT or select an uncompiled backend.
- Unavailable AOT core or requested-but-unavailable JIT fails closed
  with an explicit error; no silent fallback, no silent JIT drop.

## Evidence

Receipts record backend, JIT on/off, commit, checker/tool versions,
AOT artefact digest, JIT unit digests/policy version where applicable,
scenario IDs executed/passed/failed, negative controls, and peak/drift
occupancy. GOS-CAP-012..014 are required only when JIT is enabled;
while JIT is off the receipt must state that explicitly.
