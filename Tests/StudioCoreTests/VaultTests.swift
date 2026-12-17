import CoreGraphics
import MarkdownEngine
import ImageIO
import UniformTypeIdentifiers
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
    #expect(Set(try fm.contentsOfDirectory(atPath: folder.path)) == ["需求.md", "Prompt.md", ".intent-id"])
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

private func sampleBitmap(_ type: UTType, _ width: Int, _ height: Int) throws -> Data {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 0.7, green: 0.1, blue: 0.2, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try #require(context.makeImage())
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
}

@Test func markdownLayoutSupportsCommonStructureAndDoesNotTurnRawHTMLOrCodeIntoImages() {
    let text = """
        # 标题

        **粗体** 和 *斜体*，还有 [链接](https://example.invalid/manual)

        1. 列表
        2. 其他

        > 引用

        <img src="https://example.invalid/tracker.png">

        ---
        """
        + "\n```swift\n![代码样例不请求](https://example.invalid/bad.png)\n```\n\n| A | B |\n|---|---|\n| 1 | 2 |\n"
    let result = StandardMarkdownInspection(text)
    #expect(result.blocks.contains(.heading(1)))
    #expect(result.blocks.contains(.quote))
    #expect(result.blocks.contains(.list))
    #expect(result.blocks.contains(.table))
    #expect(result.blocks.contains(.code("swift")))
    #expect(result.blocks.contains(.divider))
    #expect(result.links.count == 1 && result.links[0].label == "链接")
    #expect(result.links.allSatisfy { !$0.image && !$0.href.contains("tracker.png") && !$0.href.contains("bad.png") })
}

@Test func actualPNGAndJPEGDecodeAfterResourceVaultMoveFromBothEditorsAndPromptHistory() throws {
    let f = try VaultFixture()
    let pngURL = f.parent.appending(path: "来自 正文 (图片) %20.png")
    let jpegURL = f.parent.appending(path: "来自 提示词 (图片) %5C.jpg")
    let documentURL = f.parent.appending(path: "会议 文件 (1).txt")
    try sampleBitmap(.png, 32, 20).write(to: pngURL)
    try sampleBitmap(.jpeg, 27, 19).write(to: jpegURL)
    try Data("保持原件".utf8).write(to: documentURL)
    let body = try f.paste([.file(pngURL), .file(documentURL)])
    let initial = try f.store.read(.prompt, of: f.item)
    let seed = try f.store.save("## 还在写\n", to: .prompt, of: f.item, expecting: initial)
    let prompt = try f.store.paste([.file(jpegURL), .file(documentURL)], at: NSRange(location: seed.value.utf16.count, length: 0),
                                  into: f.item, document: .prompt, expecting: seed)
    #expect(try f.store.read(.requirement, of: f.item) == body.body)
    let version = try f.store.savePromptVersion(of: f.item, expecting: prompt.body)
    #expect(body.assets[1] == prompt.assets[1])
    #expect(try f.store.attachments(in: f.project.id).count == 3)
    let originalBodyURL = try f.store.demandURL(f.item, file: .requirement)
    let originalBody = try Data(contentsOf: originalBodyURL)
    let renamed = f.parent.appending(path: "搬家后 不同目录")
    try FileManager.default.moveItem(at: f.root, to: renamed)
    let new = try VaultStore(root: renamed)
    let results: [(String, String, Int, Int)] = [
        (try new.read(.requirement, of: f.item).value, "来自 正文 (图片) %20.png", 32, 20),
        (try new.read(.prompt, of: f.item).value, "来自 提示词 (图片) %5C.jpg", 27, 19),
        (try new.readPromptVersion(version, of: f.item).value, "来自 提示词 (图片) %5C.jpg", 27, 19)
    ]
    for (markdown, name, width, height) in results {
        let references = standardReferences(in: markdown)
        let image = try #require(references.first { $0.image })
        let media = try new.markdownAsset(image, demand: f.item)
        #expect(media.attachment.filename == name)
        let pixels = try #require(media.thumbnail)
        #expect(pixels.width == width && pixels.height == height)
        let link = try #require(references.first { !$0.image })
        let ordinary = try new.markdownAsset(link, demand: f.item)
        #expect(ordinary.thumbnail == nil && ordinary.attachment == body.assets[1])
        #expect(image.href.contains("%20") && image.href.contains("%25"))
        #expect(try new.revealMarkdownAsset(image, demand: f.item).path.hasPrefix(new.root.path + "/"))
    }
    #expect(try Data(contentsOf: new.demandURL(f.item, file: .requirement)) == originalBody)
    _ = try new.setAttachmentDirectory("新资料", for: f.project.id)
    let previous = try #require(standardReferences(in: body.body.value).first { $0.image })
    #expect(try new.markdownAsset(previous, demand: f.item).thumbnail?.width == 32)
}

