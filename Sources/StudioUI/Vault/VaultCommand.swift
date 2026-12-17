import Foundation
import MarkdownEngine
import StudioCore

/// Explicit local commands for inspecting portable data and creating isolated examples.
@MainActor
public enum VaultCommand {
    public static func run(_ args: [String]) async throws -> Bool {
        switch args.first {
        case "--workspace-pointer-native-diagnostics":
            guard args.count == 2 else { throw VaultError.invalid("--workspace-pointer-native-diagnostics <不存在的目录>") }
            try await NativeWorkspacePointerDiagnostics.run(in: URL(filePath: args[1], directoryHint: .isDirectory))
        case "--parallel-workspace-native-diagnostics":
            guard args.count == 2 || (args.count == 3 && args[2] == "--scale") else {
                throw VaultError.invalid("--parallel-workspace-native-diagnostics <不存在的目录> [--scale]")
            }
            try await NativeParallelWorkspaceDiagnostics.run(in: URL(filePath: args[1], directoryHint: .isDirectory), scale: args.count == 3)
        case "--intent-stream-native-diagnostics":
            guard args.count == 2 else { throw VaultError.invalid("--intent-stream-native-diagnostics <不存在的目录>") }
            _ = try await NativeIntentStreamDiagnostics.run(in: URL(filePath: args[1], directoryHint: .isDirectory))
        case "--glass-workspace-native-diagnostics":
            guard args.count == 2 else { throw VaultError.invalid("--glass-workspace-native-diagnostics <不存在的目录>") }
            _ = try await NativeThemeDiagnostics.run(in: URL(filePath: args[1], directoryHint: .isDirectory))
        case "--material-links-native-diagnostics":
            guard args.count == 2 else { throw VaultError.invalid("--material-links-native-diagnostics <不存在的目录>") }
            _ = try await NativeMaterialDiagnostics.run(in: URL(filePath: args[1], directoryHint: .isDirectory))
        case "--v41-native-diagnostics":
            guard args.count == 2 else { throw VaultError.invalid("--v41-native-diagnostics <不存在的目录>") }
            try await NativeAttachmentDiagnostics.run(in: URL(filePath: args[1], directoryHint: .isDirectory))
        case "--v4-native-diagnostics":
            guard args.count == 2 || args.count == 3,
                  let seconds = args.count == 3 ? Double(args[2]) : 60 else {
                throw VaultError.invalid("--v4-native-diagnostics <不存在的目录> [输入采样秒数]")
            }
            try await NativeEditorDiagnostics.run(in: URL(filePath: args[1], directoryHint: .isDirectory), seconds: seconds)
        case "--vault-example":
            guard args.count == 2 else { throw VaultError.invalid("--vault-example <不存在的目录>") }
            try await sample(URL(filePath: args[1], directoryHint: .isDirectory))
        case "--vault-render-check":
            guard args.count == 2 else { throw VaultError.invalid("--vault-render-check <资源库目录>") }
            let vault = try VaultStore(root: URL(filePath: args[1], directoryHint: .isDirectory))
            var reports: [RenderCheck] = []
            for project in try vault.projects() {
                for item in try vault.demands(in: project.name) {
                    for document in VaultDocument.allCases {
                        let original = try vault.read(document, of: item).value
                        reports.append(try await render(original, as: document.rawValue, demand: item, in: vault))
                    }
                    for version in try vault.promptVersions(of: item) {
                        let original = try vault.readPromptVersion(version, of: item).value
                        reports.append(try await render(original, as: "V\(version.number)", demand: item, in: vault))
                    }
                }
            }
            print(String(decoding: try JSONEncoder().encode(reports), as: UTF8.self))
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

    private struct RenderCheck: Encodable {
        let document: String
        let decodedImages: Int
        let verifiedFiles: Int
    }

    private static func render(_ text: String, as label: String, demand: VaultDemand, in store: VaultStore) async throws -> RenderCheck {
        let links = StandardMarkdownInspection(text).links
        var visited = Set<String>()
        var imageCount = 0
        var fileCount = 0
        for link in links where visited.insert(link.href).inserted {
            let target = MarkdownReference(href: link.href, label: link.label, image: link.image)
            if let asset = try? store.markdownAsset(target, demand: demand) {
                if asset.thumbnail == nil { fileCount += 1 } else { imageCount += 1 }
            }
        }
        return RenderCheck(document: label, decodedImages: imageCount, verifiedFiles: fileCount)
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
        session.edit("# 最新正文\n", in: .requirement)
        session.edit("正式保存的 Prompt", in: .prompt)
        session.direction(.sideBySide)
        session.resize(0.61, finished: true)
        session.direction(.stacked)
        let src = root.appending(path: ".demo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: src) }
        let file = src.appending(path: "会议 记录(2026).txt")
        let other = src.appending(path: "样本.bin")
        try Data("原版文档".utf8).write(to: file)
        try Data([0, 1, 2, 3]).write(to: other)
        guard let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAABYAAAASCAIAAADQR7l6AAAAGklEQVR4nGPYYhJJIWIYNWLUiFEjRo2gnxEAb8zwnM4b6C0AAAAASUVORK5CYII=") else { throw VaultError.missing }
        let inputs: [VaultImport] = [.file(file), .png(png), .file(other)]
        try await session.paste(inputs, at: session.attachmentInsertion(in: .requirement))
        let before = session.buffer(.requirement).text
        try await session.paste(inputs, at: session.attachmentInsertion(in: .requirement))
        guard before == session.buffer(.requirement).text else { throw VaultError.damaged("重复粘贴没有复用") }
        try Data("新版文档".utf8).write(to: file, options: .atomic)
        try await session.paste([.file(file)], at: session.attachmentInsertion(in: .requirement))
        let originals = try store.attachments(in: project.name)
        guard let image = originals.first(where: { $0.group == .images }),
              let document = originals.first(where: { $0.filename == "会议 记录(2026).txt" }) else { throw VaultError.missing }
        try await session.paste([.png(png)], at: session.attachmentInsertion(in: .prompt), into: .prompt)
        try session.linkFromProject(document, to: .prompt, selection: session.selectionID)
        try session.saveVersion()
        session.edit("仅保存到工作稿\n" + image.markdown + "\n" + document.markdown, in: .prompt)
        try session.flush()
        guard try store.demands(in: project.name) == [demand], try store.promptVersions(of: demand).count == 1 else {
            throw VaultError.damaged("内联建档或 Prompt 版本")
        }
        print(root.path)
    }
}
