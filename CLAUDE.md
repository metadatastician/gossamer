<!-- SPDX-License-Identifier: CC-BY-SA-4.0 -->
# CLAUDE.md — working notes for agents

Facts below were checked on 2026-12-08 (`main` 39b74eb). Read `gossamer_chora.deed` for the repo identity and
`docs/handover/2026-12-08.md` for current state and open decisions.

## Commands that work
- Zig FFI tests: `cd src/interface/ffi && zig build test` (Zig **0.15.2** exactly; Debian/Ubuntu needs
  `libgtk-3-dev libwebkit2gtk-4.1-dev pkg-config`). 120 tests pass on `main`.
- Rust bindings: `cd bindings/rust && cargo test --locked` (its build script runs the Zig build).
- Dependency audit: `cargo audit --file bindings/rust/Cargo.lock` (CI: cargo-audit 0.22.2).
- Workflow lock sync: `bash scripts/check-lock-sync.sh`.
- ABI mirror check: `bash scripts/gen-abi-foreign.sh --check` and `bash scripts/check-abi-ffi-cleave.sh`.
- DEED files: lint with the pinned `deed_lint.js` from `hyperpolymath/standards` (see
  `.github/workflows/dogfood-gate.yml`). `.a2ml` files are retired and fail CI.

## Rules
- Agents never merge, never force-push, never bypass a gate. Open draft PRs; the owner merges.
- Fail loudly: a missing or invalid input must produce an error, never a silent default.
- Review bots (CodeRabbit, Codex) are optional extras: never wait on them or on their usage-limit notices.
- Before blaming a PR for red CI, check whether `main` is red too.
- Verify a bot finding against the code before acting; do not resolve security findings.

## Pitfalls
- Zig is lazy: code for other platforms is never analysed in a Linux build. Prove a cast removal was
  analysed with a conditional `@compileError` probe; passing tests alone is not evidence there.
- The `panic-attack` `UnsafeCode` finding is per file, not per cast.
- `Gossamer.ABI.ForeignGen` is generated (`just abi-gen`) and only covers `gossamer_*` exports.
