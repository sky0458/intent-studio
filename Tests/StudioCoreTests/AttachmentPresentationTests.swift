import Foundation
import MarkdownEngine
import Testing
@testable import StudioCore

private func references(_ source: String) -> [PresentationReference] {
    StandardMarkdownInspection(source).links.map { .init(range: $0.range, target: $0.href, label: $0.label, kind: $0.image ? "image" : "link") }
}

@Test func independentReferenceDisplaySurvivesPrefixEditsAndReload() throws {
    let initial = "先看图片\n\n![同一原件](../../附件/images/a.png)\n\n后看图片\n\n![同一原件](../../附件/images/a.png)\n"
    let refs = references(initial)
    #expect(refs.count == 2)
    var index = PresentationReferenceLedger()
    index.reconcile(initial, references: refs)
    index.set(.init(.title), for: refs[0])
    index.set(.init(.large), for: refs[1])
    let first = index.catalog.entries[0].id
    let second = index.catalog.entries[1].id
    #expect(first != second)
    let updated = "新增中文👩‍💻\n\n" + initial
    let moved = references(updated)
    index.reconcile(updated, references: moved)
    #expect(index.presentation(for: moved[0]) == .init(.title))
    #expect(index.presentation(for: moved[1]) == .init(.large))
    let changed = updated.replacingOccurrences(of: "同一原件", with: "修改标题", options: [], range: updated.range(of: "同一原件"))
    let retitled = references(changed)
    index.reconcile(changed, references: retitled)
    #expect(index.catalog.entries.map(\.id) == [first, second])
    var restarted = PresentationReferenceLedger()
    restarted.reconcile(changed, references: retitled, saved: index.catalog)
    #expect(restarted.catalog.entries.map(\.id) == [first, second])
    #expect(restarted.presentation(for: retitled[1]) == .init(.large))
}

@Test func persistedAmbiguityDoesNotAssignStyleToWrongDuplicate() {
    let snippet = String(repeating: "x", count: 40) + "\n\n![同一个](../../附件/images/a.png)\n\n" +
        String(repeating: "y", count: 40) + "\n\n"
    let text = snippet + snippet
    var source = PresentationReferenceLedger()
    let refs = references(text)
    source.reconcile(text, references: refs)
    source.set(.init(.title), for: refs[0])
    let edited = "换了文档开头\n\n" + snippet + snippet + snippet
    var loaded = PresentationReferenceLedger()
    loaded.reconcile(edited, references: references(edited), saved: source.catalog)
    #expect(loaded.catalog.entries.isEmpty)
}

@Test func attachmentMetadataMovesWithVaultWithoutChangingMarkdownOrPromptHistory() throws {
    let base = FileManager.default.temporaryDirectory.appending(path: "v41-sidecar-\(UUID())")
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: base) }
    let root = base.appending(path: "更新前")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let store = try VaultStore(root: root)
    let p = try store.createProject("分开")
    let item = try store.createDemand("材料", in: p.name)
    let text = "👩‍💻\n\n![试图](../../附件/images/a.png)\r\n"
    let before = try store.save(text, to: .requirement, of: item, expecting: store.read(.requirement, of: item))
    let work = try store.save(text, to: .prompt, of: item, expecting: store.read(.prompt, of: item))
    let version = try store.savePromptVersion(of: item, expecting: work)
    var placements = PresentationReferenceLedger()
    let links = references(text)
    placements.reconcile(text, references: links)
    placements.set(.init(.title), for: links[0])
    try store.savePresentation(placements.catalog, in: item, document: .requirement)
    placements.set(.init(.small), for: links[0])
    try store.savePresentation(placements.catalog, in: item, document: .prompt, history: version)
    #expect(try store.presentation(in: item, document: .prompt).entries.isEmpty)
    #expect(try store.read(.requirement, of: item) == before)
    #expect(try store.read(.prompt, of: item) == work)
    #expect(try store.readPromptVersion(version, of: item) == work)
    #expect(try store.promptVersions(of: item).map(\.number) == [1])
    let moved = base.appending(path: "移动后")
    try FileManager.default.moveItem(at: root, to: moved)
    let relocated = try VaultStore(root: moved)
    #expect(try relocated.presentation(in: item, document: .requirement).entries[0].presentation.mode == .title)
    #expect(try relocated.presentation(in: item, document: .prompt, history: version).entries[0].presentation.mode == .small)
    let sidecar = try relocated.demandURL(item, file: .requirement).deletingLastPathComponent().appending(path: ".intent-presentation.json")
    try Data("not a sidecar".utf8).write(to: sidecar)
    #expect(try relocated.presentation(in: item, document: .requirement).entries.isEmpty)
    try FileManager.default.removeItem(at: sidecar)
    let outside = base.appending(path: "outside")
    try Data("保持原样".utf8).write(to: outside)
    try FileManager.default.createSymbolicLink(at: sidecar, withDestinationURL: outside)
    #expect(throws: VaultError.self) { try relocated.savePresentation(placements.catalog, in: item, document: .requirement) }
    #expect(try Data(contentsOf: outside) == Data("保持原样".utf8))
    #expect(try relocated.read(.requirement, of: item) == before)
}

@Test func originalCopyAndExportDoNotFollowSymlinksOrOverwriteExistingFiles() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "v41-original-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try VaultStore(root: root)
    let project = try store.createProject("安全")
    let demand = try store.createDemand("验证", in: project.name)
    let file = root.appending(path: "输入 (图).png")
    let pristine = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAABYAAAASCAIAAADQR7l6AAAAGklEQVR4nGPYYhJJIWIYNWLUiFEjRo2gnxEAb8zwnM4b6C0AAAAASUVORK5CYII="))
    try pristine.write(to: file)
    let record = try store.paste([.file(file)], at: NSRange(location: 0, length: 0), into: demand, expecting: store.read(.requirement, of: demand))
    let asset = try #require(record.assets.first)
    let target = MarkdownReference(href: asset.markdownHref, label: asset.filename, image: true)
    let image = try store.originalImage(target, demand: demand)
    #expect(image.width == 22 && image.height == 18 && image.bytes == pristine)
    let export = root.appending(path: "导出.png")
    try store.exportAttachment(target, demand: demand, to: export)
    #expect(try Data(contentsOf: export) == pristine)
    #expect(throws: VaultError.self) { try store.exportAttachment(target, demand: demand, to: export) }
    let original = try store.attachmentInfo(target, demand: demand)
    try FileManager.default.removeItem(at: original.url)
    try FileManager.default.createSymbolicLink(at: original.url, withDestinationURL: export)
    #expect(throws: VaultError.self) { try store.originalImage(target, demand: demand) }
    #expect(throws: VaultError.self) { try store.readAttachment(target, demand: demand, limit: 1024) }
    #expect(throws: VaultError.self) {
        try store.attachmentInfo(.init(href: "https://example.invalid/a.png", label: "X", image: true), demand: demand)
    }
}
