#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# The bundled Wasm guest does not implement the desktop event loop.
if [ "$1" = run ] && [ -z "${GOSSAMER_WASM+x}" ]; then
    exec /usr/bin/gossamer-desktop "$@"
fi
exec /usr/bin/gossamer-launcher "$@"
