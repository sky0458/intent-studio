import Darwin
import Foundation

public struct VaultStreamEntry: Identifiable, Equatable, Sendable {
    public let id: String
    public let demand: VaultDemand
    public let modified: Date
    public let title: String?

    public init(id: String, demand: VaultDemand, modified: Date) {
        self.init(id: id, demand: demand, modified: modified, title: demand.name)
    }

    public init(id: String, demand: VaultDemand, modified: Date, title: String?) {
        self.id = id; self.demand = demand; self.modified = modified; self.title = title
    }

    public var cursor: VaultStreamCursor { .init(modified: modified, id: id) }
}

public struct VaultStreamCursor: Equatable, Sendable {
    let modified: Date
    let id: String

    func precedes(_ next: Self) -> Bool {
        modified != next.modified ? modified > next.modified : id < next.id
    }
}

public struct VaultStreamPage: Sendable {
    public let entries: [VaultStreamEntry]
    public let next: VaultStreamCursor?
}

public struct VaultStreamIndex: Sendable {
    public let projects: [VaultProject]
    public let entries: [VaultStreamEntry]
    public let unreadable: Int
    private let byProject: [String: [VaultStreamEntry]]
    private let positions: [String: Int]

    public init(projects: [VaultProject], entries: [VaultStreamEntry], unreadable: Int = 0) {
        self.projects = projects
        self.entries = entries.sorted { $0.cursor.precedes($1.cursor) }
        self.unreadable = unreadable
        byProject = Dictionary(grouping: self.entries, by: { $0.demand.project })
        positions = Dictionary(self.entries.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
    }

    private init(projects: [VaultProject], ordered: [VaultStreamEntry], unreadable: Int, byProject: [String: [VaultStreamEntry]]) {
        self.projects = projects; self.entries = ordered; self.unreadable = unreadable; self.byProject = byProject
        positions = Dictionary(ordered.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
    }

    public func replacing(_ item: VaultStreamEntry) -> Self {
        let old = positions[item.id].map { entries[$0] }
        var rows = entries
        if let at = positions[item.id] { rows.remove(at: at) }
        Self.place(item, in: &rows)
        var perProject = byProject
        if let old { perProject[old.demand.project]?.removeAll { $0.id == item.id } }
        var project = perProject[item.demand.project] ?? []
        Self.place(item, in: &project)
        perProject[item.demand.project] = project
        return .init(projects: projects, ordered: rows, unreadable: unreadable, byProject: perProject)
    }

    private static func place(_ item: VaultStreamEntry, in rows: inout [VaultStreamEntry]) {
        var lo = 0, hi = rows.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if rows[mid].cursor.precedes(item.cursor) { lo = mid + 1 } else { hi = mid }
        }
        rows.insert(item, at: lo)
    }

    public func entry(_ id: String) -> VaultStreamEntry? { positions[id].map { entries[$0] } }

    public func inProject(_ name: String?) -> [VaultStreamEntry] {
        if let name { return byProject[name] ?? [] }; return entries
    }

    public func page(after cursor: VaultStreamCursor? = nil, project: String? = nil,
                     matching allowed: Set<String>? = nil, limit: Int = 5) -> VaultStreamPage {
        let count = min(25, max(1, limit))
        let entries = inProject(project)
        var low = 0, high = entries.count
        if let cursor {
            while low < high {
                let mid = low + (high - low) / 2
                if cursor.precedes(entries[mid].cursor) { high = mid } else { low = mid + 1 }
            }
        }
        var found: [VaultStreamEntry] = []
        for entry in entries[low...] {
            guard allowed?.contains(entry.id) != false else { continue }
            found.append(entry)
            if found.count > count { break }
        }
        let more = found.count > count
        if more { found.removeLast() }
        return .init(entries: found, next: more ? found.last?.cursor : nil)
    }

    public func preceding(_ cursor: VaultStreamCursor, project: String? = nil,
                          matching allowed: Set<String>? = nil, limit: Int = 5) -> [VaultStreamEntry] {
        let entries = inProject(project)
        var low = 0, high = entries.count
        while low < high {
            let mid = low + (high - low) / 2
            if entries[mid].cursor.precedes(cursor) { low = mid + 1 } else { high = mid }
        }
        let found = entries[..<low].reversed().lazy.filter { entry in
            allowed?.contains(entry.id) != false
        }.prefix(min(25, max(1, limit)))
        return Array(found.reversed())
    }

}

public struct VaultStreamVersionPage: Sendable {
    public let rows: [PromptVersion]
    public let total: Int
    public let next: Int?
}

public struct VaultStreamMaterial: Identifiable, Equatable, Sendable {
    public let attachment: VaultAttachment
    public let bytes: Int64
    public let modified: Date
    public var id: String { attachment.id }
}

public struct VaultStreamMaterialSnapshot: Codable, Equatable, Sendable {
    public let relativePath: String
    public let filename: String
    public let bytes: Int64
}

extension VaultStore {
    static let streamIdentifierFile = ".intent-id"
    static let streamMaterialsFile = ".intent-materials.json"
    static let maxStreamMaterials = 4096

