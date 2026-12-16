import Foundation

extension StudioStore {
    public func handoffs(_ intentID: UUID) throws -> [HandoffManifest] {
        try db.records("SELECT manifest FROM handoff_run WHERE intent=? ORDER BY rowid DESC", [intentID.uuidString])
    }

    public func handoff(_ runID: UUID) throws -> HandoffRun {
        let rows = try db.run("SELECT manifest,request FROM handoff_run WHERE id=?", [runID.uuidString])
        guard let row = rows.first else { throw StudioError.missing }
        return try decodeHandoff(row)
    }

    private func decodeHandoff(_ row: [String]) throws -> HandoffRun {
        let manifest = try JSONDecoder().decode(HandoffManifest.self, from: Data(row[0].utf8))
        let run = HandoffRun(manifest: manifest, request: row[1])
        try run.verify()
        return run
    }

    func allHandoffs() throws -> [HandoffRun] {
        try db.run("SELECT manifest,request FROM handoff_run ORDER BY rowid").map(decodeHandoff)
    }

    public func receipts(_ runID: UUID) throws -> [HandoffReceipt] {
        try db.records("SELECT data FROM handoff_receipt WHERE run=? ORDER BY rowid DESC", [runID.uuidString])
    }

    public func receipt(_ id: UUID) throws -> HandoffReceipt {
        try db.record("SELECT data FROM handoff_receipt WHERE id=?", [id.uuidString])
    }

    @discardableResult
    public func saveHandoff(_ preview: HandoffPreview) throws -> HandoffRun {
        let run = preview.run
        try run.verify()
        let manifest = run.manifest
        let anchor = try revision(manifest.revisionID)
        let selected = Set(manifest.materials.map(\.id))
        guard anchor.intentID == manifest.intentID, anchor.number == manifest.revisionNumber,
              selected.count == manifest.materials.count,
              Set(anchor.content.materialVersionIDs).isSuperset(of: selected) else {
            throw StudioError.invalid("无法把此交接保存到当前工作空间。")
        }

        try db.transaction {
            // A double press saves one immutable copy of this preview, not duplicate attempts.
            if let row = try db.run("SELECT manifest,request FROM handoff_run WHERE id=?", [run.id.uuidString]).first {
                guard try decodeHandoff(row) == run else { throw StudioError.damaged("交接编号冲突") }
                return
            }
            try db.run("INSERT INTO handoff_run VALUES(?,?,?,?,?)",
                       [run.id.uuidString, manifest.intentID.uuidString, manifest.revisionID.uuidString,
                        db.json(manifest), run.request])
            try index(id: run.id, kind: .handoff, intent: manifest.intentID,
                      title: "\(manifest.title) · V\(manifest.revisionNumber) · \(manifest.purpose.label)",
                      body: manifest.focus)
        }
        return run
    }

    public func addReceipt(runID: UUID, input: ReceiptInput) throws -> HandoffReceipt {
        let run = try handoff(runID)
        let source = try input.source.required("人工登记的来源")
        guard source.utf8.count <= 512, input.reference.utf8.count <= 4_096,
              input.observedTools.utf8.count <= 1_048_576, input.sentText.utf8.count <= 4_194_304,
              input.result.utf8.count <= 4_194_304 else { throw StudioError.invalid("登记内容过长。") }
        _ = try input.result.required("结果正文")
        let actual: String?
        let digest: String?
        switch input.sentInput {
        case .unknown: actual = nil; digest = nil
        case .matchesPrepared: actual = nil; digest = run.manifest.requestSHA256
        case .changedText:
            _ = try input.sentText.required("实际发送文本")
            actual = input.sentText
            digest = textDigest(input.sentText)
        }
        let record = HandoffReceipt(
            id: UUID(), runID: runID, source: source, reference: input.reference.trimmed, sentInput: input.sentInput,
            sentText: actual, sentTextSHA256: digest, observedTools: input.observedTools,
            result: input.result, created: Date()
        )
        try db.transaction {
            try db.run("INSERT INTO handoff_receipt VALUES(?,?,?)", [record.id.uuidString, runID.uuidString, db.json(record)])
            try index(id: record.id, kind: .receipt, intent: run.manifest.intentID,
                      title: "\(run.manifest.title) · 外部结果 · \(source)",
                      body: [record.result, source, record.reference].joined(separator: "\n"))
        }
        return record
    }

    /// Adopt exactly a result passage while preserving its immutable source. Once per receipt in a draft.
    public func adoptReceipt(_ receiptID: UUID, title: String, excerpt: String, selected: Bool,
                             into working: WorkingDraft) throws -> HandoffAdoption {
        let source = try receipt(receiptID)
        let run = try handoff(source.runID)
        guard run.manifest.intentID == working.intentID else {
            throw StudioError.invalid("不可把外部结果自动写进其他需求。")
        }
        _ = try excerpt.required("原文片段")
        guard excerpt.utf8.count <= 262_144, source.result.range(of: excerpt, options: .literal) != nil else {
            throw StudioError.invalid("请粘贴结果正文中的连续原文片段（最多 256 KiB）。")
        }
        return try db.transaction {
            try check(working)
            if working.content.notes.contains(where: { $0.receiptOrigin?.receiptID == receiptID }) {
                return HandoffAdoption(draft: working, inserted: false)
            }
            var entry = ContextNote()
            entry.title = try title.required("摘录标题")
            entry.body = excerpt
            entry.selected = selected
            entry.receiptOrigin = ReceiptOrigin(runID: run.id, receiptID: receiptID,
                                               revisionNumber: run.manifest.revisionNumber, source: source.source)
            var next = working
            next.content.notes.append(entry)
            next.generation += 1
            next.updated = Date()
            try write(next, title: intent(next.intentID).title)
            return HandoffAdoption(draft: next, inserted: true)
        }
    }
}
