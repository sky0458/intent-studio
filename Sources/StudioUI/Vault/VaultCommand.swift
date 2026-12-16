import Foundation
import StudioCore

/// Explicit local commands for inspecting portable data and creating isolated examples.
@MainActor
public enum VaultCommand {
    public static func run(_ args: [String]) async throws -> Bool {
        switch args.first {
        case "--vault-example":
            guard args.count == 2 else { throw VaultError.invalid("--vault-example <不存在的目录>") }
            try await sample(URL(filePath: args[1], directoryHint: .isDirectory))
        case "--vault-inspect":
            guard args.count == 2 else { throw VaultError.invalid("--vault-inspect <资源库目录>") }
            let vault = try VaultStore(root: URL(filePath: args[1], directoryHint: .isDirectory))
            let rows = try vault.projects().map { project in
                Row(project: project.name, attachments: project.attachmentDirectory,
                    demands: try vault.demands(in: project.name).map { demand in
                        Summary(name: demand.name, versions: try vault.promptVersions(of: demand).map(\.number))
                    })
            }
            print(String(decoding: try JSONEncoder().encode(rows), as: UTF8.self))
        default: return false
        }
        return true
    }

    private struct Row: Encodable {
        let project: String
        let attachments: String
        let demands: [Summary]
    }

    private struct Summary: Encodable {
        let name: String
        let versions: [Int]
    }

    private static func sample(_ root: URL) async throws {
        guard !FileManager.default.fileExists(atPath: root.path) else { throw VaultError.collision(root.lastPathComponent) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let session = VaultSession(root: root, preferences: false)
        guard let store = session.store else { throw VaultError.missingLibrary }
        session.beginCreation(in: nil)
        session.inline?.name = "项目 A"
        session.finishCreation()
        guard let project = session.project else { throw VaultError.missing }
        try session.setAttachmentDirectory("物料 栏/贴图和文档", project: project.name)
        session.beginCreation(in: project.name)
        session.inline?.name = "取消示例"
        session.cancelCreation()
        session.beginCreation(in: project.name)
        session.inline?.name = "中文需求"
        session.finishCreation()
        guard let demand = session.demand else { throw VaultError.missing }
        session.edit("# 最新正文\n")
        let src = root.appending(path: ".demo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: src) }
        let file = src.appending(path: "会议 记录(2026).txt")
        let other = src.appending(path: "样本.bin")
        try Data("原版文档".utf8).write(to: file)
        try Data([0, 1, 2, 3]).write(to: other)
        guard let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=") else { throw VaultError.missing }
        let inputs: [VaultImport] = [.file(file), .png(png), .file(other)]
        try await session.paste(inputs, at: NSRange(location: session.text.utf16.count, length: 0))
        let before = session.text
        try await session.paste(inputs, at: NSRange(location: session.text.utf16.count, length: 0))
        guard before == session.text else { throw VaultError.damaged("重复粘贴没有复用") }
        try Data("新版文档".utf8).write(to: file, options: .atomic)
        try await session.paste([.file(file)], at: NSRange(location: session.text.utf16.count, length: 0))
        try session.switchPart(.prompt)
        session.edit("正式保存的 Prompt")
        try session.saveVersion()
        session.edit("仅保存到工作稿")
        try session.switchPart(.requirement)
        guard try store.demands(in: project.name) == [demand], try store.promptVersions(of: demand).count == 1 else {
            throw VaultError.damaged("内联建档或 Prompt 版本")
        }
        print(root.path)
    }
}
