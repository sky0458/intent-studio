#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/dist/Intent Studio.app/Contents/MacOS/IntentStudio"
if [[ "$#" == 1 ]]; then app="$1"; fi
mkdir -p .build
scratch="$(mktemp -d "$PWD/.build/smoke.XXXXXXXX")"
root="$scratch/workspace"
id="$("$app" --create-example "$root")"
"$app" --workspace "$root" --export-version "$id" "$scratch/v1"
"$app" --workspace "$root" --export-all "$scratch/all"
python3 - "$scratch" <<'PY'
from hashlib import sha256
from pathlib import Path
import json, sys

base = Path(sys.argv[1])
def verify(condition, message):
    if not condition:
        raise SystemExit(message)

def read(name):
    folder = base / name
    manifest = json.loads((folder / "manifest.json").read_bytes())
    payloads = {}
    for attachment in manifest["attachments"]:
        item = attachment["version"]
        data = (folder / attachment["path"]).read_bytes()
        verify(sha256(data).hexdigest() == item["sha256"], "digest mismatch")
        payloads[item["id"]] = data.decode()
    return manifest, payloads

all_data, originals = read("all")
v1_data, scoped = read("v1")
one, two = all_data["revisions"]
verify(one == v1_data["revisions"][0], "snapshot changed after reopening")
verify(len(scoped) == 1 and not v1_data["drafts"] and len(v1_data["revisions"]) == 1, "export leaked unrelated work")
verify(len(originals) == 3 and two["parentID"] == one["id"], "broken lineage")
verify(all_data["intents"][0]["baselineID"] == one["id"], "baseline moved")
verify("按书名查找。" == scoped[one["content"]["materialVersionIDs"][0]], "V1 material changed")
verify([originals[i] for i in two["content"]["materialVersionIDs"]] == ["按书名或作者查找。", "不区分大小写。"], "V2 did not pin new references")
verify(one["content"]["prompt"] == "请审查书名匹配的边界。" and one["content"]["draft"] == "输入书名，列出命中的图书。", "V1 text changed")
verify("标签" in all_data["drafts"][0]["content"]["draft"] and "标签" not in two["content"]["draft"], "autosave overwrote snapshot")
verify("作者" not in (base / "v1" / one["intentID"] / "V1.md").read_text(), "V1 Markdown leaked V2")
print("PASS: packaged app · 3 launches · V1/V2 · draft · baseline · scoped export · SHA-256")
PY
