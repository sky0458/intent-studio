# Intent Studio

**Intent Studio V5.2 · 多项目工作台候选（0.5.3，Build 16）· macOS 14+**

- **拖项目到工作区两端或分隔线的高亮落区**，各自按时间倒序向上找历史；最新在底部，首批五条。相邻两屏共用一个插入位置。标题可拖动排屏，分隔线拖动宽度或双击均分，关闭分屏不删除项目；窄窗打开第二屏时会自动露出新分屏。点工具栏侧栏图标彻底隐藏或恢复项目导航；⌘⌥0 也可切换，⌘⇧P 查找项目。
- **双击分屏下方的留白、按 ⌘N，或点底部快速记录**。无需填写标题。正文、Prompt 或仅粘贴一份文件都可成稿；内容为空不创建文件。首次落盘不更换编辑器，不重置布局、焦点或撤销。已有需求可右键补标题，原文件夹和 Markdown 保持不变。若在「全部项目」视图，入口明确显示写入哪个项目。
- **一个「展示」菜单设置上下、左右、标签与两栏共用的 Markdown 模式**。正文与 Prompt 用框线内嵌短标签标识，可拖动区块分隔线或临时最大化；工作稿的三个展示状态和布局均来自所在分屏。非焦点节点默认只显示时间、内容及已设置的标题；版本、资料、复制和收起集中在「更多」。点击节点外会先保存工作稿再收起编辑；两栏互切、打开资料窗不收起，组字未完成或保存冲突时保留编辑器与文字。
- **⌘⇧L 独立资料库**。全局 / 当前项目 / 当前需求，默认五份；可搜索、继续翻页、导入文件/截图/文本（链接只存文字）或拖入需求的两个编辑区。默认仅在本应用内浮动，可关置顶或手动改为系统级置顶。
- **⌘S 保存工作稿、⌘⇧S 保存 Prompt 版本**。历史分页、对比、复制、确认恢复和材料清单保留；历史永远只读。查看、复制和滚动不改排序。搜索默认先给近期结果，可继续读取完整正文及历史。
- 原文件依然留在资源库。Markdown 保持开放格式，本机工作不接模型或联网后端。支持亮、暗、跟随系统。

## 本机安装候选

安装包只在目标 Mac 构建与签验；GitHub Actions 仅验证，不打包或上传。使用包含 macOS 26 SDK 的 Xcode 26 或更新工具链构建，产物部署下限为 macOS 14。构建脚本使用本机 ad-hoc 签名，不是 Developer ID 签名或公证包。

~~~sh
swift test -j 2
INTENT_DIST_DIR="$PWD/dist/workspace-build-16" ./Scripts/package.sh
codesign --verify --deep --strict "dist/workspace-build-16/Intent Studio.app"
~~~

手动测试可指定独立合成库，不切换默认库或覆盖现有 App：

~~~sh
scratch="$(mktemp -d)"
app="$PWD/dist/workspace-build-16/Intent Studio.app"
"$app/Contents/MacOS/IntentStudio" --vault-example "$scratch/演示库"
open -n "$app" --args --vault "$scratch/演示库"
~~~

## 本地文件

~~~text
资源库/项目/
├── .intent-studio.json             # 项目配置和附件相对目录
├── 需求/独立需求/
│   ├── .intent-id                  # 新需求稳定身份，旧需求无需迁移
│   ├── .intent-title.json          # 可选标题；不向正文自动填标题
│   ├── .intent-materials.json      # 可选的资料池成员清单
│   ├── 需求.md
│   ├── Prompt.md
│   └── Prompt 版本/V000001/
│       ├── Prompt.md
│       └── version.json            # 原文校验和，新版可含资料清单
└── 附件/                          # 按需分类，同名不覆盖
~~~

资源库根目录另外有 `.intent-studio-originals/<SHA-256>/<分类>/<原文件名>`。新资料按内容在同库内只保留一份；各项目和需求用标准相对链接引用。已有项目附件不移动，跨项目使用这种旧原件仍需要校验与确认导入。移动整个资源库可保留共享链接，单独移动一个项目须同时带上共享原件。资料小窗关闭不删除原件；移除正文链接也不会删除原件。

## 验收和源码

~~~sh
app="$PWD/dist/workspace-build-16/Intent Studio.app/Contents/MacOS/IntentStudio"
./Scripts/smoke.sh "$app"
"$app" --intent-stream-native-diagnostics "$(mktemp -d)/stream"
"$app" --parallel-workspace-native-diagnostics "$(mktemp -d)/parallel" --scale
"$app" --workspace-pointer-native-diagnostics "$(mktemp -d)/pointer"
~~~

- [V5.2 统一插槽、留白新建与编辑连续性](Docs/V5.2-workspace-interaction.md)
- [V5.1 多项目工作台与验收](Docs/V5.1-parallel-workspace.md)
- [V5 设计、边界与验收](Docs/V5-intent-stream.md)
- [V4.1 富 Markdown](Docs/V4.1-verification.md)、[材料](Docs/V4.1-material-links.md)与[原生外观](Docs/V4.1-liquid-glass-workspace.md)
- [V4 实机门禁](Docs/V4-verification.md)
- [SwiftMarkdownEngine 的固定版本、修改及许可证](Vendor/MarkdownEngine/UPSTREAM.md)

离屏 AppKit、合成剪贴板和 CI 不代替真实输入法、物理拖拽、系统视觉和长时间稳定性验收。
