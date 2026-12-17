import AppKit
import MarkdownEngine
import StudioCore
import SwiftUI

/// Exercises the normal V5 scene, including actual TextKit handoff, in a
/// non-visible window. Uses no real resources or general pasteboard.
@MainActor enum NativeIntentStreamDiagnostics {
    struct Report: Codable {
        var initialFive = false
        var allProjects = false
        var stableSingletons = false
        var noTextKitOnBrowse = false
        var visibleRowBudget = false
        var viewportPaging = false
        var scrollRestored = false
        var savesBeforeSwitch = false
        var cursorRestored = false
        var sameNativeEditor = false
        var nativeUndoRestored = false
        var markedTextProtected = false
        var sharedPoolIsolated = false
        var originalImageBytes = false
        var historyReadOnly = false
        var copiedOriginalVersion = false
        var restoresOnlyWorkingDraft = false
        var lookupDoesNotPromote = false
        var immutableMaterialList = false
        var exactVersionComparison = false
        var versionPager = false
        var dateNodeCount = 0
        var maximumMaterializedEditors = 0
        var method = "Actual V5 SwiftUI scene, private non-visible AppKit window and private pasteboard; not physical input or screen timing"
    }

    static func run(in root: URL) async throws -> Report {
        guard !FileManager.default.fileExists(atPath: root.path) else { throw VaultError.collision(root.lastPathComponent) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let vaultURL = root.appending(path: "临时的多项目库")
        try FileManager.default.createDirectory(at: vaultURL, withIntermediateDirectories: false)
        let vault = try VaultStore(root: vaultURL)
        let a = try vault.createProjectWithDemand("不同项目 A", title: "材料与 Prompt 的旧需求")
        let b = try vault.createProjectWithDemand("不同项目 B", title: "另一件需求")
        let initial = "原 Prompt 保持不变\n\n" +
            (1...68).map { "第 \($0) 段：连续工作中的原始文字。\n\n" }.joined()
        let originalA = try vault.save(initial, to: .prompt, of: a, expecting: vault.read(.prompt, of: a))
        _ = try vault.save("独立项目数据\n", to: .prompt, of: b, expecting: vault.read(.prompt, of: b))
        for n in 0..<54 {
            let item = try vault.createDemand("额外需求 \(n)", in: n.isMultiple(of: 2) ? a.project : b.project)
            let old = Date().addingTimeInterval(-172_800 - Double(n) * 3600)
            for doc in VaultDocument.allCases {
                try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: vault.demandURL(item, file: doc).path)
            }
        }
        let originalPng = try asset()
        let files = try vault.importStreamMaterials([.png(originalPng)], into: a)
        let v1 = try vault.savePromptVersion(of: a, expecting: originalA, streamReferences: [])

        _ = NSApplication.shared
        let size = NSRect(x: 0, y: 0, width: 860, height: 580)
        let window = NSWindow(contentRect: size, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let docs = VaultSession(root: vaultURL, preferences: false, intentStream: true)
        let workspace = StreamWorkspace(session: docs)
        let host = NSHostingView(rootView: IntentStreamWindow(workspace: workspace))
        window.contentView = host
        host.frame = size
        defer { window.close() }
        var report = Report()

        func textEditors(in node: NSView) -> [NSTextView] {
            let selfEditors: [NSTextView] = (node as? NSTextView).flatMap {
                $0.accessibilityIdentifier().hasPrefix("vault-editor-") == true ? [$0] : nil
            } ?? []
            return selfEditors + node.subviews.flatMap(textEditors)
        }
        func scrollViews(in node: NSView) -> [NSScrollView] {
            let selfScroll = (node as? NSScrollView).map { [$0] } ?? []
            return selfScroll + node.subviews.flatMap(scrollViews)
        }
        func require(_ condition: @autoclosure () -> Bool, _ name: String) throws {
            guard condition() else { throw VaultError.damaged("V5 时间轴：\(name)") }
        }
        func wait(_ name: String, _ condition: () -> Bool) async throws {
            for _ in 0..<85 {
                host.layoutSubtreeIfNeeded()
                report.maximumMaterializedEditors = max(report.maximumMaterializedEditors, textEditors(in: host).count)
                if condition() { return }
                try await Task.sleep(for: .milliseconds(21))
            }
            throw VaultError.damaged("V5 等待失败：\(name)")
        }
        func editor(_ name: String) -> NSTextView? {
            textEditors(in: host).first { $0.accessibilityIdentifier() == "vault-editor-" + name }
        }

        try await wait("正常打开应用后的五个初始节点") { workspace.index.entries.count == 56 && !workspace.loading && workspace.focused != nil }
        let stream = try request(workspace.focused, "找不到工作空间")
        report.initialFive = stream.entries.count == 5
        report.allProjects = Set(stream.entries.map(\.demand.project)) == Set([a.project, b.project])
        report.noTextKitOnBrowse = textEditors(in: host).isEmpty && docs.demand == nil && docs.assets.isEmpty
        report.dateNodeCount = stream.rows.filter { if case .day = $0 { true } else { false } }.count
        report.stableSingletons = Set(stream.entries.map(\.id)).count == stream.entries.count
        try require(report.initialFive && report.allProjects && report.noTextKitOnBrowse && report.dateNodeCount >= 2, "初始界面不是跨项目的日期/需求节点")
        do { try await wait("新时间轴初始定位到最新") { stream.viewport.ready && stream.viewport.atLatest } }
        catch { throw VaultError.damaged("新时间轴初始定位：\(stream.viewport.diagnostics)") }
        let scroller = try request(stream.viewport.scrollView, "找不到时间轴的原生滚动容器")
        let end = max(1, (scroller.documentView?.bounds.height ?? 0) - scroller.contentView.bounds.height)
        let target = scroller.documentView?.isFlipped == true ? CGFloat(0) : end
        let before = scroller.contentView.bounds.minY
        scroller.contentView.scroll(to: NSPoint(x: 0, y: target))
        scroller.reflectScrolledClipView(scroller.contentView)
        do { try await wait("真实视口进入分页哨兵") { stream.entries.count >= 10 } }
        catch {
            throw VaultError.damaged("V5 实际裁剪区从 \(before) 滚到 \(target) 后未载入旧页；\(stream.viewport.diagnostics)")
        }
        report.viewportPaging = true
        var amount = stream.entries.count
        while stream.next != nil { stream.loadMore(); amount = max(amount, stream.entries.count) }
        report.visibleRowBudget = amount == 45 && stream.hasNewer && textEditors(in: host).isEmpty
        stream.showLatest()
        let aRow = try request(stream.index.entries.first { $0.demand == a }, "缺需求 A")
        let bRow = try request(stream.index.entries.first { $0.demand == b }, "缺需求 B")
        _ = await stream.activate(aRow)
        try await wait("A 原生编辑器") { editor("Prompt")?.string == initial }
        let nativeA = try request(editor("Prompt"), "缺原生视图")
        let oldOffset = (initial as NSString).range(of: "第 35 段").location
        nativeA.setSelectedRange(NSRange(location: oldOffset, length: 0))
        nativeA.scrollRangeToVisible(nativeA.selectedRange())
        host.layoutSubtreeIfNeeded()
        let segment = "快速"
        nativeA.insertText(segment, replacementRange: nativeA.selectedRange())
        let edited = nativeA.string
        let caret = nativeA.selectedRange().location
        let oldScroll = nativeA.enclosingScrollView?.contentView.bounds.minY ?? 0
        try require(edited != initial, "原生快速编辑无效")
        _ = await stream.activate(bRow)
        try await wait("B 原生编辑器") { editor("Prompt")?.string == "独立项目数据\n" }
        report.savesBeforeSwitch = try vault.read(.prompt, of: a).value.utf8.elementsEqual(edited.utf8)
        let nativeB = try request(editor("Prompt"), "B 缺原生视图")
        report.sameNativeEditor = nativeB === nativeA
        nativeB.setSelectedRange(NSRange(location: 0, length: 0))
        nativeB.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: 0, length: 0))
        let refused = !(await stream.activate(aRow))
        report.markedTextProtected = refused && nativeB.hasMarkedText() && docs.demand == b
        nativeB.insertText("中", replacementRange: nativeB.markedRange())
        nativeB.unmarkText()
        docs.error = nil
        _ = await stream.activate(aRow)
        try await wait("A 当前内容与工作稿恢复") { editor("Prompt")?.string.utf8.elementsEqual(edited.utf8) == true }
        let returning = try request(editor("Prompt"), "A 返回时没有原生视图")
        report.cursorRestored = returning.selectedRange().location == caret
        try await wait("A 的滚动位置") {
            oldScroll > 0 && abs((returning.enclosingScrollView?.contentView.bounds.minY ?? 0) - oldScroll) < 2
        }
        report.scrollRestored = true
        if returning.undoManager?.canUndo == true { returning.undoManager?.undo() }
        try await wait("原生撤销还原 A") { editor("Prompt")?.string == initial }
        report.nativeUndoRestored = returning.string == initial
        try docs.flush()
        try require(report.sameNativeEditor && report.cursorRestored && report.nativeUndoRestored && report.markedTextProtected, "编辑器复用=\(report.sameNativeEditor)，光标=\(report.cursorRestored)，撤销=\(report.nativeUndoRestored)，组字=\(report.markedTextProtected)")

