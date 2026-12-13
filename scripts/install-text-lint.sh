#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Build the GTK clipboard/CLI host and install its provider with the Linux package.
set -eu
stage=${1:?expected package staging directory}
install -d "$stage/usr/bin" "$stage/usr/share/gossamer/lint" "$stage/usr/share/applications"
${CC:-cc} -O2 -Wall -Wextra -Werror cli/text-lint/main.c $(pkg-config --cflags --libs gtk+-3.0) -o "$stage/usr/bin/gossamer-lint"
install -m755 cli/text-lint/vale-provider "$stage/usr/share/gossamer/lint/"
install -m644 cli/text-lint/vale.ini "$stage/usr/share/gossamer/lint/"
install -m644 cli/text-lint/gossamer-lint.desktop "$stage/usr/share/applications/"
