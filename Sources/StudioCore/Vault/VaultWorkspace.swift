import Darwin
import Foundation

/// A single, explicit additional namespace. Never interpret arbitrary path
/// ascents, sibling projects, symlinks, URLs or percent-encoded ".." as shared.
struct SharedMaterialPath {
    static let folder = ".intent-studio-originals"
    let parent: [String]
    let asset: VaultAttachment

    init?(id: String) {
        let parts = id.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 5, parts[0] == "..", parts[1] == Self.folder, Self.isDigest(parts[2]),
              let group = VaultAttachmentGroup(rawValue: parts[3]), (try? VaultPaths.name(parts[4])) == parts[4] else { return nil }
        self.parent = Array(parts[1..<4])
        self.asset = .init(group: group, filename: parts[4], relativePath: id)
    }

    static func isDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

public extension VaultAttachment {
    var isWorkspaceOriginal: Bool { SharedMaterialPath(id: id) != nil }
}

public struct WorkspaceMaterial: Identifiable, Sendable, Equatable {
    public let project: String?
    public let object: VaultStreamMaterial
    public var id: String { (project ?? "") + "\u{0}" + object.id }
    public let identity: AttachmentContentID?
    public init(project: String?, object: VaultStreamMaterial, identity: AttachmentContentID? = nil) {
        self.project = project; self.object = object; self.identity = identity
    }
}

public struct WorkspaceMaterialCursor: Sendable, Equatable {
    public let id: String
    public let modified: Date
    public init(_ material: WorkspaceMaterial) { id = material.id; modified = material.object.modified }
}

public struct WorkspaceMaterialPage: Sendable {
    public let rows: [WorkspaceMaterial]
    public let hasMore: Bool
    public let unreadable: Int
    public var next: WorkspaceMaterialCursor? { hasMore ? rows.last.map(WorkspaceMaterialCursor.init) : nil }

    public init(rows: [WorkspaceMaterial], hasMore: Bool, unreadable: Int) {
        self.rows = rows; self.hasMore = hasMore; self.unreadable = unreadable
    }
}

/// Reserve an in-memory identity without touching Finder. The same ID is
/// used by the active editor, the timeline row and the eventual Markdown pair.
public struct VaultWorkspaceDraft: Equatable, Sendable {
    private let uuid: UUID
    public let entry: VaultStreamEntry

    public init(project: String, now: Date = .now) {
        let uuid = UUID()
        self.uuid = uuid
        entry = .init(id: "intent:" + uuid.uuidString,
                      demand: .init(project: project, name: "Intent-" + uuid.uuidString), modified: now, title: nil)
    }

    fileprivate var storedID: Data { Data(uuid.uuidString.utf8) }
}

public struct VaultWorkspacePublication: Sendable {
    public let entry: VaultStreamEntry
    public let requirement: VaultText
    public let prompt: VaultText
    public let attachmentEdit: VaultPaste?
}

extension VaultStore {
    static let sharedProjectFile = ".intent-shared-materials.json"
    static let streamTitleFile = ".intent-title.json"
    struct StreamTitle: Codable { let title: String? }

    public func setWorkspaceTitle(_ title: String, for demand: VaultDemand) throws -> VaultStreamEntry {
        let display = title.trimmed
        guard display.count <= 160, !display.contains(where: { $0.isNewline || $0 == "\0" }) else {
            throw VaultError.invalid("标题最多 160 字，不可换行。")
        }
        try atRoot(writing: true) { root in
            let dir = try Self.demandFolder(demand, in: root)
            let value = display.isEmpty ? nil : display
            let existing = try dir.node(Self.streamTitleFile)
            guard existing == nil || existing == .file else { throw VaultError.unsupported(Self.streamTitleFile) }
            if let existing, existing == .file,
               let saved = try? JSONDecoder().decode(StreamTitle.self, from: dir.data(Self.streamTitleFile)), saved.title == value { return }
            if existing == nil && display == demand.name { return }
            try dir.write(Self.encode(StreamTitle(title: value)), to: Self.streamTitleFile, replace: true)
        }
        return try streamEntry(for: demand)
    }

