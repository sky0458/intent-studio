import AppKit
import Foundation
import MarkdownEngine
import StudioCore
import Testing
@testable import StudioUI

@MainActor
@Test func studioThemeChoiceIsDurableAndUnknownValueFollowsSystem() throws {
    let suite = "IntentStudio.Tests.Appearance.\(UUID())"
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    prefs.set("unknown-theme", forKey: ThemeManager.preferenceKey)
    let theme = ThemeManager(defaults: prefs, controlsApplication: false)
    #expect(theme.mode == .system)
    #expect(theme.mode.appKit(highContrast: false) == nil)
    theme.select(.dark)
    #expect(ThemeManager(defaults: prefs, controlsApplication: false).mode == .dark)
    #expect(theme.mode.requestedAppKitName(highContrast: true) == .accessibilityHighContrastDarkAqua)
    theme.select(.light)
    #expect(ThemeManager(defaults: prefs, controlsApplication: false).mode == .light)
    theme.select(.system)
    #expect(ThemeManager(defaults: prefs, controlsApplication: false).mode == .system)
}

@MainActor
@Test func glassThemeChangesPreserveActualNativeWorkspaceAndVerifiedPaste() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "intent-glass-native-\(UUID())")
    defer { try? FileManager.default.removeItem(at: dir) }
    let report = try await NativeThemeDiagnostics.run(in: dir)
    #expect(report.stableTextKit && report.stableUndo && report.markedTextProtected &&
            report.sameImageInstance && report.adaptiveWindows && report.nativeFloatingSurface)
    #expect(report.mixedClipboard && report.crossProjectChoice && report.crossProjectReuse)
    #expect(report.effectiveChangeMS.count == 12 && report.effectiveChangeMS.allSatisfy(\.isFinite))
}

@MainActor
@Test func materialFilteringAndReferenceLookupStayScopedAndUseCurrentDraft() throws {
    let setup = try GlassFixtures()
    defer { setup.remove() }
    let vault = setup.vault
    let first = try vault.createProject("范围")
    let selected = try vault.createDemand("在编辑", in: first.name)
    let sibling = try vault.createDemand("同项目", in: first.name)
    let foreign = try vault.createProject("不应扫描")
    let elsewhere = try vault.createDemand("另一项目", in: foreign.name)
    let path = try setup.document(name: "资料(说明) e\u{301}.txt", text: "合成测试。")
    let initial = try vault.paste([.file(path)], at: .init(location: 0, length: 0), into: selected,
                                  expecting: vault.read(.requirement, of: selected))
    let asset = try #require(initial.assets.first)
    let markdown = asset.markdown
    let saved = try vault.save(markdown, to: .prompt, of: sibling, expecting: vault.read(.prompt, of: sibling))
    let history = try vault.savePromptVersion(of: sibling, expecting: saved)
    _ = try vault.save(markdown, to: .requirement, of: elsewhere, expecting: vault.read(.requirement, of: elsewhere))

    let model = VaultSession(root: vault.root, preferences: false)
    try model.select(selected)
    model.filterMaterials("意外无结果")
    #expect(model.materialsInSelectedGroup.isEmpty)
    model.filterMaterials("说明")
    #expect(model.materialsInSelectedGroup == [asset])
    #expect(model.materialSizes[asset.id] == Int64("合成测试。".utf8.count))
    model.chooseGroup(.images)
    #expect(model.materialsInSelectedGroup.isEmpty)
    model.chooseGroup(.docs)
    #expect(model.materialsInSelectedGroup == [asset])

    let drafts: [VaultDocument: String] = [.requirement: "", .prompt: "尚未保存 " + markdown + "\n\n~~~\n" + markdown + "\n~~~"]
    let current = try MaterialReferenceSearch.find(asset, vault: vault, in: selected, scope: .current, drafts: drafts)
    #expect(current.locations.count == 1)
    #expect(current.locations.first?.demand == selected && current.locations.first?.part == .prompt)
    let all = try MaterialReferenceSearch.find(asset, vault: vault, in: selected, scope: .history, drafts: drafts)
    #expect(all.locations.count == 3 && !all.truncated && all.unreadable == 0)
    #expect(all.locations.contains { $0.demand == sibling && $0.version == history })
    #expect(!all.locations.contains { $0.demand == elsewhere })
}

