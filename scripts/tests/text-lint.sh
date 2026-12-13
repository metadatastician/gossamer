#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail
lint=( "${1:-gossamer}" lint )
d=$(mktemp -d)
trap 'rm -rf -- "$d"' EXIT
export XDG_CONFIG_HOME="$d/config"
unset VALE_CONFIG_PATH
text="$d/text with spaces"
printf 'café and a a repeated word\n' > "$text"
before=$(sha256sum "$text")
run() {
    local expected=$1 rc=0
    shift
    "${lint[@]}" "$@" > "$d/out" 2> "$d/err" || rc=$?
    if [[ $rc != "$expected" ]]; then cat "$d/out" "$d/err" >&2; return 1; fi
}
run 0 <<< 'clean words'
run 1 "$text"
grep -F 'Vale.Repetition' "$d/out"
mkdir -p "$XDG_CONFIG_HOME/gossamer/lint.d"
plugin="$XDG_CONFIG_HOME/gossamer/lint.d/provider with spaces"
cat > "$plugin" <<'PLUGIN'
#!/bin/sh
sha256sum | cut -d' ' -f1
exit 1
PLUGIN
chmod +x "$plugin"
run 1 < "$text"
grep -F 'Vale.Repetition' "$d/out"
grep -Fx "${before%% *}" "$d/out"
run 1 --provider 'provider with spaces' -- "$text"
grep -Fx '[provider with spaces]' "$d/out"
run 2 --provider absent < "$text"
run 2 < <(printf 'bad\0text')
printf '#!/bin/sh\nexit 2\n' > "$plugin"
run 2 < "$text"
grep -F 'Provider failed' "$d/err"
test "$(sha256sum "$text")" = "$before"
if [[ -n ${DISPLAY:-} ]]; then
    for source in clipboard primary; do
        xclip -selection "$source" -i "$text"
        flag=--clipboard
        if [[ $source == primary ]]; then flag=--selection; fi
        run 1 --provider vale "$flag"
        grep -F 'Vale.Repetition' "$d/out"
        xclip -selection "$source" -o | cmp "$text" -
    done
fi
mkdir -p "$XDG_CONFIG_HOME/gossamer/styles/Pilot"
cat > "$XDG_CONFIG_HOME/gossamer/vale.ini" <<'CONFIG'
StylesPath = styles
[*.txt]
BasedOnStyles = Pilot
CONFIG
cat > "$XDG_CONFIG_HOME/gossamer/styles/Pilot/Draft.yml" <<'RULE'
extends: existence
message: 'Resolve the draft marker.'
level: error
tokens: ['DRAFTWORD']
RULE
run 1 --provider vale <<< 'DRAFTWORD before shipping.'
grep -F 'Pilot.Draft' "$d/out"
echo 'PASS Vale, custom styles, provider discovery, input fidelity and error propagation'