    /// Publish no folder at all until text or material actually exists.
    /// Titles never become synthesized headings in user text.
    public func createWorkspaceDemand(in project: String, requirement: String, prompt: String,
                                      imports: [VaultImport] = [], into part: VaultDocument = .requirement) throws -> VaultStreamEntry {
        try publishWorkspaceDraft(.init(project: project), requirement: requirement, prompt: prompt,
                                  imports: imports, into: part).entry
    }

    /// Record source baselines in the same staged transaction, not by
    /// reopening the new folder after publishing. No fallible second phase.
    public func publishWorkspaceDraft(_ draft: VaultWorkspaceDraft, requirement: String, prompt: String,
                                      imports: [VaultImport] = [], into part: VaultDocument = .requirement,
                                      at selection: NSRange? = nil) throws -> VaultWorkspacePublication {
        guard !requirement.trimmed.isEmpty || !prompt.trimmed.isEmpty || !imports.isEmpty else {
            throw VaultError.invalid("先写正文、Prompt 或添加资料。")
        }
        guard requirement.utf8.count <= 16 * 1024 * 1024, prompt.utf8.count <= 16 * 1024 * 1024 else { throw VaultError.tooLarge }
        let body = try VaultText(Data(requirement.utf8), filename: VaultDocument.requirement.filename)
        let instructions = try VaultText(Data(prompt.utf8), filename: VaultDocument.prompt.filename)
        let target = part == .requirement ? body : instructions
        let rawAt = selection ?? NSRange(location: target.value.utf16.count, length: 0)
        if !imports.isEmpty, Range(rawAt, in: target.value) == nil {
            throw VaultError.invalid("光标位置已变化。请重新选择插入位置。")
        }
        let demand = draft.entry.demand
        return try atRoot(writing: true) { root in
            let project = try Self.projectFolder(demand.project, in: root)
            let rooms = try project.directory(Self.intentsFolder)
            guard try rooms.node(demand.name) == nil else { throw VaultError.collision(demand.name) }
            // Validate selection before touching the shared store. A checked
            // insertion preserves an existing text selection rather than cutting it.
            let assets = imports.isEmpty ? [] : try Self.saveWorkspaceMaterials(imports, in: root)
            let edit = assets.isEmpty ? nil : try Self.attachmentEdit(assets, at: .init(location: NSMaxRange(rawAt), length: 0),
                                                                     to: part, actual: target)
            let requirement = part == .requirement ? edit?.body ?? body : body
            let prompt = part == .prompt ? edit?.body ?? instructions : instructions
            return try rooms.stageDirectory(as: demand.name) { folder, _ in
                try folder.write(Data(requirement.value.utf8), to: VaultDocument.requirement.filename)
                try folder.write(Data(prompt.value.utf8), to: VaultDocument.prompt.filename)
                try folder.write(draft.storedID, to: Self.streamIdentifierFile)
                try folder.write(Self.encode(StreamTitle(title: nil)), to: Self.streamTitleFile)
                if !assets.isEmpty { _ = try Self.recordStreamMaterials(assets, demandFolder: folder, project: project, root: root) }
                guard let entry = try Self.streamEntry(demand, room: folder), entry.id == draft.entry.id else { throw VaultError.damaged(demand.name) }
                return .init(entry: entry, requirement: requirement, prompt: prompt, attachmentEdit: edit)
            }
        }
    }

    /// New vault-wide imports are content-addressed across all projects.
    /// Existing project paths remain where they are; app never deletes an
    /// original just because a demand removes its reference.
    public func importWorkspaceMaterials(_ inputs: [VaultImport]) throws -> [VaultAttachment] {
        try atRoot(writing: true) { try Self.saveWorkspaceMaterials(inputs, in: $0) }
    }

