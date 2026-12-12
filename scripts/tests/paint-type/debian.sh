#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Run as root inside the disposable Debian container. All inputs are read-only.
set -euo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive
shopt -s nullglob
candidates=(/hosted/*.deb)
[[ ${#candidates[@]} == 1 ]]
candidate=${candidates[0]}
old=/inputs/gossamer_0.3.0_amd64.deb
(cd /inputs && sha256sum -c SHA256SUMS)
(cd /hosted && sha256sum -c /candidate.sha256)
for package in "$old" "$candidate"; do
    test "$(dpkg-deb -f "$package" Package)" = gossamer
    test "$(dpkg-deb -f "$package" Architecture)" = amd64
done
test "$(dpkg-deb -f "$old" Version)" = 0.3.0
dpkg --compare-versions "$(dpkg-deb -f "$candidate" Version)" gt 0.3.0
if dpkg-query -W gossamer >/dev/null 2>&1; then exit 1; fi

apt-get -qq update
apt-get install -y --no-install-recommends openbox wmctrl xdotool xvfb xauth \
    dbus-x11 at-spi2-core python3-pyatspi
useradd -m painter
document=/home/painter/pilot.ptype

install_package() {
    local archive=$1
    shift
    apt-get install -y --no-install-recommends "$@" "$archive"
    test "$(dpkg-query -W -f='${Version}' gossamer)" = "$(dpkg-deb -f "$archive" Version)"
    local expected
    expected=$(mktemp -d)
    dpkg-deb -x "$archive" "$expected"
    (
        cd "$expected"
        find usr -type f -print0 | sort -z | xargs -0 sha256sum | (cd / && sha256sum -c -)
        while IFS= read -r link; do
            test "$(readlink "$link")" = "$(readlink "/$link")"
        done < <(find usr -type l)
    )
    rm -r "$expected"
}

owned_paths() {
    dpkg-query -L gossamer | while IFS= read -r path; do
        if [[ -f $path || -L $path ]]; then echo "$path"; fi
    done | sort
}

check_absent() {
    while IFS= read -r path; do
        if [[ -e $path || -L $path ]]; then
            echo "Unexpected remaining path: $path" >&2
            return 1
        fi
        echo "Removed $path"
    done
}

gui() {
    runuser -u painter -- env HOME=/home/painter xvfb-run -a -s '-screen 0 1440x1080x24' \
        dbus-run-session -- bash /pilot/session.sh "$1" "$document"
}

purge() {
    owned_paths > /tmp/before-purge
    test -s /tmp/before-purge
    apt-get purge -y gossamer
    if dpkg-query -W gossamer >/dev/null 2>&1; then exit 1; fi
    check_absent < /tmp/before-purge
    ldd /inputs/paint-type | grep -F 'libgossamer.so.0 => not found'
    sha256sum -c /tmp/drawings.sha256
    echo "Purged $(wc -l < /tmp/before-purge) package-owned files and links"
}

echo 'Create the drawing on 0.3.0'
install_package "$old"
owned_paths > /tmp/old-paths
gui create
python3 /pilot/document.py "$document"
sha256sum "$document" > /tmp/drawings.sha256

echo 'Upgrade to the downloaded CI artifact'
install_package "$candidate"
owned_paths > /tmp/beta-paths
gui reopen
sha256sum -c /tmp/drawings.sha256

echo 'Roll back to the same 0.3.0 archive'
install_package "$old" --allow-downgrades
comm -23 /tmp/beta-paths /tmp/old-paths | check_absent
gui reopen
purge

echo 'Clean install and purge of the hosted beta'
install_package "$candidate"
document=/home/painter/clean-install.ptype
gui create
python3 /pilot/document.py "$document"
sha256sum "$document" >> /tmp/drawings.sha256
gui reopen
purge
