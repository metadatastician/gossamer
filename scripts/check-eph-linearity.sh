#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Copyright (c) 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
#
# check-eph-linearity.sh — the Ephapax linearity gate for gossamer#82.
#
# The `src/core/*.eph` files are the Ephapax-side bindings to the libgossamer
# C ABI. They used to be `__ffi(...)` passthroughs over raw `I64` handles with
# comments CLAIMING linearity — but zero `let!` bindings, and (because `__ffi`
# is typed `I64` while the wrappers declared `: I32` / `: ()` / `String`
# returns) NOT ONE of them even type-checked. A comment is not a proof.
#
# This gate makes the Ephapax compiler the oracle, in two directions:
#
#   POSITIVE: check shipped Ephapax sources with the pinned compiler.
#   NEGATIVE: require ownership diagnostics from mutants of the real sources
#   and from the capability fixtures. A parse error is a gate failure.
#   ARTIFACT: compile the actual frame guest with ownership verification.
#
# Requires the ephapax binary. Set EPHAPAX to its path, or put `ephapax` on
# PATH. (CI builds it from hyperpolymath/ephapax — see the workflow.)
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

EPH="${EPHAPAX:-ephapax}"
EPH_DIR="src/core"

if ! command -v "$EPH" >/dev/null 2>&1 && [ ! -x "$EPH" ]; then
  echo "::error::ephapax not found (set EPHAPAX=/path/to/ephapax or add it to PATH)." >&2
  echo "  The Ephapax linearity gate needs the compiler to act as the oracle." >&2
  exit 1
fi

check() { "$EPH" check "$1" 2>&1; }

fail=0
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

echo "== Ephapax linearity gate (gossamer#82) =="
echo "  ephapax: $("$EPH" --version 2>/dev/null || echo "$EPH")"
echo

