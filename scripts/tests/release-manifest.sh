#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export GITHUB_OUTPUT="$work/outputs"
mkdir -p "$work/src/interface/ffi/src" "$work/packaging/debian" "$work/packages"
script="$PWD/scripts/release-manifest.sh"
cd "$work"
echo 'const VERSION = "1.0.0";' > src/interface/ffi/src/main.zig
echo 'Version: 1.0.0-1~beta1' > packaging/debian/control
deb=packages/gossamer_1.0.0-1~beta1_amd64.deb
runtime=packages/gossamer-1.0.0-1.x86_64.rpm
devel=packages/gossamer-devel-1.0.0-1.x86_64.rpm
dmg=packages/gossamer-1.0.0-arm64.dmg
for path in "$deb" "$runtime" "$devel" "$dmg"; do echo "$path" > "$path"; done

reject() {
    if bash "$script" packages "$@" >/dev/null 2>&1; then
        echo "Invalid release inputs accepted: $*" >&2
        exit 1
    fi
}

bash "$script" packages v1.0.0-beta.1 > SHA256SUMS
grep -qx 'tag=v1.0.0-beta.1' "$GITHUB_OUTPUT"
test "$(wc -l < SHA256SUMS)" -eq 4
(cd packages && sha256sum -c ../SHA256SUMS)
reject v1.0.0
reject v1.0.0-beta.2
mv "$devel" "$work/saved"
reject
mv "$work/saved" "$devel"
cp "$dmg" packages/gossamer-1.0.0-universal.dmg
reject
rm packages/gossamer-1.0.0-universal.dmg
echo modified > "$runtime"
if (cd packages && sha256sum -c ../SHA256SUMS >/dev/null 2>&1); then
    echo "Changed RPM passed the original checksum check" >&2
    exit 1
fi
echo 'Version: 1.0.0-1' > packaging/debian/control
reject
mv "$deb" packages/gossamer_1.0.0-1_amd64.deb
bash "$script" packages v1.0.0 >/dev/null
grep -qx 'tag=v1.0.0' "$GITHUB_OUTPUT"
echo 'Release manifest controls passed'
