import AppKit
import MarkdownEngine
import StudioCore
import SwiftUI

/// Actual AppKit/SwiftUI workbench and private pasteboards, never a live desktop.
@MainActor enum NativeThemeDiagnostics {
    struct Report: Codable {
        var method = "Offscreen workbench, effective AppKit appearance and native TextKit state. No physical input, screenshots or display-latency claims."
        var loadsSelectedDemand = false
        var stableTextKit = false
        var unchangedCaret = false
        var sameImageInstance = false
        var stableScroll = false
        var tablePaletteChanged = false
        var objectSelection = false
        var unchangedMarkdown = false
        var stableHistory = false
        var stableUndo = false
        var markedTextProtected = false
        var adaptiveWindows = false
        var fallbackPolicy = false
        var nativeFloatingSurface = false
        var mixedClipboard = false
        var crossProjectChoice = false
        var crossProjectReuse = false
        var effectiveChangeMS: [Double] = []
    }

    @discardableResult
    static func run(in root: URL) async throws -> Report {
        guard !FileManager.default.fileExists(atPath: root.path) else { throw VaultError.collision(root.lastPathComponent) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let library = root.appending(path: "合成主题库", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: false)
        let vault = try VaultStore(root: library)
        let first = try vault.createProject("产品")
        let target = try vault.createDemand("主题与输入", in: first.name)
        let other = try vault.createProject("组外")
        let receiver = try vault.createDemand("确认后复用", in: other.name)

        guard let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAABYAAAASCAIAAADQR7l6AAAAGklEQVR4nGPYYhJJIWIYNWLUiFEjRo2gnxEAb8zwnM4b6C0AAAAASUVORK5CYII=")
        else { throw VaultError.missing }
        let photo = root.appending(path: "截图 空格(原件).png")
        try png.write(to: photo)
        let bodyImport = try vault.paste([.file(photo)], at: .init(location: 0, length: 0), into: target,
                                        expecting: vault.read(.requirement, of: target))
        guard let original = bodyImport.assets.first else { throw VaultError.missing }
        let bodyText = "# 原位阅读\n\n正文保持正常。\n\n\(original.markdown)\n\n" +
            (1...66).map { "第 \($0) 段，拖拽和主题不能重建编辑器。带 Emoji 👩🏽‍💻。\n\n" }.joined()
        let promptText = "保持光标 姓名与字符。\n\n~~~swift\n// 原样保留\nlet value = \"你好\"\n~~~\n\n| 样本 | 颜色 |\n| --- | --- |\n| Value | Aligned |\n"
        _ = try vault.save(bodyText, to: .requirement, of: target, expecting: bodyImport.body)
        let promptSeed = try vault.save(promptText, to: .prompt, of: target, expecting: vault.read(.prompt, of: target))
        let version = try vault.savePromptVersion(of: target, expecting: promptSeed)
        let link = StandardMarkdownInspection.links(in: bodyText)[0]
        let model = VaultSession(root: library, preferences: false)
        try model.select(target)
        let theme = ThemeManager(defaults: nil, controlsApplication: false)
        theme.select(.light)

        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 1180, height: 850)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: VaultWindow(session: model, theme: theme))
        window.contentView = host
        host.frame = frame
        let prefs = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        prefs.isReleasedWhenClosed = false
        defer { prefs.close() }
        let settings = NSHostingView(rootView: IntentStudioPreferences(theme: theme))
        prefs.contentView = settings
        settings.frame = frame

