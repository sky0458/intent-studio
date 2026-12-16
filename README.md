# Intent Studio

一个以需求为中心的 macOS 原生工作台。想法还在变化时写工作稿；在收到新材料、改变方案或交接前保存一版。几个月后点开 V1，看到的仍是当时的 Prompt、思考和原件。

**v0.1.0 · macOS 14+ · Swift 6 / SwiftUI · 无第三方运行依赖**

## 开始使用

如果已有打包产物，打开 **dist/Intent Studio.app**。从 GitHub Actions 下载时，在成功的 **Intent Studio · macOS** 运行中取 **IntentStudio-macOS**，解开 artifact 后再解开其中的应用 ZIP。CI 默认面向 Apple Silicon；使用的是本地临时签名，未做 Developer ID 签名或公证。若系统拦截下载的应用，建议核对源码并在本机打包，不要全局关闭安全检查。

从源码启动需要含 Swift 6 的 Xcode（16 或更高），无需安装任何 Swift 外部包：

~~~sh
swift test -j 2
./Scripts/package.sh
open 'dist/Intent Studio.app'
~~~

也可用 Xcode 打开 Package.swift，选择 IntentStudio 运行。

## 一条完整的使用路径

1. 左侧 **新建需求**（⌘N），选择项目或直接创建新项目。用上方编辑器写 Markdown 草稿，下方写自己的 Prompt。更换需求、退出或编辑停顿约 320 ms 时保存工作稿；不会因此产生历史版本。
2. 在 **材料库** 添加一段原文，或用 ⌘I / 拖入文件保存实际副本。选择具体版本后按 **引用此版到工作稿**。可用相同方法跨项目复用。材料库与工作稿相互独立，导入不等于引用。
3. 在右侧添加讨论摘录、决策、原因。摘录可保留但不选入上下文；决策分待定、采纳和否决。**复制上下文文本**只复制被选中的讨论、决策、原文草稿、Prompt 和可提取的材料文本，不会上传任何内容。图片和附件仍需另附。
4. 按 **⌘S**，填写修改原因、署名，得到 V1。继续在同一工作稿写下一版，不会改写 V1。
5. 在材料库点 **新增版本** 更新一份已有材料。原工作稿仍引用旧版，需手动改用新版。补充新材料、更新 Prompt 和草稿，再保存 V2。
6. 在 **版本历史** 选 V2，切换为 **对比 V1 → V2**，查看字段、逐行文本、讨论、决策和引用版本变化。选择 V1 可查看旧原件、导出此版、标记正式基线，或 **从此版继续**。继续前如果当前工作稿有改动，会先原子地留存一版。后续新版本的父版本是所选旧版，正式基线不会随之移动。
7. 用 **⌘F** 搜索需求标题、工作稿、历史、决策和材料，点击结果定位对应版本。清空搜索回到项目树。可右键重命名项目或需求，旧快照标题不会改变。

### 试用一个独立的示例工作空间

下面三条命令仅在临时新目录中生成示例，不会改写个人工作空间。第二条会输出 V1 的 UUID。关闭示例后正常打开应用即可回到默认空间。

~~~sh
base="$(mktemp -d)"
'dist/Intent Studio.app/Contents/MacOS/IntentStudio' --create-example "$base/books"
open -n 'dist/Intent Studio.app' --args --workspace "$base/books"
~~~

## 本地存储与导出

- 默认目录：~/Library/Application Support/IntentStudio/。SQLite 管理项目、工作稿、不可变快照及全文索引。原件以 SHA-256 命名保存在 blobs/；相同内容只存一份。原路径变化不影响保存的文件。Quick Look 使用校验后的临时副本。工作空间不附带数据库加密，安全性依赖本机账户权限和磁盘保护。
- **导出此版**仅导出这一版及其引用的原件，不附带后来的工作稿、其他版本或无关材料。左下角导出图标则包含整个工作空间，含未引用的材料。导出前会提示范围。JSON 保留完整记录，含未选中的私人摘录，分享前请检查；Markdown 只展示已选摘录。
- 导出结果含 manifest.json（intent-studio/1，ISO 8601 时间）、按需求 ID 分类的 Working.md / Vn.md，以及 attachments/版本ID/原文件名。manifest 的 materialVersionIDs 对应 attachments[].version.id；path 和 sha256 可用于离线核验。先写入独立目录，校验每份原件后再发布，不覆盖已有目录。
- 也能指定工作空间做无界面导出。目录参数必须显式提供，不会自动访问默认空间：

~~~sh
app='dist/Intent Studio.app/Contents/MacOS/IntentStudio'
"$app" --workspace "$base/books" --export-all "$base/archive"
# 单版导出时将 REVISION_UUID 替换成示例命令输出的 UUID
"$app" --workspace "$base/books" --export-version REVISION_UUID "$base/only-v1"
~~~

开放导出不是应用内还原包。要迁移整个工作空间，请先彻底退出应用，完整备份数据库、日志文件和 blobs/ 所在的工作空间目录。v0.1 不提供删除原件或历史的命令。

## 验收与边界

~~~sh
swift test -j 2
./Scripts/package.sh
./Scripts/smoke.sh
~~~

测试覆盖真实 SQLite 和磁盘原件、并发旧工作稿保护、跨项目复用、历史分支、精确引用、全文搜索、校验失败、局部导出、SwiftUI 根视图布局、切换与重开。smoke.sh 使用已打包的可执行文件，启动三个独立进程，生成示例、导出 V1、再导出全部内容，并交叉核验文件、上下文、基线和父子关系。此脚本需要 Python 3；应用不需要。Actions 还会在解压后检查临时签名与 ZIP 校验和，再运行同一流程。

v0.1 的范围是个人本地工作台。使用 SQLite FTS5 trigram，1–2 字走子串查找，默认最多返回 80 条结果。直接录入的文本会完整索引；文本文件提取开头约 2 MiB；可读取的 PDF（≤32 MiB）最多提取前 150 页，达到约 2 MiB 时停止。图片、扫描件和其他二进制附件保留原件并可按元数据查找，预览依赖系统 Quick Look，不承诺 Office 正文索引。Markdown 预览支持基本标题、行内样式和代码块；超长内容与版本历史按原文显示。没有联网模型、聊天代理、OCR、语义推理、云同步或自动派工。
