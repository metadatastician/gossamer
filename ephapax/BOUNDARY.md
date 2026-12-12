# Boundary register (capabilities slice)

| Surface | Class | Owner after slice | Notes |
|---|---|---|---|
| `gossamer_cap_grant/check/resource_kind/revoke` | D -> A+B | Ephapax policy/registry; Zig ABI/host | Raw token copy remains a bypass until ABI is classified/internalised. |
| `gossamer_cap_set_max/get_max` | D -> A | Ephapax | Refuse shrink below live occupancy unless drain semantics are specified/proved. |
| Filesystem/shell/clipboard/dialog/Groove/plug-in checks | D | Ephapax decision, Zig effect | No ambient authority; exact kind required. |
| JS IPC capability-gated commands | D | Ephapax dispatch | Least-trusted caller; command table must declare capability per command. |
| JNI/Rust/AffineScript bindings | D | Owned token types | No public copyable escape hatch. |
| Token minting/entropy | B | Zig/native | Only if Ephapax cannot mint unforgeable IDs itself. |
| Idris ABI/proofs | C | Idris 2 | Model proof is not implementation proof. |
| AOT Ephapax core (registry/policy) | A | Ephapax, AOT-compiled | Sole owner of grant/check/revoke/set-max decisions and live/revoked state. |
| JIT seam | A (constrained) | Ephapax policy gates JIT | Utility only; no mint/grant/revoke/widen; see HOSTING.md. |
| JIT-compiled units | D | Untrusted until checked | Checked, capability-scoped, versioned, invalidated on revoke/policy change. |

Unclassified new Zig exports must fail CI once the export inventory gate
lands. Exported must not silently mean public and bypassable.
