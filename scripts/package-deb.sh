#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Build a Debian binary package from the already-verified release artefacts.
set -euo pipefail

arch="$(dpkg --print-architecture)"
readonly arch
readonly output_dir="dist/linux"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT

chmod 0755 "$stage"
sh scripts/install-text-lint.sh "$stage"
install -d "$stage/DEBIAN" "$stage/usr/bin" "$stage/usr/lib" \
  "$stage/usr/share/gossamer" "$stage/usr/include/gossamer"
sed -e '/^#/d' -e '/./,$!d' -e "s/^Architecture:.*/Architecture: $arch/" \
  packaging/debian/control > "$stage/DEBIAN/control"
install -m 0755 packaging/debian/gossamer.sh "$stage/usr/bin/gossamer"
install -m 0755 cli/launcher/zig-out/bin/gossamer-launcher \
  "$stage/usr/bin/gossamer-launcher"
install -m 0755 cli/zig-out/bin/gossamer "$stage/usr/bin/gossamer-desktop"
install -m 0755 cli/launcher/zig-out/bin/gossamer-frame-session "$stage/usr/bin/gossamer-frame-session"
install -m 0644 cli/launcher/zig-out/share/gossamer/frame-session.wasm "$stage/usr/share/gossamer/frame-session.wasm"
# Launchers resolve libgossamer from the installation.
patchelf --remove-rpath "$stage/usr/bin/gossamer-launcher"
patchelf --remove-rpath "$stage/usr/bin/gossamer-desktop"
patchelf --remove-rpath "$stage/usr/bin/gossamer-frame-session"
# Keep the runtime SONAME and the development linker name owned by dpkg.
cp -a src/interface/ffi/zig-out/lib/libgossamer.so* "$stage/usr/lib/"
install -m 0644 src/interface/ffi/zig-out/lib/libgossamer.a \
  "$stage/usr/lib/libgossamer.a"
install -m 0644 cli/launcher/zig-out/share/gossamer/cli.wasm \
  "$stage/usr/share/gossamer/cli.wasm"
install -m 0644 generated/abi/gossamer.h \
  "$stage/usr/include/gossamer/gossamer.h"

# Install the config and entry page for the self-contained HTML examples.
for config in examples/*/gossamer.conf.json; do
  project="${config%/*}"
  [[ -f "$project/index.html" ]] || continue
  install -Dm0644 -t "$stage/usr/share/gossamer/$project" "$config" "$project/index.html"
done

mkdir -p "$output_dir"
version="$(sed -n 's/^Version: //p' "$stage/DEBIAN/control")"
output="$output_dir/gossamer_${version}_${arch}.deb"
dpkg-deb --build --root-owner-group "$stage" "$output"
dpkg-deb --info "$output" >/dev/null
dpkg-deb --contents "$output" >/dev/null
printf 'Built %s\n' "$output"
