import Foundation

extension SQLite {
    func prepareSchema() throws {
        try transaction {
            let version = try run("PRAGMA user_version").first?.first
            guard version == "0" || version == "1" else {
                throw StudioError.database("此工作空间需要更新版本的 Intent Studio")
            }
            guard version == "0" else { return }
            try execute("""
            CREATE TABLE preference (key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL);
            CREATE TABLE project (id TEXT PRIMARY KEY NOT NULL, data TEXT NOT NULL);
            CREATE TABLE intent (
                id TEXT PRIMARY KEY NOT NULL, project TEXT NOT NULL REFERENCES project(id), data TEXT NOT NULL
            );
            CREATE TABLE material_version (
                id TEXT PRIMARY KEY NOT NULL, material TEXT NOT NULL, number INTEGER NOT NULL,
                data TEXT NOT NULL, extracted TEXT NOT NULL, UNIQUE(material, number)
            );
            CREATE TABLE revision (
                id TEXT PRIMARY KEY NOT NULL, intent TEXT NOT NULL REFERENCES intent(id),
                number INTEGER NOT NULL, data TEXT NOT NULL, UNIQUE(intent, number)
            );
            CREATE TABLE draft (
                intent TEXT PRIMARY KEY NOT NULL REFERENCES intent(id), data TEXT NOT NULL
            );
            CREATE TABLE co_reference (
                owner TEXT NOT NULL, version TEXT NOT NULL REFERENCES material_version(id),
                PRIMARY KEY(owner, version)
            );
            CREATE INDEX ref_version ON co_reference(version);
            CREATE TABLE search_slot (slot INTEGER PRIMARY KEY, id TEXT UNIQUE NOT NULL);
            CREATE VIRTUAL TABLE lookup USING fts5(
                id UNINDEXED, kind UNINDEXED, intent UNINDEXED, title, body, tokenize='trigram'
            );
            CREATE TRIGGER revision_fixed BEFORE UPDATE ON revision BEGIN SELECT RAISE(ABORT,'fixed revision'); END;
            CREATE TRIGGER revision_keep BEFORE DELETE ON revision BEGIN SELECT RAISE(ABORT,'fixed revision'); END;
            CREATE TRIGGER material_fixed BEFORE UPDATE ON material_version BEGIN SELECT RAISE(ABORT,'fixed original'); END;
            CREATE TRIGGER material_keep BEFORE DELETE ON material_version BEGIN SELECT RAISE(ABORT,'fixed original'); END;
            PRAGMA user_version = 1;
            """)
        }
    }
}
