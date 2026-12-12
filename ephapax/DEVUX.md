# Cheap DevUX improvements that fit this slice

Scope: only improvements that make the capabilities slice easier to
write, check and debug. No language redesign is proposed here, and
none of this is implemented yet; Ephapax checker availability is the
gate for pinning exact behaviour.

1. Linear-error guidance. When the checker rejects a leaked or
   double-consumed `CapToken`, the message should name the token, the
   consuming operation that is missing or duplicated, and the fix
   ("revoke it, or return it to the caller"). Pin the exact text in
   GOS-CAP-009 once the checker is available; until then the negative
   controls in `tests/linearity-negative/` are the specification.
2. Session template/pattern. Document one blessed shape, taken from
   the witness in `capabilities/Capabilities.eph`: grant with `let!`,
   borrow for check/kind, consume by revoke on every path. New
   capability code copies this shape instead of inventing lifetimes.
   A template file should only be added once it typechecks in CI.
3. Decision-first errors. Policy denials already return a `Decision`;
   surface its name (DenyWrongKind, DenyRegistryFull, ...) in logs and
   test failures rather than a bare numeric code, keeping
   `decisionCode` for the ABI only.
4. String/callback ergonomics at the host boundary. Keep capability
   code free of ad-hoc string handling: kind names and error text are
   produced by the host from codes, and callbacks receive borrowed
   tokens with an explicit "do not retain" contract (HOSTING.md).
   If Ephapax string/callback support proves awkward in this slice,
   record the minimal failing example here instead of working around
   it silently in Zig.
5. One-command evidence. The parity runner should print backend, JIT
   state, scenario IDs and peak/drift in receipt-ready form, so a
   developer cannot accidentally claim a pass from a skipped run.
