import Darwin
import Foundation

public struct VaultProject: Identifiable, Equatable, Sendable {
    public let name: String
    public let attachmentDirectory: String
    public var id: String { name }
}

public struct VaultDemand: Identifiable, Equatable, Hashable, Sendable {
    public let project: String
    public let name: String
    public var id: Self { self }
    public init(project: String, name: String) { self.project = project; self.name = name }
}

public enum VaultDocument: String, CaseIterable, Identifiable, Codable, Sendable {
    case requirement, prompt
    public var id: Self { self }
    public var title: String { self == .requirement ? "需求正文" : "Prompt" }
    public var filename: String { self == .requirement ? "需求.md" : "Prompt.md" }
}

public struct VaultText: Equatable, Sendable {
    public let value: String
    let token: Data
    init(_ bytes: Data, filename: String) throws {
        value = try VaultPaths.text(bytes, file: filename)
        token = VaultPaths.digest(bytes)
    }
}

public struct PromptVersion: Codable, Equatable, Identifiable, Sendable {
    public let number: Int
    public let created: Date
    public let reason: String
    public let sha256: String
    public let materials: [VaultStreamMaterialSnapshot]?
    public var id: Int { number }
    var directory: String { Self.directory(number) }
    static func directory(_ number: Int) -> String { "V" + String(format: "%06ld", number) }
}

/// A user-chosen directory is the only source of truth. No database or private cache serves live projects.
public final class VaultStore: Sendable {
    public static let intentsFolder = "需求"
    public static let versionFolder = "Prompt 版本"
    public static let defaultAttachmentDirectory = "附件"
    static let configuration = ".intent-studio.json"
    public let root: URL
    private let identity: VaultIdentity

    private struct ProjectFile: Codable {
        let format: Int
        let attachments: String
        let previousAttachmentDirectories: [String]?
        init(_ attachments: String, previous: [String]? = nil) {
            self.format = 1
            self.attachments = attachments
            self.previousAttachmentDirectories = previous
        }
    }

    public init(root: URL) throws {
        guard root.isFileURL else { throw VaultError.missingLibrary }
        let folder = try VaultDirectory(root: root.standardizedFileURL)
        self.root = root.resolvingSymlinksInPath().standardizedFileURL
        let identity = try folder.identity()
        guard try VaultDirectory(root: self.root).identity() == identity else { throw VaultError.missingLibrary }
        self.identity = identity
    }

    func atRoot<T>(writing: Bool = false, metadataOnly: Bool = false, _ operation: (VaultDirectory) throws -> T) throws -> T {
        let folder: VaultDirectory
        do { folder = try VaultDirectory(root: root) }
        catch VaultError.system(_, let code) where code == ENOENT || code == ENOTDIR || code == ELOOP {
            throw VaultError.missingLibrary
        }
        guard try folder.identity() == identity else { throw VaultError.missingLibrary }
        // A one-pass read-only directory index may take time on an external
        // drive. It uses verified descriptors and per-entry errors rather
        // than holding a shared lock across the entire vault.
        if writing || !metadataOnly { try folder.lock(writing: writing) }
        return try operation(folder)
    }

    public func projects() throws -> [VaultProject] {
        try atRoot { folder in
            try Self.sortedNames(folder).compactMap { name in
                guard try folder.node(name) == .directory else { return nil }
                let candidate = try folder.directory(name)
                guard let marker = try candidate.node(Self.configuration) else { return nil }
                guard marker == .file else { throw VaultError.unsupported(Self.configuration) }
                return try Self.project(candidate)
            }
        }
    }

    public func createProject(_ name: String, attachments: String = defaultAttachmentDirectory) throws -> VaultProject {
        let name = try VaultPaths.name(name)
        _ = try VaultPaths.attachments(attachments)
        return try atRoot(writing: true) { root in
            try root.stageDirectory(as: name) { folder, _ in
                _ = try folder.directory(Self.intentsFolder, create: true)
                try folder.write(Self.encode(ProjectFile(attachments)), to: Self.configuration)
                return VaultProject(name: name, attachmentDirectory: attachments)
            }
        }
    }

