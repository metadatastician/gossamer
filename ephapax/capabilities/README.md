# Capabilities slice

Goal: Ephapax owns capability registry/policy; Zig keeps only native
minting/entropy if needed, the transitional C ABI/host bridge, and
runtime defence checks.

Present: pure policy decisions, linear token boundary, Idris model,
GOS-CAP scenarios, negative controls, taxonomy/receipt scaffold.

Hosting: AOT-compiled Ephapax core owns registry/policy; a JIT seam
may be added later for utility parts only and cannot bypass Ephapax
policy (see ../HOSTING.md). Blocked/next: Ephapax long-lived registry
storage (maps/arrays with linear values), AOT hosting demonstration,
parity runner execution, raw-boundary closure. No Ephapax compiler was available in the authoring
environment, so these sources are not yet checker-verified.
