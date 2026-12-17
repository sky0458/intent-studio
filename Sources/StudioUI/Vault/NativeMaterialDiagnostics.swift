import AppKit
import MarkdownEngine
import StudioCore
import SwiftUI

/// Compiled into the packaged app for isolated, reproducible native entry-point tests.
/// Windows are never ordered front and the board is private. The prepared AppKit
/// writers and drop destination run against true controls, not posted mouse events.
@MainActor enum NativeMaterialDiagnostics {
    struct Report: Codable {
        var materialWriters = false
        var requirementAtPointer = false
        var promptAtPointer = false
        var atomicUndo = false
        var originalClipboard = false
        var reuseAcrossDemands = false
        var reverseLocate = false
        var noOverwrite = false
        var duplicateSemantics = false
        var readonlyRefused = false
        var historicalRefused = false
        var staleRefused = false
        var crossProjectRefused = false
        var keyboardTarget = false
        var originalsUnchanged = false
        var historyUnchanged = false
        var clipboardMarkdown = false
        var unfinishedFence = false
    }

    static func run(in root: URL) async throws -> Report {
        guard !FileManager.default.fileExists(atPath: root.path) else { throw VaultError.collision(root.lastPathComponent) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let library = root.appending(path: "合成材料库")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: false)
        let store = try VaultStore(root: library)
        let project = try store.createProject("设计项目", attachments: "原始 (材料)/附件 %")
        let source = try store.createDemand("文件来源", in: project.name)
        let target = try store.createDemand("第一需求", in: project.name)
        let second = try store.createDemand("第二需求", in: project.name)
        let foreign = try store.createProject("另一项目", attachments: "原始 (材料)/附件 %")
        let foreignDemand = try store.createDemand("独立需求", in: foreign.name)
        let originalBody = "不要覆盖选区 👩🏽‍💻\n\n拖拽落点行 甲乙丙\n\n远处另一个段落\n"
        let originalPrompt = "首段不要改\n\nPrompt 目标 甲乙丙\n\n另一段文字\n"
        _ = try store.save(originalBody, to: .requirement, of: target, expecting: store.read(.requirement, of: target))
        let seedPrompt = try store.save(originalPrompt, to: .prompt, of: target, expecting: store.read(.prompt, of: target))
        let v1 = try store.savePromptVersion(of: target, expecting: seedPrompt)
        guard let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAABYAAAASCAIAAADQR7l6AAAAGklEQVR4nGPYYhJJIWIYNWLUiFEjRo2gnxEAb8zwnM4b6C0AAAAASUVORK5CYII=") else { throw VaultError.missing }
        let photo = root.appending(path: "原图 (示意) [α] %.png")
        let document = root.appending(path: "说明 (合成) [乙] %.txt")
        let rawText = Data("测试文件原字节 e\u{301} ☂️".utf8)
        try png.write(to: photo)
        try rawText.write(to: document)
        _ = try store.paste([.file(photo), .file(document)], at: .init(location: 0, length: 0), into: source,
                            expecting: store.read(.requirement, of: source))
        let model = VaultSession(root: library, preferences: false)
        try model.select(target)
        model.direction(.stacked)

        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 1180, height: 830)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: VaultWindow(session: model))
        window.contentView = host
        host.frame = frame

        func find<T: NSView>(_ type: T.Type, in root: NSView, _ matches: (T) -> Bool) -> T? {
            if let typed = root as? T, matches(typed) { return typed }
            for child in root.subviews { if let result = find(type, in: child, matches) { return result } }
            return nil
        }
        func editor(_ label: String, root: NSView? = nil) -> NSTextView? {
            find(NSTextView.self, in: root ?? host) { $0.accessibilityIdentifier() == "vault-editor-" + label }
        }
        func table() -> MaterialTableView? { find(MaterialTableView.self, in: host) { _ in true } }
        func require(_ condition: @autoclosure () -> Bool, _ label: String) throws {
            if !condition() { throw VaultError.damaged(label) }
        }
        func wait(_ condition: () -> Bool, _ label: String) async throws {
            for _ in 0..<160 {
                host.layoutSubtreeIfNeeded()
                if condition() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            try require(condition(), label)
        }
        func nativePoint(in view: NSTextView, at offset: Int) throws -> NSPoint {
            view.scrollRangeToVisible(NSRange(location: offset, length: 0))
            guard let manager = view.textLayoutManager, let content = manager.textContentManager,
                  let point = content.location(content.documentRange.location, offsetBy: offset) else { throw VaultError.missing }
            manager.ensureLayout(for: NSTextRange(location: point))
            var box: NSRect?
            manager.enumerateTextSegments(in: NSTextRange(location: point), type: .selection, options: [.rangeNotRequired]) { _, rect, _, _ in
                box = rect
                return false
            }
            if box == nil && view.string.isEmpty { return view.convert(view.textContainerOrigin, to: nil) }
            guard let box else { throw VaultError.damaged("找不到 TextKit 落点") }
            return view.convert(NSPoint(x: view.textContainerOrigin.x + box.minX + 0.25,
                                        y: view.textContainerOrigin.y + box.midY), to: nil)
        }
        func dragBoard(_ rows: [Int], from list: MaterialTableView, to disk: NSPasteboard) throws {
            list.selectRowIndexes(IndexSet(rows), byExtendingSelection: false)
            let items = rows.compactMap { list.dataSource?.tableView?(list, pasteboardWriterForRow: $0) }
            try require(items.count == rows.count, "原生材料行没有产生拖拽数据")
            disk.clearContents()
            try require(disk.writeObjects(items), "私有拖拽板未写入")
        }

        try await wait({ table()?.files.count == 2 && editor("需求正文") != nil && editor("Prompt") != nil }, "工作台中的真实材料列表或两栏未安装")
        guard let list = table(), let body = editor("需求正文"), let prompt = editor("Prompt"),
              let fileRow = list.files.firstIndex(where: { $0.group != .images }),
              let imgRow = list.files.firstIndex(where: { $0.group == .images }) else { throw VaultError.missing }
        let allAssets = list.files
        let board = NSPasteboard(name: .init("IntentStudio.MaterialDrag.\(UUID())"))
        let paste = NSPasteboard(name: .init("IntentStudio.MaterialClipboard.\(UUID())"))
        let plain = NSPasteboard(name: .init("IntentStudio.MaterialMarkdown.\(UUID())"))
        defer { board.clearContents(); paste.clearContents(); plain.clearContents() }
        var report = Report()
        try dragBoard([imgRow, fileRow], from: list, to: board)
        report.materialWriters = list.selectedFiles == allAssets &&
            board.pasteboardItems?.count == 2 && board.availableType(from: [.fileURL, .string]) == nil
        try require(report.materialWriters, "多选或私有拖拽发布不正确")
        let bodyPoint = try nativePoint(in: body, at: (originalBody as NSString).range(of: "落点").location)
        body.setSelectedRange((originalBody as NSString).range(of: "不要覆盖选区"))
        let bodyDrag = AttachmentDragProbe(board, location: bodyPoint, source: list, window: window)
        try require(body.draggingEntered(bodyDrag) == .copy &&
            MarkdownEditorAccess.referenceDropMarkerFrame(in: body)?.height == 2, "没有显示正文块落点线")
        try require(body.prepareForDragOperation(bodyDrag) && body.performDragOperation(bodyDrag), "正文未接收材料拖拽")
        try await wait({ StandardMarkdownInspection(body.string).links.count == 2 }, "正文批量引用没有写进真实编辑器")
        let beforeTail = (body.string as NSString).range(of: "远处另一个段落").location
        let afterAnchor = (body.string as NSString).range(of: "拖拽落点行").location
        let links = StandardMarkdownInspection(body.string).links
        report.requirementAtPointer = links.map(\.href) == allAssets.map(\.markdownHref) &&
            links.allSatisfy { $0.range.location > afterAnchor && $0.range.location < beforeTail } &&
            MarkdownEditorAccess.referenceDropMarkerFrame(in: body) == nil
        report.noOverwrite = body.string.contains("不要覆盖选区 👩🏽‍💻") && prompt.string == originalPrompt
        try require(report.requirementAtPointer && report.noOverwrite, "正文投放使用了旧光标、改变了选区或写错一栏")
        let afterDrop = body.string
        guard let undo = body.undoManager else { throw VaultError.missing }
        try await wait({ undo.groupingLevel == 0 && undo.canUndo }, "批量拖入没有产生一个原生撤销记录")
        undo.undo()
        try require(body.string == originalBody, "一次撤销没有同时撤下两项材料")
        undo.redo()
        report.atomicUndo = body.string == afterDrop
        try require(report.atomicUndo, "重做没有还原整个批次")

        let textOnly = allAssets[fileRow]
        try dragBoard([fileRow], from: list, to: board)
        let promptRange = (originalPrompt as NSString).range(of: "甲乙丙")
        let promptPoint = try nativePoint(in: prompt, at: promptRange.location + 1)
        let promptDrag = AttachmentDragProbe(board, location: promptPoint, source: list, window: window)
        try require(prompt.draggingEntered(promptDrag) == .copy &&
            MarkdownEditorAccess.referenceDropMarkerFrame(in: prompt)?.width == 2, "没有显示 Prompt 行内插入光标")
        try require(prompt.performDragOperation(promptDrag), "Prompt 未接收材料")
        try await wait({ StandardMarkdownInspection(prompt.string).links.count == 1 }, "Prompt 链接没有写进实际落点")
        report.promptAtPointer = prompt.string.contains("甲 " + textOnly.markdown + " 乙丙") && body.string == afterDrop
        try require(report.promptAtPointer, "Prompt 普通文件没有插到文字光标")

        let dedupPoint = NSMaxRange(StandardMarkdownInspection(prompt.string).links[0].range)
        let retained = prompt.string
        _ = model.insertMaterials([textOnly], into: .prompt, selection: model.selectionID,
                                  landing: .init(index: dedupPoint, block: false))
        try await wait({ model.notice == "这里已引用所选材料" }, "同一位置重复没有得到去重提示")
        try require(prompt.string == retained, "同一位置重复加了一份引用")
        _ = model.insertMaterials([textOnly], into: .prompt, selection: model.selectionID,
                                  landing: .init(index: prompt.string.utf16.count, block: false))
        try await wait({ StandardMarkdownInspection(prompt.string).links.count == 2 }, "在远处重复引用被误拦截")
        report.duplicateSemantics = true

        list.selectRowIndexes(IndexSet(integer: imgRow), byExtendingSelection: false)
        let enter = String(UnicodeScalar(13))
        window.makeFirstResponder(body)
        try require(!list.routeShortcut(characters: enter, modifiers: .command, board: paste),
                    "正文焦点下快捷键被材料区截获")
        window.makeFirstResponder(list)
        try require(list.routeShortcut(characters: enter, modifiers: .command, board: paste),
                    "材料列表没有接管 ⌘回车")
        try await wait({ StandardMarkdownInspection(prompt.string).links.contains { $0.image } }, "键盘插入没有沿用已选 Prompt 目标")
        report.keyboardTarget = body.string == afterDrop && model.lastMaterialTarget == .prompt
        try require(report.keyboardTarget, "材料键盘命令写错目标")

        model.direction(.sideBySide)
        model.dockOpen = false
        model.chooseGroup(textOnly.group)
        let image = allAssets[imgRow]
        model.locateOriginalMaterial(image.materialReference, selection: model.selectionID)
        try await wait({ model.materialSelection == [image.id] && model.materialReveal?.assetID == image.id }, "从引用反查没有到达真实材料列表")
        report.reverseLocate = model.dockOpen && model.selectedGroup == nil
        try require(report.reverseLocate, "反查没有打开面板或清除挡住原件的筛选")
        model.direction(.stacked)
        try await wait({ table()?.files.count == 2 }, "材料列表切回分屏时没有恢复")
        guard let restored = table() else { throw VaultError.missing }
        await model.copyMaterials(allAssets, mode: .contents, selection: model.selectionID, to: paste)
        report.originalClipboard = paste.pasteboardItems?.count == 2 &&
            paste.pasteboardItems?.contains { $0.data(forType: .png) == png } == true &&
            paste.pasteboardItems?.allSatisfy { $0.string(forType: .fileURL) != nil } == true
        try require(report.originalClipboard, "复制材料没有保留原图或原文件的原生格式")
        await model.copyMaterials(allAssets, mode: .markdown, selection: model.selectionID, to: plain)
        report.clipboardMarkdown = plain.string(forType: .string) == allAssets.map(\.markdown).joined(separator: "\n") &&
            plain.availableType(from: [.fileURL, .png, AttachmentClipboard.materialCopyType]) == nil
        try require(report.clipboardMarkdown, "显式复制 Markdown 未保存可粘贴的纯相对引用")

        // Test readonly before switching while the source view/token is still valid.
        try dragBoard([fileRow], from: restored, to: board)
        let stationary = body.string
        let readonlyPoint = try nativePoint(in: body, at: 0)
        model.setEditorMode(.reading, for: .requirement)
        try await wait({ !body.isEditable }, "阅读模式没有正确锁住正文")
        let readonlyDrag = AttachmentDragProbe(board, location: readonlyPoint, source: restored, window: window)
        model.startMaterialPaste([.file(photo)], selection: model.selectionID)
        report.readonlyRefused = body.draggingEntered(readonlyDrag).isEmpty && !body.performDragOperation(readonlyDrag) &&
            !model.insertMaterials([image], into: .requirement, selection: model.selectionID) &&
            !MarkdownEditorAccess.routeAttachmentPaste(paste, to: body) && body.string == stationary && model.progress == nil
        try require(report.readonlyRefused, "只读正文仍接受附件入口")
        model.setEditorMode(.live, for: .requirement)

        // Use the real read-only editor configuration, but do not show a history popover.
        let historyWindow = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        historyWindow.isReleasedWhenClosed = false
        defer { historyWindow.close() }
        let history = PromptReading(version: v1, text: try store.readPromptVersion(v1, of: target))
        let historyHost = NSHostingView(rootView: LiveMarkdownEditor(part: .prompt, history: history).environment(model))
        historyWindow.contentView = historyHost
        historyHost.frame = frame
        historyHost.layoutSubtreeIfNeeded()
        guard let historyEditor = editor("Prompt 历史", root: historyHost) else { throw VaultError.missing }
        let historyDrag = AttachmentDragProbe(board, location: .zero, source: restored, window: historyWindow)
        report.historicalRefused = !historyEditor.isEditable && !historyEditor.performDragOperation(historyDrag) &&
            !MarkdownEditorAccess.routeAttachmentPaste(paste, to: historyEditor) && historyEditor.string == originalPrompt
        try require(report.historicalRefused, "历史阅读器接受了附件写入")

        try model.select(second)
        try await wait({ editor("Prompt")?.string == model.buffer(.prompt).text && table()?.files.count == 2 }, "同项目另一个需求未安装")
        guard let next = editor("Prompt") else { throw VaultError.missing }
        let stale = AttachmentDragProbe(board, location: try nativePoint(in: next, at: 0), source: restored, window: window)
        report.staleRefused = next.draggingEntered(stale).isEmpty && !next.performDragOperation(stale)
        try require(report.staleRefused, "切换需求后，旧材料拖拽仍被接受")
        model.notice = ""
        try require(window.makeFirstResponder(next), "当前 Prompt 无法取得键盘焦点")
        try require(MarkdownEditorAccess.routeAttachmentPaste(paste, to: next), "材料粘贴没有通过真实键盘路径")
        try await wait({ StandardMarkdownInspection(next.string).links.count == 2 }, "同项目另一个需求的空白 Prompt 没有复用原件")
        try model.flush()
        report.reuseAcrossDemands = try store.attachments(in: project.name).count == 2 &&
            store.read(.prompt, of: second).value.utf8.elementsEqual(next.string.utf8)
        try require(report.reuseAcrossDemands, "同项目粘贴复制了物理文件")

        let fence = "~~~text\r\n这段未关闭，必须保持原字节"
        _ = try store.save(fence, to: .prompt, of: second, expecting: store.read(.prompt, of: second))
        try model.refresh()
        try await wait({ next.string.utf8.elementsEqual(fence.utf8) }, "未关闭代码块未载入")
        next.setSelectedRange(NSRange(location: fence.utf16.count, length: 0))
        try require(MarkdownEditorAccess.routeAttachmentPaste(paste, to: next), "代码块末尾粘贴没有到达范围保护")
        try await wait({ StandardMarkdownInspection(next.string).links.count == 2 }, "附件变成了代码而不是可显示的链接")
        report.unfinishedFence = next.string.hasSuffix(fence) && next.string.contains("\r\n\r\n" + fence)
        try require(report.unfinishedFence, "未关闭代码块内容或 CRLF 行尾被改写")

        try model.select(foreignDemand)
        try await wait({ editor("Prompt")?.string == model.buffer(.prompt).text && table()?.files.isEmpty == true }, "另一个项目未安装")
        guard let independent = editor("Prompt") else { throw VaultError.missing }
        let prior = independent.string
        try require(MarkdownEditorAccess.routeAttachmentPaste(paste, to: independent), "跨项目私有材料没有在入口终止")
        report.crossProjectRefused = try independent.string == prior && model.progress == nil && store.attachments(in: foreign.name).isEmpty
        try require(report.crossProjectRefused, "跨项目粘贴回退成了文件导入")

        report.originalsUnchanged = try allAssets.allSatisfy {
            try store.readAttachment($0.materialReference, demand: target, limit: 64 * 1024) == ($0.group == .images ? png : rawText)
        }
        report.historyUnchanged = try store.readPromptVersion(v1, of: target).value == originalPrompt &&
            store.promptVersions(of: target).count == 1 && store.promptVersions(of: second).isEmpty
        try require(report.originalsUnchanged && report.historyUnchanged, "修改了原件或历史快照")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: root.appending(path: "material-links-native.json"), options: .atomic)
        return report
    }
}
