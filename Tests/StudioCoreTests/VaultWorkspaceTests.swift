import Foundation
import Testing
@testable import StudioCore

private func withWorkspace(_ run: (VaultStore, URL) throws -> Void) throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "IntentWorkspace-Test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    try run(VaultStore(root: root), root)
}

@Test func parallelWorkspacePublishesOnlyEffectiveDraftsAndKeepsThePortableTitleIndependent() throws {
    try withWorkspace { vault, _ in
        _ = try vault.createProject("实验项目")
        #expect(throws: VaultError.self) { try vault.createWorkspaceDemand(in: "实验项目", requirement: " \n", prompt: "") }
        #expect(try vault.streamIndex().entries.isEmpty)
        let source = "真实正文\r\n跨行，以原字节保留 ☕"
        let entry = try vault.createWorkspaceDemand(in: "实验项目", requirement: source, prompt: "原始 Prompt")
        #expect(entry.title == nil)
        #expect(try vault.read(.requirement, of: entry.demand).value.utf8.elementsEqual(source.utf8))
        #expect(try vault.read(.prompt, of: entry.demand).value == "原始 Prompt")
        #expect(try vault.streamVersionPage(of: entry.demand).total == 0)
        let named = try vault.setWorkspaceTitle("以后补这个标题", for: entry.demand)
        #expect(named.id == entry.id && named.demand == entry.demand && named.title == "以后补这个标题")
        #expect(try vault.setWorkspaceTitle("", for: entry.demand).title == nil)
        #expect(try vault.streamIndex().entries.single?.id == entry.id)
        #expect(try vault.read(.requirement, of: entry.demand).value == source)
        let attachmentOnly = try vault.createWorkspaceDemand(in: "实验项目", requirement: "", prompt: "",
                                                               imports: [.text("一个只粘贴资料的节点")], into: .prompt)
        #expect(attachmentOnly.title == nil)
        #expect(try vault.read(.requirement, of: attachmentOnly.demand).value.isEmpty)
        #expect(try vault.read(.prompt, of: attachmentOnly.demand).value.contains("../../../.intent-studio-originals/"))
        #expect(try vault.streamMaterials(of: attachmentOnly.demand, alsoReferenced: []).single?.attachment.isWorkspaceOriginal == true)
    }
}

@Test func sameWorkspaceOriginalHasOneFileAcrossProjectsAndLegacyIsStillConfined() throws {
    try withWorkspace { vault, root in
        let a = try vault.createProjectWithDemand("项目甲", title: "验证单份")
        let b = try vault.createProjectWithDemand("项目乙", title: "验证跨项目")
        let staging = root.appending(path: "独立待导入文件")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        let aFile = staging.appending(path: "源 (百分比%).txt")
        let bFile = staging.appending(path: "改名后.md")
        let data = Data("同一份资料的中文、空格和身份🔒".utf8)
        try data.write(to: aFile); try data.write(to: bFile)
        let first = try #require(vault.importWorkspaceMaterials([.file(aFile)]).single)
        let same = try #require(vault.importWorkspaceMaterials([.file(bFile)]).single)
        #expect(first == same && first.isWorkspaceOriginal)
        #expect(first.markdownHref.hasPrefix("../../../.intent-studio-originals/"))
        #expect(first.markdownHref.contains("%25"))
        let ref = MarkdownReference(href: first.markdownHref, label: first.filename, image: false)
        let fromA = try vault.attachmentInfo(ref, demand: a)
        let fromB = try vault.attachmentInfo(ref, demand: b)
        #expect(fromA.contentID == fromB.contentID && fromA.url == fromB.url)
        #expect(try vault.readAttachment(ref, demand: b, limit: 1024) == data)
        #expect(try vault.workspaceMaterialPage(project: nil, query: "百分比", limit: 5).rows.single?.object.attachment == first)
        #expect(try vault.workspaceMaterialPage(project: b.project, query: "", limit: 5).rows.isEmpty)
        try vault.includeWorkspaceMaterials([first], inProject: a.project)
        _ = try vault.includeStreamMaterials([first], in: b)
        #expect(try vault.workspaceMaterialPage(project: a.project, query: "", limit: 5).rows.single?.object.attachment == first)
        #expect(try vault.workspaceMaterialPage(project: b.project, query: "", limit: 5).rows.single?.object.attachment == first)
        let made = try vault.link(first, at: 0, to: .prompt, of: b, expecting: vault.read(.prompt, of: b))
        let version = try vault.savePromptVersion(of: b, expecting: made.body, streamReferences: [first.id])
        #expect(version.materials?.single?.relativePath == first.id)
        let local = try #require(vault.importStreamMaterials([.text("此前项目内的资料")], into: a).single)
        #expect(throws: VaultError.self) {
            try vault.attachmentInfo(.init(href: local.markdownHref, label: local.filename, image: false), demand: b)
        }
        #expect(VaultMarkdownPath.referenceID(first.markdownHref.replacingOccurrences(of: "../../../", with: "../../%2E%2E/")) == nil)
        #expect(VaultMarkdownPath.referenceID(first.markdownHref.replacingOccurrences(of: ".intent-studio-originals", with: "项目甲")) == nil)
        try FileManager.default.removeItem(at: fromA.url)
        try FileManager.default.createSymbolicLink(at: fromA.url, withDestinationURL: aFile)
        #expect(throws: VaultError.self) { try vault.attachmentInfo(ref, demand: b) }
        #expect(try vault.readPromptVersion(version, of: b).value == made.body.value)
    }
}

