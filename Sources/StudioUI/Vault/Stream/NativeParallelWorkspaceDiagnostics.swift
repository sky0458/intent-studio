import AppKit
import MarkdownEngine
import StudioCore
import SwiftUI

/// The actual app view in a non-visible window. No system events,
/// human clipboard or real documents. Timings exclude display scanout.
@MainActor enum NativeParallelWorkspaceDiagnostics {
    struct Report: Encodable {
        var projects = 0
        var demands = 0
        var lanes = 0
        var indexMS = 0.0
        var pageMS: [Double] = []
        var allAtBottom = false
        var defaultFive = false
        var olderAppeared = false
        var prependErrorPoints: Double = -1
        var noJumpOnNewItem = false
        var independentScroll = false
        var oneNativePair = false
        var layoutPreservesEditors = false
        var viewAndProjectOrderRestored = false
        var restoresLaneSelection = false
        var draftAfterSwitch = false
        var archivedViewOnly = false
        var zeroEmptyDrafts = false
        var firstAttachmentValid = false
        var sameSharedOriginal = false
        var independentScopes = false
        var nativeTargetInsert = false
        var staleDropRejected = false
        var historyAndDraftSeparate = false
        var immutableSharedSnapshot = false
        var method = "Offscreen SwiftUI + AppKit, actual native clip geometry; synthetic fixture, no physical cursor, IME keyboard, display latency or GPU claim"
    }

    static func run(in root: URL, scale: Bool) async throws {
        try validate(!FileManager.default.fileExists(atPath: root.path), "必须使用不存在的空目录")
        let disk = FileManager.default
        try disk.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let path = root.appending(path: "全合成分屏库")
        try disk.createDirectory(at: path, withIntermediateDirectories: false)
        let vault = try VaultStore(root: path)
        let sizes = scale ? (100, 100) : (8, 18)
        let projectNames = (0..<sizes.0).map { String(format: "项目-%03d", $0) }
        let days = Date().addingTimeInterval(-3600 * 24 * 8)
        let body = (0..<28).map { "原始需求正文模拟 \($0)\n\n" }.joined()
        let original = "Prompt 原文\n\n最近需求里的第二行\n"
        // Fixture publication is not the product's write path: only synthetic
        // empty directories and small source writes, avoiding 20k fsyncs.
        for (p, name) in projectNames.enumerated() {
            _ = try vault.createProject(name)
            for n in 0..<sizes.1 {
                let url = path.appending(path: name).appending(path: VaultStore.intentsFolder)
                    .appending(path: String(format: "条目-%03d", n))
                try disk.createDirectory(at: url, withIntermediateDirectories: false)
                let time = days.addingTimeInterval(Double(n * 2300 + p))
                let texts = [VaultDocument.requirement: body, .prompt: original]
                for kind in VaultDocument.allCases {
                    let file = url.appending(path: kind.filename)
                    try Data((texts[kind] ?? "").utf8).write(to: file)
                    try disk.setAttributes([.modificationDate: time], ofItemAtPath: file.path)
                }
            }
        }
        var report = Report()
        let start = ContinuousClock.now
        let index = try vault.streamIndex()
        report.indexMS = elapsed(start)
        report.projects = index.projects.count
        report.demands = index.entries.count
        for name in projectNames.prefix(6) {
            var cursor: VaultStreamCursor?
            repeat {
                let begin = ContinuousClock.now
                let page = index.page(after: cursor, project: name)
                report.pageMS.append(elapsed(begin))
                cursor = page.next
            } while cursor != nil
        }
        try validate(report.projects == sizes.0 && report.demands == sizes.0 * sizes.1, "合成索引不完整")
        let suite = "IntentStudio.Parallel.Diagnostic." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw VaultError.missing }
        defer { defaults.removePersistentDomain(forName: suite) }
        let docs = VaultSession(root: path, defaults: defaults, intentStream: true)
        let stage = StreamWorkspace(session: docs)
        _ = NSApplication.shared
        let rectangle = NSRect(x: 0, y: 0, width: 2160, height: 540)
        let window = NSWindow(contentRect: rectangle, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: IntentStreamWindow(workspace: stage))
        window.contentView = host
        host.frame = rectangle
        defer { window.close() }

