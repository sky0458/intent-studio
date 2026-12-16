#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
old="$PWD/dist/IntentStudio-0.1.0-$(uname -m).zip"
new="$PWD/dist/Intent Studio.app/Contents/MacOS/IntentStudio"
if [[ "$#" == 2 ]]; then old="$1"; new="$2"; fi
[[ -f "$old" && -x "$new" ]]
mkdir -p .build
base="$(mktemp -d "$PWD/.build/upgrade-smoke.XXXXXXXX")"
ditto -x -k "$old" "$base/legacy"
prior_app="$base/legacy/Intent Studio.app"
codesign --verify --deep --strict "$prior_app"
[[ "$(plutil -extract CFBundleShortVersionString raw "$prior_app/Contents/Info.plist")" == "0.1.0" ]]
[[ "$(plutil -extract CFBundleShortVersionString raw "$(dirname "$new")/../Info.plist")" == "0.2.0" ]]
prior="$prior_app/Contents/MacOS/IntentStudio"
root="$base/workspace"
id="$("$prior" --create-example "$root")"
"$prior" --workspace "$root" --export-all "$base/before"
"$prior" --workspace "$root" --export-version "$id" "$base/before-one"
[[ "$(sqlite3 "$root/workspace.sqlite" "pragma user_version;")" == 1 ]]
"$new" --workspace "$root" --export-all "$base/after"
[[ "$(sqlite3 "$root/workspace.sqlite" "pragma user_version;")" == 2 ]]
"$new" --workspace "$root" --export-version "$id" "$base/after-one"
[[ "$(sqlite3 "$root/workspace.sqlite" "pragma integrity_check; pragma foreign_key_check;")" == ok ]]
if "$prior" --workspace "$root" --export-all "$base/should-not-be-created" >"$base/old-output" 2>&1; then
  printf 'Old build should not open v2 metadata.\n' >&2
  exit 1
fi
[[ ! -e "$base/should-not-be-created" ]]
python3 - "$base" <<'PY'
from pathlib import Path
from hashlib import sha256
import json,sys
root=Path(sys.argv[1])
def snapshot(label):
    directory=root/label
    data=json.loads((directory/"manifest.json").read_bytes())
    data.pop("created")
    for row in data["attachments"]:
        payload=(directory/row["path"]).read_bytes()
        if sha256(payload).hexdigest()!=row["version"]["sha256"]:
            raise SystemExit("Corrupt legacy attachment")
    files={str(p.relative_to(directory)):p.read_bytes() for p in directory.rglob("*") if p.is_file() and p.name!="manifest.json"}
    return data, files
if snapshot("before")!=snapshot("after") or snapshot("before-one")!=snapshot("after-one"):
    raise SystemExit("Migration changed pre-existing data or originals")
print("PASS: signed v0.1.0 → v0.2.0 · real database migrated · workspace and single-version data identical · reopen and integrity validated")
PY
