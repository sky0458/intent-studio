import AppKit
import MarkdownEngine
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
    let originalViews = descendants(host, of: NSTextView.self).filter { $0.accessibilityIdentifier().hasPrefix("vault-editor-") == true }
    #expect(originalViews.count == 2)
    let req = try #require(originalViews.first { $0.accessibilityIdentifier() == "vault-editor-需求正文" })
    let prompt = try #require(originalViews.first { $0.accessibilityIdentifier() == "vault-editor-Prompt" })
    let proof = NSRange(location: 65, length: 5)
    #expect(window.makeFirstResponder(prompt))
    prompt.setSelectedRange(proof)
    let scroll = try #require(prompt.enclosingScrollView)
    if let layout = prompt.textLayoutManager { layout.ensureLayout(for: layout.documentRange) }
    scroll.contentView.scroll(to: NSPoint(x: 0, y: 550))
    scroll.reflectScrolledClipView(scroll.contentView)
    func topLogicalLine() -> Int {
        guard let source = MarkdownEditorAccess.firstVisibleSourceOffset(in: prompt) else { return -1 }
        return (prompt.string as NSString).lineRange(for: NSRange(location: source, length: 0)).location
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
    let moved = descendants(host, of: NSTextView.self).filter { $0.accessibilityIdentifier().hasPrefix("vault-editor-") == true }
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
    let editors = descendants(host, of: NSTextView.self).filter { $0.accessibilityIdentifier().hasPrefix("vault-editor-") == true }
    let body = try #require(editors.first { $0.accessibilityIdentifier() == "vault-editor-需求正文" })
    let prompt = try #require(editors.first { $0.accessibilityIdentifier() == "vault-editor-Prompt" })
    let target = try #require(descendants(host, of: MaterialPasteView.self).first)
    #expect(prompt.textLayoutManager != nil && body.textLayoutManager != nil)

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

@MainActor
@Test func nativeEditorsShowDecodedPicturesAfterDirectPasteAndReopeningWithoutChangingMarkdown() async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: "markdown-native-" + UUID().uuidString)
    let library = home.appending(path: "原资源库")
    defer { try? FileManager.default.removeItem(at: home) }
    try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
    let store = try VaultStore(root: library)
    let project = try store.createProject("本地课题", attachments: "资料 源/附件")
    let demand = try store.createDemand("完整 Markdown", in: project.id)
    let model = VaultSession(root: library, preferences: false)
    try model.select(demand)
    model.edit("# 正文开头\n\n保留正文末尾", in: .requirement)
    model.edit("## Prompt 开头\n\n**保留 Prompt 末尾**", in: .prompt)

    func pixels(_ type: NSBitmapImageRep.FileType, width: Int, height: Int) throws -> Data {
        let bmp = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                                bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
                                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        for y in 0..<height { for x in 0..<width { bmp.setColor(NSColor(deviceRed: 0.2, green: 0.4, blue: 0.8, alpha: 1), atX: x, y: y) } }
        return try #require(bmp.representation(using: type, properties: [:]))
    }
    let png = try pixels(.png, width: 33, height: 21)
    let jpeg = home.appending(path: "原图 (示例) JPEG.jpg")
    try pixels(.jpeg, width: 27, height: 17).write(to: jpeg)
    let paper = home.appending(path: "说明 文件 (已确认).txt")
    try Data("普通文件应是链接".utf8).write(to: paper)

    let bounds = NSRect(x: 0, y: 0, width: 1070, height: 700)
    _ = NSApplication.shared
    let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: VaultWindow(session: model))
    window.contentView = host
    host.frame = bounds
    host.layoutSubtreeIfNeeded()
    let views = descendants(host, of: NSTextView.self).filter { $0.accessibilityIdentifier().hasPrefix("vault-editor-") == true }
    let body = try #require(views.first { $0.accessibilityIdentifier() == "vault-editor-需求正文" })
    let prompt = try #require(views.first { $0.accessibilityIdentifier() == "vault-editor-Prompt" })
    let board = NSPasteboard(name: .init("IntentStudio.NativeMedia." + UUID().uuidString))
    defer { board.clearContents() }

    #expect(window.makeFirstResponder(body))
    body.setSelectedRange(NSRange(location: "# 正文开头\n".utf16.count, length: 0))
    board.declareTypes([.png], owner: nil)
    board.setData(png, forType: .png)
    #expect(MarkdownEditorAccess.routeAttachmentPaste(board, to: body))
    for _ in 0..<120 where model.progress != nil { try await Task.sleep(for: .milliseconds(15)) }
    #expect(model.progress == nil)

    #expect(window.makeFirstResponder(prompt))
    prompt.setSelectedRange(NSRange(location: "## Prompt 开头\n".utf16.count, length: 0))
    board.clearContents()
    board.writeObjects([jpeg as NSURL, paper as NSURL])
    #expect(MarkdownEditorAccess.routeAttachmentPaste(board, to: prompt))
    for _ in 0..<120 where model.progress != nil { try await Task.sleep(for: .milliseconds(15)) }
    #expect(model.progress == nil && model.error == nil)
    let bodyBytes = try Data(contentsOf: store.demandURL(demand, file: .requirement))
    let promptBytes = try Data(contentsOf: store.demandURL(demand, file: .prompt))
    let bodyText = String(decoding: bodyBytes, as: UTF8.self)
    let promptText = String(decoding: promptBytes, as: UTF8.self)
    #expect(bodyText.hasPrefix("# 正文开头\n![") && bodyText.contains("保留正文末尾"))
    #expect(!bodyText.contains(".jpg"))
    #expect(promptText.hasPrefix("## Prompt 开头\n![原图 (示例) JPEG.jpg]"))
    #expect(promptText.contains("[说明 文件 (已确认).txt](") && promptText.contains("**保留 Prompt 末尾**"))

    func displayed(_ root: NSView, width: Int, height: Int) -> Bool {
        descendants(root, of: NSTextView.self).contains { editor in
            guard editor.textLayoutManager != nil else { return false }
            return StandardMarkdownInspection(editor.string).links.contains { ref in
                guard ref.image, let bitmap = MarkdownEditorAccess.visibleImage(in: editor, at: ref.range.location) else { return false }
                var rect = NSRect(origin: .zero, size: bitmap.size)
                guard let decoded = bitmap.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return false }
                return decoded.width == width && decoded.height == height
            }
        }
    }
    for _ in 0..<100 {
        host.layoutSubtreeIfNeeded()
        if displayed(host, width: 33, height: 21) && displayed(host, width: 27, height: 17) { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(displayed(host, width: 33, height: 21))
    #expect(displayed(host, width: 27, height: 17))
    #expect(window.firstResponder === prompt)
    #expect(try Data(contentsOf: store.demandURL(demand, file: .requirement)) == bodyBytes)
    #expect(try Data(contentsOf: store.demandURL(demand, file: .prompt)) == promptBytes)

    try model.saveVersion()
    let version = try #require(model.versionRows.first)
    let moved = home.appending(path: "搬家 之后")
    try FileManager.default.moveItem(at: library, to: moved)
    try model.open(moved)
    try model.select(demand)
    host.rootView = VaultWindow(session: model)
    for _ in 0..<100 {
        host.layoutSubtreeIfNeeded()
        if displayed(host, width: 33, height: 21) && displayed(host, width: 27, height: 17) { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(displayed(host, width: 33, height: 21) && displayed(host, width: 27, height: 17))

    try model.showVersion(version)
    let reading = try #require(model.preview)
    let historical = NSHostingView(rootView: LiveMarkdownEditor(part: .prompt, history: reading).environment(model).frame(width: 360, height: 310))
    historical.frame = bounds
    window.contentView = historical
    for _ in 0..<100 {
        historical.layoutSubtreeIfNeeded()
        if displayed(historical, width: 27, height: 17) { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(displayed(historical, width: 27, height: 17))
    #expect(Data(reading.text.value.utf8) == promptBytes)
}

@Test func recentItemsAreOnlyPrioritizedWhenParsedAsMarkdownLinks() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "render-scope-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let store = try VaultStore(root: root)
    let project = try store.createProject("本地课题")
    let demand = try store.createDemand("需求", in: project.name)
    let sample = root.appending(path: "文件 名称(示例).txt")
    try Data("资源库内的示例文件".utf8).write(to: sample)
    let before = try store.read(.requirement, of: demand)
    let imported = try store.paste([.file(sample)], at: NSRange(location: before.value.utf16.count, length: 0), into: demand, expecting: before)
    let file = try #require(imported.assets.first)
    let source = "~~~markdown\n\(file.markdown)\n~~~\n\n[远程链接](https://example.invalid/document.txt)"
    let parsed = StandardMarkdownInspection(source)
    #expect(parsed.links.count == 1)
    #expect(parsed.links.first?.href == "https://example.invalid/document.txt")
    #expect(parsed.links.allSatisfy { $0.href != file.markdownHref })
    let media = VaultVisibleImages(vault: store, demand: demand)
    let link = try #require(parsed.links.first)
    #expect(media.image(for: EmbeddedImageRequest(name: link.href, standardLink: link)) == nil)
}

@MainActor
@Test func v4SameTextKit2SessionPreservesSourceUndoAndSelectionInThreeModes() async throws {
    let temp = FileManager.default.temporaryDirectory.appending(path: "intent-v4-modes-\(UUID())")
    defer { try? FileManager.default.removeItem(at: temp) }
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    let model = VaultSession(root: temp, preferences: false)
    let store = try #require(model.store)
    let project = try store.createProject("编辑")
    let demand = try store.createDemand("原文", in: project.name)
    let text = "## 标题\r\n\r\n**带组合字符 e\u{301}👨‍👩‍👦**\r\n\r\n 未闭合 **"
    _ = try store.save(text, to: .prompt, of: demand, expecting: store.read(.prompt, of: demand))
    try model.select(demand)
    _ = NSApplication.shared
    let bounds = NSRect(x: 0, y: 0, width: 1020, height: 665)
    let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: VaultWindow(session: model))
    window.contentView = host
    host.frame = bounds
    host.layoutSubtreeIfNeeded()
    let editor = try #require(descendants(host, of: NSTextView.self).first { $0.accessibilityIdentifier() == "vault-editor-Prompt" })
    let manager = try #require(editor.textLayoutManager)
    let backing = try #require(editor.textStorage)
    #expect(editor.isRichText)  // Native attributes remain available without resetting the AppKit default.
    #expect(window.makeFirstResponder(editor))
    let cursor = NSRange(location: text.utf16.count, length: 0)
    editor.setSelectedRange(cursor)
    let tokenRange = NSRange(location: 0, length: 2)
    let inactive = (backing.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize
    editor.setSelectedRange(tokenRange)
    try await Task.sleep(for: .milliseconds(35))
    let active = (backing.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize
    #expect(active ?? 0 >= inactive ?? 0)
    editor.setSelectedRange(cursor)
    for mode in [VaultEditorMode.source, .reading, .live] {
        model.setEditorMode(mode, for: .prompt)
        host.rootView = VaultWindow(session: model)
        try await Task.sleep(for: .milliseconds(35))
        host.layoutSubtreeIfNeeded()
        #expect(editor.textLayoutManager === manager && editor.textStorage === backing)
        #expect(editor.string.utf8.elementsEqual(text.utf8))
        #expect(editor.selectedRange() == cursor)
        #expect(editor.isEditable == (mode != .reading))
    }
    #expect(editor.undoManager?.canUndo == false && !model.buffer(.prompt).dirty)
    #expect(try store.promptVersions(of: demand).isEmpty)
    #expect(try Data(contentsOf: store.demandURL(demand, file: .prompt)) == Data(text.utf8))
    editor.insertText("新🧪", replacementRange: cursor)
    editor.breakUndoCoalescing()
    try await Task.sleep(for: .milliseconds(35))
    #expect(model.buffer(.prompt).text == text + "新🧪")
    let oldManager = try #require(editor.undoManager)
    model.setEditorMode(.source, for: .prompt)
    host.rootView = VaultWindow(session: model)
    try await Task.sleep(for: .milliseconds(35))
    #expect(editor.undoManager === oldManager && oldManager.canUndo)
    oldManager.undo()
    #expect(editor.string.utf8.elementsEqual(text.utf8))
    #expect(model.buffer(.prompt).text.utf8.elementsEqual(text.utf8))
    try model.flush()
    #expect(try Data(contentsOf: store.demandURL(demand, file: .prompt)) == Data(text.utf8))
}

@MainActor
@Test func v4NativeAttachmentUndoRedoKeepsSharedOriginalAndNeverCrossesDemand() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "intent-v4-attachment-undo-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let model = VaultSession(root: root, preferences: false)
    let store = try #require(model.store)
    let item = try store.createProject("共享")
    let demand = try store.createDemand("一", in: item.name)
    let other = try store.createDemand("二", in: item.name)
    try model.select(demand)
    let prior = try store.read(.requirement, of: demand).value
    let file = root.appending(path: "原件 (共享) 资料.txt")
    try Data("不能被撤销删除。".utf8).write(to: file)
    _ = NSApplication.shared
    let bounds = NSRect(x: 0, y: 0, width: 1020, height: 665)
    let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: VaultWindow(session: model))
    window.contentView = host
    host.frame = bounds
    host.layoutSubtreeIfNeeded()
    func bodyEditor() -> NSTextView? {
        descendants(host, of: NSTextView.self).first { $0.accessibilityIdentifier() == "vault-editor-需求正文" }
    }
    let body = try #require(bodyEditor())
    #expect(window.makeFirstResponder(body))
    body.setSelectedRange(NSRange(location: prior.utf16.count, length: 0))
    let board = NSPasteboard(name: .init("Intent.V4.shared.\(UUID())"))
    defer { board.clearContents() }
    board.writeObjects([file as NSURL])
    #expect(MarkdownEditorAccess.routeAttachmentPaste(board, to: body))
    for _ in 0..<100 {
        try await Task.sleep(for: .milliseconds(20))
        host.layoutSubtreeIfNeeded()
        if model.progress == nil && body.string.contains(file.lastPathComponent) { break }
    }
    let asset = try #require(store.attachments(in: item.name).first)
    let imported = body.string
    #expect(imported.contains(asset.markdown))
    try model.linkFromProject(asset, to: .prompt, selection: model.selectionID)
    try model.saveVersion()
    let version = try #require(model.versionRows.first)
    let originalSnapshot = try store.readPromptVersion(version, of: demand)
    let bodyUndo = try #require(body.undoManager)
    #expect(bodyUndo.canUndo)
    bodyUndo.undo()
    #expect(body.string == prior)
    try model.flush()
    #expect(try store.read(.requirement, of: demand).value == prior)
    #expect(try store.read(.prompt, of: demand).value.contains(asset.markdown))
    #expect(try store.attachments(in: item.name) == [asset])
    #expect(try store.readPromptVersion(version, of: demand) == originalSnapshot)
    bodyUndo.redo()
    #expect(body.string == imported)
    try model.select(other)
    host.rootView = VaultWindow(session: model)
    host.layoutSubtreeIfNeeded()
    let otherEditor = try #require(bodyEditor())
    #expect(otherEditor !== body && otherEditor.undoManager?.canUndo == false)
    #expect(!otherEditor.string.contains(asset.markdown))
}

@MainActor
@Test func v4MarkedTextIsProvisionalUntilAppKitCommits() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "intent-v4-ime-synthetic-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let model = VaultSession(root: root, preferences: false)
    let store = try #require(model.store)
    let project = try store.createProject("输入法")
    let demand = try store.createDemand("组合", in: project.name)
    try model.select(demand)
    let source = "## 一行"
    model.edit(source, in: .prompt)
    try model.flush()
    _ = NSApplication.shared
    let rect = NSRect(x: 0, y: 0, width: 980, height: 620)
    let window = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: VaultWindow(session: model))
    window.contentView = host
    host.frame = rect
    host.layoutSubtreeIfNeeded()
    let view = try #require(descendants(host, of: NSTextView.self).first { $0.accessibilityIdentifier() == "vault-editor-Prompt" })
    #expect(window.makeFirstResponder(view))
    view.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
    view.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(view.hasMarkedText())
    #expect(model.buffer(.prompt).text == source && !model.buffer(.prompt).dirty)
    model.setEditorMode(.source, for: .prompt)
    try await Task.sleep(for: .milliseconds(20))
    #expect(view.hasMarkedText())
    view.insertText("你😀", replacementRange: view.markedRange())
    view.unmarkText()
    try await Task.sleep(for: .milliseconds(20))
    #expect(!view.hasMarkedText() && view.string == source + "你😀")
    #expect(model.buffer(.prompt).text == source + "你😀")
    try model.flush()
    #expect(try store.read(.prompt, of: demand).value == source + "你😀")
}

@MainActor
@Test func v4OffscreenWideTableRendersAndScrollsAfterEnteringNativeClip() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "intent-v4-wide-table-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let model = VaultSession(root: root, preferences: false)
    let store = try #require(model.store)
    let project = try store.createProject("表格")
    let demand = try store.createDemand("窗口滚动", in: project.name)
    let heading = (0..<14).map { "字段 \($0)" }.joined(separator: " | ")
    let divider = Array(repeating: "---", count: 14).joined(separator: " | ")
    let fields = Array(repeating: "原文", count: 14).joined(separator: " | ")
    let source = String(repeating: "一条真实的正文，不在表格内。\n\n", count: 45)
        + "| \(heading) |\n| \(divider) |\n| \(fields) |\n\n表格后仍可编辑。"
    _ = try store.save(source, to: .requirement, of: demand, expecting: store.read(.requirement, of: demand))
    try model.select(demand)
    model.direction(.sideBySide)
    _ = NSApplication.shared
    let frame = NSRect(x: 0, y: 0, width: 900, height: 605)
    let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: VaultWindow(session: model))
    window.contentView = host
    host.frame = frame
    host.layoutSubtreeIfNeeded()
    let body = try #require(descendants(host, of: NSTextView.self).first { $0.accessibilityIdentifier() == "vault-editor-需求正文" })
    let prompt = try #require(descendants(host, of: NSTextView.self).first { $0.accessibilityIdentifier() == "vault-editor-Prompt" })
    #expect(window.makeFirstResponder(prompt))
    let outer = try #require(body.enclosingScrollView)
    func renderedTable() -> NSScrollView? {
        descendants(body, of: NSScrollView.self).first {
            $0.hasHorizontalScroller && ($0.documentView as? NSImageView)?.image != nil
        }
    }
    let location = (source as NSString).range(of: "| \(heading)").location
    #expect(location != NSNotFound)
    for _ in 0..<80 {
        body.scrollRangeToVisible(NSRange(location: location, length: 0))
        try await Task.sleep(for: .milliseconds(16))
        host.layoutSubtreeIfNeeded()
        if renderedTable() != nil && outer.contentView.bounds.origin.y > 200 { break }
    }
    #expect(outer.contentView.bounds.origin.y > 200)
    let overlay = try #require(renderedTable())
    #expect((overlay.documentView?.frame.width ?? 0) > overlay.contentView.bounds.width)
    var desired = overlay.contentView.bounds
    desired.origin.x = 30
    overlay.contentView.scroll(to: overlay.contentView.constrainBoundsRect(desired).origin)
    overlay.reflectScrolledClipView(overlay.contentView)
    #expect(overlay.contentView.bounds.minX > 0)
    #expect(window.makeFirstResponder(body))
    body.setSelectedRange(NSRange(location: location + 3, length: 0))
    for _ in 0..<40 where renderedTable() != nil { try await Task.sleep(for: .milliseconds(16)) }
    #expect(renderedTable() == nil)
    #expect(body.string.utf8.elementsEqual(source.utf8))
    #expect(try store.promptVersions(of: demand).isEmpty)
}
