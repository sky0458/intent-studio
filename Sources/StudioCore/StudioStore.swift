import Foundation

/// A session owns one SQLite connection. Reopen at the same root for background readers.
public final class StudioStore {
    public let root: URL
    public let files: BlobStore
    let db: SQLite

    public static var defaultRoot: URL {
        URL.applicationSupportDirectory.appending(path: "IntentStudio", directoryHint: .isDirectory)
    }

    public init(root: URL = StudioStore.defaultRoot) throws {
        self.root = root
        try BlobStore.makeDirectory(root)
        files = try BlobStore(root: root.appending(path: "blobs", directoryHint: .isDirectory))
        db = try SQLite(root.appending(path: "workspace.sqlite"))
        try db.prepareSchema()
    }

    public func projects() throws -> [Project] {
        try db.records("SELECT data FROM project ORDER BY rowid")
    }

    public func intents() throws -> [Intent] {
        try db.records("SELECT data FROM intent ORDER BY rowid DESC")
    }

    public func intent(_ id: UUID) throws -> Intent {
        try db.record("SELECT data FROM intent WHERE id=?", [id.uuidString])
    }

    public func draft(_ intentID: UUID) throws -> WorkingDraft {
        try db.record("SELECT data FROM draft WHERE intent=?", [intentID.uuidString])
    }

    public func history(_ intentID: UUID) throws -> [Revision] {
        try db.records("SELECT data FROM revision WHERE intent=? ORDER BY number DESC", [intentID.uuidString])
    }

    public func revision(_ id: UUID) throws -> Revision {
        try db.record("SELECT data FROM revision WHERE id=?", [id.uuidString])
    }

    @discardableResult
    public func createProject(_ name: String) throws -> Project {
        let project = Project(id: UUID(), name: try name.required("项目名"))
        try db.run("INSERT INTO project VALUES(?,?)", [project.id.uuidString, db.json(project)])
        return project
    }

    @discardableResult
    public func createIntent(_ title: String, in projectID: UUID) throws -> Intent {
        let item = Intent(id: UUID(), projectID: projectID, title: try title.required("需求名"))
        let initial = WorkingDraft(intentID: item.id, generation: 0, updated: Date(), content: .init(), reason: "")
        try db.transaction {
            try db.run("INSERT INTO intent VALUES(?,?,?)", [item.id.uuidString, projectID.uuidString, db.json(item)])
            try write(initial, title: item.title)
        }
        return item
    }

    public func renameIntent(_ id: UUID, title: String) throws {
        try db.transaction {
            var item = try intent(id)
            item.title = try title.required("需求名")
            try db.run("UPDATE intent SET data=? WHERE id=?", [db.json(item), id.uuidString])
            try write(draft(id), title: item.title)
        }
    }

    public func renameProject(_ id: UUID, name: String) throws {
        let project = Project(id: id, name: try name.required("项目名"))
        try db.run("UPDATE project SET data=? WHERE id=?", [db.json(project), id.uuidString])
    }

    /// The mutable buffer is always separate. Never create revisions during ordinary editing.
    @discardableResult
    public func save(_ draft: WorkingDraft) throws -> WorkingDraft {
        try db.transaction {
            try check(draft)
            var next = draft
            next.generation += 1
            next.updated = Date()
            try write(next, title: intent(draft.intentID).title)
            return next
        }
    }

    @discardableResult
    public func commit(_ draft: WorkingDraft, author: String = "我") throws -> Revision {
        try db.transaction {
            try check(draft)
            let saved = try snapshot(draft, author: author)
            try write(continued(from: saved, generation: draft.generation + 1), title: saved.title)
            return saved
        }
    }

