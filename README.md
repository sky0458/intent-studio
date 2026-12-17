# Intent Studio

**Intent Stream V5.0 候选（0.5.0，Build 13）· macOS 14+ · Swift / SwiftUI / AppKit**

一条时间轴同时处理多个项目。需求按最后有效修改时间倒序，点卡片就能在原位写 Prompt，不必先进入项目。所有源文件留在所选资源库，不需要模型、联网服务或数据库。

1. **⌘N 新建需求**：在时间轴顶部输入名称，选已有项目或当场新建项目。项目标签和搜索只筛选视图。
2. **点卡片内编辑**：默认是 Prompt，也可切到同卡片的需求正文。支持实时 Markdown、源码和只读阅读。换卡先保存草稿；「显示 → 外观」有亮色、暗色和跟随系统。
3. **资料属于需求**：点「资料」，默认最近五份。可粘贴、拖入文件和图片、添加文本、预览或复用项目里已有原件。入池不修改工作稿；拖进编辑器或点「插入到 Prompt」，只增加相对引用。
4. **工作稿和版本分开**：⌘S 保存工作稿，⌘⇧S 显式保存版本。历史默认最近五个，可分页、复制、与工作稿或另一个已加载版本比较，也可确认后从旧版继续。保存版本记录当时的资料清单，不复制原件、不改历史。阅读、复制和展开历史不改变需求排序。
5. **找旧需求**：每批五个，可向更早日期滚动，也可搜索项目、需求名、工作稿或材料名。内容搜索限量，不读原件正文。Finder 外部编辑不会被旧工作稿覆盖；有冲突时可先复制待保存内容再重新载入。

## 本机安装候选

安装包只在目标 Mac 构建与签验；GitHub Actions 仅验证，不打包或上传。使用包含 macOS 26 SDK 的 Xcode 26 或更新工具链构建，产物部署下限为 macOS 14。构建脚本使用本机 ad-hoc 签名，不是 Developer ID 签名或公证包。

~~~sh
swift test -j 2
INTENT_DIST_DIR="$PWD/dist/stream-build-13" ./Scripts/package.sh
codesign --verify --deep --strict "dist/stream-build-13/Intent Studio.app"
~~~

手动测试可指定独立合成库，不切换默认库或覆盖现有 App：

~~~sh
scratch="$(mktemp -d)"
app="$PWD/dist/stream-build-13/Intent Studio.app"
"$app/Contents/MacOS/IntentStudio" --vault-example "$scratch/演示库"
open -n "$app" --args --vault "$scratch/演示库"
~~~

## 本地文件

~~~text
资源库/项目/
├── .intent-studio.json             # 项目配置和附件相对目录
├── 需求/独立需求/
│   ├── .intent-id                  # 新需求稳定身份，旧需求无需迁移
│   ├── .intent-materials.json      # 可选的资料池成员清单
│   ├── 需求.md
│   ├── Prompt.md
│   └── Prompt 版本/V000001/
│       ├── Prompt.md
│       └── version.json            # 原文校验和，新版可含资料清单
└── 附件/                          # 按需分类，同名不覆盖
~~~

文件系统是真相；项目搬家时相对链接仍可用。旧版本缺少资料清单时如实展示，仍可原样读取、比较或复制，不强制迁移。

## 验收和源码

~~~sh
app="$PWD/dist/stream-build-13/Intent Studio.app/Contents/MacOS/IntentStudio"
./Scripts/smoke.sh "$app"
"$app" --intent-stream-native-diagnostics "$(mktemp -d)/stream"
~~~

- [V5 设计、边界与验收](Docs/V5-intent-stream.md)
- [V4.1 富 Markdown](Docs/V4.1-verification.md)、[材料](Docs/V4.1-material-links.md)与[原生外观](Docs/V4.1-liquid-glass-workspace.md)
- [V4 实机门禁](Docs/V4-verification.md)
- [SwiftMarkdownEngine 的固定版本、修改及许可证](Vendor/MarkdownEngine/UPSTREAM.md)

离屏 AppKit、合成剪贴板和 CI 不代替真实输入法、物理拖拽、系统视觉和长时间稳定性验收。
