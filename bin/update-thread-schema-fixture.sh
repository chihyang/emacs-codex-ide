#!/usr/bin/env bash
# Regenerate tests/fixtures/app-server-thread-schema.json from the installed
# Codex CLI.  The fixture lists the fields of Thread and Turn and the fields of
# each ThreadItem type, so tests can check the session graph model against the
# protocol without running codex.  Requires `codex' and `python3'.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT_DIR/tests/fixtures/app-server-thread-schema.json"
SCHEMA_DIR="$(mktemp -d)"
trap 'rm -rf "$SCHEMA_DIR"' EXIT

codex app-server generate-json-schema --out "$SCHEMA_DIR" >/dev/null
VERSION="$(codex --version)"
mkdir -p "$(dirname "$OUT")"

python3 -I - "$SCHEMA_DIR" "$VERSION" "$OUT" <<'EOF'
import glob, json, sys

schema_dir, version, out = sys.argv[1:4]
defs = {}
for path in glob.glob(schema_dir + "/**/*.json", recursive=True):
    with open(path) as handle:
        data = json.load(handle)
    for key in ("definitions", "$defs"):
        defs.update(data.get(key, {}))

def fields(name):
    return sorted(defs[name].get("properties", {}).keys())

items = {}
for variant in defs["ThreadItem"]["oneOf"]:
    properties = variant.get("properties", {})
    item_type = properties["type"]["enum"][0]
    items[item_type] = sorted(properties.keys())

fixture = {
    "codexVersion": version,
    "thread": fields("Thread"),
    "turn": fields("Turn"),
    "items": dict(sorted(items.items())),
}
with open(out, "w") as handle:
    json.dump(fixture, handle, indent=2)
    handle.write("\n")
EOF

echo "Wrote $OUT ($VERSION)"
