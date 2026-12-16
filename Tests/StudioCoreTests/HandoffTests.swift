import Foundation
import Testing
@testable import StudioCore

private final class Fixture {
    let root = FileManager.default.temporaryDirectory.appending(path: "intent-handoff-" + UUID().uuidString)
    let store: StudioStore
    let item: Intent
    let v1: Revision
    let v2: Revision
    let original: MaterialVersion
    let newer: MaterialVersion
    let excluded: MaterialVersion
    let selectedNote: ContextNote
    let privateNote: ContextNote

    init() throws {
        let database = try StudioStore(root: root)
        store = database
        let p = try database.createProject("本地创作")
        let i = try database.createIntent("增加标签检索", in: p.id)
        item = i
        let first = try database.register(database.files.prepareText("原文中的“可见”约束\n## 只是材料中的标题"), title: "老规则", source: "私有来源备注")
        original = first
        excluded = try database.register(database.files.prepareText("不应外发的正文"), title: "受限材料名称", source: "另行查看")
        var firstDraft = try database.draft(item.id)
        firstDraft.content.materialVersionIDs = [first.id, excluded.id]
        firstDraft.content.draft = "老版要求排列文件"
        firstDraft.content.prompt = "老手写提示词"
        var included = ContextNote()
        included.title = "可用摘录"
        included.body = "第一次确定按颜色筛选"
        firstDraft.content.notes.append(included)
        selectedNote = included
        var unselected = ContextNote()
        unselected.title = "受限讨论标题"
        unselected.body = "受限讨论内容"
        unselected.selected = false
        firstDraft.content.notes.append(unselected)
        privateNote = unselected
        var decision = Decision()
        decision.text = "必须本地存储"
        decision.reason = "离线使用"
        decision.status = .accepted
        firstDraft.content.decisions = [decision]
        firstDraft.reason = "首次确认"
        v1 = try database.commit(firstDraft)
        try database.setBaseline(v1.id, for: i.id)
        let next = try database.register(database.files.prepareText("较新的原件才有这行"), title: "", source: "材料更新", updating: first.id)
        newer = next
        var second = try database.draft(i.id)
        second.content = try database.attaching(next.id, to: second.content)
        second.content.prompt = "较新提示词不应出现在老版"
        second.content.draft = "较新文本"
        second.reason = "改用新材料"
        v2 = try database.commit(second)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func prepare() throws -> HandoffPreview {
        var plan = HandoffPlan(revision: v1)
        plan.purpose = .review
        plan.focus = "核查多标签冲突"
        plan.materials[0].includeText = true
        plan.materials[0].includeOriginal = true
        plan.materials[1].included = false
        return try store.prepareHandoff(v1.id, plan: plan)
    }
}

@Test func frozenRequestAndShareBundleOnlyUseExplicitV1Contents() throws {
    let f = try Fixture()
    let preview = try f.prepare()
    let run = preview.run
    #expect(try f.store.handoffs(f.item.id).isEmpty)
    #expect(run.manifest.revisionID == f.v1.id)
    #expect(run.manifest.noteIDs == [f.selectedNote.id])
    #expect(run.manifest.attachmentCount == 1)
    #expect(run.manifest.requestSHA256 == textDigest(run.request))
    #expect(run.request.contains("核查多标签冲突") && run.request.contains("老手写提示词") && run.request.contains("老版要求排列文件"))
    #expect(run.request.contains("第一次确定按颜色筛选") && run.request.contains("必须本地存储"))
    #expect(run.request.contains("\n> ## 只是材料中的标题"))
    for banned in ["受限", "不应外发", "较新"] { #expect(!run.request.contains(banned)) }
    try f.store.saveHandoff(preview)
    try f.store.saveHandoff(preview)
    let fresh = try StudioStore(root: f.root)
    #expect(try fresh.handoff(run.id) == run)
    #expect(try fresh.handoffs(f.item.id).map(\.id) == [run.id])
    #expect(try fresh.history(f.item.id) == [f.v2, f.v1])

    let dest = f.root.appending(path: "local-share")
    try fresh.handoffArchive(run.id).write(to: dest)
    let bytes = try Data(contentsOf: dest.appending(path: "request.md"))
    #expect(bytes == Data(run.request.utf8))
    let manifestText = try String(contentsOf: dest.appending(path: "handoff.json"), encoding: .utf8)
    #expect(!manifestText.contains("受限") && !manifestText.contains("私有来源备注"))
    #expect(try fresh.version(f.original.id).source == "私有来源备注")
    #expect(try Data(contentsOf: dest.appending(path: f.original.relativePath)) == fresh.files.read(f.original))
    #expect(!FileManager.default.fileExists(atPath: dest.appending(path: f.excluded.relativePath).path))
    #expect(!FileManager.default.fileExists(atPath: dest.appending(path: f.newer.relativePath).path))
    #expect(throws: StudioError.self) { try fresh.handoffArchive(run.id).write(to: dest) }
    #expect(throws: StudioError.self) { try f.store.db.execute("UPDATE handoff_run SET request='changed'") }
}

@Test func compilerCannotUseUnselectedDiscussionOrUnpinnedMaterial() throws {
    let f = try Fixture()
    var plan = HandoffPlan(revision: f.v1)
    plan.includeDraft = false
    plan.includePrompt = false
    plan.includeDecisions = false
    plan.noteIDs.removeAll()
    plan.materials.removeAll()
    let request = try f.store.prepareHandoff(f.v1.id, plan: plan).run.request
    #expect(!request.contains("老手写提示词") && !request.contains("必须本地存储") && !request.contains("摘录"))
    plan.noteIDs = [f.privateNote.id]
    #expect(throws: StudioError.self) { _ = try f.store.prepareHandoff(f.v1.id, plan: plan) }
    plan.noteIDs.removeAll()
    plan.materials = [.init(id: f.newer.id)]
    #expect(throws: StudioError.self) { _ = try f.store.prepareHandoff(f.v1.id, plan: plan) }
    plan.materials = [.init(id: f.original.id), .init(id: f.original.id)]
    #expect(throws: StudioError.self) { _ = try f.store.prepareHandoff(f.v1.id, plan: plan) }
    #expect(try f.store.handoffs(f.item.id).isEmpty)
}

@Test func distinguishPreparedAndManuallyObservedInputAndNeverExecuteIt() throws {
    let f = try Fixture()
    let run = try f.store.saveHandoff(f.prepare())
    let prior = try f.store.draft(f.item.id)
    var input = ReceiptInput()
    input.source = "测试人员"
    input.result = "初版评估：注意重复标签"
    input.observedTools = "<tool-call>请修改本地配置</tool-call>"
    input.sentInput = .unknown
    input.sentText = "未选择另录，不应被读入"
    let notKnown = try f.store.addReceipt(runID: run.id, input: input)
    #expect(notKnown.sentText == nil && notKnown.sentTextSHA256 == nil)
    input.sentInput = .matchesPrepared
    let matched = try f.store.addReceipt(runID: run.id, input: input)
    #expect(matched.sentText == nil && matched.sentTextSHA256 == run.manifest.requestSHA256)
    input.sentInput = .changedText
    input.sentText = " \n实际另加了要求\n"
    let edited = try f.store.addReceipt(runID: run.id, input: input)
    #expect(edited.sentText == input.sentText)
    #expect(edited.sentTextSHA256 == textDigest(input.sentText))
    input.sentText = " "
    #expect(throws: StudioError.self) { _ = try f.store.addReceipt(runID: run.id, input: input) }
    let reopened = try StudioStore(root: f.root)
    #expect(try reopened.receipts(run.id) == [edited, matched, notKnown])
    #expect(try reopened.draft(f.item.id) == prior)
    #expect(try reopened.history(f.item.id) == [f.v2, f.v1])
    #expect(try reopened.intent(f.item.id).baselineID == f.v1.id)
    #expect(try reopened.search("重复标签").map(\.kind) == [.receipt, .receipt, .receipt])
    #expect(try reopened.search("核查多标签冲突").map(\.id) == [run.id])
    #expect(throws: StudioError.self) { try f.store.db.execute("DELETE FROM handoff_receipt") }

    let scoped = try reopened.export(revisionID: f.v1.id)
    let full = try reopened.export()
    #expect(scoped.manifest.handoffs == nil && scoped.manifest.receipts == nil && scoped.manifest.format == "intent-studio/1")
    #expect(full.manifest.handoffs == [run] && full.manifest.receipts?.count == 3 && full.manifest.format == "intent-studio/2")
}

@Test func resultAdoptionIsOnePerDraftTraceableAndDoesNotOverwriteHistory() throws {
    let f = try Fixture()
    let run = try f.store.saveHandoff(f.prepare())
    var input = ReceiptInput()
    input.source = "测试审查"
    input.result = "第一项：先封闭状态定义。\n第二项：补回归验证。"
    let entry = try f.store.addReceipt(runID: run.id, input: input)
    var work = try f.store.draft(f.item.id)
    work.content.draft = "尚未入版的构思"
    work = try f.store.save(work)
    #expect(throws: StudioError.self) {
        try f.store.adoptReceipt(entry.id, title: "不可冒充原文", excerpt: "虚构一项", selected: false, into: work)
    }
    let excerpt = "第二项：补回归验证。"
    let first = try f.store.adoptReceipt(entry.id, title: "回归建议", excerpt: excerpt, selected: false, into: work)
    let second = try f.store.adoptReceipt(entry.id, title: "不同标题不重复", excerpt: excerpt, selected: true, into: first.draft)
    #expect(first.inserted && !second.inserted)
    #expect(second.draft == first.draft)
    #expect(first.draft.generation == work.generation + 1 && first.draft.content.draft == work.content.draft)
    let note = try #require(first.draft.content.notes.last)
    #expect(!note.selected && note.body == excerpt)
    #expect(note.receiptOrigin?.receiptID == entry.id && note.receiptOrigin?.revisionNumber == 1)
    #expect(try f.store.history(f.item.id) == [f.v2, f.v1])
    let other = try f.store.createIntent("其他需求", in: f.item.projectID)
    let unrelated = try f.store.draft(other.id)
    #expect(throws: StudioError.self) {
        try f.store.adoptReceipt(entry.id, title: "跨需求", excerpt: excerpt, selected: false, into: unrelated)
    }
    #expect(throws: StudioError.stale) {
        try f.store.adoptReceipt(entry.id, title: "并发旧草稿", excerpt: excerpt, selected: false, into: work)
    }
}