    struct StreamMembership: Codable {
        var files: [String: Date] = [:]
    }

    /// Exactly one cancellable metadata pass, no Markdown body, history JSON,
    /// material lists, thumbnail decoders or native views are opened here.
    public func streamIndex() throws -> VaultStreamIndex {
        try atRoot(metadataOnly: true) { root in
            var projects: [VaultProject] = [], entries: [VaultStreamEntry] = [], unreadable = 0
            var ids = Set<String>()
            for name in try Self.sortedNames(root) {
                try Task.checkCancellation()
                guard try root.node(name) == .directory else { continue }
                do {
                    let folder = try root.directory(name)
                    guard let marker = try folder.node(Self.configuration) else { continue }
                    guard marker == .file else { unreadable += 1; continue }
                    let project = try Self.project(folder)
                    projects.append(project)
                    let intents = try folder.directory(Self.intentsFolder)
                    for title in try Self.sortedNames(intents) {
                        try Task.checkCancellation()
                        guard try intents.node(title) == .directory else { continue }
                        do {
                            let room = try intents.directory(title)
                            guard let entry = try Self.streamEntry(VaultDemand(project: name, name: title), room: room) else { continue }
                            if ids.insert(entry.id).inserted { entries.append(entry) }
                            else {
                                let identity = try room.identity()
                                entries.append(.init(id: Self.fallbackID(identity), demand: entry.demand, modified: entry.modified, title: entry.title))
                            }
                        } catch is CancellationError { throw CancellationError() }
                        catch { unreadable += 1 }
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { unreadable += 1 }
            }
            return .init(projects: projects, entries: entries, unreadable: unreadable)
        }
    }

    public func streamEntry(for demand: VaultDemand) throws -> VaultStreamEntry {
        try atRoot { root in
            let room = try Self.demandFolder(demand, in: root)
            guard let found = try Self.streamEntry(demand, room: room) else { throw VaultError.missing }
            return found
        }
    }

    private static func streamEntry(_ demand: VaultDemand, room: VaultDirectory) throws -> VaultStreamEntry? {
        guard let body = try room.entryStat(VaultDocument.requirement.filename), body.st_mode & S_IFMT == S_IFREG,
              let prompt = try room.entryStat(VaultDocument.prompt.filename), prompt.st_mode & S_IFMT == S_IFREG else { return nil }
        var modified = max(date(body), date(prompt))
        if let history = try room.entryStat(Self.versionFolder), history.st_mode & S_IFMT == S_IFDIR {
            modified = max(modified, date(history))
        }
        if let material = try room.entryStat(Self.streamMaterialsFile), material.st_mode & S_IFMT == S_IFREG {
            modified = max(modified, date(material))
        }
        let id: String
        if try room.regularFileSize(Self.streamIdentifierFile) == 36,
           let uuid = UUID(uuidString: String(decoding: try room.prefix(Self.streamIdentifierFile, upTo: 36), as: UTF8.self)) {
            id = "intent:" + uuid.uuidString
        } else { id = try fallbackID(room.identity()) }
        var title: String? = demand.name
        if let meta = try room.entryStat(streamTitleFile) {
            if meta.st_mode & S_IFMT == S_IFREG, meta.st_size <= 4096,
               let data = try? room.data(streamTitleFile),
               let parsed = try? JSONDecoder().decode(StreamTitle.self, from: data) {
                title = parsed.title
                modified = max(modified, date(meta))
            }
        }
        return .init(id: id, demand: demand, modified: modified, title: title)
    }

    private static func fallbackID(_ identity: VaultIdentity) -> String {
        "directory:\(identity.device):\(identity.inode)"
    }

    private static func date(_ info: stat) -> Date {
        Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000)
    }

    /// Lightweight reads are descriptor-confined. They are deliberately
    /// separate from the CAS-capable full editor document API.
    public func streamExcerpt(_ part: VaultDocument, of demand: VaultDemand, maximum: Int = 4096) throws -> String {
        try atRoot { root in
            let room = try Self.demandFolder(demand, in: root)
            return String(decoding: try room.prefix(part.filename, upTo: min(65_536, max(1, maximum))), as: UTF8.self)
        }
    }

    public func streamMaterialPaths(of demand: VaultDemand) throws -> [String] {
        try atRoot { root in
            let room = try Self.demandFolder(demand, in: root)
            return try Set(Self.members(room).files.keys).union(Self.previousStreamMembership(room)).sorted()
        }
    }

    public func streamMaterials(of demand: VaultDemand, alsoReferenced paths: [String]) throws -> [VaultStreamMaterial] {
        try atRoot { root in
            try Self.streamMaterials(demand, folder: Self.demandFolder(demand, in: root), in: root, alsoReferenced: paths)
        }
    }

    static func streamMaterials(_ demand: VaultDemand, folder: VaultDirectory, in root: VaultDirectory,
                                alsoReferenced paths: [String]) throws -> [VaultStreamMaterial] {
        let membership = try Self.members(folder).files
        let project = try Self.projectFolder(demand.project, in: root)
        let roots = try Self.approvedAttachmentRoots(in: project)
        let ids = try Set(membership.keys).union(previousStreamMembership(folder)).union(paths.prefix(maxStreamMaterials))
        guard ids.count <= maxStreamMaterials else { throw VaultError.invalid("此需求资料池已达 4096 项安全上限。") }
        return try ids.compactMap { relative in
            try Task.checkCancellation()
            guard let found = try? streamMaterial(relative, project: project, root: root, roots: roots, since: membership[relative]) else { return nil }
            return found
        }.sorted { left, right in
            left.modified != right.modified ? left.modified > right.modified : left.id < right.id
        }
    }

    @discardableResult
    public func includeStreamMaterials(_ items: [VaultAttachment], in demand: VaultDemand) throws -> Int {
        try atRoot(writing: true) { root in
            let folder = try Self.demandFolder(demand, in: root)
            let project = try Self.projectFolder(demand.project, in: root)
            return try Self.recordStreamMaterials(items, demandFolder: folder, project: project, root: root)
        }
    }

    static func recordStreamMaterials(_ items: [VaultAttachment], demandFolder: VaultDirectory, project: VaultDirectory, root: VaultDirectory) throws -> Int {
        let roots = try Self.approvedAttachmentRoots(in: project)
        var membership = try Self.members(demandFolder)
        let now = Date()
        var count = 0
        for asset in items {
            try Task.checkCancellation()
            guard try Self.streamMaterial(asset.id, project: project, root: root, roots: roots, since: nil)?.attachment == asset else {
                throw VaultError.unsupported("无法验证资料原件")
            }
            if membership.files[asset.id] == nil {
                membership.files[asset.id] = now
                count += 1
            }
        }
        if count > 0 {
            guard membership.files.count <= Self.maxStreamMaterials else { throw VaultError.invalid("此需求的材料清单已达安全上限。") }
            let stored = try Self.encode(membership)
            try demandFolder.write(stored, to: Self.streamMaterialsFile, replace: true)
        }
        return count
    }

    /// Last saved membership carries forward originally referenced materials
    /// even if the editor no longer links them. Only version metadata is read.
    static func previousStreamMembership(_ room: VaultDirectory) throws -> [String] {
        guard try room.node(Self.versionFolder) == .directory else { return [] }
        let versions = try room.directory(Self.versionFolder)
        guard let latest = try Self.versionNumbers(versions).first else { return [] }
        let metadata = try Self.version(latest, in: versions)
        return metadata.materials.map { Array($0.prefix(maxStreamMaterials).map(\.relativePath)) } ?? []
    }

    static func members(_ folder: VaultDirectory) throws -> StreamMembership {
        guard let node = try folder.node(Self.streamMaterialsFile) else { return StreamMembership() }
        guard node == .file, let size = try folder.regularFileSize(Self.streamMaterialsFile), size <= 2 * 1024 * 1024 else {
            throw VaultError.unsupported("资料成员清单")
        }
        let data = try folder.data(Self.streamMaterialsFile)
        let decoded = try JSONDecoder().decode(StreamMembership.self, from: data)
        guard decoded.files.count <= maxStreamMaterials else { throw VaultError.unsupported("资料成员清单超限") }
        return decoded
    }

    private static func streamMaterial(_ relative: String, project: VaultDirectory, root: VaultDirectory,
                                       roots: [[String]], since: Date?) throws -> VaultStreamMaterial? {
        if let shared = SharedMaterialPath(id: relative) {
            let folder = try root.directory(shared.parent)
            guard let info = try folder.entryStat(shared.asset.filename), info.st_mode & S_IFMT == S_IFREG else { return nil }
            return .init(attachment: shared.asset, bytes: info.st_size, modified: max(date(info), since ?? .distantPast))
        }
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3, let filename = parts.last, try VaultPaths.name(filename) == filename,
              let group = VaultAttachmentGroup(rawValue: parts[parts.count - 2]),
              roots.contains(Array(parts.dropLast(2))) else { return nil }
        let directory = try project.directory(Array(parts.dropLast()))
        guard let value = try directory.entryStat(filename), value.st_mode & S_IFMT == S_IFREG, value.st_size >= 0 else { return nil }
        return .init(attachment: .init(group: group, filename: filename, relativePath: relative),
                     bytes: value.st_size, modified: max(date(value), since ?? .distantPast))
    }
}