@Test func crossProjectTransferRejectsReplacedSourceAndPreservesNativeTransaction() throws {
    let setup = try GlassFixtures()
    defer { setup.remove() }
    let source = try setup.vault.createProject("源")
    let destination = try setup.vault.createProject("目标")
    let origin = try setup.vault.createDemand("工作稿", in: source.name)
    let target = try setup.vault.createDemand("接收", in: destination.name)
    let raw = try setup.document(name: "原件.txt", text: "真实的合成原件")
    let seeded = try setup.vault.paste([.file(raw)], at: .init(location: 0, length: 0), into: origin,
                                     expecting: setup.vault.read(.requirement, of: origin))
    let asset = try #require(seeded.assets.first)
    let info = try setup.vault.attachmentInfo(asset.materialReference, demand: origin)
    let packet = VerifiedAttachmentTransfer(vault: setup.vault, demand: origin, references: [asset.materialReference],
                                            identities: [info.contentID])
    let targetBefore = try setup.vault.read(.prompt, of: target)
    try Data("另一个文件".utf8).write(to: info.url, options: .atomic)
    #expect(throws: VaultError.self) {
        _ = try packet.copy(to: setup.vault, demand: target, document: .prompt, at: 0, expecting: targetBefore)
    }
    #expect(try setup.vault.attachments(in: destination.name).isEmpty)
    #expect(try setup.vault.read(.prompt, of: target) == targetBefore)
    try FileManager.default.removeItem(at: info.url)
    try FileManager.default.createSymbolicLink(at: info.url, withDestinationURL: raw)
    #expect(throws: VaultError.self) {
        _ = try packet.copy(to: setup.vault, demand: target, document: .prompt, at: 0, expecting: targetBefore)
    }
    #expect(try setup.vault.attachments(in: destination.name).isEmpty)
}

@Test func renamingFolderAndDemandLeavesLinksWorkingAndHistoryByteIdentical() throws {
    let setup = try GlassFixtures()
    defer { setup.remove() }
    let project = try setup.vault.createProject("完整项目", attachments: "文件 目录/原件")
    let original = try setup.vault.createDemand("老名称", in: project.name)
    _ = try setup.vault.createDemand("同名保护", in: project.name)
    let raw = try setup.document(name: "原件 [旧].txt", text: "原件未修改")
    let imported = try setup.vault.paste([.file(raw)], at: .init(location: 0, length: 0), into: original,
                                        expecting: setup.vault.read(.requirement, of: original))
    let item = try #require(imported.assets.first)
    let p = try setup.vault.save(item.markdown, to: .prompt, of: original,
                                expecting: setup.vault.read(.prompt, of: original))
    let history = try setup.vault.savePromptVersion(of: original, expecting: p)
    #expect(throws: VaultError.self) { _ = try setup.vault.renameDemand(original, to: "同名保护") }
    #expect(throws: VaultError.self) { _ = try setup.vault.renameDemand(original, to: "../不安全") }
    _ = try setup.vault.renameDemand(original, to: "新名称 (需求)")
    let newProject = try setup.vault.renameProject(project, to: "改名后的项目")
    let renamed = VaultDemand(project: newProject.name, name: "新名称 (需求)")
    #expect(try setup.vault.read(.requirement, of: renamed) == imported.body)
    #expect(try setup.vault.readPromptVersion(history, of: renamed) == p)
    #expect(try setup.vault.readAttachment(item.materialReference, demand: renamed, limit: 256) == Data("原件未修改".utf8))
}

private struct GlassFixtures {
    let directory: URL
    let vault: VaultStore

    init() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "studio-glass-fixtures-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let root = directory.appending(path: "临时库")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        vault = try VaultStore(root: root)
    }

    func document(name: String, text: String) throws -> URL {
        let url = directory.appending(path: name)
        try Data(text.utf8).write(to: url)
        return url
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}
