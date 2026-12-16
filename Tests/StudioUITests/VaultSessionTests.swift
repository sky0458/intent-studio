import AppKit
import StudioCore
import SwiftUI
import Testing
@testable import StudioUI

@MainActor
@Test func inlineCreationCancelAndFastSwitchesNeverCreateVersions() throws {
    let parent = FileManager.default.temporaryDirectory.appending(path: "vault-ui-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: parent) }
    let a = parent.appending(path: "A"), b = parent.appending(path: "B")
    for root in [a, b] { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
    let model = VaultSession(root: a, preferences: false)
    let store = try #require(model.store)
    model.beginCreation(in: nil)
    model.inline?.name = "第一个项目"
    model.finishCreation()
    model.beginCreation(in: "第一个项目")
    model.inline?.name = "不该存在"
    model.cancelCreation()
    #expect(try store.demands(in: "第一个项目").isEmpty)

    model.beginCreation(in: "第一个项目")
    model.inline?.name = "../无效"
    model.finishCreation()
    #expect(model.inline?.failure != nil)
    model.inline?.name = "第一个需求"
    model.finishCreation()
    let first = try #require(model.demand)
    model.edit("切换需求前需要写回的数据", in: .requirement)
    model.edit("并行的 Prompt 工作稿", in: .prompt)
    model.beginCreation(in: "第一个项目")
    model.inline?.name = "第二个需求"
    model.finishCreation()
    let second = try #require(model.demand)
    #expect(try store.read(.requirement, of: first).value == "切换需求前需要写回的数据")
    #expect(try store.read(.prompt, of: first).value == "并行的 Prompt 工作稿")
    model.edit("是工作稿，不是历史", in: .prompt)
    try model.selectProject("第一个项目")
    #expect(try store.read(.prompt, of: second).value == "是工作稿，不是历史")
    #expect(try store.promptVersions(of: second).isEmpty)
    try model.select(first)
    model.edit("快切换资源库", in: .requirement)
    try model.open(b)
    #expect(try store.read(.requirement, of: first).value == "快切换资源库")
    #expect(try store.promptVersions(of: first).isEmpty)
    #expect(model.store?.root.path == b.resolvingSymlinksInPath().path)
    #expect(model.demand == nil && model.tree.isEmpty)
}

@MainActor
@Test func externalEditorConflictDoesNotDiscardInputOrSwitchLocation() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "vault-foreign-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let model = VaultSession(root: root, preferences: false)
    let store = try #require(model.store)
    let p = try store.createProject("P")
    let item = try store.createDemand("工作", in: p.id)
    try model.refresh()
    try model.select(item)
    model.edit("仍在内存的编辑", in: .requirement)
    model.edit("另一个健康的编辑器", in: .prompt)
    let url = try store.demandURL(item, file: .requirement)
    try Data("Finder/Zed 写入".utf8).write(to: url, options: .atomic)
    #expect(throws: VaultError.conflict("需求.md")) { try model.selectProject(p.id) }
    #expect(model.dirty && model.demand == item)
    #expect(model.failureBuffer == .requirement)
    #expect(model.buffer(.requirement).text == "仍在内存的编辑")
    #expect(try store.read(.prompt, of: item).value == "另一个健康的编辑器")
    #expect(try store.read(.requirement, of: item).value == "Finder/Zed 写入")
    try model.installExternalReplacement(.requirement)
    #expect(model.buffer(.requirement).text == "Finder/Zed 写入" && !model.dirty)
}

@MainActor
@Test func textClipboardWinsUnlessThereAreExplicitFinderFiles() throws {
    let board = NSPasteboard(name: .init("IntentTest." + UUID().uuidString))
    defer { board.clearContents() }
    board.declareTypes([.string, .png], owner: nil)
    board.setString("正常粘贴的文本", forType: .string)
    board.setData(Data([0x89, 0x50]), forType: .png)
    #expect(VaultPasteboard.attachments(from: board) == nil)
    #expect(board.string(forType: .string) == "正常粘贴的文本")

    board.clearContents()
    let supplied = URL(filePath: "/tmp/pasteboard-test.synthetic")
    board.writeObjects([supplied as NSURL])
    let got = try #require(VaultPasteboard.attachments(from: board))
    #expect(got.count == 1)
    if case .file(let file) = got[0] { #expect(file.path == supplied.path) }
    else { Issue.record("Finder data should enter the file pipeline.") }
}

@MainActor
@Test func nativeWorkspaceHostsInlineAndPromptViewsAtMinimumSize() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "vault-layout-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    _ = NSApplication.shared
    let model = VaultSession(root: root, preferences: false)
    let rect = NSRect(x: 0, y: 0, width: 820, height: 555)
    let window = NSWindow(contentRect: rect, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: VaultWindow(session: model))
    window.contentView = host
    host.frame = rect
    host.layoutSubtreeIfNeeded()
    model.beginCreation(in: nil)
    model.inline?.name = "P"
    model.finishCreation()
    model.beginCreation(in: "P")
    host.rootView = VaultWindow(session: model)
    host.layoutSubtreeIfNeeded()
    #expect(model.inline?.parent == "P" && host.fittingSize.width.isFinite)
    model.inline?.name = "需求"
    model.finishCreation()
    model.edit("独立 Prompt", in: .prompt)
    try model.saveVersion()
    let saved = try #require(model.versionRows.first)
    try model.showVersion(saved)
    host.rootView = VaultWindow(session: model)
    host.layoutSubtreeIfNeeded()
    #expect(model.preview?.version == saved && host.fittingSize.height.isFinite)
}

@MainActor
@Test func realFieldEditorCommandsCommitReturnAndCancelEscape() {
    _ = NSApplication.shared
    var events: [String] = []
    let binding = VaultInlineName(value: "", placeholder: "需求名",
                                 edited: { events.append("edit:" + $0) },
                                 submit: { events.append("submit") },
                                 cancel: { events.append("cancel") })
    let delegate = binding.makeCoordinator()
    let text = NSTextView()
    text.string = "真实字段编辑器"
    let input = NSTextField()
    #expect(delegate.control(input, textView: text, doCommandBy: #selector(NSResponder.insertNewline(_:))))
    #expect(delegate.control(input, textView: text, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
    #expect(events == ["edit:真实字段编辑器", "submit", "cancel"])
}

@MainActor
private func descendants<T: NSView>(_ root: NSView, of type: T.Type) -> [T] {
    [root as? T].compactMap { $0 } + root.subviews.flatMap { descendants($0, of: type) }
}

@MainActor
@Test func dualNativeBuffersStayMountedAndKeepFocusSelectionAndScrollOnBothAxes() async throws {
    let parent = FileManager.default.temporaryDirectory.appending(path: "split-window-" + UUID().uuidString)
    let defaultsName = "IntentStudio.Tests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: defaultsName))
    defer {
        defaults.removePersistentDomain(forName: defaultsName)
        try? FileManager.default.removeItem(at: parent)
    }
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    let model = VaultSession(root: parent, defaults: defaults)
    let store = try #require(model.store)
    let project = try store.createProject("窗口")
    let item = try store.createDemand("同时编辑", in: project.name)
    try model.refresh()
    try model.select(item)
    let lines = (0..<150).map { "第 \($0) 行 · 在两个方向保持当前位置" }.joined(separator: "\n")
    model.edit(lines, in: .requirement)
    model.edit(lines + "\n保留 Prompt 草稿", in: .prompt)
    let bounds = NSRect(x: 0, y: 0, width: 920, height: 610)
    _ = NSApplication.shared
    let window = NSWindow(contentRect: bounds, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: VaultWindow(session: model))
    window.contentView = host
    host.frame = bounds
    host.layoutSubtreeIfNeeded()
    let originalViews = descendants(host, of: VaultNativeTextView.self)
    #expect(originalViews.count == 2)
    let req = try #require(originalViews.first { $0.accessibilityIdentifier() == "vault-editor-需求正文" })
    let prompt = try #require(originalViews.first { $0.accessibilityIdentifier() == "vault-editor-Prompt" })
    let proof = NSRange(location: 65, length: 5)
    #expect(window.makeFirstResponder(prompt))
    prompt.setSelectedRange(proof)
    let scroll = try #require(prompt.enclosingScrollView)
    if let container = prompt.textContainer { prompt.layoutManager?.ensureLayout(for: container) }
    scroll.contentView.scroll(to: NSPoint(x: 0, y: 550))
    scroll.reflectScrolledClipView(scroll.contentView)
    func topLogicalLine() -> Int {
        guard let layout = prompt.layoutManager, let box = prompt.textContainer else { return -1 }
        let origin = prompt.textContainerOrigin
        let glyph = layout.glyphIndex(for: NSPoint(x: 1, y: max(0, scroll.contentView.bounds.minY - origin.y)),
                                      in: box, fractionOfDistanceThroughGlyph: nil)
        return (prompt.string as NSString).lineRange(for: NSRange(location: layout.characterIndexForGlyph(at: glyph), length: 0)).location
    }
    let oldLine = topLogicalLine()
    #expect(scroll.contentView.bounds.minY > 200 && oldLine > 0)
    #expect(req.isEditable && prompt.isEditable)

    model.direction(.sideBySide)
    model.resize(0.62, finished: true)
    model.dockOpen = false
    host.rootView = VaultWindow(session: model)
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(80))
    host.layoutSubtreeIfNeeded()
    let moved = descendants(host, of: VaultNativeTextView.self)
    #expect(moved.contains { $0 === req } && moved.contains { $0 === prompt })
    #expect(window.firstResponder === prompt)
    #expect(prompt.selectedRange() == proof)
    #expect(topLogicalLine() == oldLine)
    #expect(req.frame.width > 180 && prompt.frame.width > 180)

    model.direction(.stacked)
    model.resize(0.58, finished: true)
    host.rootView = VaultWindow(session: model)
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(60))
    #expect(window.firstResponder === prompt && prompt.selectedRange() == proof)
    #expect(topLogicalLine() == oldLine)
    #expect(model.buffer(.prompt).text.hasSuffix("保留 Prompt 草稿"))
    #expect(model.buffer(.requirement).text == lines)
    try model.flush()
    #expect(try store.promptVersions(of: item).isEmpty)
    let reopened = VaultSession(root: parent, defaults: defaults)
    #expect(reopened.layout.direction == .stacked && reopened.layout.vertical == 0.58 && reopened.layout.horizontal == 0.62)
}

