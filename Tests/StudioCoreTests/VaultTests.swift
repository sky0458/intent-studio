import Darwin
import Foundation
import Testing
@testable import StudioCore

private final class VaultFixture {
    let parent = FileManager.default.temporaryDirectory.appending(path: "intent-vault-" + UUID().uuidString)
    let root: URL
    let store: VaultStore
    let project: VaultProject
    let item: VaultDemand

    init() throws {
        let location = parent.appending(path: "库")
        root = location
        try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
        store = try VaultStore(root: location)
        project = try store.createProject("示例工程", attachments: "素材 栏/附件")
        item = try store.createDemand("项目需求", in: project.name)
    }
    deinit { try? FileManager.default.removeItem(at: parent) }

    func paste(_ values: [VaultImport]) throws -> VaultPaste {
        let body = try store.read(.requirement, of: item)
        return try store.paste(values, at: NSRange(location: body.value.utf16.count, length: 0), into: item, expecting: body)
    }
}

@Test func vaultIsReadableWithoutAnAppAndOnlyPromptVersionsAreWritten() throws {
    let f = try VaultFixture()
    let old = try f.store.read(.requirement, of: f.item)
    try f.store.save("# 当前构思", to: .requirement, of: f.item, expecting: old)
    let draft = try f.store.read(.prompt, of: f.item)
    let first = try f.store.save("第一版 Prompt", to: .prompt, of: f.item, expecting: draft)
    let version = try f.store.savePromptVersion(of: f.item, expecting: first)
    try f.store.save("下一轮还在写", to: .prompt, of: f.item, expecting: first)
    let reopened = try VaultStore(root: f.root)
    #expect(try reopened.projects() == [f.project])
    #expect(try reopened.demands(in: f.project.name) == [f.item])
    #expect(try reopened.promptVersions(of: f.item) == [version])
    #expect(try reopened.readPromptVersion(version, of: f.item).value == "第一版 Prompt")
    #expect(try reopened.read(.prompt, of: f.item).value == "下一轮还在写")
    let bodyURL = try f.store.demandURL(f.item, file: .requirement)
    #expect(try String(contentsOf: bodyURL, encoding: .utf8) == "# 当前构思")
    let folder = bodyURL.deletingLastPathComponent()
    let versionFolder = folder.appending(path: "Prompt 版本/V000001")
    #expect(Set(try FileManager.default.contentsOfDirectory(atPath: versionFolder.path)) == ["Prompt.md", "version.json"])
    #expect(!FileManager.default.fileExists(atPath: f.root.appending(path: "workspace.sqlite").path))
}

@Test func portableRelativeLinksDeduplicateAndDisambiguateInAllThreeGroups() throws {
    let f = try VaultFixture()
    let original = f.parent.appending(path: "接口 样例(1) [甲].pdf")
    try Data("first".utf8).write(to: original)
    let unknown = f.parent.appending(path: "素材.unknown-intent-test")
    try Data("misc".utf8).write(to: unknown)
    let image = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII="))
    let input: [VaultImport] = [.file(original), .png(image), .file(unknown)]
    let first = try f.paste(input)
    #expect(first.assets.map(\.group) == [.docs, .images, .others])
    #expect(first.insertedLinks == 3)
    let repeated = try f.paste(input)
    #expect(repeated.insertedLinks == 0 && repeated.body == first.body)
    try Data("new bytes".utf8).write(to: original)
    let second = try f.paste([.file(original)])
    let added = try #require(second.assets.first)
    #expect(added.filename == "接口 样例(1) [甲]-2.pdf")
    #expect(second.insertedLinks == 1)
    let body = try f.store.demandURL(f.item, file: .requirement).deletingLastPathComponent()
    for asset in first.assets + second.assets {
        let href = try #require(asset.markdown.components(separatedBy: "](").last?.dropLast())
        let link = try #require(URL(string: String(href), relativeTo: body)?.absoluteURL)
        let target = try f.store.attachmentURL(asset, project: f.project.name)
        #expect(link.standardizedFileURL.path == target.standardizedFileURL.path)
    }
    let inventory = try f.store.attachments(in: f.project.name)
    #expect(inventory.count == 4)
    #expect(try Data(contentsOf: f.store.attachmentURL(first.assets[0], project: f.project.name)) == Data("first".utf8))
    #expect(try Data(contentsOf: f.store.attachmentURL(added, project: f.project.name)) == Data("new bytes".utf8))
    #expect(try f.store.promptVersions(of: f.item).isEmpty)
}