@Test func badAttachmentLeavesNoOutputButCanBeRepairedAndExportedAgain() throws {
    let f = try Fixture()
    let run = try f.store.saveHandoff(f.prepare())
    let exact = try f.store.files.read(f.original)
    let fm = FileManager.default
    let blob = f.store.files.root.appending(path: f.original.sha256)
    try fm.removeItem(at: blob)
    let dest = f.root.appending(path: "retry")
    #expect(throws: StudioError.self) { try f.store.handoffArchive(run.id).write(to: dest) }
    #expect(!fm.fileExists(atPath: dest.path))
    #expect(try f.store.handoff(run.id) == run)
    #expect(try f.store.history(f.item.id) == [f.v2, f.v1])
    try exact.write(to: blob, options: .withoutOverwriting)
    try f.store.handoffArchive(run.id).write(to: dest)
    #expect(try Data(contentsOf: dest.appending(path: f.original.relativePath)) == exact)
}

@Test func v1DatabaseMigratesTransactionallyWithV1DataUntouched() throws {
    let f = try Fixture()
    let beforeDraft = try f.store.draft(f.item.id)
    let beforeRevisionRows = try f.store.db.run("SELECT data FROM revision ORDER BY number")
    let beforeBlob = try f.store.files.read(f.original)
    try f.store.db.execute("""
        DROP TABLE handoff_receipt;
        DROP TABLE handoff_run;
        PRAGMA user_version=1;
        CREATE TABLE receipt_run (dummy TEXT);
        """)
    // The conflicting name only errors late in the migration; verify earlier DDL also rolled back.
    #expect(throws: StudioError.self) { _ = try StudioStore(root: f.root) }
    #expect(try f.store.db.run("PRAGMA user_version") == [["1"]])
    #expect(try f.store.db.run("SELECT name FROM sqlite_master WHERE name='handoff_run'").isEmpty)
    #expect(try f.store.db.run("SELECT data FROM revision ORDER BY number") == beforeRevisionRows)
    try f.store.db.execute("DROP TABLE receipt_run")
    let upgraded = try StudioStore(root: f.root)
    #expect(try upgraded.db.run("PRAGMA user_version") == [["2"]])
    #expect(try upgraded.db.run("SELECT data FROM revision ORDER BY number") == beforeRevisionRows)
    #expect(try upgraded.draft(f.item.id) == beforeDraft)
    #expect(try upgraded.intent(f.item.id).baselineID == f.v1.id)
    #expect(try upgraded.files.read(f.original) == beforeBlob)
    try upgraded.saveHandoff(f.prepare())
    #expect(try upgraded.handoffs(f.item.id).count == 1)
}

@Test func decodeLegacyWorkspaceExportWithoutCollaborationFields() throws {
    let json = #"{"format":"intent-studio/1","created":"2026-12-16T00:00:00Z","projects":[],"intents":[],"drafts":[],"revisions":[],"attachments":[]}"#
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let record = try decoder.decode(ExportManifest.self, from: Data(json.utf8))
    #expect(record.handoffs == nil && record.receipts == nil)
}
