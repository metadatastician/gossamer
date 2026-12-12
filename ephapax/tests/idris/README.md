# Idris capability model

`CapabilityModel.idr` is a total registry model with concrete witnesses.
It is not yet wired into `gossamer-abi.ipkg`, and no Idris toolchain was
available in the authoring environment. Before claiming
Actually-Proven, typecheck it in CI, add general theorems
(revoke removes authorisation, grant respects capacity, invalid kind
creates no entry), add negative `failing` controls, and receipt the
checker version/commit/inputs.
