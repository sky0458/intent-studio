import Darwin
import Foundation

public struct VaultAttachment: Identifiable, Equatable, Sendable {
    public let group: VaultAttachmentGroup
    public let filename: String
    public let relativePath: String
    public var id: String { relativePath }

    /// Both working files share this project-relative destination.
    public var markdownHref: String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~/")
        let encoded = relativePath.addingPercentEncoding(withAllowedCharacters: safe) ?? relativePath
        return "../../" + encoded
    }

    public var markdown: String {
        let label = filename.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        let image = group == .images ? "!" : ""
        return "\(image)[\(label)](\(markdownHref))"
    }
}

public struct VaultMaterialSummary: Identifiable, Equatable, Sendable {
    public let attachment: VaultAttachment
    public let bytes: Int64
    public var id: String { attachment.id }
}

public enum VaultImport: Sendable {
    case file(URL)
    case png(Data)
    case jpeg(Data)
    case text(String)
}

public struct VaultPaste: Sendable {
    public let body: VaultText
    public let assets: [VaultAttachment]
    public let insertedLinks: Int
    public let caret: Int
    public let editRange: NSRange
    public let insertion: String
}

extension VaultStore {
    public func attachments(in project: String) throws -> [VaultAttachment] {
        try materials(in: project).map(\.attachment)
    }

    public func materials(in project: String) throws -> [VaultMaterialSummary] {
        try atRoot { root in
            let project = try Self.projectFolder(project, in: root)
            var seen = Set<String>()
            return try Self.approvedAttachmentRoots(in: project).flatMap { path -> [VaultMaterialSummary] in
                let parent: VaultDirectory
                do { parent = try project.directory(path) }
                catch VaultError.system(_, let code) where code == ENOENT { return [] }
                return try VaultAttachmentGroup.allCases.flatMap { group -> [VaultMaterialSummary] in
                    guard try parent.node(group.rawValue) != nil else { return [] }
                    let folder = try parent.directory(group.rawValue)
                    return try Self.sortedNames(folder).compactMap { name in
                        guard let bytes = try folder.regularFileSize(name) else { return nil }
                        let asset = Self.attachment(group, path: path, name: name)
                        return seen.insert(asset.id).inserted ? VaultMaterialSummary(attachment: asset, bytes: bytes) : nil
                    }
                }
            }
        }
    }

    public func attachmentURL(_ asset: VaultAttachment, project: String) throws -> URL {
        try revealMarkdownAsset(.init(href: asset.markdownHref, label: asset.filename, image: asset.group == .images),
                                demand: .init(project: project, name: ""))

    }

    /// Insert a verified existing link. It shares the asset, and never copies bytes or creates a snapshot.
    public func link(_ asset: VaultAttachment, at location: Int, to part: VaultDocument,
                     of demand: VaultDemand, expecting previous: VaultText) throws -> VaultPaste {
        try atRoot(writing: true) { root in
            _ = try Self.verifyAttachment(asset, project: demand.project, in: root)
            let folder = try Self.demandFolder(demand, in: root)
            let actual = try Self.read(part, folder: folder)
            guard actual.token == previous.token else { throw VaultError.conflict(part.filename) }
            return try Self.insertLinks([asset], at: NSRange(location: location, length: 0),
                                        to: part, folder: folder, actual: actual)
        }
    }

    private static func verifyAttachment(_ asset: VaultAttachment, project: String,
                                         in root: VaultDirectory) throws -> [String] {
        let directory = try projectFolder(project, in: root)
        if let shared = SharedMaterialPath(id: asset.id), shared.asset == asset {
            _ = try root.directory(shared.parent).reader(asset.filename)
            return shared.parent
        }
        guard VaultDirectory.isComponent(asset.filename),
              let path = try Self.approvedAttachmentRoots(in: directory).first(where: {
                  Self.attachment(asset.group, path: $0, name: asset.filename) == asset
              }) else {
            throw VaultError.unsupported("附件路径已改变")
        }
        _ = try directory.directory(path).directory(asset.group.rawValue).reader(asset.filename)
        return path
    }

