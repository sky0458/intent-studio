import Foundation

extension StudioStore {
    public func materials() throws -> [MaterialVersion] {
        try db.records("SELECT data FROM material_version ORDER BY rowid DESC")
    }

    public func version(_ id: UUID) throws -> MaterialVersion {
        try db.record("SELECT data FROM material_version WHERE id=?", [id.uuidString])
    }

    public func extracted(_ id: UUID) throws -> String {
        try db.run("SELECT extracted FROM material_version WHERE id=?", [id.uuidString]).first?.first ?? ""
    }

    public func references(to id: UUID) throws -> [Reference] {
        let rows = try db.run("""
            SELECT r.owner,i.data,v.data FROM co_reference r
            LEFT JOIN revision v ON r.owner=v.id
            JOIN intent i ON i.id=coalesce(v.intent,r.owner)
            WHERE r.version=? ORDER BY v.number DESC
            """, [id.uuidString])
        let decoder = JSONDecoder()
        return try rows.map { row in
            let intent = try decoder.decode(Intent.self, from: Data(row[1].utf8))
            let rev = row[2].isEmpty ? nil : try decoder.decode(Revision.self, from: Data(row[2].utf8))
            return Reference(id: rev?.id ?? intent.id, label: intent.title + (rev.map { " · V\($0.number)" } ?? " · 工作稿"),
                             intentID: intent.id, revisionID: rev?.id)
        }
    }

    /// Creating a version has no side effect on any intent, draft, or previous material.
    @discardableResult
    public func register(_ original: Original, title: String, source: String, updating previousID: UUID? = nil) throws -> MaterialVersion {
        try db.transaction {
            let previous = try previousID.map { try version($0) }
            let material = previous?.materialID ?? UUID()
            let number = try nextNumber("SELECT coalesce(max(number),0)+1 FROM material_version WHERE material=?", material)
            let record = MaterialVersion(
                id: UUID(), materialID: material, number: number, title: try previous?.title ?? title.required("材料名称"),
                filename: original.name, source: source.trimmed, kind: original.kind, sha256: original.digest,
                byteCount: original.size, created: Date()
            )
            try db.run("INSERT INTO material_version VALUES(?,?,?,?,?)",
                       [record.id.uuidString, material.uuidString, String(number), db.json(record), original.extracted])
            try index(id: record.id, kind: .material, intent: nil, title: record.displayName,
                      body: [record.filename, record.source, original.extracted].joined(separator: "\n"))
            return record
        }
    }

    public func resolve(_ content: Composition) throws -> [MaterialVersion] {
        let records = try content.materialVersionIDs.map { try version($0) }
        guard Set(records.map(\.materialID)).count == records.count else {
            throw StudioError.invalid("每份材料只能选择一个具体版本。")
        }
        return records
    }

    public func attaching(_ id: UUID, to content: Composition) throws -> Composition {
        let materials = try resolve(content)
        let selection = try version(id)
        var result = content
        if let index = materials.firstIndex(where: { $0.materialID == selection.materialID }) {
            result.materialVersionIDs[index] = id
        } else {
            result.materialVersionIDs.append(id)
        }
        return result
    }
}