# ── POSITIVE: every .eph file must type-check (linear mode) ─────────────────
echo "-- positive: per-binding Ephapax ownership checks --"
n_ok=0; n_all=0
for f in "$EPH_DIR"/*.eph cli/src/Main.eph ephapax/capabilities/*.eph ephapax/frames/*.eph; do
  n_all=$((n_all + 1))
  if check "$f" | grep -q '✓'; then
    n_ok=$((n_ok + 1))
    printf '  ✓ %s\n' "$(basename "$f")"
  else
    fail=1
    printf '::error::  ✗ %s does not type-check:\n' "$f"
    check "$f" | sed 's/^/      /' >&2 || true
  fi
done
echo "  type-check: ${n_ok}/${n_all} clean"
echo

# ── NEGATIVE: leaking a linear handle must be a compile error ───────────────
#
# module | sed program that removes the consuming call from the module's
#          linearity witness. After the mutation the handle is opened/granted
#          but never consumed, so `ephapax check` must reject it.
#
# Keep this table in sync with the `session` witnesses in each module.
declare -A LEAK_MUT=(
  [Bridge]=$'s/fn session(webview: I64, callback: I64, userData: I64): Unit =/fn session(webview: I64, callback: I64, userData: I64): I32 =/;s/^  close(ch)$/  _r/'
  [Shell]=$'s/fn session(title: String, html: String): Unit =/fn session(title: String, html: String): I32 =/;s/^  run(w)$/  _r/'
  [Tray]=$'s/fn session(tooltip: String, label: String): Unit =/fn session(tooltip: String, label: String): I32 =/;s/^  destroy(t)$/  _r/'
  [ShellExec]=$'s/^  spawnKill(child, capToken)$/  0/'
  [Capabilities]=$'/^  let _u = revoke(tok)$/d'
  [Conf]=$'/^  let _u = close(c)$/d'
  [ClosureConversion]=$'/^  let _u = freeClosure(clo)$/d'
  [Dialog]=$'0,/^  let _u = freePath(p)$/{/^  let _u = freePath(p)$/d}'
)

echo "-- negative: drop the consume → 'Linear variable not consumed' expected --"
for m in Bridge Shell Tray ShellExec Capabilities Conf ClosureConversion Dialog; do
  src="$EPH_DIR/$m.eph"
  if [ ! -f "$src" ]; then
    fail=1; printf '::error::  ✗ %s: module missing\n' "$m"; continue
  fi
  mut="$tmp/leak_$m.eph"
  sed "${LEAK_MUT[$m]}" "$src" > "$mut"
  out="$(check "$mut" | grep -iE 'not consumed|error' | head -1 || true)"
  if echo "$out" | grep -qi 'Type error:.*not consumed'; then
    printf '  ✓ %-18s leak REJECTED: %s\n' "$m" "$out"
  else
    fail=1
    printf '::error::  ✗ %-18s leak NOT rejected — linearity is not being enforced!\n' "$m"
    printf '::error::      got: %s\n' "${out:-<no error>}"
  fi
done

expect_rejection() {
  local file="$1" diagnostic="$2" out
  if out="$(check "$file")"; then
    echo "::error::Expected ownership rejection for $file"
    fail=1
  elif [[ "$out" != *"$diagnostic"* ]]; then
    printf '::error::Wrong diagnostic for %s\n%s\n' "$file" "$out"
    fail=1
  else
    printf '  ✓ %s: %s\n' "$(basename "$file")" "$out"
  fi
}

frame=ephapax/frames/FrameSession.eph
sed '/^  let! left/i\  let! orphan = frame_v1_open(1)' "$frame" > "$tmp/frame-leak.eph"
sed '/^    frame_v1_retire(right)$/i\    let _duplicate = frame_v1_retire(left)'   "$frame" > "$tmp/frame-after-retire.eph"
sed '/let _retired = frame_v1_retire(right)/d'   "$frame" > "$tmp/frame-unbalanced-branch.eph"
sed 's/frame_v1_retire(left)/frame_v1_retire(1)/g' "$frame" > "$tmp/frame-raw-slot.eph"
sed '/^  let! right/a\  let alias = left' "$frame" |
  sed '/^    let _retired = frame_v1_retire(left)$/s/retire(left)/retire(alias)/' > "$tmp/frame-alias.eph"
expect_rejection "$tmp/frame-leak.eph" 'Linear variable `orphan` not consumed'
expect_rejection "$tmp/frame-after-retire.eph" 'used more than once'
expect_rejection "$tmp/frame-unbalanced-branch.eph" 'Branch linearity mismatch'
expect_rejection "$tmp/frame-raw-slot.eph" 'Type mismatch: expected Var("View"), found Base(I32)'
expect_rejection "$tmp/frame-alias.eph" 'used more than once'
sed '/^  let! leftChannel/a\  let! orphanChannel = frame_v1_channel_open(1)' "$frame" > "$tmp/channel-leak.eph"
sed '/^    let _retired = frame_v1_retire(left)$/i\    let _duplicateChannel = frame_v1_channel_close(leftChannel)' "$frame" > "$tmp/channel-duplicate.eph"
sed 's/frame_v1_channel_close(leftChannel)/frame_v1_channel_close(left)/g' "$frame" > "$tmp/channel-view-substitution.eph"
expect_rejection "$tmp/channel-leak.eph" 'Linear variable `orphanChannel` not consumed'
expect_rejection "$tmp/channel-duplicate.eph" 'used more than once'
expect_rejection "$tmp/channel-view-substitution.eph" 'Type mismatch: expected Var("Channel"), found Var("View")'
expect_rejection ephapax/tests/linearity-negative/LeakCapToken.eph 'not consumed'
expect_rejection ephapax/tests/linearity-negative/DoubleRevoke.eph 'used more than once'

if verification="$("$EPH" compile "$frame" -o "$tmp/frame-session.wasm" --verify-ownership -v 2>&1)" &&
  [[ "$verification" == *'typed-wasm L7+L10 verification: clean'* ]]; then
  printf '%s\n' "$verification"
else
  printf '::error::Frame ownership verification did not run successfully\n%s\n' "$verification"
  fail=1
fi

# Check native tables against every transition of their compiled Ephapax owner.
check_table() {
  local module=$1 table=$2 states=$3 events=$4 state event
  cp "ephapax/frames/$module.eph" "$tmp/policy.eph"
  for ((state=0; state<states; state++)); do
    for ((event=0; event<events; event++)); do
      printf '\nfn cell%s%s(): I32 = transition(%s, %s)\n' "$state" "$event" "$state" "$event" >> "$tmp/policy.eph"
    done
  done
  "$EPH" compile "$tmp/policy.eph" -o "$tmp/policy.wasm" --verify-ownership
  wasm-interp "$tmp/policy.wasm" --dummy-import-func --run-all-exports > "$tmp/cells"
  for ((state=0; state<states; state++)); do
    for ((event=0; event<events; event++)); do
      sed -n "s/^cell${state}${event}() => i32:\([0-9]\)$/\1/p" "$tmp/cells" | tr -d '\n'
    done
    printf '\n'
  done > "$tmp/actual"
  diff -u "src/interface/ffi/src/$table.transitions" "$tmp/actual" || fail=1
}
check_table Shutter shutter 4 3
check_table PinSource pin-source 5 5

# ── GitHub step summary ─────────────────────────────────────────────────────
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "## Ephapax linearity gate (gossamer#82)"
    echo ""
    echo "| Metric | Value |"
    echo "|--------|-------|"
    echo "| .eph files type-checking (linear mode) | ${n_ok}/${n_all} |"
    echo "| Handle modules whose leak is a compile error | 8 checked above |"
  } >> "$GITHUB_STEP_SUMMARY"
fi

echo
if [ "$fail" -ne 0 ]; then
  echo "Ephapax linearity gate: FAILED." >&2
  exit 1
fi
echo "Ephapax linearity gate: PASSED — positive checks, ownership controls and frame code generation."
