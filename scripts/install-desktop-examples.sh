#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
set -eu
dest=${1:?destination examples directory}
for config in examples/*/gossamer.conf.json; do
    project="${config%/*}"
    [ -f "$project/index.html" ] || continue
    install -Dm0644 -t "$dest/${project##*/}" "$config" "$project/index.html"
done
# The workbench references both pages relative to the examples directory.
install -Dm0644 examples/workbench/gossamer.conf.json "$dest/workbench/gossamer.conf.json"