        let oldB = try vault.streamEntry(for: b).modified
        let selection = docs.selectionID
        docs.setStreamShelf(true)
        try await wait("资料只按需装载") { !docs.streamMaterialLoading && docs.assets.count == 1 }
        let otherFile = root.appending(path: "现场补充 (资料) %.txt")
        try Data("合成外部材料".utf8).write(to: otherFile)
        let board = NSPasteboard(name: .init("IntentStudio.V5.Diagnostics." + UUID().uuidString))
        defer { board.releaseGlobally() }
        _ = board.writeObjects([otherFile as NSURL])
        guard let items = VaultPasteboard.attachments(from: board) else { throw VaultError.damaged("V5 私有板文件") }
        try await docs.importIntoStreamShelf(items, selection: selection)
        try await wait("本需求的资料库显示两项") { !docs.streamMaterialLoading && docs.assets.count == 2 }
        let written = try vault.streamMaterials(of: a, alsoReferenced: [])
        report.sharedPoolIsolated = try (written.count == 2 && vault.streamMaterials(of: b, alsoReferenced: []).isEmpty && vault.read(.prompt, of: a).value == initial)
        let photo = try request(files.first, "图原件丢失")
        report.originalImageBytes = try vault.originalImage(photo.materialReference, demand: a).bytes == originalPng

