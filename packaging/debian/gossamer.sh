#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
set -eu
bin_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
if [ "${1-}" = lint ]; then shift; exec "$bin_dir/gossamer-lint" "$@"; fi
if [ "${1-}" = run ] && [ "${2-}" = --pair ]; then
    if [ "$#" -ne 2 ]; then
        printf '%s\n' 'Usage: gossamer run --pair' >&2
        exit 2
    fi
    exec "$bin_dir/gossamer-frame-session" "$bin_dir/../share/gossamer/frame-session.wasm" --project
fi
if [ "${1-}" = run ] && [ -z "${GOSSAMER_WASM+x}" ]; then
    exec "$bin_dir/gossamer-desktop" "$@"
fi
exec "$bin_dir/gossamer-launcher" "$@"
