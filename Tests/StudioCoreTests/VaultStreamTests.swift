import Foundation
import Testing
@testable import StudioCore

private func streamTestRoot(_ body: (VaultStore, URL) throws -> Void) throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "IntentStreamCore-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    try body(try VaultStore(root: root), root)
}

@Test func streamMetadataCursorUsesGlobalEffectiveTimeAndUniqueStableIntentIdentity() throws {
    try streamTestRoot { store, root in
        _ = try store.createProject("另一个项目")
        var candidates: [VaultDemand] = [try store.createProjectWithDemand("时间流", title: "第一个")]
        for n in 1...11 {
            candidates.append(try store.createDemand("需求 \(n)", in: n.isMultiple(of: 2) ? "时间流" : "另一个项目"))
        }
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        for (i, demand) in candidates.enumerated() {
            for part in VaultDocument.allCases {
                try FileManager.default.setAttributes([.modificationDate: old.addingTimeInterval(Double(i / 2))],
                                                      ofItemAtPath: store.demandURL(demand, file: part).path)
            }
        }
        let index = try store.streamIndex()
        #expect(index.projects.count == 2)
        #expect(index.entries.count == 12)
        #expect(index.entries.first?.modified == old.addingTimeInterval(5))
        let a = index.page()
        let b = index.page(after: a.next)
        let c = index.page(after: b.next)
        let counts: [Int] = [a.entries.count, b.entries.count, c.entries.count]
        #expect(counts == [5, 5, 2])
        #expect(c.next == nil)
        #expect((a.entries + b.entries + c.entries).map(\.id) == index.entries.map(\.id))
        #expect(index.preceding(b.entries[0].cursor) == a.entries)
        #expect(index.page(project: "时间流").entries.allSatisfy({ $0.demand.project == "时间流" }))
        let legacy = try #require(candidates.last)
        let oldMarker = try store.demandURL(legacy, file: .prompt).deletingLastPathComponent().appending(path: ".intent-id")
        try FileManager.default.removeItem(at: oldMarker)
        let legacyID = try store.streamEntry(for: legacy).id
        #expect(legacyID.hasPrefix("directory:"))
        #expect(try store.streamEntry(for: store.renameDemand(legacy, to: "旧目录直接改名")).id == legacyID)
        #expect(!FileManager.default.fileExists(atPath: oldMarker.path))
        let original = candidates[0], initial = try store.streamEntry(for: original)
        _ = try store.read(.prompt, of: original)
        _ = try store.streamExcerpt(.prompt, of: original)
        _ = try store.streamVersionPage(of: original)
        try store.savePresentation(.init(entries: []), in: original, document: .prompt)
        #expect(try store.streamEntry(for: original).modified == initial.modified)
        let renamed = try store.renameDemand(original, to: "改名不影响身份")
        #expect(try store.streamEntry(for: renamed).id == initial.id)
        #expect(try store.streamEntry(for: renamed).modified == initial.modified)
        let current = try store.read(.prompt, of: renamed)
        _ = try store.save("真正编辑后抬升", to: .prompt, of: renamed, expecting: current)
        #expect(try store.streamIndex().entries.first?.demand == renamed)
        let copyPath = root.appending(path: "另一个项目/需求/外部副本")
        try FileManager.default.copyItem(at: store.demandURL(renamed, file: .prompt).deletingLastPathComponent(), to: copyPath)
        let afterCopy = try store.streamIndex()
        #expect(Set(afterCopy.entries.map(\.id)).count == afterCopy.entries.count)
    }
}

