# Ephapax-first Gossamer

This directory grows beside current Gossamer. It is not a wrapper layer:
policy, registries, lifecycle decisions and orchestration move here;
Idris 2 owns ABI/proof contracts; Zig remains the thin native edge.

## Status: capabilities slice 0 (scaffold; hosting decided, not yet hosted)

Hosting decision (12/12/2026): the core registry/capability logic is
**ahead-of-time (AOT) compiled**, with a clear seam for just-in-time
(JIT) parts only where utility requires it. See `HOSTING.md` for the
AOT/JIT boundary and `DEVUX.md` for cheap developer-experience work
that fits this slice.

Implemented here as source:
- pure Ephapax capability policy decisions (kind validation, capacity,
  set-max refusal, occupancy peak/drift arithmetic);
- linear `CapToken` boundary (grant mints, check/resource-kind borrow,
  revoke consumes);
- Idris capability registry model with concrete scenario witnesses;
- GOS-CAP-001..010 conformance scenarios and negative linearity controls;
- standards taxonomy declaration and receipt template for this slice.

Not yet demonstrated:
- Ephapax-owned long-lived registry storage;
- AOT-compiled Ephapax core linked/hosted inside libgossamer;
- any JIT seam implementation (none is required for this slice);
- parity execution against Zig baseline;
- raw C/JS/JNI/binding bypass closure.

Current Zig behaviour remains the baseline and default
(`-Dcapability-backend=zig`). The Ephapax candidate is
`-Dcapability-backend=ephapax-aot`, with JIT off unless explicitly
enabled as described in `HOSTING.md`. Do not claim
end-to-end linear resource management from this scaffold alone.
