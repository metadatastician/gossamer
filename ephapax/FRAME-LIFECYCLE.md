# Gossamer frame lifecycle migration to Ephapax

The paired-frame prototype at Gossamer `b6a13a0` demonstrated clip, unclip,
merge and split with two live WebKit views. Its 628-line GTK module also
owns geometry policy, transitions, guard decisions and recovery. Keep that
revision as the executable reference. Ship the production feature only
after its state machine and ownership move into compiled Ephapax.

## Ownership and boundary

| Surface | Production owner | Deliverable |
| --- | --- | --- |
| CLI and project launch | Ephapax | Parse `run --pair` in the typed CLI. Use the same Ephapax launch path through the installed wrapper and direct entry point. Select supported modes and validate project intent there. Migrate remaining CLI/config policy as subsequent slices. |
| Frame lifecycle | Ephapax | Own two view leases and their channel lifetimes. Own preview, clip, unclip, merge, split, survivor and terminal transitions, including cancellation, guards, geometry locks, snapping, layout, divider orientation and restore policy. Emit typed native requests. |
| Native effects and interop | Zig | GTK main-thread scheduling, signal/timer registration and disconnect, event and rectangle measurement, Cairo drawing, window calls, refcounted widget attach/reparent, WebKit calls, hosting the compiled guest and checked ABI translation. A native recovery path may restore or destroy only resources already held by the adapter. |
| ABI and contract | Idris 2 | Define and validate transition, effect, outcome and lifecycle contracts, stable tags/layout and marshalling obligations. Separate model proofs from evidence about the implementation. |

Use two leased slots with stable view identity. A lease is ownership of one
view or channel, an effect ID identifies one request, and an event payload
carries observations and IDs. IDs alone confer no ownership. Native
widget pointers stay with the adapter. Treat visibility, DOM identity,
GTK reference ownership and IPC channel ownership as separate facts.
The Zig resource table validates generation, identity, kind, session,
thread and pending-effect correlation at each ABI entry. Unchecked raw
handle conversions and direct policy-changing side paths must be absent
from the shipped pair route.

Use two state dimensions. The relationship is independent, clipped or
merged, with transient preview and pending effects. Each view is live,
closing or retired. A merge owns both views and changes their native
parenting. Split restores both existing views. Unclip changes the movement
relationship without changing parentage. Closing either view dissolves the
relationship, restores the surviving view and drains only the closing
view's channel and callbacks. A terminal session drains both, disposes
of its timers and rejects further events. A guard change, cancelled drag
or effect failure returns to a defined recoverable state. A queued
callback reports its session generation and is dropped if it has expired.

## Delivery sequence

| Slice | Work | Gate before advancing |
| --- | --- | --- |
| 0. Reference and boundary inventory | Freeze the four-edge GTK test and the CLI smoke test at the Zig prototype. Replay timestamped input and native outcomes for guard changes, resize locks, close order and injected failures. Inventory outward entry points, timer/callback lifetime and IPC routes. Record which live WSLg cases genuinely reproduce. | Reproducible reference evidence at an exact head. Every existing rule and native call has an owner. Packaging entry points and bypasses are enumerated. |
| 1. Qualify the compiler and ABI | Pin one Ephapax revision and build identity. Exercise linear pair acquisition, scoped use, transitions, failed acquisition of the second resource, return/retire of both leases and exception paths. Prototype persistent state across host calls using an Ephapax-owned event loop or a verified state-threading mechanism. Run a real compiled guest against a minimal GTK adapter with no Zig transition logic. | Positive source check and emitted-artifact verification pass. Leak, copy, double consume, use after consume, arm imbalance, stale borrow and callback escape are rejected by the checker or made unrepresentable by the qualified API, with evidence for each. Missing compiler, missing artifact, incompatible ABI or missing required check fails the release gate. |
| 2. Port policy | Implement the ownership and transition core under `ephapax/`, then geometry and gesture rules. Run the same recorded inputs against the reference and candidate. Compare decisions, frame/view identities, rectangles, resources and outcomes. Change intentional semantics only with a recorded contract decision. | All four edges and operations, all lock combinations in scope, filtered/late events, cancellation and duplicate events. Explicit same-input parity report with permitted geometry tolerances. |
| 3. Replace native orchestration | GTK dispatches events and applies bounded effects, returning success or typed failure. Ephapax commits transitions on observed completion. During reparenting, Zig uses temporary refs, GTK-thread affinity and cancellation fences. A bounded host cleanup path handles guest trap or process shutdown. Bring `run --pair` through the packaged typed CLI, including startup failure before the first frame and mid-creation rollback. | Inject errors at each intermediate GTK mutation and replay duplicate/stale completion, close during pending merge, close either side first, guard during merge, partial create, exit and re-entry. Assert zero leaked live slots, pending effects, channels and timers at session end. |
| 4. Cut over and delete | Build the Ephapax artifact before packaging. Start with build-time candidate selection for comparison, then remove the Zig frame policy and production bypasses. Record the installed path, artifact digest, ABI revision and toolchain. Retain the prototype solely by Git revision and fixtures. | The installed command executes the compiled state machine. An instrumented receipt shows GTK event → Ephapax decision → Zig primitive → Ephapax acknowledgement. An absent or mismatched guest causes explicit failure. Installed native and explicit guest entry points agree on supported pair behaviour. |
| 5. Continue the estate migration | Apply the same inventory to remaining desktop/config, IPC and capability code. Follow `MIGRATION.md` for capabilities and use its separate parity suite. Sequence Groove, plug-ins, updater, bundler, bindings and Android by ownership risk and actual call path. | Each subsystem has its own typed boundary, executable parity receipt and deletion of duplicated Zig policy. The frame slice alone makes no claim about other subsystems. |

