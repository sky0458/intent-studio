#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/dist/Intent Studio.app/Contents/MacOS/IntentStudio"
if [[ "$#" == 1 ]]; then app="$1"; fi
mkdir -p .build
base="$(mktemp -d "$PWD/.build/smoke-vault.XXXXXXXX")"
"$app" --vault-example "$base/原资源库"
"$app" --vault-inspect "$base/原资源库" >"$base/before.json"
"$app" --vault-render-check "$base/原资源库" >"$base/render-before.json"
mv "$base/原资源库" "$base/可搬走的真实资源库"
"$app" --vault-inspect "$base/可搬走的真实资源库" >"$base/after.json"
"$app" --vault-render-check "$base/可搬走的真实资源库" >"$base/render-after.json"
python3 - "$base" <<'PY'
from pathlib import Path
from hashlib import sha256
import json, re, sys
from urllib.parse import unquote
base=Path(sys.argv[1])
root=base/"可搬走的真实资源库"
project=root/"项目 A"
room=project/"需求/中文需求"
def check(condition, message):
    if not condition:
        raise SystemExit(message)
rows=json.loads((base/"after.json").read_bytes())
check(rows==json.loads((base/"before.json").read_bytes()), "moved vault changed observable state")
check(rows==[{"project":"项目 A","attachments":"物料 栏/贴图和文档","demands":[{"name":"中文需求","versions":[1]}]}], "incorrect app-visible state on reopening")
check(not (project/"需求/取消示例").exists(), "Escape created a file")
doc=room/"需求.md"
links=re.findall(r'\]\((\.\./\.\./[^)\r\n]+)\)',doc.read_text())
targets=[(doc.parent / unquote(href)).resolve() for href in links]
check(len(targets)==4 and len(set(targets))==4, "duplicate or missing Markdown attachment URL")
assets=project/"物料 栏/贴图和文档"
check(all(f.is_file() and assets.resolve() in f.parents for f in targets), "link does not resolve inside project attachment folder")
found={f.name:f.read_bytes() for f in targets}
check(found["会议 记录(2026).txt"].decode()=="原版文档" and found["会议 记录(2026)-2.txt"].decode()=="新版文档", "filename collision overwrote an original")
check(found["样本.bin"]==b"\0\1\2\3", "unknown file bytes changed")
image=next(f for f in targets if f.parent.name=="images")
check(image.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"), "screenshot bytes not saved")
check({p.name for p in assets.iterdir()}=={"images","docs","others"}, "unused classifications were created")
prompt=room/"Prompt.md"
draft=prompt.read_text()
check(draft.startswith("仅保存到工作稿\n"), "session lost unsaved version draft")
prompt_links=re.findall(r'\]\((\.\./\.\./[^)\r\n]+)\)', draft)
prompt_files={(prompt.parent / unquote(href)).resolve() for href in prompt_links}
check(prompt_files=={image, next(f for f in targets if f.name=="会议 记录(2026).txt")}, "Prompt did not link the same project originals")
version=room/"Prompt 版本/V000001"
check({p.name for p in version.iterdir()}=={"Prompt.md","version.json"}, "non-Prompt content was versioned")
saved=(version/"Prompt.md").read_bytes()
check(saved.decode()==draft.replace("仅保存到工作稿", "正式保存的 Prompt", 1)+"\n", "version lost the original link text or was overwritten")
check(json.loads((version/"version.json").read_bytes())["sha256"]==sha256(saved).hexdigest(), "version text digest mismatch")
check(not list(root.rglob("*.sqlite*")), "new file vault depends on a legacy database")
expected_preview = {"requirement": (1, 3), "prompt": (1, 1), "V1": (1, 1)}
for name in ("render-before.json", "render-after.json"):
    preview = json.loads((base/name).read_bytes())
    observed = {item["document"]: (item["decodedImages"], item["verifiedFiles"]) for item in preview}
    check(len(preview) == len(expected_preview) and observed == expected_preview,
          f"actual image decode or valid file link failed in body/Prompt/history at {name}: {observed}")
print("PASS: packaged app · 5 launches · portable Markdown and files · actual preview decoding in both editors and Prompt history before and after moving · Prompt-only history")
PY
