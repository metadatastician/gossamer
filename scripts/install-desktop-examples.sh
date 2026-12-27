#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
set -eu
dest=${1:?destination examples directory}
for project in hello window-controls; do
    install -Dm0644 -t "$dest/$project" "examples/$project/gossamer.conf.json" "examples/$project/index.html"
done
# The workbench references both pages relative to the examples directory.
install -Dm0644 examples/workbench/gossamer.conf.json "$dest/workbench/gossamer.conf.json"
