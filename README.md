# Intent Studio

**V4.1 候选（0.4.1）· macOS 14+ · Swift 6 / SwiftUI · 本地文件工作台**

V4.1 在实时预览中把图片、文件和链接作为原生对象：单击选中、双击局部源码、空格预览、⌘C 复制原图或文件。图片默认占内容宽度 65%，可在设置或单个引用上调整；图片大小、代码或章节折叠保存在独立展示侧车，不修改标准 Markdown。代码块、表格和标题也有原生悬浮操作。当前仍是候选分支；见 [V4.1 操作与验收](Docs/V4.1-verification.md)。


在原始材料区可多选并直接拖进需求正文或 Prompt；同项目只写相对引用，不复制文件。还可从附件反查原件。见 [原始材料的交互与验收](Docs/V4.1-material-links.md)。

统一工作台候选使用 Mac 原生侧栏与工具栏；在「显示 → 外观」或设置切换亮色、暗色、跟随系统。材料区可按名称和类别筛选、查看同项目各工作稿及历史引用；跨项目粘贴仅在确认后复制经过验证的原件。见 [Liquid Glass 与统一工作台验收](Docs/V4.1-liquid-glass-workspace.md)。

选择一个资源库文件夹。每个项目都是真实目录，正文和提示词是 Markdown，复制的材料是可用 Finder 找到的原文件。只有 Prompt 可以显式保存独立版本，普通编辑不会生成历史。应用不运行模型、不上传素材，也不依赖数据库。

## 开始使用

打开 **dist/Intent Studio.app**，或从 [GitHub Actions](https://github.com/sky0458/intent-studio/actions) 成功运行的 `IntentStudio-macOS` 下载包。解开 artifact，再解开其中的应用 ZIP。CI 默认 Apple Silicon，由临时签名打包，未做 Developer ID 签名、公证。若系统拦截下载的应用，建议核对源码并在本机打包，不要全局关闭安全检查。

本机用 Swift 6 / Xcode 16+ 打包，无额外包依赖：

~~~sh
swift test -j 2
./Scripts/package.sh
open 'dist/Intent Studio.app'
~~~

## 使用

1. 点 **选择资源库**，选一个本地目录。左侧的新建项目会在里面创建实际文件夹。项目旁的 **＋** 会在项目下出现一行名称输入，**Enter** 建档，**Esc** 取消，不弹新建需求对话框。可在左侧按名称查找项目或需求。
2. 选需求，**需求正文和 Prompt 同时可编辑**。顶部可选左右或上下；拖动分隔条来分配空间，应用分别记住两个方向的比例。打开或收起正文的原始材料栏，不会把另一个编辑器替换掉。
3. 在 **需求正文** 或 **Prompt** 直接 **⌘V** 粘贴 Finder 文件或剪贴板图片，链接插入当前编辑器光标处。也可在 **原始材料** 区粘贴，那里一律插正文最近的光标处（未定位则追加）。普通文本保留系统编辑行为。原件保存在项目附件目录，分类按需显示；如把目录设为 `资料/附件`，只影响以后粘贴，旧附件和链接仍可用。
4. 默认是 **实时预览**。光标离开时，就地显示标题、列表、代码、表格和图片；进入内容时恢复 Markdown 标记。两个编辑器可独立切换源码或只读阅读。图片在引用处显示，双击可放大、缩放、复制和定位；普通附件以链接展示，可编辑或明确选择打开原件。外链图片不联网、HTML 不执行。
5. **复制 Prompt 原文** 不需要先保存或切换源码。**⌘S** 只写两个工作稿，点 **保存版本** 才建立版本。时钟按钮打开只读历史，支持复制原文和确认恢复；历史保存的是 Markdown 和相对链接，引用当前项目原件，不复制附件。
6. 用 Finder 或 Zed 可直接打开 Markdown。切换需求或资源库前会保存；检测到外部编辑不会用旧内容覆盖，可复制工作稿后再重新载入。撤销附件链接不会删除原件。

## 磁盘结构

~~~text
你的资源库/
└── 项目 A/
    ├── .intent-studio.json       # 项目配置：附件相对路径
    ├── 需求/
    │   └── 中文需求/
    │       ├── 需求.md          # 正文和附件链接，始终是当前状态
    │       ├── Prompt.md        # 工作稿
    │       └── Prompt 版本/
    │           └── V000001/
    │               ├── Prompt.md
    │               └── version.json
    └── 资料/附件/                 # 按项目配置；第一次使用才创建
        ├── images/
        ├── docs/
        ├── spreadsheets/
        ├── slides/
        ├── audio/
        ├── video/
        ├── archives/
        └── others/
~~~

只在粘贴命中某分类时建立对应子目录。常见类型用可识别的文件头优先判断，再按扩展名/系统类型分类；无法判断的文件归 `others`。同目录、同名且内容一致时复用；同名但内容不同则追加 `-2` 等后缀。取消或单次粘贴失败不会留下不完整附件。本地内容通过目录边界验证与原子保存；资源库脱离原路径后可重新选择它，项目整体复制、搬家或备份时相对链接仍可用。应用只把带自己项目配置的目录视为项目，不接管资源库中已有的其他文件夹。

v0.3 是文件式新实现，**无旧数据库、旧方式或迁移入口**。不会读取、改动或删除你已有的其他内容。

## 验收与源码

~~~sh
swift test -j 2
./Scripts/package.sh
./Scripts/smoke.sh
~~~

原生编辑器基于固定版本的 SwiftMarkdownEngine / TextKit 2。来源、Apache 2.0 许可证和修改记录见 [vendored engine](Vendor/MarkdownEngine/UPSTREAM.md)。没有 WebView、联网资源或远程 SwiftPM 包。

`smoke.sh` 使用实际打包程序创建、重新打开并搬动示例库，检查原文、相对链接、图片与 Prompt 版本。测试还覆盖 AppKit 的剪贴板、真实 PNG/JPEG 像素和用户编辑路径。未经实际输入法、目标系统、长稳和覆盖安装证据，不把 CI 当成发布验收；见 [V4 发版门禁](Docs/V4-verification.md)。

想在图形界面单独试用合成数据，不动你的默认库：

~~~sh
scratch="$(mktemp -d)"
app='dist/Intent Studio.app/Contents/MacOS/IntentStudio'
"$app" --vault-example "$scratch/演示库"
open -n 'dist/Intent Studio.app' --args --vault "$scratch/演示库"
~~~