    /// Names are on-disk directories. Renaming does not rewrite Markdown
    /// links (their ancestry inside the project is identical), snapshots,
    /// attachment identities or per-document display sidecars.
    public func renameProject(_ project: VaultProject, to title: String) throws -> VaultProject {
        let newName = try VaultPaths.name(title)
        return try atRoot(writing: true) { root in
            let previous = try Self.project(Self.projectFolder(project.name, in: root))
            if newName == previous.name { return previous }
            try root.publish(previous.name, as: newName)
            return VaultProject(name: newName, attachmentDirectory: previous.attachmentDirectory)
        }
    }

    public func renameDemand(_ demand: VaultDemand, to title: String) throws -> VaultDemand {
        let newName = try VaultPaths.name(title)
        return try atRoot(writing: true) { root in
            _ = try Self.demandFolder(demand, in: root).reader(VaultDocument.requirement.filename)
            if newName == demand.name { return demand }
            let parent = try Self.projectFolder(demand.project, in: root).directory(Self.intentsFolder)
            try parent.publish(demand.name, as: newName)
            return VaultDemand(project: demand.project, name: newName)
        }
    }

    public func setAttachmentDirectory(_ path: String, for project: String) throws -> VaultProject {
        let relative = try VaultPaths.attachments(path)
        return try atRoot(writing: true) { root in
            let folder = try Self.projectFolder(project, in: root)
            let configuration = try Self.projectFile(folder)
            try Self.checkAttachments(relative, in: folder)
            let past = Set((configuration.previousAttachmentDirectories ?? []) + [configuration.attachments])
                .filter { $0 != path }.sorted()
            try folder.write(Self.encode(ProjectFile(path, previous: past.isEmpty ? nil : past)),
                             to: Self.configuration, replace: true)
            return VaultProject(name: project, attachmentDirectory: path)
        }
    }

    public func demands(in project: String) throws -> [VaultDemand] {
        try atRoot { root in
            let directory = try Self.projectFolder(project, in: root).directory(Self.intentsFolder)
            return try Self.sortedNames(directory).compactMap { name in
                guard try directory.node(name) == .directory else { return nil }
                let child = try directory.directory(name)
                guard let shape = try child.node(VaultDocument.requirement.filename) else { return nil }
                guard shape == .file else { throw VaultError.unsupported(name) }
                return VaultDemand(project: project, name: name)
            }
        }
    }

    public func createDemand(_ title: String, in project: String) throws -> VaultDemand {
        let name = try VaultPaths.name(title)
        return try atRoot(writing: true) { root in
            let directory = try Self.projectFolder(project, in: root).directory(Self.intentsFolder)
            return try Self.publishDemand(name, project: project, in: directory)
        }
    }

    public func createProjectWithDemand(_ project: String, title: String) throws -> VaultDemand {
        let name = try VaultPaths.name(project)
        let title = try VaultPaths.name(title)
        return try atRoot(writing: true) { root in
            try root.stageDirectory(as: name) { folder, _ in
                let intents = try folder.directory(Self.intentsFolder, create: true)
                try folder.write(Self.encode(ProjectFile(Self.defaultAttachmentDirectory)), to: Self.configuration)
                return try Self.publishDemand(title, project: name, in: intents)
            }
        }
    }

    private static func publishDemand(_ title: String, project: String, in intents: VaultDirectory) throws -> VaultDemand {
        try intents.stageDirectory(as: title) { folder, _ in
            try folder.write(Data("# \(title)\n\n".utf8), to: VaultDocument.requirement.filename)
            try folder.write(Data(), to: VaultDocument.prompt.filename)
            try folder.write(Data(UUID().uuidString.utf8), to: streamIdentifierFile)
            return VaultDemand(project: project, name: title)
        }
    }

    public func read(_ part: VaultDocument, of demand: VaultDemand) throws -> VaultText {
        try atRoot { try Self.read(part, folder: Self.demandFolder(demand, in: $0)) }
    }

    @discardableResult
    public func save(_ value: String, to part: VaultDocument, of demand: VaultDemand, expecting previous: VaultText) throws -> VaultText {
        try atRoot(writing: true) { try Self.save(value, to: part, folder: Self.demandFolder(demand, in: $0), expecting: previous) }
    }

