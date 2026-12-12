#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail
launcher=$(realpath "${1:?expected launcher path}")
guest=$(realpath "${2:?expected CLI guest path}")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

check_dispatch() {
    local status=$1 base=$2 banner=$3 actual=0 grooves caps
    shift 3
    timeout 15 "$launcher" "$guest" "$@" >"$work/output" 2>&1 || actual=$?
    if [[ $actual != "$status" ]]; then
        echo "Expected exit $status for [$*], got $actual" >&2
        return 1
    fi
    # Compare the full byte stream, including the discovery count, capability
    # bit and final newline. An embedded NUL must fail this check.
    for grooves in {0..9}; do
        for caps in 0 1; do
            printf '%s%d\n' "$banner" "$((base + grooves * 10 + caps))" >"$work/expected"
            if cmp -s "$work/expected" "$work/output"; then
                printf 'exit %d | ' "$actual"
                cat "$work/output"
                return 0
            fi
        done
    done
    echo "Unexpected output for [$*] (hex):" >&2
    od -An -tx1 "$work/output" >&2
    return 1
}

# A headless project exercises the same run dispatch without a display server.
printf '%s\n' '{"mode":"headless"}' >"$work/gossamer.conf.json"
(cd "$work" && timeout 15 "$launcher" "$guest" run >run-output 2>&1)
grep -Fq 'Headless mode selected' "$work/run-output"
# Project setup errors must propagate back through the Wasm host call.
printf '%s\n' '{"frontendDist":"missing"}' >"$work/gossamer.conf.json"
status=0
(cd "$work" && timeout 15 "$launcher" "$guest" run >run-error 2>&1) || status=$?
[[ $status == 1 ]]
grep -Fq 'DistNotFound' "$work/run-error"
# An explicit ordinary guest cannot fall back to a single window for a pair request.
status=0
(cd "$work" && timeout 15 "$launcher" "$guest" run --pair >pair-error 2>&1) || status=$?
[[ $status == 1 ]]
grep -Fq 'cli_run_project requires plain run' "$work/pair-error"
check_dispatch 0 500 'gossamer bundle: would assemble deb package (stub)' bundle
check_dispatch 0 600 'gossamer init: would create gossamer.conf.json (stub)' init
check_dispatch 2 900 'gossamer: unknown subcommand' unknown-command
check_dispatch 2 100 'gossamer: no subcommand (run `gossamer info` for help)'
