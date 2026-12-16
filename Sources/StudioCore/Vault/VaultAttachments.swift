import Darwin
import Foundation

public struct VaultAttachment: Identifiable, Equatable, Sendable {
    public let group: VaultAttachmentGroup
    public let filename: String
    public let relativePath: String
    public var id: String { relativePath }

    /// A portable relative Markdown URL, resolved from Project/需求/<Title>/需求.md.
    public var markdown: String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~/")
        let encoded = relativePath.addingPercentEncoding(withAllowedCharacters: safe) ?? relativePath
        let label = filename.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        let image = group == .images ? "!" : ""
        return "\(image)[\(label)](../../\(encoded))"
    }
}

public enum VaultImport: Sendable {
    case file(URL)
    case png(Data)
}

public struct VaultPaste: Sendable {
    public let body: VaultText
    public let assets: [VaultAttachment]
    public let insertedLinks: Int
    public let caret: Int
}

extension VaultStore {
    public func attachments(in project: String) throws -> [VaultAttachment] {
        try atRoot { root in
            let project = try Self.projectFolder(project, in: root)
            let path = try VaultPaths.attachments(Self.project(project).attachmentDirectory)
            let parent: VaultDirectory
            do { parent = try project.directory(path) }
            catch VaultError.system(_, let code) where code == ENOENT { return [] }
            return try VaultAttachmentGroup.allCases.flatMap { group -> [VaultAttachment] in
                guard try parent.node(group.rawValue) != nil else { return [] }
                let folder = try parent.directory(group.rawValue)
                return try Self.sortedNames(folder).compactMap { name in
                    guard try folder.node(name) == .file else { return nil }
                    return Self.attachment(group, path: path, name: name)
                }
            }
        }
    }

    public func attachmentURL(_ asset: VaultAttachment, project: String) throws -> URL {
        try atRoot { root in
            let directory = try Self.projectFolder(project, in: root)
            let config = try Self.project(directory)
            let path = try VaultPaths.attachments(config.attachmentDirectory)
            guard Self.attachment(asset.group, path: path, name: asset.filename) == asset else {
                throw VaultError.unsupported("附件路径已改变")
            }
            _ = try directory.directory(path).directory(asset.group.rawValue).reader(asset.filename)
            return rootURL(for: project, components: path + [asset.group.rawValue, asset.filename])
        }
    }

    public func paste(_ items: [VaultImport], at selection: NSRange, into demand: VaultDemand,
                      expecting previous: VaultText) throws -> VaultPaste {
        guard !items.isEmpty else { throw VaultError.unsupported("没有可粘贴的图片或文件") }
        return try atRoot(writing: true) { root in
            let project = try Self.projectFolder(demand.project, in: root)
            let config = try Self.project(project)
            let path = try VaultPaths.attachments(config.attachmentDirectory)
            let room = try Self.demandFolder(demand, in: root)
            let actual = try Self.read(.requirement, folder: room)
            guard actual.token == previous.token else { throw VaultError.conflict(VaultDocument.requirement.filename) }
            let original = actual.value
            guard let range = Range(selection, in: original) else {
                throw VaultError.invalid("光标位置已变化。请重新选择插入位置。")
            }
            let attachmentRoot = try project.directory(path, create: true)
            var created: [(dir: VaultDirectory, name: String, hash: Data)] = []
            do {
                var result = [VaultAttachment]()
                var inserted = Set<String>()
                for item in items {
                    try Task.checkCancellation()
                    let (group, filename, source) = try Self.input(item)
                    let folder = try attachmentRoot.directory(group.rawValue, create: true)
                    var digest = Data()
                    let stage = try folder.stagedFile { destination in
                        switch source {
                        case .file(let file, let before):
                            defer { try? file.close() }
                            digest = try VaultPaths.digest(file, copyingTo: destination)
                            guard try Self.stamp(file) == before else {
                                throw VaultError.conflict(filename)
                            }
                        case .bytes(let data):
                            try destination.write(contentsOf: data)
                            digest = VaultPaths.digest(data)
                        }
                    }
                    defer { folder.unlink(stage) }
                    let publication = try Self.publishAttachment(stage, in: folder, filename: filename, digest: digest)
                    if publication.created { created.append((folder, publication.name, digest)) }
                    let reference = Self.attachment(group, path: path, name: publication.name)
                    if inserted.insert(reference.id).inserted { result.append(reference) }
                }

                let fresh = result.filter { !original.contains($0.markdown) }
                let body: VaultText
                let caret: Int
                if fresh.isEmpty {
                    body = actual
                    caret = selection.location + selection.length
                } else {
                    let prefix = String(original[..<range.lowerBound])
                    let suffix = String(original[range.upperBound...])
                    let before = prefix.isEmpty || prefix.hasSuffix("\n") ? "" : "\n"
                    let after = suffix.hasPrefix("\n") ? "" : "\n"
                    let insertion = before + fresh.map(\.markdown).joined(separator: "\n") + after
                    body = try Self.save(prefix + insertion + suffix, to: .requirement, folder: room, expecting: previous)
                    caret = prefix.utf16.count + insertion.utf16.count
                }
                return VaultPaste(body: body, assets: result, insertedLinks: fresh.count, caret: caret)
            } catch {
                for item in created.reversed() where (try? Self.hash(item.name, in: item.dir)) == item.hash {
                    item.dir.unlink(item.name)
                }
                throw error
            }
        }
    }

    private enum Source { case file(FileHandle, CopyStamp), bytes(Data) }

    private static func input(_ value: VaultImport) throws -> (VaultAttachmentGroup, String, Source) {
        switch value {
        case .file(let url):
            let name = try VaultPaths.name(url.lastPathComponent)
            let file = try VaultDirectory.externalReader(url)
            let before = try stamp(file)
            let header = try file.read(upToCount: 65_536) ?? Data()
            try file.seek(toOffset: 0)
            return (VaultAttachmentGroup.classify(name: name, header: header), name, .file(file, before))
        case .png(let data):
            guard data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), data.count > 24,
                  data.count <= 64 * 1_024 * 1_024 else { throw VaultError.unsupported("剪贴板 PNG 超过限制或已损坏") }
            let tag = VaultPaths.digest(data).prefix(10).map { String(format: "%02x", $0) }.joined()
            return (.images, "image-\(tag).png", .bytes(data))
        }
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

    private struct CopyStamp: Equatable {
        let size: Int64
        let seconds: Int
        let nanos: Int
    }

    private static func stamp(_ handle: FileHandle) throws -> CopyStamp {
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
