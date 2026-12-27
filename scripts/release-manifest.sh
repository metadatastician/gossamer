#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Validate the flat package directory and write sha256sum-compatible SLSA subjects.
set -euo pipefail
export LC_ALL=C
shopt -s nullglob dotglob

fail() {
    echo "Release manifest: $*" >&2
    exit 1
}

version=$(sed -n 's/^const VERSION = "\(.*\)";$/\1/p' src/interface/ffi/src/main.zig)
deb_version=$(sed -n 's/^Version: //p' packaging/debian/control)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "invalid native version '$version'"
[[ ${deb_version%%-*} == "$version" ]] || fail "Debian version $deb_version disagrees with $version"

tag="v$version"
if [[ $deb_version != "$version" ]]; then
    revision=${deb_version#*-}
    [[ $revision =~ ^[0-9]+(~(alpha|beta|rc)([0-9]+))?$ ]] || fail "unsupported Debian revision $revision"
    if [[ -n ${BASH_REMATCH[1]} ]]; then
        tag+="-${BASH_REMATCH[2]}.${BASH_REMATCH[3]}"
    fi
fi
if [[ -n ${2:-} && $2 != "$tag" ]]; then
    fail "expected $tag for Debian $deb_version, got $2"
fi

cd "${1:?expected the directory containing the four packages}"
deb="gossamer_${deb_version}_amd64.deb"
runtime=(gossamer-"$version"-*.x86_64.rpm)
devel=(gossamer-devel-"$version"-*.x86_64.rpm)
dmg=(gossamer-"$version"-*.dmg)
all=(*)
[[ ${#all[@]} == 4 && ${#runtime[@]} == 1 && ${#devel[@]} == 1 && ${#dmg[@]} == 1 ]] ||
    fail "expected one Debian package, runtime and development RPMs and one macOS image"
[[ ${runtime[0]#gossamer-} =~ ^[0-9.]+-[0-9][a-zA-Z0-9.]*\.x86_64\.rpm$ ]] ||
    fail "invalid RPM filename"
[[ ${devel[0]} == "gossamer-devel-${runtime[0]#gossamer-}" ]] || fail "RPM releases differ"
[[ ${dmg[0]#gossamer-"$version"-} =~ ^(arm64|x86_64|universal)\.dmg$ ]] || fail "unexpected macOS architecture"
files=("$deb" "${runtime[0]}" "${devel[0]}" "${dmg[0]}")
for file in "${files[@]}"; do
    [[ -f $file && -s $file && ! -L $file ]] || fail "missing, empty or linked package: $file"
done
sha256sum -- "${files[@]}"
if [[ -n ${GITHUB_OUTPUT:-} ]]; then
    echo "tag=$tag" >> "$GITHUB_OUTPUT"
fi