    static func saveWorkspaceMaterials(_ inputs: [VaultImport], in root: VaultDirectory) throws -> [VaultAttachment] {
        guard (1...64).contains(inputs.count) else { throw VaultError.invalid("一次可添加 1–64 份资料。") }
        let shelf = try root.directory(SharedMaterialPath.folder, create: true)
        var available: Int64 = 512 * 1024 * 1024
        var added: [VaultAttachment] = []
        var digests = Set<String>()
        for item in inputs {
            try Task.checkCancellation()
            let (group, filename, source) = try Self.input(item)
            guard source.size >= 0, source.size <= available else { throw VaultError.invalid("此次资料超过 512 MiB 导入预算。") }
            available -= source.size
            // Stage once; reuse the same inode on publish. Source files are
            // opened no-follow and must remain unchanged while reading.
            var digest = Data()
            let staging = try shelf.stagedFile { destination in
                switch source {
                case .file(let file, let before):
                    defer { try? file.close() }
                    digest = try VaultPaths.digest(file, copyingTo: destination)
                    guard try Self.stamp(file) == before else { throw VaultError.conflict(filename) }
                case .bytes(let data):
                    try destination.write(contentsOf: data)
                    digest = VaultPaths.digest(data)
                }
            }
            defer { shelf.unlink(staging) }
            let key = digest.map { String(format: "%02x", $0) }.joined()
            guard digests.insert(key).inserted else { continue }
            if try shelf.node(key) == nil {
                try shelf.stageDirectory(as: key) { folder, _ in
                    let family = try folder.directory(group.rawValue, create: true)
                    guard linkat(shelf.fd, staging, family.fd, filename, 0) == 0 else {
                        throw VaultError.system("保存共享附件", errno)
                    }
                    _ = fsync(family.fd)
                }
            }
            let existing = try sharedEntry(shelf, digest: key)
            let dir = try root.directory(existing.parent)
            let handle = try dir.reader(existing.asset.filename)
            defer { try? handle.close() }
            if let stat = try dir.entryStat(existing.asset.filename),
               stat.st_size == source.size, try VaultPaths.digest(handle) == digest {
                added.append(existing.asset)
            } else { throw VaultError.conflict("共享原件 \(existing.asset.filename)") }
        }
        return added
    }

    private static func sharedEntry(_ shelf: VaultDirectory, digest: String) throws -> SharedMaterialPath {
        let folder = try shelf.directory(digest)
        let groups = try folder.names().filter { VaultAttachmentGroup(rawValue: $0) != nil }
        guard groups.count == 1, let group = groups.first else { throw VaultError.damaged("共享资料目录") }
        let files = try folder.directory(group)
        let names = try files.names().filter { (try? files.node($0)) == .file && !$0.hasPrefix(".intent-") }
        guard names.count == 1, let filename = names.first,
              let entry = SharedMaterialPath(id: ["..", SharedMaterialPath.folder, digest, group, filename].joined(separator: "/")) else {
            throw VaultError.damaged("共享原件目录")
        }
        return entry
    }

    public func includeWorkspaceMaterials(_ items: [VaultAttachment], inProject name: String) throws {
        try atRoot(writing: true) { root in
            let project = try Self.projectFolder(name, in: root)
            var refs = try Self.projectWorkspaceReferences(project)
            for item in items {
                guard let path = SharedMaterialPath(id: item.id), path.asset == item else { throw VaultError.missing }
                _ = try root.directory(path.parent).reader(item.filename)
                refs.insert(item.id)
            }
            guard refs.count <= Self.maxStreamMaterials else { throw VaultError.invalid("项目共享资料清单已达上限。") }
            try project.write(Self.encode(refs.sorted()), to: Self.sharedProjectFile, replace: true)
        }
    }

    private static func projectWorkspaceReferences(_ project: VaultDirectory) throws -> Set<String> {
        guard let mark = try project.node(Self.sharedProjectFile) else { return [] }
        guard mark == .file, let length = try project.regularFileSize(Self.sharedProjectFile), length <= 2 * 1024 * 1024 else {
            throw VaultError.unsupported(Self.sharedProjectFile)
        }
        let raw = try JSONDecoder().decode([String].self, from: project.data(Self.sharedProjectFile))
        guard raw.count <= Self.maxStreamMaterials else { throw VaultError.unsupported(Self.sharedProjectFile) }
        return Set(raw.filter { SharedMaterialPath(id: $0) != nil })
    }