        func wait(_ description: String, _ ready: () -> Bool) async throws {
            for _ in 0..<155 {
                host.layoutSubtreeIfNeeded()
                if ready() { return }
                try await Task.sleep(for: .milliseconds(17))
            }
            let states = stage.panes.map { ($0.project ?? "all") + " " + $0.viewport.diagnostics }.joined(separator: "\n")
            throw VaultError.damaged("分屏工作台等待：\(description)\n" + states)
        }
        func textViews(_ node: NSView, id: String) -> [NSTextView] {
            let item = (node as? NSTextView).map { $0.accessibilityIdentifier() == id ? [$0] : [] } ?? []
            return item + node.subviews.flatMap { textViews($0, id: id) }
        }

        try await wait("读取工作台") { stage.index.entries.count == report.demands && stage.focused != nil && !stage.loading }
        await stage.openProject(projectNames[0])
        for name in projectNames[1..<6] {
            guard let last = stage.panes.last else { throw VaultError.missing }
            try validate(stage.split(project: name, beside: last.id, after: true), "实际空间未打开六个分屏")
        }
        report.lanes = stage.panes.count
        try await wait("每屏定位最新") { stage.panes.allSatisfy { $0.viewport.ready && $0.viewport.atLatest } }
        report.allAtBottom = stage.panes.allSatisfy { $0.viewport.atLatest }
        report.defaultFive = stage.panes.allSatisfy { pane in
            pane.entries.count == 5 && pane.entries.map(\.id) == index.page(project: pane.project).entries.map(\.id)
                && pane.rows.compactMap { row -> String? in if case .demand(let item) = row { return item.id }; return nil } == pane.entries.reversed().map(\.id)
        }
        let a = stage.panes[0], b = stage.panes[1]
        guard let aScroll = a.viewport.scrollView, let bScroll = b.viewport.scrollView,
              let first = a.entries.last, let bEntry = b.entries.first, let aEntry = a.entries.first else { throw VaultError.missing }
        let bOrigin = bScroll.contentView.bounds.minY
        let oldTop = aScroll.documentView?.isFlipped == true ? 0.0 :
            max(0, (aScroll.documentView?.bounds.height ?? 0) - aScroll.contentView.bounds.height)
        aScroll.contentView.scroll(to: NSPoint(x: 0, y: oldTop))
        aScroll.reflectScrolledClipView(aScroll.contentView)
        let inset = a.viewport.measuredInset(first.id)
        try await wait("滚入上缘后自动加早期记录") { a.entries.count >= 10 }
        if let inset {
            try await wait("翻页后原位置稳定") {
                a.viewport.measuredInset(first.id).map { abs($0 - inset) < 2.0 } == true
            }
            report.prependErrorPoints = abs((a.viewport.measuredInset(first.id) ?? -1000) - inset)
        }
        report.olderAppeared = a.entries.count >= 10
        report.independentScroll = abs(bScroll.contentView.bounds.minY - bOrigin) < 1 && b.entries.count == 5
        let new = try vault.createWorkspaceDemand(in: projectNames[0], requirement: "远处新出现的记录", prompt: "")
        await stage.refresh()
        try await wait("新增时历史视口不被拉回底部") {
            if let inset, let changed = a.viewport.measuredInset(first.id) { return abs(changed - inset) < 2.0 && !a.isAtNewest }
            return !a.isAtNewest
        }
        report.noJumpOnNewItem = !a.isAtNewest
        a.showLatest()
        try await wait("回到最新显示新记录") { a.viewport.atLatest && a.entries.first?.id == new.id }
        let oldNav = stage.showNavigation
        stage.showNavigation = !oldNav
        stage.focus(a)
        a.go(to: aEntry.id)
        _ = await a.activate(aEntry, part: .requirement)
        try await wait("两个实际可写编辑区") {
            textViews(host, id: "vault-editor-需求正文").first?.isEditable == true &&
            textViews(host, id: "vault-editor-Prompt").first?.isEditable == true
        }
        guard let actualBody = textViews(host, id: "vault-editor-需求正文").first,
              let actualPrompt = textViews(host, id: "vault-editor-Prompt").first else { throw VaultError.missing }
        report.oneNativePair = docs.streamMountedEditorCount == 2
        let caret = (body as NSString).range(of: "模拟 4").location
        actualBody.setSelectedRange(NSRange(location: caret, length: 0))
        actualBody.insertText("保留位置", replacementRange: actualBody.selectedRange())
        let liveBody = actualBody.string
        let nativeCaret = actualBody.selectedRange()
        a.editorLayout = .columns
        a.editorFraction = 0.61
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        a.editorLayout = .tabs
        a.solo = .requirement
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        a.solo = nil
        a.editorLayout = .columns
        report.layoutPreservesEditors = textViews(host, id: "vault-editor-需求正文").first === actualBody &&
            textViews(host, id: "vault-editor-Prompt").first === actualPrompt && actualBody.string == liveBody &&
            actualBody.selectedRange() == nativeCaret && actualBody.undoManager?.canUndo == true
        _ = await b.activate(bEntry, part: .prompt)
        try await wait("光标已切到另一分屏") {
            docs.demand == bEntry.demand && textViews(host, id: "vault-editor-Prompt").first?.string == original
        }
        report.draftAfterSwitch = try vault.read(.requirement, of: aEntry.demand).value == liveBody
        _ = await a.activate(aEntry, part: .requirement)
        try await wait("返回分屏恢复正文编辑器") {
            textViews(host, id: "vault-editor-需求正文").first === actualBody && actualBody.string == liveBody
        }
        let sharedPng = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAABYAAAASCAIAAADQR7l6AAAAGklEQVR4nGPYYhJJIWIYNWLUiFEjRo2gnxEAb8zwnM4b6C0AAAAASUVORK5CYII=")!
        let shared = try vault.importWorkspaceMaterials([.png(sharedPng)]).first!
        let sharedAgain = try vault.importWorkspaceMaterials([.png(sharedPng)]).first!
        try validate(shared == sharedAgain, "相同图片未按内容去重")
        let page = try vault.workspaceMaterialPage(project: nil, query: "", limit: 5)
        guard let item = page.rows.first(where: { $0.object.attachment == shared }) else { throw VaultError.missing }
        let cross = WorkspaceMaterialDrag.Payload(vault: docs.store!, source: aEntry.demand, objects: [item])
        let board = NSPasteboard(name: .init("IntentStudio.Parallel.Harness." + UUID().uuidString))
        defer { board.releaseGlobally() }
        let pasteItem = NSPasteboardItem()
        pasteItem.setString(UUID().uuidString, forType: AttachmentClipboard.materialDragType)
        _ = board.writeObjects([pasteItem])
        report.staleDropRejected = WorkspaceMaterialDrag.recognize(board) == nil
        let issued = NSPasteboardItem()
        issued.setString(WorkspaceMaterialDrag.issue(cross).uuidString, forType: AttachmentClipboard.materialDragType)
        board.clearContents()
        _ = board.writeObjects([issued])
        guard let payload = WorkspaceMaterialDrag.recognize(board) else { throw VaultError.missing }
        let ref = shared.materialReference
        report.sameSharedOriginal = try vault.attachmentInfo(ref, demand: aEntry.demand).contentID ==
            vault.attachmentInfo(ref, demand: bEntry.demand).contentID && vault.originalImage(ref, demand: bEntry.demand).bytes == sharedPng
        let from = MarkdownEditorAccess.referenceLanding(in: actualBody, at: 0, block: true)
        guard let from, payload.apply(into: docs, part: .requirement, selection: docs.selectionID, landing: from) else {
            throw VaultError.damaged("原生正文没有接收共享资料")
        }
        try await wait("正文最前位置的真实链接") { actualBody.string.hasPrefix("![") && actualBody.string.contains(shared.markdownHref) }
        try await wait("正文引用记入同一资料清单") { (try? vault.streamMaterialPaths(of: aEntry.demand).contains(shared.id)) == true }
        _ = await b.activate(bEntry, part: .prompt)
        try await wait("另一个项目的原生 Prompt") { docs.demand == bEntry.demand && textViews(host, id: "vault-editor-Prompt").first?.string == original }
        guard let prompt = textViews(host, id: "vault-editor-Prompt").first,
              let landing = MarkdownEditorAccess.referenceLanding(in: prompt, at: 0, block: true),
              payload.apply(into: docs, part: .prompt, selection: docs.selectionID, landing: landing) else { throw VaultError.missing }
        try await wait("不同项目原生落点复用同一像素原件") { prompt.string.hasPrefix("![") && prompt.string.contains(shared.markdownHref) }
        report.nativeTargetInsert = true
        try await wait("Prompt 引用最终入池") { (try? vault.streamMaterialPaths(of: bEntry.demand).contains(shared.id)) == true }
        let firstVersion = try await docs.saveStreamVersion()
        let sourceVersion = try vault.readPromptVersion(firstVersion, of: bEntry.demand).value
        await b.openVersion(firstVersion, entry: bEntry)
        try await wait("旧 Prompt 原文只读且需求正文仍独立可编辑") {
            textViews(host, id: "vault-editor-Prompt 历史").first?.isEditable == false &&
            textViews(host, id: "vault-editor-需求正文").first?.isEditable == true
        }
        report.historyAndDraftSeparate = !payload.apply(into: docs, part: .prompt, selection: docs.selectionID, landing: landing)
        report.immutableSharedSnapshot = firstVersion.materials?.first?.relativePath == shared.id &&
            sourceVersion.contains(shared.markdownHref)
        report.independentScopes = try vault.workspaceMaterialPage(project: projectNames[0], query: "", limit: 5).rows.count == 1 &&
            vault.workspaceMaterialPage(project: projectNames[1], query: "", limit: 5).rows.count == 1 &&
            vault.workspaceMaterialPage(project: projectNames[2], query: "", limit: 5).rows.isEmpty