@Test func pathsCannotEscapeSafelyAndFailedBatchLeavesNoImportedFiles() throws {
    let f = try VaultFixture()
    let fm = FileManager.default
    let outside = f.parent.appending(path: "outside")
    try fm.createDirectory(at: outside, withIntermediateDirectories: false)
    let project = try f.store.folderURL(for: f.project)
    try fm.createSymbolicLink(at: project.appending(path: "别名"), withDestinationURL: outside)
    #expect(throws: VaultError.self) { try f.store.setAttachmentDirectory("别名/深处", for: f.project.name) }
    for path in ["../逃走", "/tmp", "资料//更多", "需求/不行", "资料/./无", "X\\Y", ".隐藏"] {
        #expect(throws: VaultError.invalidRelativePath) { try f.store.setAttachmentDirectory(path, for: f.project.name) }
    }
    #expect(throws: VaultError.invalidName) { try f.store.createDemand("../hidden", in: f.project.name) }
    #expect(try fm.contentsOfDirectory(atPath: outside.path).isEmpty)

    let first = f.parent.appending(path: "测试.txt")
    try Data("before".utf8).write(to: first)
    let link = f.parent.appending(path: "symlink.txt")
    try fm.createSymbolicLink(at: link, withDestinationURL: first)
    let original = try f.store.read(.requirement, of: f.item)
    #expect(throws: Error.self) { try f.paste([.file(first), .file(link)]) }
    #expect(try f.store.attachments(in: f.project.name).isEmpty)
    #expect(try f.store.read(.requirement, of: f.item) == original)

    let real = try f.store.demandURL(f.item, file: .requirement)
    try fm.removeItem(at: real)
    try fm.createSymbolicLink(at: real, withDestinationURL: first)
    #expect(throws: Error.self) { try f.store.save("cannot write", to: .requirement, of: f.item, expecting: original) }
    #expect(try Data(contentsOf: first) == Data("before".utf8))
}

@Test func editorUsesOptimisticDiskTokensAndDoesNotFollowAReplacedVault() throws {
    let f = try VaultFixture()
    let fm = FileManager.default
    let before = try f.store.read(.requirement, of: f.item)
    let url = try f.store.demandURL(f.item, file: .requirement)
    try Data("在 Zed 改过正文".utf8).write(to: url, options: .atomic)
    #expect(throws: VaultError.conflict("需求.md")) {
        try f.store.save("旧编辑器", to: .requirement, of: f.item, expecting: before)
    }
    #expect(try f.store.read(.requirement, of: f.item).value == "在 Zed 改过正文")
    let moved = f.parent.appending(path: "移动位置")
    try fm.moveItem(at: f.root, to: moved)
    #expect(throws: VaultError.missingLibrary) { try f.store.projects() }
    try fm.createDirectory(at: f.root, withIntermediateDirectories: false)
    #expect(throws: VaultError.missingLibrary) { try f.store.createProject("不要创建") }
    #expect(try fm.contentsOfDirectory(atPath: f.root.path).isEmpty)
    let reselected = try VaultStore(root: moved)
    #expect(try reselected.read(.requirement, of: f.item).value == "在 Zed 改过正文")
}