    /// Only called when the floating library is open. No attachment bytes
    /// or image decoding; a top-K selection bounds retained results.
    public func workspaceMaterialPage(project: String?, query: String, limit: Int,
                                      after cursor: WorkspaceMaterialCursor? = nil) throws -> WorkspaceMaterialPage {
        let limit = max(5, min(500, limit))
        let query = query.trimmed
        return try atRoot(metadataOnly: true) { root in
            var rows: [WorkspaceMaterial] = [], seen = 0, unreadable = 0
            func precedes(_ left: WorkspaceMaterial, _ right: WorkspaceMaterial) -> Bool {
                left.object.modified == right.object.modified ? left.id < right.id : left.object.modified > right.object.modified
            }
            func offer(project: String?, asset: VaultAttachment, info: stat) {
                guard query.isEmpty || asset.filename.localizedStandardContains(query) ||
                        project?.localizedStandardContains(query) == true || asset.group.label.localizedStandardContains(query) else { return }
                let date = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
                let material = WorkspaceMaterial(project: project, object: .init(attachment: asset, bytes: info.st_size, modified: date),
                                                 identity: .init(info))
                if let cursor, date > cursor.modified || date == cursor.modified && material.id <= cursor.id { return }
                seen += 1
                if rows.count == limit, let tail = rows.last, !precedes(material, tail) { return }
                var a = 0, b = rows.count
                while a < b {
                    let m = (a + b) / 2
                    if precedes(material, rows[m]) { b = m } else { a = m + 1 }
                }
                rows.insert(material, at: a)
                if rows.count > limit { rows.removeLast() }
            }
            var projectShared: Set<String>? = nil
            if let project {
                let p = try Self.projectFolder(project, in: root)
                var paths = try Self.projectWorkspaceReferences(p)
                let demands = try p.directory(Self.intentsFolder)
                for name in try demands.names() {
                    try Task.checkCancellation()
                    guard let dir = try? demands.directory(name) else { continue }
                    do {
                        let membership = try Self.members(dir)
                        let former = try Self.previousStreamMembership(dir)
                        for id in membership.files.keys where SharedMaterialPath(id: id) != nil { paths.insert(id) }
                        for id in former where SharedMaterialPath(id: id) != nil { paths.insert(id) }
                    } catch is CancellationError { throw CancellationError() }
                    catch { unreadable += 1 }
                }
                projectShared = Set(paths.compactMap { SharedMaterialPath(id: $0)?.parent[1] })
            }
            if try root.node(SharedMaterialPath.folder) != nil {
                let shelf = try root.directory(SharedMaterialPath.folder)
                let keys = try projectShared.map(Array.init) ?? shelf.names()
                for digest in keys where SharedMaterialPath.isDigest(digest) {
                    try Task.checkCancellation()
                    do {
                        let path = try Self.sharedEntry(shelf, digest: digest)
                        let dir = try root.directory(path.parent)
                        if let info = try dir.entryStat(path.asset.filename), info.st_mode & S_IFMT == S_IFREG {
                            offer(project: nil, asset: path.asset, info: info)
                        }
                    } catch { unreadable += 1 }
                }
            }
            let projects = try project.map { [$0] } ?? root.names()
            for name in projects {
                try Task.checkCancellation()
                do {
                    guard try root.node(name) == .directory else { continue }
                    let project = try root.directory(name)
                    guard try project.node(Self.configuration) == .file else { continue }
                    var paths = Set<String>()
                    for path in try Self.approvedAttachmentRoots(in: project) where paths.insert(path.joined(separator: "/")).inserted {
                        guard let folder = try? project.directory(path) else { continue }
                        for group in VaultAttachmentGroup.allCases {
                            guard let dir = try? folder.directory(group.rawValue) else { continue }
                            for filename in try dir.names() {
                                try Task.checkCancellation()
                                guard !filename.hasPrefix(".intent-"), try VaultPaths.name(filename) == filename,
                                      let info = try dir.entryStat(filename), info.st_mode & S_IFMT == S_IFREG else { continue }
                                let asset = VaultAttachment(group: group, filename: filename,
                                    relativePath: (path + [group.rawValue, filename]).joined(separator: "/"))
                                offer(project: name, asset: asset, info: info)
                            }
                        }
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { unreadable += 1 }
            }
            return .init(rows: rows, hasMore: seen > limit, unreadable: unreadable)
        }
    }
}
