import Foundation

public struct ExportManifest: Codable, Sendable {
    public struct Attachment: Codable, Sendable {
        public let version: MaterialVersion
        public let path: String
    }

    public let format: String
    public let created: Date
    public let projects: [Project]
    public let intents: [Intent]
    public let drafts: [WorkingDraft]
    public let revisions: [Revision]
    public let attachments: [Attachment]
}

public struct ExportBundle: Sendable {
    public let manifest: ExportManifest
    let files: BlobStore

    /// Write into a private sibling first; a missing or modified original leaves no partial output.
    public func write(to destination: URL) throws {
        let fm = FileManager.default
        guard destination.isFileURL, !fm.fileExists(atPath: destination.path) else {
            throw StudioError.invalid("请为导出选择新的本地文件夹。")
        }
        let staging = destination.deletingLastPathComponent().appending(path: ".intent-\(UUID().uuidString)")
        try BlobStore.makeDirectory(staging)
        defer { try? fm.removeItem(at: staging) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(manifest).write(to: staging.appending(path: "manifest.json"))
        var byID = [UUID: MaterialVersion]()
        for item in manifest.attachments {
            let name = item.version.filename
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
                throw StudioError.invalid("附件名称无效")
            }
            let output = staging.appending(path: item.path)
            try BlobStore.makeDirectory(output.deletingLastPathComponent())
            try files.copy(item.version, to: output)
            byID[item.version.id] = item.version
        }
        let titles = Dictionary(uniqueKeysWithValues: manifest.intents.map { ($0.id, $0.title) })
        func write(_ text: String, for id: UUID, name: String) throws {
            let folder = staging.appending(path: id.uuidString, directoryHint: .isDirectory)
            try BlobStore.makeDirectory(folder)
            try text.write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
        }
        for draft in manifest.drafts {
            let text = "# \(titles[draft.intentID] ?? "") · 工作稿\n\n\(draft.reason)\n\n"
            try write(text + draft.content.markdown(materials: byID), for: draft.intentID, name: "Working.md")
        }
        for revision in manifest.revisions {
            let text = """
            # \(revision.title) · V\(revision.number)

            \(revision.project) · \(revision.created.ISO8601Format()) · \(revision.author)
            父版本 ID：\(revision.parentID?.uuidString ?? "无")

            \(revision.reason)

            """
            try write(text + "\n" + revision.content.markdown(materials: byID),
                      for: revision.intentID, name: "V\(revision.number).md")
        }
        try fm.moveItem(at: staging, to: destination)
    }
}

extension Composition {
    public func markdown(materials: [UUID: MaterialVersion], extracts: [UUID: String] = [:]) -> String {
        var blocks = ["## 需求草稿\n\n\(draft)", "## Prompt\n\n\(prompt)"]
        if !materialVersionIDs.isEmpty {
            let items = materialVersionIDs.compactMap { id -> String? in
                guard let item = materials[id] else { return nil }
                if let text = extracts[id] {
                    let detail = text.isEmpty ? "（原件需另附，未提取正文）" : text
                    return "### \(item.displayName) · \(item.filename)\n\n\(detail)"
                }
                return "- \(item.displayName) · \(item.source) · ../\(item.relativePath)"
            }
            blocks.append("## 引用材料\n\n" + items.joined(separator: "\n\n"))
        }
        let selected = notes.filter(\.selected).map { "### \($0.title)\n\n\($0.body)" }
        if !selected.isEmpty { blocks.append("## 讨论摘录\n\n" + selected.joined(separator: "\n\n")) }
        if !decisions.isEmpty {
            blocks.append("## 决策\n\n" + decisions.map { "- [\($0.status.label)] \($0.text)：\($0.reason)" }.joined(separator: "\n"))
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }
}

extension StudioStore {
    /// A historical export is strictly scoped: do not leak newer work, names, or unrelated drafts.
    public func export(revisionID: UUID? = nil) throws -> ExportBundle {
        try db.transaction(readOnly: true) {
            let manifest: ExportManifest
            if let revisionID {
                let snapshot = try revision(revisionID)
                let current = try intent(snapshot.intentID)
                let owner = Project(id: current.projectID, name: snapshot.project)
                let item = Intent(id: current.id, projectID: current.projectID, title: snapshot.title,
                                  baselineID: current.baselineID == snapshot.id ? snapshot.id : nil)
                manifest = ExportManifest(
                    format: "intent-studio/1", created: Date(), projects: [owner], intents: [item], drafts: [],
                    revisions: [snapshot],
                    attachments: try resolve(snapshot.content).map { .init(version: $0, path: $0.relativePath) }
                )
            } else {
                manifest = ExportManifest(
                    format: "intent-studio/1", created: Date(), projects: try projects(), intents: try intents(),
                    drafts: try db.records("SELECT data FROM draft ORDER BY rowid"),
                    revisions: try db.records("SELECT data FROM revision ORDER BY rowid"),
                    attachments: try materials().map { .init(version: $0, path: $0.relativePath) }
                )
            }
            return ExportBundle(manifest: manifest, files: files)
        }
    }

    public func handoff(_ content: Composition) throws -> String {
        var materials = [UUID: MaterialVersion]()
        var extracts = [UUID: String]()
        for item in try resolve(content) {
            materials[item.id] = item
            let text = try extracted(item.id)
            extracts[item.id] = text.isEmpty ? "" : "以下是本地提取的文本，可能不完整：\n\n" + text
        }
        return content.markdown(materials: materials, extracts: extracts)
    }
}