@Test func streamSharedPoolIsDemandScopedAndVersionSnapshotNeverCopiesAnOriginal() throws {
    try streamTestRoot { store, _ in
        let demand = try store.createProjectWithDemand("项目", title: "第一个需求")
        let other = try store.createDemand("另一个需求", in: demand.project)
        let first = try store.importStreamMaterials([.text("会议原始记录")], into: demand)
        #expect(first.count == 1)
        #expect(try store.read(.requirement, of: demand).value == "# 第一个需求\n\n")
        #expect(try store.read(.prompt, of: demand).value.isEmpty)
        #expect(try store.streamMaterials(of: other, alsoReferenced: []).isEmpty)
        #expect(try store.includeStreamMaterials(first, in: other) == 1)
        #expect(try store.attachments(in: demand.project).count == 1)
        let saved = try store.save("Prompt 初版", to: .prompt, of: demand, expecting: store.read(.prompt, of: demand))
        let oldStyle = try store.savePromptVersion(of: demand, expecting: saved)
        let v1 = try store.savePromptVersion(of: demand, expecting: saved, streamReferences: [])
        #expect(oldStyle.materials == nil)
        #expect(v1.materials?.map(\.relativePath) == first.map(\.id))
        let newer = try store.importStreamMaterials([.text("新资料"), .text("会议原始记录")], into: demand)
        #expect(newer.count == 2)
        #expect(try store.attachments(in: demand.project).count == 2)
        let after = try store.save("Prompt 新版", to: .prompt, of: demand, expecting: saved)
        for _ in 0..<6 { _ = try store.savePromptVersion(of: demand, expecting: after, streamReferences: []) }
        let page = try store.streamVersionPage(of: demand)
        let rest = try store.streamVersionPage(of: demand, before: page.next)
        #expect(page.rows.map(\.number) == [8, 7, 6, 5, 4])
        #expect(rest.rows.map(\.number) == [3, 2, 1])
        #expect(page.total == 8 && rest.next == nil)
        #expect(page.rows.first?.materials?.count == 2)
        #expect(try store.readPromptVersion(v1, of: demand).value == "Prompt 初版")
        #expect(v1.materials?.count == 1)
        #expect(try store.streamMaterials(of: other, alsoReferenced: []).count == 1)
    }
}

@Test func streamPreviewIsBoundedAndCannotReadOrAdmitSymbolicLinks() throws {
    try streamTestRoot { store, root in
        let demand = try store.createProjectWithDemand("白名单", title: "安全目录")
        let prompt = try store.demandURL(demand, file: .prompt)
        let payload = String(repeating: "🧪只读", count: 3000)
        _ = try store.save(payload, to: .prompt, of: demand, expecting: store.read(.prompt, of: demand))
        #expect(try store.streamExcerpt(.prompt, of: demand, maximum: 32).utf8.count <= 35)
        let asset = try #require(store.importStreamMaterials([.text("本地真实数据")], into: demand).first)
        let url = try store.attachmentURL(asset, project: demand.project)
        let outside = root.appending(path: "不可经符号链接读取")
        try Data("外部内容".utf8).write(to: outside)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: outside)
        #expect(try store.streamMaterials(of: demand, alsoReferenced: [asset.id]).isEmpty)
        #expect(throws: VaultError.self) { try store.includeStreamMaterials([asset], in: demand) }
        try FileManager.default.removeItem(at: prompt)
        try FileManager.default.createSymbolicLink(at: prompt, withDestinationURL: outside)
        #expect(try store.streamIndex().entries.isEmpty)
        #expect(throws: VaultError.self) { try store.streamExcerpt(.prompt, of: demand) }
    }
}


@Test func rosterKeepsPreviouslyRecordedMaterialAfterItsMarkdownLinkIsRemoved() throws {
    try streamTestRoot { store, _ in
        let item = try store.createProjectWithDemand("历史项目", title: "旧正文引用")
        let linked = try store.paste([.text("旧资源")], at: .init(location: 0, length: 0), into: item,
                                     document: .prompt, expecting: store.read(.prompt, of: item))
        let asset = try #require(linked.assets.first)
        let first = try store.savePromptVersion(of: item, expecting: linked.body, streamReferences: [asset.id])
        #expect(first.materials?.map(\.relativePath) == [asset.id])
        let noLink = try store.save("接着写但这次不引用", to: .prompt, of: item, expecting: linked.body)
        #expect(try store.streamMaterials(of: item, alsoReferenced: []).map(\.id) == [asset.id])
        let next = try store.savePromptVersion(of: item, expecting: noLink, streamReferences: [])
        #expect(next.materials?.map(\.relativePath) == [asset.id])
        #expect(try store.readPromptVersion(first, of: item).value == linked.body.value)
        #expect(try store.attachments(in: item.project).count == 1)
    }
}


@Test func streamFailedBatchRollsBackNewOriginalAndLeavesPoolAndExistingFileUnchanged() throws {
    try streamTestRoot { store, root in
        let item = try store.createProjectWithDemand("回滚项目", title: "不影响已保存的资料")
        let existing = try store.importStreamMaterials([.text("保留原件")], into: item)
        let before = try store.streamEntry(for: item)
        let missing = root.appending(path: "这份附件不存在.txt")
        #expect(throws: VaultError.self) {
            try store.importStreamMaterials([.text("不应留下的第一项"), .file(missing)], into: item)
        }
        #expect(try store.attachments(in: item.project) == existing)
        #expect(try store.streamMaterials(of: item, alsoReferenced: []).map(\.id) == existing.map(\.id))
        #expect(try store.streamEntry(for: item) == before)
    }
}