        let empty = stage.panes[2]
        stage.beginQuick(empty)
        let countBefore = stage.index.entries.count
        report.zeroEmptyDrafts = !stage.saveQuick(empty, activate: false) && stage.index.entries.count == countBefore
        stage.quickImport([.text("只有资料，没有标题或正文预填")], part: .prompt, into: empty)
        try await wait("无标题、仅附件的快速记录实际发布") {
            empty.quick == nil && stage.index.entries.count == countBefore + 1 && docs.demand?.project == empty.project &&
                docs.buffer(.prompt).text.contains("../../../.intent-studio-originals/")
        }
        report.firstAttachmentValid = docs.demand.flatMap { try? vault.streamEntry(for: $0).title } == nil
            && docs.buffer(.requirement).text.isEmpty
        stage.move(a.id, beside: stage.panes.last!.id, after: true)
        stage.weightsForTest(left: stage.panes[0].id, right: stage.panes[1].id)
        stage.archived.insert(projectNames[5])
        await stage.activateRemembered(b, entry: bEntry)
        stage.persist()
        let shadow = StreamWorkspace(session: VaultSession(root: path, defaults: defaults, intentStream: true))
        await shadow.refresh()
        let expectedOrder = stage.panes.map(\.project)
        report.viewAndProjectOrderRestored = shadow.panes.map(\.project) == expectedOrder &&
            shadow.activePane == b.id && !shadow.showNavigation && shadow.weights == stage.weights &&
            shadow.panes.first(where: { $0.id == a.id })?.editorFraction == 0.61
        report.restoresLaneSelection = shadow.panes.first(where: { $0.id == b.id })?.selection?.id == bEntry.id &&
            shadow.panes.first(where: { $0.id == b.id })?.selectedVersion == firstVersion.number
        if let removable = stage.panes.first(where: { $0.project == projectNames[5] }) { await stage.close(removable) }
        report.archivedViewOnly = try vault.projects().contains(where: { $0.name == projectNames[5] }) && !stage.panes.contains(where: { $0.project == projectNames[5] })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let summary = root.appending(path: "parallel-workspace-native.json")
        try encoder.encode(report).write(to: summary, options: .atomic)
        print(summary.path)
        try validate(report.allAtBottom && report.defaultFive && report.olderAppeared && report.prependErrorPoints >= 0 &&
            report.prependErrorPoints < 2 && report.noJumpOnNewItem && report.independentScroll && report.oneNativePair &&
            report.layoutPreservesEditors && report.viewAndProjectOrderRestored && report.restoresLaneSelection &&
            report.draftAfterSwitch && report.archivedViewOnly && report.zeroEmptyDrafts && report.firstAttachmentValid &&
            report.sameSharedOriginal && report.independentScopes && report.nativeTargetInsert && report.staleDropRejected &&
            report.historyAndDraftSeparate && report.immutableSharedSnapshot, "核对 parallel-workspace-native.json")
    }

    private static func validate(_ condition: @autoclosure () -> Bool, _ failure: String) throws {
        guard condition() else { throw VaultError.damaged("并行工作台：\(failure)") }
    }

    private static func elapsed(_ start: ContinuousClock.Instant) -> Double {
        let duration = start.duration(to: .now).components
        return Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
    }
}

private extension StreamWorkspace {
    func weightsForTest(left: UUID, right: UUID) {
        let frame = fitWidths(1980)
        if let leftSpan = frame[left], let rightSpan = frame[right] {
            resize(left, right, firstWidth: leftSpan + 25, secondWidth: rightSpan - 25, base: frame)
        }
    }
}
