#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Build the historical package and a client linked against its ABI.
set -euo pipefail
driver=$(realpath "$(dirname "$0")")
inputs=$1
mkdir -p "$inputs"
inputs=$(realpath "$inputs")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fetch_revision() {
    local name=$1 revision=$2
    git -C "$work" init -q "$name"
    git -C "$work/$name" fetch -q --depth=1 "https://github.com/metadatastician/$name.git" "$revision"
    git -C "$work/$name" checkout -q --detach FETCH_HEAD
    test "$(git -C "$work/$name" rev-parse HEAD)" = "$revision"
    echo "Building $name at $revision"
}

fetch_revision gossamer b3c77f00fe23cfa7da8c8030053f77bbfb0dffd8
(cd "$work/gossamer" && just package-deb)
old=gossamer_0.3.0_amd64.deb
cp "$work/gossamer/dist/linux/$old" "$inputs/"
test "$(dpkg-deb -f "$inputs/$old" Version)" = 0.3.0
dpkg-deb -x "$inputs/$old" "$work/link-input"

fetch_revision paint-type c1f5198a85447e34ae05358b72a443dadbdeb679
cd "$work/paint-type"
mkdir -p third_party/gossamer/src/interface/ffi/zig-out
ln -s "$work/link-input/usr/lib" third_party/gossamer/src/interface/ffi/zig-out/lib
(cd src/interface/ffi && zig build -j2 -Doptimize=ReleaseFast)
cargo build --release --locked -j2 --manifest-path src/host/Cargo.toml
install -m755 src/host/target/release/paint-type "$inputs/paint-type"
# Build the self-contained format library at a stable path on every runner.
rustc --edition=2021 --crate-name ptype_format --crate-type rlib \
    src/ptype_format/src/lib.rs -o "$work/libptype_format.rlib"
rustc --edition=2021 --extern "ptype_format=$work/libptype_format.rlib" \
    "$driver/document.rs" -o "$inputs/check-document"
cc -std=c11 -Wall -Wextra -Werror "$driver/ui.c" -o "$inputs/paint-controls" $(pkg-config --cflags --libs atspi-2 gobject-2.0)
(cd "$inputs" && sha256sum paint-type paint-controls check-document "$old" > SHA256SUMS && cat SHA256SUMS)
