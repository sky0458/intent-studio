import Foundation

extension StudioStore {
    func index(id: UUID, kind: Match.Kind, intent: UUID?, title: String, body: String) throws {
        let key = id.uuidString
        try db.run("INSERT OR IGNORE INTO search_slot(id) VALUES(?)", [key])
        try db.run("""
            INSERT OR REPLACE INTO lookup(rowid,id,kind,intent,title,body)
            SELECT slot, ?, ?, ?, ?, ? FROM search_slot WHERE id=?
            """, [key, kind.rawValue, intent?.uuidString, title, body, key])
    }

    /// Literal phrases, not an FTS expression supplied by a user. Trigrams support unsegmented Chinese.
    public func search(_ query: String, limit: Int = 80) throws -> [Match] {
        let term = String(query.trimmed.prefix(256))
        guard !term.isEmpty else { return [] }
        let size = String(max(1, min(limit, 500)))
        let rows: [[String]]
        if term.unicodeScalars.count >= 3 {
            let literal = "\"" + term.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            rows = try db.run("""
                SELECT id,kind,intent,title,snippet(lookup,4,'','','…',40) FROM lookup
                WHERE lookup MATCH ? ORDER BY rank LIMIT ?
                """, [literal, size])
        } else {
            rows = try db.run("""
                SELECT id,kind,intent,title,substr(body,max(1,instr(lower(body),lower(?))-12),48)
                FROM lookup WHERE instr(lower(title),lower(?)) OR instr(lower(body),lower(?))
                ORDER BY rowid DESC LIMIT ?
                """, [term, term, term, size])
        }
        return rows.compactMap { row in
            guard let id = UUID(uuidString: row[0]), let kind = Match.Kind(rawValue: row[1]) else { return nil }
            return Match(id: id, intentID: UUID(uuidString: row[2]), kind: kind, title: row[3],
                         excerpt: row[4].replacingOccurrences(of: "\n", with: " ").trimmed)
        }
    }
}