## Qualified guest path

The [GTK lifecycle guest](frames/README.md) owns two WebKit view leases
and two asynchronous IPC channel leases. It drives the four relationship
transitions against the existing GTK gesture and widget effects. Both
native close orders pass, and the same views and IPC channels remain live
through merge and split. The Linux packages invoke the Ephapax path and load the current
project. The former Zig event-loop entry point and policy fallback have
been removed. Release artifact provenance is tracked separately.

## Compiler findings and cutover decisions

- The locally accepted CLI compiler revision `df6883ec5cf0bf0550f4d80283dc8dcca58dc20f`
  checked a minimal frame lease and compiled it to Wasm with
  `--verify-ownership`. It rejected a leaked lease and double retirement.
  The same checker **accepted a borrow after retirement**, and the Wasm
  ownership verifier also accepted that output. This is a reproducer
  against that revision. Probe the selected release pin and establish the
  upstream fix or qualify a consuming-only, state-threaded API that
  removes borrow-after-consume from the supported surface. A runtime
  stale-handle check is required either way. A second probe compiled a
  consuming-only attach → advance → retire chain with ownership
  verification and rejected advance after retire. It exercises typing
  and code generation. Persistence, branching and native effects are
  still qualification work.
- The same binary failed Gossamer's existing `scripts/check-eph-linearity.sh`
  on all 13 `src/core` inputs at parse time. The hosted workflow also has
  a different pin, can skip on missing compiler and excludes the top-level
  `ephapax/` tree. Repair and run the required gate on the actual
  production modules and real negative fixtures. A parse error, skipped
  job or only checking a standalone witness cannot satisfy it.
- The existing launcher demonstrates build-time Wasm compilation and
  runtime loading. That is distinct from Wasmtime ahead-of-time native
  precompilation. Decide whether the release contract requires native AOT
  execution or build-time-produced Wasm hosted by Wasmtime. Prove the
  selected route against the production artifact. Frame authority requires
  neither a utility JIT nor a Zig fallback.
- The experimental `gossamer_run_pair` symbol was removed at cutover.
  The new native effects borrow a view only for the lifetime of the
  guest's view lease. The Idris contract and runtime guards cover ordering
  and stale completion separately from the compiler's linear checks.
- For any upstream Ephapax Rust changes, scope Creusot and Pearlite to
  ownership checking and diagnostic invariants, and Verus to a bounded
  transition or resource-table model where applicable. Record each proof
  as executed, pending, blocked or inapplicable. Keep the unproved
  compiler, host-marshalling and GTK correspondence obligations in the
  receipt.

## Release acceptance

- Run type checking and ownership-negative controls on actual release
  sources and emitted artifact. Record compiler source SHA and binary
  digest, compile flags, artifact digest and real command exit codes.
- Run Idris ABI typecheck and ABI/FFI cleave, C header compilation, and
  host/guest conformance for tag values, width, alignment, calling
  convention, bounds, invalid discriminants and pointer/slot lifetime.
- Run existing Zig unit, headless integration and GTK display suites,
  the four-edge parity regression, repeat cycles, normal and interrupted
  shutdown, fault injection, and a clean Debian install, launch and
  purge. Track live WSLg pointer testing separately from Xvfb.
- Record event-to-effect latency, CPU and allocations across representative
  gesture and lifecycle events for both builds. Use real measurements
  before setting a regression budget. Retain prior content and IPC
  identity checks on every merge/split path.
- Scope the first cutover to the existing same-process GTK/X11 pair.
  Windows Explorer interoperability requires a distinct platform
  integration and contract.