    public func paste(_ items: [VaultImport], at selection: NSRange, into demand: VaultDemand,
                      document: VaultDocument = .requirement, expecting previous: VaultText,
                      replacingReference: Bool = false, workspaceOriginals: Bool = false) throws -> VaultPaste {
        guard !items.isEmpty else { throw VaultError.unsupported("没有可粘贴的图片或文件") }
        return try atRoot(writing: true) { root in
            let project = try Self.projectFolder(demand.project, in: root)
            let room = try Self.demandFolder(demand, in: root)
            let actual = try Self.read(document, folder: room)
            guard actual.token == previous.token else { throw VaultError.conflict(document.filename) }
            // Validate the text selection before touching any local originals.
            guard Range(selection, in: actual.value) != nil else {
                throw VaultError.invalid("光标位置已变化。请重新选择插入位置。")
            }
            if workspaceOriginals {
                let assets = try Self.saveWorkspaceMaterials(items, in: root)
                return try Self.insertLinks(assets, at: selection, to: document, folder: room, actual: actual,
                                            replacingReference: replacingReference)
            }
            return try Self.withImportedOriginals(items, project: project) { assets in
                try Self.insertLinks(assets, at: selection, to: document, folder: room, actual: actual,
                                     replacingReference: replacingReference)
            }
        }
    }

    /// The shared pool and a working document are genuinely separate. This
    /// entry point never writes a Markdown file or creates a Prompt version.
    public func importStreamMaterials(_ items: [VaultImport], into demand: VaultDemand) throws -> [VaultAttachment] {
        guard (1...64).contains(items.count) else { throw VaultError.invalid("一次请选择 1–64 项原始材料。") }
        return try atRoot(writing: true) { root in
            let project = try Self.projectFolder(demand.project, in: root)
            let room = try Self.demandFolder(demand, in: root)
            return try Self.withImportedOriginals(items, project: project, byteBudget: 512 * 1024 * 1024) { assets in
                _ = try Self.recordStreamMaterials(assets, demandFolder: room, project: project, root: root)
                return assets
            }
        }
    }

