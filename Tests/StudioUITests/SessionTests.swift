import AppKit
import SwiftUI
import Testing
import StudioCore
@testable import StudioUI

/// Exercises the same session, importer, autosave, selection and export paths as the SwiftUI commands.
@MainActor
@Test func workspaceJourneyAcrossFreshSessions() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "studio-ui-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    var session: StudioSession? = try StudioSession(root: root)
    let firstID: UUID
    let v1: Revision
    let v2: Revision
    let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII="))
    do {
        let model = try #require(session)
        try model.createIntent("书单", project: nil, newProject: "内容")
        firstID = try #require(model.current?.id)
        let input = root.appending(path: "草图.png")
        try png.write(to: input)
        try await model.importFiles([input])
        try FileManager.default.removeItem(at: input)
        let artwork = try #require(model.selectedMaterial)
        #expect(artwork.kind == .image && model.page == .library)
        #expect(model.draft?.content.materialVersionIDs.isEmpty == true)
        try model.attach(artwork)
        try await model.importText("书名必填", title: "字段规则", source: "访谈", update: nil)
        let original = try #require(model.selectedMaterial)
        try model.attach(original)
        model.edit { $0.prompt = "检查书名"; $0.draft = "支持录入书名" }
        model.editReason("初步讨论")
        try model.commit()
        v1 = try #require(model.history.first)
        try await model.importText("作者必填", title: "", source: "确认", update: original)
        let changed = try #require(model.selectedMaterial)
        #expect(model.draft?.content.materialVersionIDs == [artwork.id, original.id])
        try model.attach(changed)
        model.edit { $0.draft = "支持作者检索"; $0.prompt = "检查作者" }
        model.editReason("新增字段")
        try model.commit()
        v2 = try #require(model.history.first)
        try model.baseline(v1)
        model.edit { $0.draft = "刚刚想到的临时说明" }
        #expect(model.dirty)
        try await Task.sleep(for: .milliseconds(550))
        #expect(!model.dirty)
        #expect(model.history.count == 2)
    }
    session = nil

    let fresh = try StudioSession(root: root)
    #expect(fresh.current?.id == firstID)
    #expect(fresh.draft?.content.draft == "刚刚想到的临时说明")
    #expect(fresh.history == [v2, v1])
    #expect(fresh.baseline == v1)
    fresh.show(.history)
    let firstResult = try #require(fresh.store.search("检查书名").first)
    fresh.visit(firstResult)
    #expect(fresh.page == .history && fresh.selectedRevision == v1)
    try fresh.resume(v1)
    #expect(fresh.page == .draft && fresh.draft?.content == v1.content)
    #expect(fresh.history.first?.content.draft == "刚刚想到的临时说明")
    let out = root.appending(path: "历史导出")
    try await fresh.writeExport(to: out, version: v1)
    let material = try #require(fresh.store.resolve(v1.content).first)
    #expect(try Data(contentsOf: out.appending(path: material.relativePath)) == png)
    let readme = try String(contentsOf: out.appending(path: firstID.uuidString + "/V1.md"), encoding: .utf8)
    #expect(readme.contains("检查书名") && !readme.contains("检查作者"))
}

@MainActor
@Test func quickSwitchFlushesEditingBeforeDebounceAndSearchIgnoresObsoleteResults() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "studio-switch-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = try StudioSession(root: root)
    try model.createIntent("工作稿甲", project: nil)
    let first = try #require(model.current)
    model.edit { $0.draft = "用户不应丢失" }
    try model.createIntent("工作稿乙", project: first.projectID)
    let second = try #require(model.current)
    model.edit { $0.draft = "按键尚未结束" }
    model.query = "不应丢失"
    model.query = "尚未结束"
    for _ in 0..<30 where model.searching { try await Task.sleep(for: .milliseconds(50)) }
    #expect(model.results.map(\.intentID) == [second.id])
    model.query = ""
    #expect(model.results.isEmpty && model.intents.count == 2)
    try model.select(first.id)
    #expect(model.draft?.content.draft == "用户不应丢失")
    try model.select(second.id)
    #expect(model.draft?.content.draft == "按键尚未结束")
}

@MainActor
@Test func actualSwiftUIRootLaysOutAtMinimumSize() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "studio-view-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    _ = NSApplication.shared
    let model = try StudioSession(root: root)
    let frame = NSRect(x: 0, y: 0, width: 1080, height: 650)
    let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let hosting = NSHostingView(rootView: StudioWindow(session: model))
    window.contentView = hosting
    hosting.frame = frame
    hosting.layoutSubtreeIfNeeded()
    #expect(hosting.bounds.width == frame.width)
    try model.createIntent("首次启动", project: nil)
    model.edit { $0.draft = "界面布局"; $0.prompt = "示例" }
    model.editReason("初稿")
    try model.commit()
    for page in [Page.draft, .history, .library, .collaboration] {
        model.show(page)
        hosting.rootView = StudioWindow(session: model)
        hosting.layoutSubtreeIfNeeded()
        #expect(hosting.fittingSize.width.isFinite)
        #expect(hosting.fittingSize.height.isFinite)
        #expect(model.page == page)
    }
}

@MainActor
@Test func workspaceHandoffRemembersWhatWasPreparedReportedAndAdopted() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "intent-ui-handoff-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let session = try StudioSession(root: root)
    try session.createIntent("上传标签", project: nil)
    let material = try session.register(session.store.files.prepareText("不接受连续空格"),
                                        title: "业务方提供的约束", source: "访谈", update: nil)
    try session.attach(material)
    session.edit { $0.prompt = "审查输入框"; $0.draft = "支持名称校验" }
    session.editReason("首次保存")
    try session.commit()
    let saved = try #require(session.history.first)
    session.edit { $0.prompt = "继续优化导出" }
    var plan = HandoffPlan(revision: saved)
    plan.purpose = .review
    plan.materials[0].includeOriginal = true
    let preview = try await session.compile(saved.id, plan: plan)
    #expect(preview.run.request.contains("审查输入框") && !preview.run.request.contains("继续优化导出"))
    try session.archive(preview)
    #expect(session.page == .collaboration && session.activeHandoff == preview.run)
    var input = ReceiptInput()
    input.source = "人工验收"
    input.result = "补充边界用例：首尾空格"
    input.sentInput = .matchesPrepared
    let result = try session.record(runID: preview.run.id, input: input)
    #expect(!session.isAdopted(result.id))
    #expect(try session.adopt(result: result, title: "有待采纳", excerpt: "首尾空格", selected: false))
    #expect(!(try session.adopt(result: result, title: "不同标题", excerpt: "首尾空格", selected: true)))
    let fresh = try StudioSession(root: root)
    #expect(fresh.draft?.content.prompt == "继续优化导出")
    #expect(fresh.draft?.content.notes.count == 1 && fresh.draft?.content.notes.last?.selected == false)
    let match = try #require(fresh.store.search("边界用例").first)
    fresh.visit(match)
    #expect(fresh.page == .collaboration && fresh.activeReceipt == result)
    #expect(fresh.history == [saved])
    let output = root.appending(path: "Share")
    try await fresh.writeHandoff(preview.run.id, to: output)
    #expect(try Data(contentsOf: output.appending(path: "request.md")) == Data(preview.run.request.utf8))
    #expect(try Data(contentsOf: output.appending(path: material.relativePath)) == Data("不接受连续空格".utf8))
}
