#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Regression: package.sh emits gossamer-<ver>-<arch>.pkg; notarize.sh must find it
# (it previously looked only for gossamer-<ver>.pkg and silently skipped the .pkg).
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/dist/macos"
for t in codesign xcrun lipo productsign; do printf '#!/bin/sh\nexit 0\n' > "$work/bin/$t"; chmod +x "$work/bin/$t"; done
ver="$(sed -n 's/^readonly VERSION="\(.*\)"/\1/p' "$root/packaging/macos/package.sh")"
touch "$work/dist/macos/gossamer" "$work/dist/macos/libgossamer.dylib"

run() { (cd "$work" && PATH="$work/bin:$PATH" GOSSAMER_CODESIGN_IDENTITY="Developer ID Application: T (X)" \
  GOSSAMER_KEYCHAIN_PROFILE=p bash "$root/packaging/macos/notarize.sh" --dry-run 2>&1); }

for arch in universal arm64 x86_64; do
  rm -f "$work"/dist/macos/*.pkg; touch "$work/dist/macos/gossamer-${ver}-${arch}.pkg"
  out="$(run)" || { echo "FAIL($arch): notarize.sh exited non-zero"; echo "$out"; exit 1; }
  grep -q 'Signing .pkg installer' <<<"$out" || { echo "FAIL($arch): .pkg gossamer-${ver}-${arch}.pkg was skipped"; echo "$out" | tail -5; exit 1; }
done
echo "PASS: notarize.sh finds package.sh's .pkg names"