@Test func parallelProjectCursorNeverScansAnotherProjectOrSkipsSameTimestamp() throws {
    let all: [VaultStreamEntry] = (0..<10_000).map { i in
        .init(id: String(format: "%05d", i), demand: .init(project: "项目 \(i % 100)", name: "需求 \(i)"),
              modified: Date(timeIntervalSince1970: Double(i / 310)))
    }
    let catalog = VaultStreamIndex(projects: [], entries: all)
    #expect(catalog.inProject("项目 70").count == 100)
    var cursor: VaultStreamCursor?
    var seen: [VaultStreamEntry] = []
    repeat {
        let page = catalog.page(after: cursor, project: "项目 70")
        #expect(page.entries.count <= 5)
        seen += page.entries
        cursor = page.next
    } while cursor != nil
    #expect(seen == catalog.inProject("项目 70"))
    #expect(Set(seen.map(\.id)).count == 100)
    let middle = try #require(seen.dropFirst(70).first)
    #expect(catalog.preceding(middle.cursor, project: "项目 70") == Array(seen[65..<70]))
    let changed = VaultStreamEntry(id: middle.id, demand: middle.demand, modified: .distantFuture)
    let updated = catalog.replacing(changed)
    #expect(updated.inProject("项目 69") == catalog.inProject("项目 69"))
    #expect(updated.inProject("项目 70").first == changed)
    #expect(updated.entries.count == 10_000 && updated.entry(changed.id) == changed)
}

private extension Collection {
    var single: Element? { count == 1 ? first : nil }
}

@Test func reservationPublishesOnceWithOneIdentityAndValidBaselines() throws {
    try withWorkspace { vault, _ in
        let project = try vault.createProject("共享布局")
        let draft = VaultWorkspaceDraft(project: project.name)
        #expect(try vault.demands(in: project.name).isEmpty)
        #expect(throws: VaultError.self) { try vault.publishWorkspaceDraft(draft, requirement: "\n ", prompt: "") }
        #expect(try vault.demands(in: project.name).isEmpty)
        let before = "开头🧩选中尾部"
        let selected = ("开头🧩选中尾部" as NSString).range(of: "选中")
        let created = try vault.publishWorkspaceDraft(draft, requirement: "正文", prompt: before,
                                                        imports: [.text("一个原件")], into: .prompt, at: selected)
        #expect(created.entry.id == draft.entry.id && created.entry.demand == draft.entry.demand)
        #expect(created.attachmentEdit?.editRange == NSRange(location: NSMaxRange(selected), length: 0))
        #expect(created.prompt.value.hasPrefix("开头🧩选中\n") && created.prompt.value.hasSuffix("尾部"))
        #expect(created.prompt == (try vault.read(.prompt, of: draft.entry.demand)))
        #expect(created.requirement == (try vault.read(.requirement, of: draft.entry.demand)))
        #expect(throws: VaultError.self) { try vault.publishWorkspaceDraft(draft, requirement: "不覆盖", prompt: "") }
        #expect(try vault.streamIndex().entries.map(\.id) == [draft.entry.id])
        #expect(try vault.save("更新正文", to: .requirement, of: draft.entry.demand, expecting: created.requirement).value == "更新正文")
        #expect(try vault.streamVersionPage(of: draft.entry.demand).total == 0)
    }
}
