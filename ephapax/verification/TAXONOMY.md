# Standards taxonomy declaration: capabilities slice

Foundation: standards testing taxonomy (18 categories x 14 aspects),
proven-tests-and-benches evidence tiers, proven-cicd fail-closed verdict,
Mathesis receipts derived from home-repository evidence.
Gossamer profile: GOS-LIN (linear ownership, capability authority,
raw-boundary bypass, IPC interaction, registry conformance, occupancy).

| Category | Slice status |
|---|---|
| Unit | Partial: pure policy/model source; execution pending toolchain |
| P2P | Partial: scenario corpus defined; runner pending |
| E2E | N/A for slice 0: no WebView path changed; revisit at hosting |
| Build | Partial: no build wiring yet; fail-closed CI required |
| Execution & Runtime | Missing: AOT hosting decided, not demonstrated; JIT seam specified, not implemented |
| Reflexive | Missing |
| Lifecycle | Partial: grant/check/revoke scenarios + linear witness |
| Smoke | Missing |
| Property-Based | Partial: model shape; 1000+ cases pending |
| Mutation | Missing: negative witnesses are not mutation score |
| Fuzz | Missing: token/kind fuzz pending |
| Contract / Invariant | Partial: BOUNDARY.md + Idris model |
| Regression | Partial: GOS-CAP corpus becomes regression set once executed |
| Chaos / Resilience | Partial: GOS-CAP-008 defined, not executed |
| Compatibility | Partial: Zig vs ephapax-aot (JIT off/on) parity contract, GOS-CAP-001..014 |
| Proof Regression | Partial: Idris model unwired/unchecked here |
| Type-Safe | Partial: positive witness + negative controls, checker pending |
| Coupling / Drift-freedom | Partial: boundary register; export gate pending |

Aspects: Security/Safety/Dependability are primary. Performance claim
for this slice is occupancy only (GOS-CAP-010); binary/idle/peak memory
claims require separate current receipts and must not be inferred from
shell size. Accessibility/Usability are N/A for slice 0 because no user
surface changes; all other aspects remain Partial until executed evidence.

Hosting evidence required before any upgrade: executed GOS-CAP-001..010
on `zig` and `ephapax-aot` with JIT off; GOS-CAP-011 fail-closed AOT
absence; and, only if JIT is enabled, GOS-CAP-012..014 plus identical
001..010 results with JIT on. Receipts must name backend, JIT state,
AOT artefact digest and JIT unit digests/versions. No JIT receipt is
required while JIT remains off and unimplemented, but the receipt must
say so explicitly rather than omitting the field.