    /// This is the only normal operation that creates history. Body and its attachments are never copied.
    public func savePromptVersion(of demand: VaultDemand, expecting previous: VaultText, reason: String = "",
                                  streamReferences: [String]? = nil) throws -> PromptVersion {
        try atRoot(writing: true) { root in
            let folder = try Self.demandFolder(demand, in: root)
            let prompt = try Self.read(.prompt, folder: folder)
            guard prompt.token == previous.token else { throw VaultError.conflict(VaultDocument.prompt.filename) }
            guard !prompt.value.trimmed.isEmpty else { throw VaultError.invalid("先写下 Prompt 再保存版本。") }
            let directory = try folder.directory(Self.versionFolder, create: true)
            let latest = try Self.versionNumbers(directory).first ?? 0
            if latest > 0 { _ = try Self.version(latest, in: directory) }
            guard latest < 999_999 else { throw VaultError.invalid("Prompt 版本号已用完。") }
            let snapshot = try streamReferences.map { paths in
                try Self.streamMaterials(demand, folder: folder, in: root, alsoReferenced: paths).map {
                    VaultStreamMaterialSnapshot(relativePath: $0.id, filename: $0.attachment.filename, bytes: $0.bytes)
                }.sorted { $0.relativePath < $1.relativePath }
            }
            let version = PromptVersion(number: latest + 1, created: Date(), reason: reason.trimmed,
                                        sha256: Self.hex(prompt.token), materials: snapshot)
            try Self.publishVersion(version, text: prompt.value, in: directory)
            return version
        }
    }

    public func streamVersionPage(of demand: VaultDemand, before cursor: Int? = nil, limit: Int = 5) throws -> VaultStreamVersionPage {
        try atRoot { root in
            let folder = try Self.demandFolder(demand, in: root)
            guard try folder.node(Self.versionFolder) != nil else { return .init(rows: [], total: 0, next: nil) }
            let versions = try folder.directory(Self.versionFolder)
            let numbers = try Self.versionNumbers(versions)
            let matching = numbers.lazy.filter { number in cursor.map { number < $0 } ?? true }
            let chosen = Array(matching.prefix(min(25, max(1, limit)) + 1))
            let capacity = min(25, max(1, limit))
            let page = try chosen.prefix(capacity).map { try Self.version($0, in: versions) }
            return .init(rows: page, total: numbers.count, next: chosen.count > capacity ? page.last?.number : nil)
        }
    }

    public func promptVersions(of demand: VaultDemand) throws -> [PromptVersion] {
        try atRoot { root in
            let folder = try Self.demandFolder(demand, in: root)
            guard try folder.node(Self.versionFolder) != nil else { return [] }
            return try Self.versions(folder.directory(Self.versionFolder))
        }
    }

    public func streamVersionExcerpt(_ version: PromptVersion, of demand: VaultDemand, maximum: Int) throws -> String {
        try atRoot { root in
            let folder = try Self.demandFolder(demand, in: root).directory(Self.versionFolder).directory(version.directory)
            return String(decoding: try folder.prefix(VaultDocument.prompt.filename, upTo: min(65_536, max(1, maximum))), as: UTF8.self)
        }
    }

    public func readPromptVersion(_ version: PromptVersion, of demand: VaultDemand) throws -> VaultText {
        try atRoot { root in
            let folder = try Self.demandFolder(demand, in: root)
                .directory(Self.versionFolder).directory(version.directory)
            let stored = try JSONDecoder().decode(PromptVersion.self, from: folder.data("version.json"))
            guard stored == version else { throw VaultError.conflict("Prompt V\(version.number)") }
            let saved = try Self.read(.prompt, folder: folder)
            guard stored.sha256 == Self.hex(saved.token) else { throw VaultError.damaged("Prompt V\(version.number)") }
            return saved
        }
    }

    public func folderURL(for project: VaultProject) throws -> URL {
        try atRoot { _ = try Self.projectFolder(project.name, in: $0) }
        return root.appending(path: project.name, directoryHint: .isDirectory)
    }

    public func demandURL(_ demand: VaultDemand, file: VaultDocument) throws -> URL {
        try atRoot { root in _ = try Self.demandFolder(demand, in: root).reader(file.filename) }
        return root.appending(path: demand.project).appending(path: Self.intentsFolder)
            .appending(path: demand.name).appending(path: file.filename)
    }

