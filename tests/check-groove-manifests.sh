#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail
burble=$(realpath "${1:?Pass a Burble checkout}")
cd "$(dirname "$0")/.."
manifest=.well-known/groove/manifest.json
passive=tests/fixtures/groove/passive-manifest.json

"${PYTHON:-python3}" - "$manifest" "$burble/$manifest" "$passive" <<'PY'
import json
import sys
from pathlib import Path

from jsonschema import Draft202012Validator

schema = json.loads(Path("schema/groove-manifest.schema.json").read_text())
Draft202012Validator.check_schema(schema)
validator = Draft202012Validator(schema)
gossamer, burble, passive = [json.loads(Path(path).read_bytes()) for path in sys.argv[1:]]
for manifest in (gossamer, burble, passive):
    validator.validate(manifest)
for mode in ("active", "passive"):
    validator.validate({**gossamer, "mode": mode})
without_mode = dict(gossamer)
without_mode.pop("mode", None)
validator.validate(without_mode)

def reject(manifest, keyword):
    if not any(error.validator == keyword for error in validator.iter_errors(manifest)):
        raise ValueError(f"Expected schema rejection by {keyword}: {manifest!r}")

for mode in ("Active", "soft", "hard", "", None, 0, True, [], {}):
    reject({**gossamer, "mode": mode}, "enum")
reject({**gossamer, "unexpected": True}, "additionalProperties")
reject({**gossamer, "groove_version": "2"}, "const")
reject({**gossamer, "capabilities": []}, "type")
reject({**gossamer, "capabilities": {"voice": {}}}, "required")
reject({k: v for k, v in gossamer.items() if k != "service_id"}, "required")
reject({**passive, "health": None}, "type")
reject({**passive, "invoke_patterns": {}}, "additionalProperties")
cap = passive["capabilities"]["primary"]
reject({**passive, "capabilities": {"primary": {**cap, "protocol": "unknown"}}}, "enum")
print("Gossamer, Burble, generated passive CLI and schema rejection controls passed.")
PY

zig test --dep discovery --dep gossamer_manifest --dep burble_manifest --dep passive_manifest \
    -Mroot=tests/groove_manifests.zig \
    -Mdiscovery=src/interface/ffi/src/discovery_manifest.zig \
    "-Mgossamer_manifest=$manifest" "-Mburble_manifest=$burble/$manifest" "-Mpassive_manifest=$passive"
