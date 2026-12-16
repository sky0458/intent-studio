import AppKit
import Foundation
import StudioCore

extension StudioSession {
    var activeReceipt: HandoffReceipt? { handoffReceipts.first { $0.id == receiptID } }

    func showHandoffs(runID: UUID? = nil, resultID: UUID? = nil) throws {
        guard let current else { throw StudioError.missing }
        try flush()
        let rows = try store.handoffs(current.id)
        let pick: HandoffManifest?
        if let runID {
            guard let row = rows.first(where: { $0.id == runID }) else { throw StudioError.missing }
            pick = row
        } else { pick = rows.first }
        let run = try pick.map { try store.handoff($0.id) }
        let results = try run.map { try store.receipts($0.id) } ?? []
        if let resultID, !results.contains(where: { $0.id == resultID }) { throw StudioError.missing }
        handoffList = rows
        activeHandoff = run
        handoffReceipts = results
        receiptID = resultID ?? results.first?.id
        page = .collaboration
        query = ""
    }

    func compile(_ id: UUID, plan: HandoffPlan) async throws -> HandoffPreview {
        let root = store.root
        return try await Task.detached {
            try StudioStore(root: root).prepareHandoff(id, plan: plan)
        }.value
    }

    func archive(_ preview: HandoffPreview) throws {
        try flush()
        let run = try store.saveHandoff(preview)
        try showHandoffs(runID: run.id)
        notify("已保存准备记录 · 未发送")
    }

    @discardableResult
    func record(runID: UUID, input: ReceiptInput) throws -> HandoffReceipt {
        guard activeHandoff?.id == runID else { throw StudioError.missing }
        let result = try store.addReceipt(runID: runID, input: input)
        try showHandoffs(runID: runID, resultID: result.id)
        notify("已登记外部结果 · 未修改工作稿")
        return result
    }

    func isAdopted(_ receiptID: UUID) -> Bool {
        draft?.content.notes.contains(where: { $0.receiptOrigin?.receiptID == receiptID }) == true
    }

    @discardableResult
    func adopt(result: HandoffReceipt, title: String, excerpt: String, selected: Bool) throws -> Bool {
        try flush()
        guard let draft else { throw StudioError.missing }
        let value = try store.adoptReceipt(result.id, title: title, excerpt: excerpt, selected: selected, into: draft)
        // Reload from the committed working buffer, not from a historical snapshot.
        try select(value.draft.intentID)
        notify(value.inserted ? "已摘录到工作稿 · 历史版本未变" : "此结果已回流到工作稿 · 未重复添加")
        return value.inserted
    }

    func copyHandoff(_ run: HandoffRun) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(run.request, forType: .string)
        notify("已复制请求文本 · 不含附件 · 未发送")
    }

    func exportHandoff(_ run: HandoffRun) {
        let panel = NSOpenPanel()
        panel.canCreateDirectories = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "保存交接包"
        panel.message = "仅包含准备的请求和 \(run.manifest.attachmentCount) 份选定原件；不包含外部结果或其他版本。"
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        let folder = parent.appending(path: "Handoff-V\(run.manifest.revisionNumber)-\(run.id.uuidString.prefix(8))")
        runJob(out: folder, runID: run.id)
    }

    private func runJob(out: URL, runID: UUID) {
        run("检验并保存交接包") {
            try await self.writeHandoff(runID, to: out)
            self.notify("已保存交接包 · 未发送")
            NSWorkspace.shared.activateFileViewerSelecting([out])
        }
    }

    func writeHandoff(_ id: UUID, to folder: URL) async throws {
        let root = store.root
        try await Task.detached {
            try StudioStore(root: root).handoffArchive(id).write(to: folder)
        }.value
    }
}