    /// If the work in progress diverges, checkpoint it atomically before restoring the selected version.
    @discardableResult
    public func continueFrom(_ id: UUID, replacing current: WorkingDraft, author: String = "我") throws -> WorkingDraft {
        try db.transaction {
            try check(current)
            let target = try revision(id)
            guard target.intentID == current.intentID else { throw StudioError.invalid("不能跨需求继续编辑。") }
            let previous = try current.parentID.map { try revision($0).content } ?? Composition()
            if previous != current.content || !current.reason.trimmed.isEmpty {
                var checkpoint = current
                if checkpoint.reason.trimmed.isEmpty { checkpoint.reason = "切换至 V\(target.number) 前的工作稿" }
                _ = try snapshot(checkpoint, author: author, allowEmpty: true)
            }
            let next = continued(from: target, generation: current.generation + 1)
            try write(next, title: intent(current.intentID).title)
            return next
        }
    }

    public func setBaseline(_ id: UUID, for intentID: UUID) throws {
        try db.transaction {
            guard try revision(id).intentID == intentID else { throw StudioError.invalid("基线必须属于此需求。") }
            var item = try intent(intentID)
            item.baselineID = id
            try db.run("UPDATE intent SET data=? WHERE id=?", [db.json(item), intentID.uuidString])
        }
    }

    private func check(_ incoming: WorkingDraft) throws {
        let current = try draft(incoming.intentID)
        guard current.generation == incoming.generation, current.parentID == incoming.parentID else { throw StudioError.stale }
        _ = try resolve(incoming.content)
    }

    private func write(_ draft: WorkingDraft, title: String) throws {
        let id = draft.intentID.uuidString
        try db.run("""
            INSERT INTO draft VALUES(?,?) ON CONFLICT(intent) DO UPDATE SET data=excluded.data
            """, [id, db.json(draft)])
        try index(id: draft.intentID, kind: .draft, intent: draft.intentID,
                  title: title, body: draft.content.searchable + "\n" + draft.reason)
        try db.run("DELETE FROM co_reference WHERE owner=?", [id])
        try link(draft.content, owner: draft.intentID)
    }

    private func snapshot(_ current: WorkingDraft, author: String, allowEmpty: Bool = false) throws -> Revision {
        guard allowEmpty || !current.content.isEmpty else { throw StudioError.invalid("先写下想法或引用一份材料。") }
        let item = try intent(current.intentID)
        let project: Project = try db.record("SELECT data FROM project WHERE id=?", [item.projectID.uuidString])
        let number = try nextNumber("SELECT coalesce(max(number),0)+1 FROM revision WHERE intent=?", item.id)
        let result = Revision(
            id: UUID(), number: number, intentID: item.id, title: item.title, project: project.name,
            parentID: current.parentID, author: try author.required("署名"), reason: try current.reason.required("修改原因"),
            created: Date(), content: current.content
        )
        try db.run("INSERT INTO revision VALUES(?,?,?,?)",
                   [result.id.uuidString, item.id.uuidString, String(number), db.json(result)])
        try link(result.content, owner: result.id)
        try index(id: result.id, kind: .revision, intent: item.id, title: "\(item.title) · V\(number)",
                  body: result.content.searchable + "\n" + result.reason + "\n" + result.author)
        return result
    }

    private func continued(from value: Revision, generation: Int) -> WorkingDraft {
        WorkingDraft(intentID: value.intentID, generation: generation, parentID: value.id,
                     updated: Date(), content: value.content, reason: "")
    }

    private func link(_ content: Composition, owner: UUID) throws {
        for id in content.materialVersionIDs {
            try db.run("INSERT INTO co_reference VALUES(?,?)", [owner.uuidString, id.uuidString])
        }
    }

    func nextNumber(_ sql: String, _ id: UUID) throws -> Int {
        guard let text = try db.run(sql, [id.uuidString]).first?.first, let number = Int(text) else {
            throw StudioError.database("无法分配版本号")
        }
        return number
    }
}

extension StudioStore {
    public func lastIntentID() throws -> UUID? {
        let value = try db.run("SELECT value FROM preference WHERE key='lastIntent'").first?.first
        return value.flatMap { UUID(uuidString: $0) }
    }

    public func setLastIntent(_ id: UUID) throws {
        try db.run("INSERT OR REPLACE INTO preference VALUES('lastIntent', ?)", [id.uuidString])
    }
}
