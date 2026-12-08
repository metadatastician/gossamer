#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Exercise the public launcher with void, single-result and multi-result main.
set -euo pipefail

launcher=${1:?pass the path to gossamer-launcher}
guest=${2:?pass the path to the compiled cli.wasm}
fixtures=$(cd "$(dirname "$0")/../src" && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

wat2wasm "$fixtures/hello.wat" -o "$work/hello.wasm"
output=$("$launcher" "$work/hello.wasm" one two three 2>&1)
[[ "$output" == $'3\nonetwothree' ]] || { echo "Unexpected hello output: $output" >&2; exit 1; }

output=$("$launcher" "$guest" version 2>&1)
grep -Fq 'gossamer version' <<< "$output"

wat2wasm -o "$work/multi.wasm" - <<'WAT'
(module
  (func (export "main") (result i32 i64 f32 f64 externref)
    i32.const 1 i64.const 2 f32.const 3 f64.const 4 ref.null extern))
WAT
"$launcher" "$work/multi.wasm"
