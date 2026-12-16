#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/dist/Intent Studio.app/Contents/MacOS/IntentStudio"
if [[ "$#" == 1 ]]; then app="$1"; fi
mkdir -p .build
base="$(mktemp -d "$PWD/.build/handoff-smoke.XXXXXXXX")"
root="$base/workspace"
read -r revision run <<< "$("$app" --create-collaboration-example "$root")"
"$app" --workspace "$root" --export-handoff "$run" "$base/share"
"$app" --workspace "$root" --export-version "$revision" "$base/legacy"
"$app" --workspace "$root" --export-all "$base/all"
python3 - "$base" "$revision" "$run" <<'PY'
from hashlib import sha256
from pathlib import Path
import json,sys

base=Path(sys.argv[1])
revision, run=sys.argv[2:]
def require(ok,message):
    if not ok: raise SystemExit(message)
def read(path): return json.loads((base/path).read_bytes())
share=read("share/handoff.json")
whole=read("all/manifest.json")
legacy=read("legacy/manifest.json")
past, future=whole["revisions"]
archived,=whole["handoffs"]
receipt,=whole["receipts"]
require(whole["format"]=="intent-studio/2" and legacy["format"]=="intent-studio/1", "open format version mismatch")
require(share["revisionID"]==past["id"]==revision and share["id"]==receipt["runID"]==run, "wrong revision or run")
require(archived["manifest"]==share, "handoff manifest changed")
request=(base/"share/request.md").read_bytes()
require(archived["request"].encode()==request and sha256(request).hexdigest()==share["requestSHA256"], "exact input changed")
require("请审查书名匹配的边界。".encode() in request and "按书名查找。".encode() in request and "作者".encode() not in request, "history leaked")
pin,=share["materials"]
attachment=(base/"share"/pin["attachmentPath"]).read_bytes()
require(attachment.decode()=="按书名查找。" and sha256(attachment).hexdigest()==pin["material"]["sha256"], "wrong original")
require("handoffs" not in legacy and "receipts" not in legacy, "archive leaked into version export")
require(legacy["revisions"]==[past] and future["parentID"]==past["id"] and whole["intents"][0]["baselineID"]==past["id"], "revision diverged")
require(receipt["sentInput"]=="changedText" and sha256(receipt["sentText"].encode()).hexdigest()==receipt["sentTextSHA256"], "transcription was lost")
require(receipt["sentTextSHA256"]!=share["requestSHA256"], "transcription mislabeled as prepared request")
notes=[n for n in whole["drafts"][0]["content"]["notes"] if "receiptOrigin" in n]
require(len(notes)==1 and not notes[0]["selected"], "duplicate or silently selected adoption")
require(notes[0]["receiptOrigin"]["receiptID"]==receipt["id"] and notes[0]["body"]=="建议加入空字符串用例。", "missing exact provenance")
require(not any("receiptOrigin" in note for saved in [past,future] for note in saved["content"]["notes"]), "history changed")
print("PASS: packaged app · 4 launches · prepared request + originals · manual receipt · once-only adoption · historical isolation")
PY