        func require(_ condition: @autoclosure () -> Bool, _ label: String) throws {
            if !condition() { throw VaultError.damaged(label) }
        }
        func wait(_ condition: () -> Bool, _ label: String) async throws {
            for _ in 0..<130 {
                host.layoutSubtreeIfNeeded()
                settings.layoutSubtreeIfNeeded()
                if condition() { return }
                try await Task.sleep(for: .milliseconds(12))
            }
            try require(condition(), label)
        }
        func locate(_ label: String, in view: NSView) -> NSTextView? {
            if let textView = view as? NSTextView, textView.accessibilityIdentifier() == "vault-editor-" + label,
               MarkdownEditorAccess.acceptsReferences(in: textView) { return textView }
            return view.subviews.lazy.compactMap { locate(label, in: $0) }.first
        }
        func editor(_ label: String) -> NSTextView? { locate(label, in: host) }
        func clickObject(in text: NSTextView) throws {
            guard let box = MarkdownEditorAccess.interactiveBounds(of: link, in: text) else { throw VaultError.missing }
            let point = text.convert(NSPoint(x: box.midX, y: box.midY), to: nil)
            guard let event = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            else { throw VaultError.missing }
            if let move = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                timestamp: event.timestamp, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 0, pressure: 0) { text.mouseMoved(with: move) }
            text.mouseDown(with: event)
            if let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
                timestamp: event.timestamp, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 0) { text.mouseUp(with: up) }
        }
        func dark(_ view: NSView) -> Bool {
            view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }

        try await wait({ editor("需求正文")?.string == bodyText && editor("Prompt")?.string == promptText }, "工作台原生两栏未安装")
        guard let body = editor("需求正文"), let prompt = editor("Prompt") else { throw VaultError.missing }
        var report = Report()
        report.loadsSelectedDemand = true
        try await wait({ MarkdownEditorAccess.visibleImage(in: body, at: link.range.location) != nil }, "预热图片没有进入裁剪区")
        try require(window.makeFirstResponder(prompt), "Prompt 无法取得焦点")
        try require(MarkdownEditorAccess.replaceObjectSource(in: prompt, range: .init(location: 0, length: 0),
            expected: "", replacement: "测试撤销 ", action: "诊断编辑"), "不能登记原生撤销")
        let changed = prompt.string
        let selected = (changed as NSString).range(of: "姓名")
        prompt.setSelectedRange(selected)
        try require(window.makeFirstResponder(body), "正文无法取得焦点")
        try await Task.sleep(for: .milliseconds(35))
        try clickObject(in: body)
        try require(MarkdownEditorAccess.interactiveSelection(in: body) == [link], "主题切换前对象未选中")
        let tableIndex = (changed as NSString).range(of: "| 样本").location
        do {
            try await wait({ tableIndex != NSNotFound &&
                MarkdownEditorAccess.renderedTablePalette(in: prompt, at: tableIndex) == prompt.effectiveAppearance.name.rawValue &&
                MarkdownEditorAccess.visibleImage(in: body, at: link.range.location) != nil &&
                MarkdownEditorAccess.localImageIntersectsViewport(in: body, source: link.range) },
                "亮色表格或图片尚未预热")
        } catch {
            throw VaultError.damaged("预热：table=\(String(describing: MarkdownEditorAccess.renderedTablePalette(in: prompt, at: tableIndex))) appearance=\(prompt.effectiveAppearance.name.rawValue) bodyClip=\(String(describing: body.enclosingScrollView?.contentView.bounds)) visible=\(MarkdownEditorAccess.localImageIntersectsViewport(in: body, source: link.range))")
        }
        guard let warm = MarkdownEditorAccess.visibleImage(in: body, at: link.range.location) else { throw VaultError.missing }
        var palettes = Set<String>()
        try require(MarkdownEditorAccess.firstVisibleSourceOffset(in: body) == 0, "内边距里的顶端锚点被误读为文末")
        MarkdownEditorAccess.refreshObject(link, in: body)
        try require(MarkdownEditorAccess.firstVisibleSourceOffset(in: body) == 0 &&
                    MarkdownEditorAccess.localImageIntersectsViewport(in: body, source: link.range),
                    "无关元数据重绘使热图离开可见区")
        let cachedRange = body.enclosingScrollView?.contentView.bounds.origin
        func geometry() -> String {
            let current = MarkdownEditorAccess.visibleImage(in: body, at: link.range.location)
            return "clip=\(body.enclosingScrollView?.contentView.bounds.debugDescription ?? "-") width=\(body.textContainer?.size.width ?? 0) source=\(String(describing: MarkdownEditorAccess.visibleSourceRange(in: body))) image=\(current == nil ? "nil" : (current === warm ? "warm" : "new"))"
        }
        var geometrySamples = [geometry()]
        let bodyLayout = body.textLayoutManager
        let promptLayout = prompt.textLayoutManager
        let bodyUndo = body.undoManager
        let promptUndo = prompt.undoManager
        for i in 0..<12 {
            let toDark = i.isMultiple(of: 2)
            let start = DispatchTime.now().uptimeNanoseconds
            theme.select(toDark ? .dark : .light)
            try await wait({ dark(body) == toDark && dark(prompt) == toDark &&
                dark(settings) == toDark && prefs.appearance?.name == (toDark ? .darkAqua : .aqua) },
                "窗口与编辑器的 AppKit 外观未同步 请求=\(toDark) 窗口=\(String(describing: window.appearance?.name))")
            report.effectiveChangeMS.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            try await wait({ MarkdownEditorAccess.renderedTablePalette(in: prompt, at: tableIndex) == prompt.effectiveAppearance.name.rawValue },
                           "可见表格仍是上一主题")
            if let palette = MarkdownEditorAccess.renderedTablePalette(in: prompt, at: tableIndex) { palettes.insert(palette) }
            geometrySamples.append(geometry())
        }
        report.tablePaletteChanged = palettes.count == 2
        try require(report.tablePaletteChanged, "没有在原地生成两套可见表格颜色")

        report.stableTextKit = editor("需求正文") === body && editor("Prompt") === prompt &&
            body.textLayoutManager === bodyLayout && prompt.textLayoutManager === promptLayout
        report.unchangedCaret = prompt.selectedRange() == selected
        report.sameImageInstance = MarkdownEditorAccess.visibleImage(in: body, at: link.range.location) === warm
        report.stableScroll = body.enclosingScrollView?.contentView.bounds.origin == cachedRange
        report.objectSelection = MarkdownEditorAccess.interactiveSelection(in: body) == [link]
        report.unchangedMarkdown = body.string.utf8.elementsEqual(bodyText.utf8) && prompt.string.utf8.elementsEqual(changed.utf8)
        report.stableHistory = try vault.readPromptVersion(version, of: target).value.utf8.elementsEqual(promptText.utf8) &&
            vault.promptVersions(of: target) == [version]
        report.stableUndo = body.undoManager === bodyUndo && prompt.undoManager === promptUndo && promptUndo?.canUndo == true
        try require(report.stableTextKit && report.unchangedCaret && report.sameImageInstance && report.stableScroll &&
                    report.objectSelection && report.unchangedMarkdown && report.stableHistory && report.stableUndo,
                    "主题切换状态：identity=\(report.stableTextKit) caret=\(report.unchangedCaret) warmImage=\(report.sameImageInstance) scroll=\(report.stableScroll) object=\(report.objectSelection) source=\(report.unchangedMarkdown) history=\(report.stableHistory) undo=\(report.stableUndo) geo=\(geometrySamples)")

        // No system settings changed: accessibility is injected into the app-owned theme only.
        theme.updateDisplay(.init(highContrast: true, reduceTransparency: true, reduceMotion: true, differentiateWithoutColor: true))
        let requested = StudioAppearance.light.appKit(highContrast: true)?.name
        try await wait({ window.appearance?.name == requested && prefs.appearance?.name == requested &&
            theme.mode.requestedAppKitName(highContrast: theme.display.highContrast) == .accessibilityHighContrastAqua },
            "手动亮色没有通过同一的高对比策略")
        theme.updateDisplay(.init())
        theme.select(.system)
        try await wait({ window.appearance == nil && prefs.appearance == nil }, "随系统没有撤销两个窗口的手动外观")
        report.adaptiveWindows = true
        report.fallbackPolicy = StudioSurfaceTreatment.floating(supportsGlass: true, reduceTransparency: false, highContrast: false) == .systemGlass &&
            StudioSurfaceTreatment.floating(supportsGlass: false, reduceTransparency: false, highContrast: false) == .material &&
            StudioSurfaceTreatment.floating(supportsGlass: true, reduceTransparency: true, highContrast: false) == .solid
        try clickObject(in: body)
        report.nativeFloatingSurface = MarkdownEditorAccess.interactiveToolbarCount(in: body) == 1 &&
            MarkdownEditorAccess.nativeToolbarTreatment(in: body) != nil
        try require(report.fallbackPolicy && report.nativeFloatingSurface, "材料级别选择或单实例浮条错误")

        try require(window.makeFirstResponder(prompt), "撤销目标无法重获焦点")
        promptUndo?.undo()
        try require(prompt.string.utf8.elementsEqual(promptText.utf8), "换主题后原生撤销不恢复原值")
        prompt.setSelectedRange(NSRange(location: 0, length: 0))
        prompt.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0),
                             replacementRange: NSRange(location: 0, length: 0))
        let marked = prompt.markedRange()
        let candidates = prompt.string
        try require(prompt.hasMarkedText(), "建立合成 IME 状态失败")
        theme.select(.dark)
        try await wait({ dark(prompt) }, "组字期间没有更新窗口外观")
        report.markedTextProtected = prompt.hasMarkedText() && prompt.markedRange() == marked &&
            prompt.string.utf8.elementsEqual(candidates.utf8)
        try require(report.markedTextProtected, "主题设置打断了 TextKit 组字")
        prompt.unmarkText()

        let board = NSPasteboard(name: .init("IntentStudio.Theme.\(UUID())"))
        defer { board.clearContents() }
        let mixed = NSRange(location: 0, length: NSMaxRange(link.range))
        body.setSelectedRange(mixed)
        report.mixedClipboard = MarkdownEditorAccess.copyStandardSelection(in: body, to: board) &&
            board.string(forType: .string) == (bodyText as NSString).substring(with: mixed) &&
            board.data(forType: .rtf)?.isEmpty == false
        try require(report.mixedClipboard, "混合 Markdown 的原文或原生富文本没有写到私有剪贴板")

        await model.copyMaterials([original], mode: .contents, selection: model.selectionID, to: board)
        try model.select(receiver)
        try await wait({ editor("Prompt")?.string == "" && model.materialsInSelectedGroup.isEmpty }, "目标项目未显示")
        guard let destination = editor("Prompt") else { throw VaultError.missing }
        try require(window.makeFirstResponder(destination), "目标项目不能粘贴")
        try require(MarkdownEditorAccess.routeAttachmentPaste(board, to: destination), "合法粘贴没有到达项目安全门")
        let isEmptyBefore = try vault.attachments(in: other.name).isEmpty
        try require(model.pendingMaterialTransfer != nil && isEmptyBefore && destination.string.isEmpty,
                    "没有确认就写入了另一个项目")
        model.pendingMaterialTransfer = nil
        try require(MarkdownEditorAccess.routeAttachmentPaste(board, to: destination), "确认取消后不能原样重试")
        guard let confirmation = model.pendingMaterialTransfer else { throw VaultError.missing }
        model.confirmMaterialTransfer(confirmation)
        try await wait({ model.progress == nil && model.assets.count == 1 }, "确认后导入没有完成")
        let imports = try vault.attachments(in: other.name)
        try require(imports.count == 1 && StandardMarkdownInspection.links(in: model.buffer(.prompt).text).count == 1,
                    "确认后没有落一个本地文件和一条相对引用")
        report.crossProjectChoice = try vault.readAttachment(original.materialReference, demand: target, limit: 65_536) == png &&
            vault.readAttachment(imports[0].materialReference, demand: receiver, limit: 65_536) == png
        try require(report.crossProjectChoice, "跨项目原件字节不匹配")

        try await wait({ editor("Prompt")?.string == model.buffer(.prompt).text }, "导入后没有更新 Prompt")
        guard let again = editor("Prompt") else { throw VaultError.missing }
        try require(MarkdownEditorAccess.routeAttachmentPaste(board, to: again), "重复跨项目粘贴丢失安全门")
        guard let repeated = model.pendingMaterialTransfer else { throw VaultError.missing }
        model.confirmMaterialTransfer(repeated)
        try await wait({ model.progress == nil }, "重复导入没有结束")
        report.crossProjectReuse = try vault.attachments(in: other.name) == imports &&
            StandardMarkdownInspection.links(in: vault.read(.prompt, of: receiver).value).count == 1 &&
            vault.promptVersions(of: receiver).isEmpty
        try require(report.crossProjectReuse, "重复导入增加了文件、引用或历史")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: root.appending(path: "glass-workspace-native.json"), options: .atomic)
        return report
    }
}
