#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Regression: the public C headers must be self-contained (CapToken was used undeclared).
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cc="${CC:-$(command -v clang || command -v gcc)}"
for h in src/interface/gossamer.h generated/abi/gossamer.h; do
  "$cc" -fsyntax-only -Wall -Werror -x c "$root/$h" || { echo "FAIL: $h does not compile standalone"; exit 1; }
done
echo "PASS: public headers compile standalone"
