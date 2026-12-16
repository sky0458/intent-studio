import Foundation
import Testing
@testable import StudioCore

private final class Workspace {
    let root = FileManager.default.temporaryDirectory.appending(path: "intent-tests-" + UUID().uuidString)
    let store: StudioStore
    let project: Project
    let intent: Intent

    init() throws {
        store = try StudioStore(root: root)
        project = try store.createProject("测试工作室")
        intent = try store.createIntent("生成一份月报", in: project.id)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func makeRevision() throws -> Revision {
        var draft = try store.draft(intent.id)
        draft.content.draft = "月报列出库存"
        draft.reason = "初稿"
        return try store.commit(draft)
    }
}

@Test func retainedOriginalAndFullContextAcrossReopen() throws {
    let w = try Workspace()
    let db = w.store
    let a = try db.register(db.files.prepareText("条款一"), title: "规则", source: "产品")
    var draft = try db.draft(w.intent.id)
    draft.content.prompt = "请列出异常"
    draft.content.draft = "输出库存"
    draft.content = try db.attaching(a.id, to: draft.content)
    var note = ContextNote()
    note.title = "访谈"
    note.body = "首批门店"
    draft.content.notes.append(note)
    var decision = Decision()
    decision.text = "只读"
    decision.reason = "降低误写风险"
    decision.status = .accepted
    draft.content.decisions.append(decision)
    draft.reason = "第一次讨论"
    let first = try db.commit(draft, author: "A")
    let b = try db.register(db.files.prepareText("条款二"), title: "忽略", source: "工程", updating: a.id)
    let extra = try db.register(db.files.prepareText("补充材料"), title: "补充", source: "")
    var second = try db.draft(w.intent.id)
    #expect(second.content.materialVersionIDs == [a.id])
    second.content = try db.attaching(b.id, to: second.content)
    second.content = try db.attaching(extra.id, to: second.content)
    second.content.draft += "以及余量"
    second.content.prompt = "请审查变更"
    second.content.notes[0].selected = false
    second.content.decisions[0].status = .pending
    second.reason = "更新条款"
    let latest = try db.commit(second, author: "B")
    try db.setBaseline(first.id, for: w.intent.id)
    try db.renameIntent(w.intent.id, title: "新月报")
    try db.renameProject(w.project.id, name: "工作室二")
    let reopened = try StudioStore(root: w.root)
    let history = try reopened.history(w.intent.id)
    #expect(history == [latest, first])
    #expect(first.content == draft.content)
    #expect(first.author == "A")
    #expect(first.title == w.intent.title)
    #expect(first.project == w.project.name)
    #expect(first.reason == "第一次讨论")
    #expect(latest.content.materialVersionIDs == [b.id, extra.id])
    #expect(first.parentID == nil)
    #expect(latest.parentID == first.id)
    #expect(try reopened.intent(w.intent.id).baselineID == first.id)
    let original = try #require(reopened.resolve(history[1].content).first)
    #expect(try reopened.files.read(original) == Data("条款一".utf8))
    #expect(try reopened.references(to: a.id).map(\.revisionID) == [first.id])
    let output = try reopened.handoff(latest.content)
    #expect(output.contains("条款二") && !output.contains("条款一") && !output.contains("首批门店"))
    #expect(try reopened.handoff(first.content).contains("首批门店"))
}

@Test func autosavingIsNotCommittingAndCannotClobber() throws {
    let w = try Workspace()
    let other = try StudioStore(root: w.root)
    var copy = try other.draft(w.intent.id)
    var current = copy
    for i in 1...20 {
        current.content.draft = "第 \(i) 次"
        current = try w.store.save(current)
    }
    #expect(try other.history(w.intent.id).isEmpty)
    #expect(try other.draft(w.intent.id).content.draft == "第 20 次")
    copy.reason = "旧副本"
    #expect(throws: StudioError.stale) { try other.commit(copy) }
    #expect(throws: StudioError.stale) { try other.save(copy) }
    #expect(try w.store.draft(w.intent.id) == current)
}

@Test func restorePreservesDirtyAndMakesAlternateBranch() throws {
    let w = try Workspace()
    let first = try w.makeRevision()
    var work = try w.store.draft(w.intent.id)
    work.content.prompt = "另一条路线"
    work.reason = "建议进一步扩展"
    let second = try w.store.commit(work)
    work = try w.store.draft(w.intent.id)
    work.content.draft = "尚未保存的思考"
    var alternate = try w.store.continueFrom(first.id, replacing: work)
    let history = try w.store.history(w.intent.id)
    #expect(history.count == 3)
    #expect(history.first?.content == work.content)
    #expect(history.first?.parentID == second.id)
    #expect(alternate.content == first.content)
    alternate.content.prompt = "保留库存单表"
    alternate.reason = "备选"
    let fourth = try w.store.commit(alternate)
    #expect(fourth.parentID == first.id && fourth.number == 4)
    #expect(try w.store.revision(second.id) == second)
    #expect(try w.store.revision(first.id) == first)
}

@Test func invalidChangesRollBackAndNeverCrossIntentBoundaries() throws {
    let w = try Workspace()
    let first = try w.makeRevision()
    let unrelated = try w.store.createIntent("导出", in: w.project.id)
    let working = try w.store.draft(unrelated.id)
    #expect(throws: StudioError.self) { try w.store.setBaseline(first.id, for: unrelated.id) }
    #expect(throws: StudioError.self) { try w.store.continueFrom(first.id, replacing: working) }
    var invalid = working
    invalid.content.draft = "未填写原因"
    #expect(throws: StudioError.self) { try w.store.commit(invalid) }
    invalid.content.materialVersionIDs = [UUID()]
    #expect(throws: StudioError.missing) { try w.store.save(invalid) }
    #expect(try w.store.draft(unrelated.id) == working)
    #expect(try w.store.history(unrelated.id).isEmpty)
    #expect(throws: StudioError.self) { try w.store.db.execute("DELETE FROM revision") }
    #expect(try w.store.revision(first.id) == first)
}

@Test func largeBinaryIsCopiedDeduplicatedAndSharedAcrossProjects() throws {
    let w = try Workspace()
    let url = w.root.appending(path: "图纸.dat")
    let payload = Data(repeating: 0xFF, count: 3_145_769)
    try payload.write(to: url)
    let original = try w.store.files.prepareFile(url)
    let a = try w.store.register(original, title: "图纸", source: "")
    let b = try w.store.register(w.store.files.prepareFile(url), title: "第二份", source: "")
    try FileManager.default.removeItem(at: url)
    #expect(a.sha256 == b.sha256)
    #expect(a.materialID != b.materialID)
    #expect(try FileManager.default.contentsOfDirectory(atPath: w.store.files.root.path) == [a.sha256])
    #expect(try w.store.files.read(a) == payload)
    let other = try w.store.createIntent("复用", in: w.store.createProject("跨项目").id)
    for intent in [w.intent, other] {
        var work = try w.store.draft(intent.id)
        work.content = try w.store.attaching(a.id, to: work.content)
        try w.store.save(work)
    }
    #expect(try w.store.references(to: a.id).count == 2)
    #expect(throws: StudioError.self) { try w.store.db.execute("UPDATE material_version SET number=0") }
    #expect(throws: StudioError.self) { try w.store.files.prepareFile(w.root) }
}

@Test func literalFullTextSearchIncludesShortChineseAndClearsOutdatedDrafts() throws {
    let w = try Workspace()
    let v = try w.store.register(w.store.files.prepareText("发货间隔 abcDEF 与 \"特殊\""), title: "条款", source: "会议纪要")
    #expect(try w.store.search("发货间隔").map(\.id) == [v.id])
    #expect(try w.store.search("发货").map(\.id) == [v.id])
    #expect(try w.store.search("ABCdef").map(\.id) == [v.id])
    #expect(try w.store.search("\"特殊\"").map(\.id) == [v.id])
    #expect(try w.store.search("会议纪要").map(\.id) == [v.id])
    #expect(try w.store.search("\" OR *").isEmpty)
    var work = try w.store.draft(w.intent.id)
    work.content.draft = "初始内容"
    work = try w.store.save(work)
    #expect(try w.store.search("初始内容").count == 1)
    work.content.draft = "替换内容"
    work.reason = "用户确认"
    try w.store.commit(work)
    #expect(try w.store.search("初始内容").isEmpty)
    #expect(try w.store.search("替换内容").count == 2)
    #expect(try w.store.search("用户确认").first?.kind == .revision)
}

@Test func portableSnapshotExportsOnlyHistoricalBytesAndNoPartialFilesOnCorruption() throws {
    let w = try Workspace()
    let old = try w.store.register(w.store.files.prepareText("原始材料"), title: "A", source: "测试")
    var draft = try w.store.draft(w.intent.id)
    draft.content.materialVersionIDs = [old.id]
    draft.reason = "V1"
    let saved = try w.store.commit(draft)
    try w.store.renameIntent(w.intent.id, title: "未来标题")
    try w.store.register(w.store.files.prepareText("未来正文"), title: "B", source: "", updating: old.id)
    let folder = w.root.appending(path: "out")
    try w.store.export(revisionID: saved.id).write(to: folder)
    let data = try Data(contentsOf: folder.appending(path: "manifest.json"))
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let manifest = try decoder.decode(ExportManifest.self, from: data)
    #expect(manifest.attachments.count == 1)
    #expect(manifest.drafts.isEmpty)
    #expect(manifest.revisions.first?.content == saved.content)
    #expect(!String(decoding: data, as: UTF8.self).contains("未来"))
    #expect(try Data(contentsOf: folder.appending(path: old.relativePath)) == Data("原始材料".utf8))
    let all = try w.store.export()
    #expect(all.manifest.attachments.count == 2 && all.manifest.drafts.count == 1)
    #expect(throws: StudioError.self) { try all.write(to: folder) }
    let broken = w.root.appending(path: "broken")
    let blob = w.store.files.root.appending(path: old.sha256)
    try FileManager.default.removeItem(at: blob)
    try Data("篡改".utf8).write(to: blob)
    #expect(throws: StudioError.self) { try all.write(to: broken) }
    #expect(!FileManager.default.fileExists(atPath: broken.path))
}

@Test func comparisonTracksMaterialRevisionsAndExactLineChanges() throws {
    let w = try Workspace()
    let a = try w.store.register(w.store.files.prepareText("a"), title: "A", source: "")
    let b = try w.store.register(w.store.files.prepareText("b"), title: "A", source: "", updating: a.id)
    var work = try w.store.draft(w.intent.id)
    work.content.materialVersionIDs = [a.id]
    work.content.prompt = "first\nold\nlast"
    work.reason = "初稿"
    let old = try w.store.commit(work)
    work = try w.store.draft(w.intent.id)
    work.content.materialVersionIDs = [b.id]
    work.content.prompt = "first\nnew\nlast"
    work.reason = "备选"
    let new = try w.store.commit(work)
    let diff = Comparison(old, new, catalog: [a.id:a, b.id:b])
    #expect(diff.materials.count == 1)
    #expect(diff.materials.first?.before == "A · v1")
    #expect(diff.materials.first?.after == "A · v2")
    #expect(diff.sections.first?.lines == ["  first", "− old", "+ new", "  last"])
}