@MainActor
@Test func nativeMaterialTargetUsesActualFileAndImagePasteboardsAndOnlyBodyCaret() async throws {
    let parent = FileManager.default.temporaryDirectory.appending(path: "dual-clipboard-" + UUID().uuidString)
    let library = parent.appending(path: "资源库")
    defer { try? FileManager.default.removeItem(at: parent) }
    try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
    let file = parent.appending(path: "会议 内容.txt")
    try Data("供验证的原件".utf8).write(to: file)
    let model = VaultSession(root: library, preferences: false)
    let store = try #require(model.store)
    let project = try store.createProject("项目", attachments: "项目 资料/附件")
    let demand = try store.createDemand("附件路由", in: project.name)
    try model.refresh()
    try model.select(demand)
    let begin = "前言\n保留选区"
    let end = "\n尾段要保留"
    let promptText = "Prompt A\nPrompt B"
    model.edit(begin + end, in: .requirement)
    model.edit(promptText, in: .prompt)

    let bounds = NSRect(x: 0, y: 0, width: 980, height: 680)
    _ = NSApplication.shared
    let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: VaultWindow(session: model))
    window.contentView = host
    host.frame = bounds
    host.layoutSubtreeIfNeeded()
    let editors = descendants(host, of: VaultNativeTextView.self)
    let body = try #require(editors.first { $0.accessibilityIdentifier() == "vault-editor-需求正文" })
    let prompt = try #require(editors.first { $0.accessibilityIdentifier() == "vault-editor-Prompt" })
    let target = try #require(descendants(host, of: MaterialPasteView.self).first)
    #expect(prompt.pasteFiles == nil)

    // No real caret yet: imported image appends instead of quietly appearing at offset zero.
    #expect(model.attachmentInsertion(in: .requirement).location == (begin + end).utf16.count)
    let board = NSPasteboard(name: .init("IntentStudio.Clipboard." + UUID().uuidString))
    defer { board.clearContents() }
    let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII="))
    board.declareTypes([.png], owner: nil)
    board.setData(png, forType: .png)
    #expect(target.accept(board))
    for _ in 0..<150 where model.progress != nil { try await Task.sleep(for: .milliseconds(15)) }
    #expect(model.progress == nil)
    let afterImage = try store.read(.requirement, of: demand).value
    #expect(afterImage.hasPrefix(begin + end + "\n![") && !afterImage.contains("Prompt"))
    try await Task.sleep(for: .milliseconds(20))
    host.layoutSubtreeIfNeeded()
    #expect(window.makeFirstResponder(body))
    body.setSelectedRange(NSRange(location: "前言\n".utf16.count, length: "保留选区".utf16.count))
    #expect(model.attachmentInsertion(in: .requirement).location == begin.utf16.count)
    #expect(window.makeFirstResponder(prompt))
    prompt.setSelectedRange(NSRange(location: "Prompt A".utf16.count, length: 0))
    board.clearContents()
    board.writeObjects([file as NSURL])
    #expect(!target.routePasteShortcut(characters: "v", modifiers: .command, from: board))
    #expect(model.progress == nil)
    let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown,
                                               location: target.convert(NSPoint(x: 14, y: 50), to: nil),
                                               modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                               context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    target.claimFocus(for: click)
    model.chooseGroup(.images) // The category selection must not redirect paste to either editor's responder.
    #expect(window.firstResponder === target)
    #expect(target.routePasteShortcut(characters: "v", modifiers: .command, from: board))
    for _ in 0..<150 where model.progress != nil { try await Task.sleep(for: .milliseconds(15)) }
    #expect(model.progress == nil && model.error == nil)
    #expect(model.selectedGroup == .images && model.materialsInSelectedGroup.allSatisfy { $0.group == .images })
    let savedBody = try store.read(.requirement, of: demand).value
    #expect(savedBody.hasPrefix(begin + "\n[会议 内容.txt]") && savedBody.contains(end))
    #expect(try store.read(.prompt, of: demand).value == promptText)

    board.declareTypes([.string], owner: nil)
    board.setString("这是普通文本", forType: .string)
    #expect(!target.routePasteShortcut(characters: "v", modifiers: .command, from: board))
    let inventory = try store.attachments(in: project.id)
    let doc = try #require(inventory.first { $0.group == .docs })
    let img = try #require(inventory.first { $0.group == .images })
    let selection = model.selectionID
    try model.linkFromProject(img, to: .prompt, selection: selection)
    try model.linkFromProject(doc, to: .prompt, selection: selection)
    let withLinks = try store.read(.prompt, of: demand).value
    #expect(withLinks.hasPrefix("Prompt A\n![") && withLinks.hasSuffix("Prompt B"))
    #expect(withLinks.contains(doc.markdown) && withLinks.contains(img.markdown))
    #expect(try store.attachments(in: project.id) == inventory)
    #expect(try store.read(.requirement, of: demand).value == savedBody)
    #expect(try store.promptVersions(of: demand).isEmpty)
    try model.saveVersion()
    let version = try #require(model.versionRows.first)
    #expect(try store.readPromptVersion(version, of: demand).value == withLinks)
    model.edit("另一个尚未保存成版本的 Prompt", in: .prompt)
    try model.showVersion(version)
    #expect(model.buffer(.prompt).text == "另一个尚未保存成版本的 Prompt")
    #expect(model.preview?.text.value == withLinks)

    let next = try store.createDemand("不能被误插入", in: project.name)
    try model.select(next)
    #expect(throws: VaultError.self) { try model.linkFromProject(doc, to: .prompt, selection: selection) }
    #expect(try store.read(.prompt, of: next).value.isEmpty)
}

