#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Run in a disposable Debian container with a hosted candidate and Vale.
set -euo pipefail
cd /hosted
sha256sum -c /candidate.sha256
shopt -s nullglob
packages=(./*.deb)
[[ ${#packages[@]} == 1 && $(dpkg-deb -f "${packages[0]}" Package) == gossamer ]]
if dpkg-query -W gossamer >/dev/null 2>&1; then exit 1; fi
export DEBIAN_FRONTEND=noninteractive
apt-get -qq update
apt-get install -y --no-install-recommends "${packages[0]}" build-essential pkg-config \
    libatspi2.0-dev libx11-dev xclip xvfb xauth xdotool x11-utils dbus-x11 at-spi2-core
useradd -m tester
display() {
    runuser -u tester -- env HOME=/home/tester GDK_BACKEND=x11 GTK_MODULES=gail:atk-bridge \
        xvfb-run -a -s '-screen 0 1600x1100x24' dbus-run-session -- bash "$@"
}
cd /usr/share/gossamer/examples/workbench
display /src/cli/launcher/tests/frame-check.sh workbench /usr/bin/gossamer
cd /src/tests/fixtures/frame-project
display /src/cli/launcher/tests/frame-check.sh package /usr/bin/gossamer
display /src/cli/launcher/tests/independent-frames.sh /usr/bin/gossamer --adjust-moves
display /src/scripts/tests/text-lint.sh /usr/bin/gossamer

mapfile -t paths < <(dpkg-query -L gossamer)
files=()
for path in "${paths[@]}"; do
    if [[ -f "$path" || -L "$path" ]]; then files+=("$path"); fi
done
(( ${#files[@]} > 0 ))
dpkg --purge gossamer
if dpkg-query -W gossamer >/dev/null 2>&1; then exit 1; fi
for path in "${files[@]}"; do
    [[ ! -e "$path" && ! -L "$path" ]]
done
echo "Purged ${#files[@]} hosted package files and links"