    static func projectFolder(_ name: String, in root: VaultDirectory) throws -> VaultDirectory {
        guard try VaultPaths.name(name) == name else { throw VaultError.invalidName }
        let folder = try root.directory(name)
        _ = try project(folder)
        return folder
    }

    static func project(_ folder: VaultDirectory) throws -> VaultProject {
        let metadata = try projectFile(folder)
        return VaultProject(name: folder.label, attachmentDirectory: metadata.attachments)
    }

    static func approvedAttachmentRoots(in folder: VaultDirectory) throws -> [[String]] {
        let metadata = try projectFile(folder)
        return try ([metadata.attachments] + (metadata.previousAttachmentDirectories ?? [])).map(VaultPaths.attachments)
    }

    private static func projectFile(_ folder: VaultDirectory) throws -> ProjectFile {
        let metadata = try JSONDecoder().decode(ProjectFile.self, from: folder.data(configuration))
        guard metadata.format == 1 else { throw VaultError.unsupported("项目设置版本") }
        _ = try VaultPaths.attachments(metadata.attachments)
        return metadata
    }

    static func demandFolder(_ demand: VaultDemand, in root: VaultDirectory) throws -> VaultDirectory {
        guard try VaultPaths.name(demand.name) == demand.name else { throw VaultError.invalidName }
        return try projectFolder(demand.project, in: root).directory(intentsFolder).directory(demand.name)
    }

    static func read(_ part: VaultDocument, folder: VaultDirectory) throws -> VaultText {
        try VaultText(folder.data(part.filename), filename: part.filename)
    }

    static func save(_ value: String, to part: VaultDocument, folder: VaultDirectory, expecting previous: VaultText) throws -> VaultText {
        let bytes = Data(value.utf8)
        guard bytes.count <= 16 * 1_024 * 1_024 else { throw VaultError.tooLarge }
        let next = try VaultText(bytes, filename: part.filename)
        let actual = try read(part, folder: folder)
        guard actual.token == previous.token else { throw VaultError.conflict(part.filename) }
        if next.token != actual.token {
            let staged = try folder.stagedFile { try $0.write(contentsOf: bytes) }
            defer { folder.unlink(staged) }
            // Staging and synchronization can take time. Re-check just before the atomic rename so an
            // independently edited file is not discarded while this process was busy preparing its update.
            guard try read(part, folder: folder).token == previous.token else { throw VaultError.conflict(part.filename) }
            try folder.publish(staged, as: part.filename, replace: true)
        }
        return next
    }

    static func checkAttachments(_ relative: [String], in project: VaultDirectory) throws {
        var ancestor = project
        for name in relative {
            guard let node = try ancestor.node(name) else { return } // create when first used
            guard node == .directory else { throw VaultError.unsupported(name) }
            ancestor = try ancestor.directory(name)
        }
    }

    static func sortedNames(_ dir: VaultDirectory) throws -> [String] {
        try dir.names().filter { !$0.hasPrefix(".") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private static func hex(_ digest: Data) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    static func versionNumbers(_ folder: VaultDirectory) throws -> [Int] {
        try folder.names().compactMap { name in
            guard name.hasPrefix("V"), let value = Int(name.dropFirst()), (1...999_999).contains(value),
                  name == PromptVersion.directory(value), try folder.node(name) == .directory else { return nil }
            return value
        }.sorted(by: >)
    }

    static func version(_ number: Int, in folder: VaultDirectory) throws -> PromptVersion {
        try Task.checkCancellation()
        let name = PromptVersion.directory(number)
        let entry = try JSONDecoder().decode(PromptVersion.self, from: folder.directory(name).data("version.json"))
        guard number == entry.number else { throw VaultError.conflict(name) }
        return entry
    }

    private static func versions(_ folder: VaultDirectory) throws -> [PromptVersion] {
        try versionNumbers(folder).map { try version($0, in: folder) }
    }

    private static func publishVersion(_ entry: PromptVersion, text: String, in versions: VaultDirectory) throws {
        try versions.stageDirectory(as: entry.directory) { folder, _ in
            try folder.write(Data(text.utf8), to: VaultDocument.prompt.filename)
            try folder.write(encode(entry), to: "version.json")
        }
    }
}