@Test func attachmentDirectoryChangesApplyOnlyToFuturePastesAndDoNotBreakLinks() throws {
    let f = try VaultFixture()
    let payload = f.parent.appending(path: "file.txt")
    try Data("example content".utf8).write(to: payload)
    let first = try f.paste([.file(payload)])
    let firstFile = try #require(first.assets.first)
    let diskURL = try f.store.attachmentURL(firstFile, project: f.project.name)
    _ = try f.store.setAttachmentDirectory("新的/材料", for: f.project.name)
    let second = try f.paste([.file(payload)])
    let secondFile = try #require(second.assets.first)
    #expect(secondFile.relativePath == "新的/材料/docs/file.txt")
    #expect(second.body.value.contains(firstFile.markdown) && second.body.value.contains(secondFile.markdown))
    #expect(try Data(contentsOf: diskURL) == Data("example content".utf8))
    #expect(try f.store.promptVersions(of: f.item).isEmpty)
}

@Test func attachmentTypesUseHeadersAndCreateOnlyTheGroupsThatAreUsed() throws {
    let f = try VaultFixture()
    let project = try f.store.folderURL(for: f.project)
    let area = project.appending(path: "素材 栏/附件")
    #expect(!FileManager.default.fileExists(atPath: area.path))
    let cases: [(String, Data, VaultAttachmentGroup)] = [
        ("扫描件.bin", Data("%PDF-1.7".utf8), .docs),
        ("表格.bin", Data([0x50, 0x4b, 0x03, 0x04]) + Data("xl/workbook.xml".utf8), .spreadsheets),
        ("slides.pptx", Data("representation".utf8), .slides),
        ("music.unknown", Data("fLaC".utf8), .audio),
        ("stream.mov", Data([0, 0, 0, 32]) + Data("ftypqt  ".utf8), .video),
        ("backup.unknown", Data([0x1f, 0x8b, 0x08]), .archives),
        ("无可用分类.bin", Data([0x00, 0x01, 0x02]), .others),
        ("图片.tmp", Data("GIF89a".utf8), .images)
    ]
    for (index, row) in cases.enumerated() {
        let (name, bytes, group) = row
        let file = f.parent.appending(path: name)
        try bytes.write(to: file)
        let paste = try f.paste([.file(file)])
        #expect(paste.assets.first?.group == group)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: area.path)) ==
                Set(cases.prefix(index + 1).map { $0.2.rawValue }))
    }
}

@Test func attachmentLinksResolveAfterMovingTheWholeProjectLibrary() throws {
    let f = try VaultFixture()
    let attachment = f.parent.appending(path: "参考 资料.txt")
    try Data("便携的文件".utf8).write(to: attachment)
    let imported = try f.paste([.file(attachment)])
    let item = try #require(imported.assets.first)
    let dst = f.parent.appending(path: "移动后")
    try FileManager.default.moveItem(at: f.root, to: dst)
    let vault = try VaultStore(root: dst)
    let markdownURL = try vault.demandURL(f.item, file: .requirement)
    let raw = try #require(item.markdown.components(separatedBy: "](").last?.dropLast())
    let resolved = try #require(URL(string: String(raw), relativeTo: markdownURL.deletingLastPathComponent()))
    #expect(resolved.absoluteURL.standardizedFileURL.path == (try vault.attachmentURL(item, project: f.project.name)).path)
    #expect(try Data(contentsOf: resolved.absoluteURL) == Data("便携的文件".utf8))
}

@Test func digestProtectsSavedPromptFromSilentExternalReplacement() throws {
    let f = try VaultFixture()
    let start = try f.store.read(.prompt, of: f.item)
    let working = try f.store.save("明确确认的提示词", to: .prompt, of: f.item, expecting: start)
    let entry = try f.store.savePromptVersion(of: f.item, expecting: working)
    let folder = try f.store.demandURL(f.item, file: .prompt).deletingLastPathComponent()
    let payload = folder.appending(path: "Prompt 版本").appending(path: "V000001/Prompt.md")
    try Data("外部修改了历史".utf8).write(to: payload, options: .atomic)
    #expect(throws: VaultError.damaged("Prompt V1")) { try f.store.readPromptVersion(entry, of: f.item) }
    #expect(try f.store.read(.prompt, of: f.item) == working)
}

