import Foundation

public struct HandoffArchive: Sendable {
    public let run: HandoffRun
    let files: BlobStore

    /// Only the archived request and the chosen original bytes. No receipts or unselected workspace data.
    public func write(to destination: URL) throws {
        try run.verify()
        try BlobStore.writeNewFolder(at: destination) { folder in
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(run.manifest).write(to: folder.appending(path: "handoff.json"))
            try Data(run.request.utf8).write(to: folder.appending(path: "request.md"))
            for item in run.manifest.materials {
                if let relative = item.attachmentPath {
                    try files.export(item.material, relativePath: relative, to: folder)
                }
            }
        }
    }
}

extension StudioStore {
    public func handoffArchive(_ runID: UUID) throws -> HandoffArchive {
        try HandoffArchive(run: handoff(runID), files: files)
    }
}

extension BlobStore {
    static func writeNewFolder(at destination: URL, _ build: (URL) throws -> Void) throws {
        let fm = FileManager.default
        guard destination.isFileURL, !fm.fileExists(atPath: destination.path) else {
            throw StudioError.invalid("请为导出选择新的本地文件夹。")
        }
        let staging = destination.deletingLastPathComponent().appending(path: ".intent-\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        try build(staging)
        try fm.moveItem(at: staging, to: destination)
    }

    func export(_ item: MaterialVersion, relativePath: String, to folder: URL) throws {
        let name = item.filename
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0"),
              relativePath == item.relativePath else {
            throw StudioError.invalid("附件名称或路径无效。")
        }
        let output = folder.appending(path: relativePath)
        try Self.makeDirectory(output.deletingLastPathComponent())
        try copy(item, to: output)
    }
}
