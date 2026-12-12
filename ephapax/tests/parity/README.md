# Parity runner contract

Run GOS-CAP.scenarios.json unchanged against:
1. current Zig backend (baseline, `-Dcapability-backend=zig`);
2. AOT Ephapax backend (`-Dcapability-backend=ephapax-aot`, JIT off);
3. AOT Ephapax backend with JIT on (`-Dcapability-jit=on`), once a JIT
   part exists. GOS-CAP-001..010 must give identical results in all
   three; GOS-CAP-011..014 cover AOT/JIT-specific failure behaviour.

A scenario passes only on executed evidence. Skipped, not_run, missing
tool, or zero executed scenarios is a failure for any proven claim.
Record backend, JIT on/off, commit, tool versions, scenario IDs, tier,
negative controls, peak/drift occupancy, AOT artefact digest, JIT unit
digests/versions where applicable, and exact failures in the receipt.
A missing AOT core or unavailable JIT must be recorded as fail-closed
evidence (GOS-CAP-011/014), never as a pass by fallback.