    private static func withImportedOriginals<T>(_ items: [VaultImport], project: VaultDirectory,
                                                 byteBudget: Int64? = nil, _ save: ([VaultAttachment]) throws -> T) throws -> T {
        let path = try VaultPaths.attachments(Self.project(project).attachmentDirectory)
        let attachmentRoot = try project.directory(path, create: true)
        var created: [(dir: VaultDirectory, name: String, identity: PublicationStamp)] = []
        do {
            var result = [VaultAttachment]()
            var inserted = Set<String>()
            var remaining = byteBudget
            for item in items {
                try Task.checkCancellation()
                let (group, filename, source) = try Self.input(item)
                if let budget = remaining {
                    guard source.size >= 0, source.size <= budget else { throw VaultError.invalid("此次材料超过 512 MiB 导入预算。") }
                    remaining = budget - source.size
                }
                let folder = try attachmentRoot.directory(group.rawValue, create: true)
                var digest = Data()
                let stage = try folder.stagedFile { destination in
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
                defer { folder.unlink(stage) }
                let publication = try Self.publishAttachment(stage, in: folder, filename: filename, digest: digest)
                if publication.created, let info = try folder.entryStat(publication.name) {
                    created.append((folder, publication.name, PublicationStamp(info)))
                }
                let reference = Self.attachment(group, path: path, name: publication.name)
                if inserted.insert(reference.id).inserted { result.append(reference) }
            }
            try Task.checkCancellation()
            return try save(result)
        } catch {
            // Cleanup must still work after cooperative cancellation and
            // must not remove a different original replaced by Finder.
            for item in created.reversed() {
                if let info = try? item.dir.entryStat(item.name), item.identity == PublicationStamp(info) {
                    item.dir.unlink(item.name)
                }
            }
            throw error
        }
    }

    private static func insertLinks(_ assets: [VaultAttachment], at selection: NSRange, to part: VaultDocument,
                                    folder: VaultDirectory, actual: VaultText, replacingReference: Bool = false) throws -> VaultPaste {
        try attachmentEdit(assets, at: selection, to: part, actual: actual, replacingReference: replacingReference) {
            try save($0, to: part, folder: folder, expecting: actual)
        }
    }

    static func attachmentEdit(_ assets: [VaultAttachment], at selection: NSRange, to part: VaultDocument,
                               actual: VaultText, replacingReference: Bool = false,
                               writing: ((String) throws -> VaultText)? = nil) throws -> VaultPaste {
        let original = actual.value
        guard let range = Range(selection, in: original) else {
            throw VaultError.invalid("光标位置已变化。请重新选择插入位置。")
        }
        let fresh = replacingReference ? assets : assets.filter { !original.contains($0.markdown) }
        guard !fresh.isEmpty else {
            return VaultPaste(body: actual, assets: assets, insertedLinks: 0, caret: NSMaxRange(selection), editRange: selection, insertion: "")
        }
        let prefix = String(original[..<range.lowerBound])
        let suffix = String(original[range.upperBound...])
        let before = prefix.isEmpty || prefix.hasSuffix("\n") ? "" : "\n"
        let after = suffix.hasPrefix("\n") ? "" : "\n"
        let insertion = replacingReference ? fresh.map(\.markdown).joined(separator: " ") :
            before + fresh.map(\.markdown).joined(separator: "\n") + after
        let value = prefix + insertion + suffix
        guard value.utf8.count <= 16 * 1024 * 1024 else { throw VaultError.tooLarge }
        let result = try writing?(value) ?? VaultText(Data(value.utf8), filename: part.filename)
        return VaultPaste(body: result, assets: assets, insertedLinks: fresh.count, caret: prefix.utf16.count + insertion.utf16.count,
                          editRange: selection, insertion: insertion)
    }

    enum Source {
        case file(FileHandle, CopyStamp), bytes(Data)
        var size: Int64 {
            switch self {
            case .file(_, let stamp): stamp.size
            case .bytes(let data): Int64(data.count)
            }
        }
    }

    static func input(_ value: VaultImport) throws -> (VaultAttachmentGroup, String, Source) {
        switch value {
        case .file(let url):
            let name = try VaultPaths.name(url.lastPathComponent)
            let file = try VaultDirectory.externalReader(url)
            let before = try stamp(file)
            let header = try file.read(upToCount: 65_536) ?? Data()
            try file.seek(toOffset: 0)
            return (VaultAttachmentGroup.classify(name: name, header: header), name, .file(file, before))
        case .png(let data):
            return try raster(data, type: "png", signature: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        case .jpeg(let data):
            return try raster(data, type: "jpg", signature: [0xff, 0xd8, 0xff])
        case .text(let text):
            let data = Data(text.utf8)
            guard !text.trimmed.isEmpty, data.count <= 1024 * 1024, !data.contains(0) else {
                throw VaultError.invalid("文本材料不能为空或超过 1 MiB。")
            }
            let id = VaultPaths.digest(data).prefix(10).map { String(format: "%02x", $0) }.joined()
            return (.docs, "笔记-\(id).txt", .bytes(data))
        }
    }

    private static func raster(_ data: Data, type: String, signature: [UInt8]) throws -> (VaultAttachmentGroup, String, Source) {
        guard data.starts(with: signature), data.count > 24, data.count <= 64 * 1_024 * 1_024 else {
            throw VaultError.unsupported("剪贴板图片超过限制或已损坏")
        }
        let tag = VaultPaths.digest(data).prefix(10).map { String(format: "%02x", $0) }.joined()
        return (.images, "image-\(tag).\(type)", .bytes(data))
    }

    private static func publishAttachment(_ staging: String, in folder: VaultDirectory, filename: String, digest: Data) throws -> (name: String, created: Bool) {
        let ext = (filename as NSString).pathExtension
        let base = (filename as NSString).deletingPathExtension
        for i in 1...10_000 {
            let candidate = i == 1 ? filename : base + "-\(i)" + (ext.isEmpty ? "" : "." + ext)
            if let node = try folder.node(candidate) {
                if node == .file, try hash(candidate, in: folder) == digest { return (candidate, false) }
                continue
            }
            do {
                try folder.publish(staging, as: candidate)
                return (candidate, true)
            } catch VaultError.collision { continue }
        }
        throw VaultError.collision(filename)
    }

    private struct PublicationStamp: Equatable {
        let identity: VaultIdentity
        let size: Int64
        let modifiedSeconds: Int
        let modifiedNanos: Int
        let changedSeconds: Int
        let changedNanos: Int

        init(_ info: stat) {
            identity = VaultIdentity(info)
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanos = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanos = info.st_ctimespec.tv_nsec
        }
    }

    struct CopyStamp: Equatable {
        let size: Int64
        let seconds: Int
        let nanos: Int
    }

    static func stamp(_ handle: FileHandle) throws -> CopyStamp {
        var state = stat()
        guard fstat(handle.fileDescriptor, &state) == 0 else { throw VaultError.system("检查附件原件", errno) }
        return CopyStamp(size: state.st_size, seconds: state.st_mtimespec.tv_sec, nanos: state.st_mtimespec.tv_nsec)
    }

    private static func hash(_ name: String, in folder: VaultDirectory) throws -> Data {
        let input = try folder.reader(name)
        defer { try? input.close() }
        return try VaultPaths.digest(input)
    }

    private static func attachment(_ group: VaultAttachmentGroup, path: [String], name: String) -> VaultAttachment {
        VaultAttachment(group: group, filename: name, relativePath: (path + [group.rawValue, name]).joined(separator: "/"))
    }

    private func rootURL(for project: String, components: [String]) -> URL {
        components.reduce(root.appending(path: project)) { $0.appending(path: $1) }
    }
}
