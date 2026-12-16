# Intent Studio

**v0.3.0 · macOS 14+ · Swift 6 / SwiftUI · 本地文件工作台**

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
2. 选需求，默认写 **需求正文**。从 Finder 复制几个普通文件，或复制截图后直接 **⌘V**；也可拖入文件或点导入。应用把原件复制到项目附件目录，并在光标处添加相对 Markdown 链接。普通文本仍由原生编辑器粘贴。
3. 项目右键或 **项目附件** 面板中可设置附件目录，填项目内相对路径，如 `资料/附件`。不能用绝对路径、上级路径、隐藏目录或符号链接。设置只影响未来粘贴，旧文件和旧链接不动。
4. **Prompt** 独立编辑，切换 `Prompt` 标签才出现 **保存版本**（⌘S）及版本区。正文、附件与提示词工作稿自动落盘；只有显式保存才产生 Prompt 历史。可查看旧版并在确认后把它用作新工作稿，不会改变那份快照。
5. 用 Finder 或 Zed 直接打开 Markdown 也可以。切换需求或资源库前会保存；若磁盘文本已被别处改动，不会用旧编辑覆盖。可先复制自己的编辑，再重新载入。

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

## 验收

~~~sh
swift test -j 2
./Scripts/package.sh
./Scripts/smoke.sh
~~~

`smoke.sh` 以实际打包程序创建一个全新示例目录、检查、移动并重新打开，校验真实文件、相对链接（中文、空格、重名）、Prompt 独立版本及重复粘贴。测试还覆盖剪贴板普通文本优先、原生 Enter/Esc 回调、分类、切换保存、外部编辑冲突、失效路径、符号链接与批量回滚。验收脚本需要 Python 3，应用不需要。

想在图形界面单独试用合成数据，不动你的默认库：

~~~sh
scratch="$(mktemp -d)"
app='dist/Intent Studio.app/Contents/MacOS/IntentStudio'
"$app" --vault-example "$scratch/演示库"
open -n 'dist/Intent Studio.app' --args --vault "$scratch/演示库"
~~~