@Test func missingWritePermissionRetainsOriginalAndDoesNotCreateAHistoryDirectory() throws {
    let f = try VaultFixture()
    guard getuid() != 0 else { return } // root can bypass normal directory mode checks
    let url = try f.store.demandURL(f.item, file: .requirement)
    let folder = url.deletingLastPathComponent()
    let fm = FileManager.default
    let text = try f.store.read(.requirement, of: f.item)
    try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
    #expect(throws: VaultError.self) {
        try f.store.save("无法保存的新正文", to: .requirement, of: f.item, expecting: text)
    }
    #expect(try f.store.read(.requirement, of: f.item) == text)
    #expect(!fm.fileExists(atPath: folder.appending(path: "Prompt 版本").path))
    #expect(Set(try fm.contentsOfDirectory(atPath: folder.path)) == ["需求.md", "Prompt.md"])
}

@Test func realContainerHintsWinOverGenericSuffixAndInventoryNeverReclassifiesOnDisk() throws {
    let zipLocal = Data([0x50, 0x4B, 0x03, 0x04])
    for (filename, innerPath, group) in [
        ("word.bin", "word/document.xml", VaultAttachmentGroup.docs),
        ("表格.bin", "xl/workbook.xml", .spreadsheets),
        ("ppt.wrong", "ppt/presentation.xml", .slides),
        ("archive.bin", "attachments/pictures/readme.txt", .archives)
    ] {
        #expect(VaultAttachmentGroup.classify(name: filename, header: zipLocal + Data(innerPath.utf8)) == group)
    }
    #expect(VaultAttachmentGroup.classify(name: "普通.bin", header: Data([0, 1, 2, 3])) == .others)
    #expect(VaultAttachmentGroup.classify(name: "预算.xlsx", header: Data()) == .spreadsheets)
    #expect(VaultAttachmentGroup.classify(name: "报告.docx", header: Data()) == .docs)
    #expect(VaultAttachmentGroup.classify(name: "演示.pptx", header: Data()) == .slides)

    let f = try VaultFixture()
    let project = try f.store.folderURL(for: f.project)
    let existing = project.appending(path: "素材 栏/附件/docs/预先存在的资料.bin")
    try FileManager.default.createDirectory(at: existing.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data([0, 1, 2, 3]).write(to: existing)
    let reopened = try VaultStore(root: f.root)
    let remembered = try #require(reopened.attachments(in: f.project.id).first)
    #expect(remembered.group == .docs && remembered.filename == existing.lastPathComponent)
    #expect(try Data(contentsOf: existing) == Data([0, 1, 2, 3]))
    #expect(!FileManager.default.fileExists(atPath: project.appending(path: "素材 栏/附件/others").path))
}

@Test func unverifiableSharedAssetNeverInsertsABrokenPromptLink() throws {
    let f = try VaultFixture()
    let source = f.parent.appending(path: "附件 证据.txt")
    try Data("原始证明".utf8).write(to: source)
    let result = try f.paste([.file(source)])
    let asset = try #require(result.assets.first)
    let whereSaved = try f.store.attachmentURL(asset, project: f.project.name)
    let start = try f.store.read(.prompt, of: f.item)
    let initial = try f.store.save("原有 Prompt 不变", to: .prompt, of: f.item, expecting: start)
    try FileManager.default.removeItem(at: whereSaved)
    #expect(throws: VaultError.self) { try f.store.link(asset, at: 0, to: .prompt, of: f.item, expecting: initial) }
    #expect(try f.store.read(.prompt, of: f.item) == initial)
    #expect(try f.store.promptVersions(of: f.item).isEmpty)
}