@Test func corruptRasterBadScopeAndSymlinksNeverProducePreviewsOrRevealTargets() throws {
    let f = try VaultFixture()
    let bad = f.parent.appending(path: "坏图片.png")
    try Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a] + Array(repeating: 0, count: 40)).write(to: bad)
    let result = try f.paste([.file(bad)])
    let ref = try #require(standardReferences(in: result.body.value).first)
    #expect(try f.store.markdownAsset(ref, demand: f.item).thumbnail == nil)
    let originals = try f.store.attachmentURL(result.assets[0], project: f.project.id).deletingLastPathComponent()
    let external = f.parent.appending(path: "越界真实图.png")
    try sampleBitmap(.png, 18, 12).write(to: external)
    let linked = originals.appending(path: "alias.png")
    try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: external)
    for path in ["https://example.invalid/tracking.png", external.absoluteString,
                 "../../素材%20栏/附件/images/alias.png", "../../素材%20栏/附件/images/%2e%2e/alias.png",
                 "../../素材%20栏/附件/images/a%2Fb.png", "../../素材%20栏/附件/images/a%5Cb.png",
                 "../../素材%20栏/附件/images/a%00.png", "../../附件/images/不会隐式读取.png",
                 "../../../旁边项目/附件/images/不同项目.png", "../需求.md"] {
        let denied = MarkdownReference(href: path, label: "绝不能加载", image: true)
        #expect(throws: Error.self) { try f.store.markdownAsset(denied, demand: f.item) }
        #expect(throws: Error.self) { try f.store.revealMarkdownAsset(denied, demand: f.item) }
    }
    #expect(try f.store.read(.requirement, of: f.item) == result.body)
}


private func standardReferences(in source: String) -> [MarkdownReference] {
    StandardMarkdownInspection(source).links.map { MarkdownReference(href: $0.href, label: $0.label, image: $0.image) }
}

@Test func standardMarkdownResolvesEscapedSquareBracketOriginalsAcrossAttachmentRoots() throws {
    let f = try VaultFixture()
    let name = "图片 [待确认] (A) %25.png"
    let inbox = f.parent.appending(path: name)
    try sampleBitmap(.png, 25, 16).write(to: inbox)
    let first = try f.paste([.file(inbox)])
    let attachment = try #require(first.assets.first)
    let ref = try #require(standardReferences(in: first.body.value).first)
    #expect(ref.image && ref.href == attachment.markdownHref)
    #expect(try f.store.markdownAsset(ref, demand: f.item).thumbnail?.width == 25)
    _ = try f.store.setAttachmentDirectory("后续附件", for: f.project.name)
    #expect(try f.store.attachments(in: f.project.name) == [attachment])
    let prompt = try f.store.read(.prompt, of: f.item)
    let linked = try f.store.link(attachment, at: prompt.value.utf16.count, to: .prompt, of: f.item, expecting: prompt)
    #expect(linked.insertedLinks == 1 && linked.assets == [attachment])
    #expect(try f.store.attachments(in: f.project.name) == [attachment])
}


@Test func standardMarkdownKeepsLiteralDoubleBracketsAndMatchesNestedLabelsInOnePass() {
    let literal = String(repeating: "[尚未关闭 ", count: 1_200)
    let source = literal + "\n\n[[编号] 原件](../../docs/example.txt)\n\n[[WikiLink]]"
    let links = StandardMarkdownInspection(source).links
    #expect(links.count == 1)
    #expect(links.first?.label == "[编号] 原件")
    #expect(links.first?.href == "../../docs/example.txt")
}