        docs.edit("现在的第二版", in: .prompt)
        // Explicit only: no frame or clipboard operation itself creates history.
        let v2 = try await docs.saveStreamVersion()
        for _ in 0..<5 { _ = try await docs.saveStreamVersion() }
        await stream.loadHistory()
        let newest = stream.history
        await stream.loadHistory(more: true)
        report.versionPager = newest.map(\.number) == [7, 6, 5, 4, 3] && stream.history.map(\.number) == Array((1...7).reversed())
        report.immutableMaterialList = v1.materials?.count == 1 && v2.materials?.count == 2
        let timestamp = try vault.streamEntry(for: a).modified
        await stream.openVersion(v1, entry: aRow)
        try await wait("只读 V1 的原生视图") { editor("Prompt 历史")?.string == initial }
        report.historyReadOnly = editor("Prompt 历史")?.isEditable == false
        let original = try request(docs.preview, "未加载 V1")
        await stream.compare(original, against: v2)
        report.exactVersionComparison = stream.comparing?.against == v2 &&
            stream.comparing?.diff.lines.contains(where: { $0.text == "现在的第二版" }) == true
        stream.closeComparison()
        _ = docs.copySource(original.text.value, to: board)
        report.copiedOriginalVersion = board.string(forType: .string)?.utf8.elementsEqual(initial.utf8) == true
        report.lookupDoesNotPromote = try vault.streamEntry(for: a).modified == timestamp && vault.streamEntry(for: b).modified == oldB
        await stream.restore(original, entry: aRow)
        try await wait("恢复后的原生工作稿") { editor("Prompt")?.string == initial }
        report.restoresOnlyWorkingDraft = try (vault.read(.prompt, of: a).value == initial
            && vault.readPromptVersion(v1, of: a).value == initial
            && vault.readPromptVersion(v2, of: a).value == "现在的第二版"
            && vault.streamVersionPage(of: a).total == 7)
        try require(report.stableSingletons && report.visibleRowBudget && report.viewportPaging && report.scrollRestored && report.savesBeforeSwitch &&
                    report.sharedPoolIsolated && report.originalImageBytes && report.historyReadOnly &&
                    report.copiedOriginalVersion && report.restoresOnlyWorkingDraft && report.lookupDoesNotPromote &&
                    report.immutableMaterialList && report.exactVersionComparison && report.versionPager && report.maximumMaterializedEditors == 2, "共享资料、历史或长滚动门禁")
        let json = JSONEncoder()
        json.outputFormatting = [.prettyPrinted, .sortedKeys]
        let output = root.appending(path: "intent-stream-native.json")
        try json.encode(report).write(to: output, options: .atomic)
        print(output.path)
        await stream.closeEditor()
        return report
    }

    private static func asset() throws -> Data {
        guard let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAABYAAAASCAIAAADQR7l6AAAAGklEQVR4nGPYYhJJIWIYNWLUiFEjRo2gnxEAb8zwnM4b6C0AAAAASUVORK5CYII=") else { throw VaultError.missing }
        return png
    }

    private static func request<T>(_ value: T?, _ detail: String) throws -> T {
        guard let value else { throw VaultError.damaged(detail) }
        return value
    }
}