@Test func smallSplitGivesEachEditorSpaceEvenWithExtremeSavedRatios() {
    let bounds = CGRect(x: 0, y: 0, width: 570, height: 410)
    for direction in EditorDirection.allCases {
        for fraction in [0.20, 0.80] {
            let layout = DualEditorLayout(direction: direction, fraction: fraction)
            let regions = layout.regions(in: bounds)
            #expect(regions.count == 3)
            #expect(direction.extent(of: regions[0].size) >= direction.minimum)
            #expect(direction.extent(of: regions[2].size) >= direction.minimum)
            #expect(regions[0].union(regions[1]).union(regions[2]) == bounds)
        }
    }
}

@MainActor
@Test func asynchronousMaterialPasteCannotEscapeItsOriginalDemandAndFailureLeavesNoBadLink() async throws {
    let parent = FileManager.default.temporaryDirectory.appending(path: "async-material-" + UUID().uuidString)
    let library = parent.appending(path: "test")
    defer { try? FileManager.default.removeItem(at: parent) }
    try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
    let model = VaultSession(root: library, preferences: false)
    let store = try #require(model.store)
    let project = try store.createProject("材料")
    let one = try store.createDemand("甲", in: project.name)
    let two = try store.createDemand("乙", in: project.name)
    let file = parent.appending(path: "合成回归.txt")
    try Data("原件内容".utf8).write(to: file)
    try model.refresh()
    try model.select(one)
    let captured = model.selectionID
    model.startMaterialPaste([.file(file)], selection: captured)
    #expect(model.progress != nil)
    #expect(throws: VaultError.self) { try model.select(two) }
    #expect(model.demand == one)
    for _ in 0..<150 where model.progress != nil { try await Task.sleep(for: .milliseconds(15)) }
    #expect(model.progress == nil && model.error == nil)
    #expect(try store.read(.requirement, of: one).value.contains("合成回归.txt"))
    try model.select(two)
    let original = try store.read(.requirement, of: two)
    model.startMaterialPaste([.file(file)], selection: captured)
    #expect(model.progress == nil)
    #expect(try store.read(.requirement, of: two) == original)

    let inventory = try store.attachments(in: project.name)
    let gone = parent.appending(path: "未生成的文件.mov")
    model.startMaterialPaste([.file(gone)], selection: model.selectionID)
    for _ in 0..<150 where model.progress != nil { try await Task.sleep(for: .milliseconds(15)) }
    #expect(model.error != nil)
    #expect(try store.read(.requirement, of: two) == original)
    #expect(try store.read(.prompt, of: two).value.isEmpty)
    #expect(try store.attachments(in: project.name) == inventory)
    #expect(try store.promptVersions(of: two).isEmpty)
}
