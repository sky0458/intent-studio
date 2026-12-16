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
    model.edit("切换需求前需要写回的数据")
    model.beginCreation(in: "第一个项目")
    model.inline?.name = "第二个需求"
    model.finishCreation()
    let second = try #require(model.demand)
    #expect(try store.read(.requirement, of: first).value == "切换需求前需要写回的数据")
    try model.switchPart(.prompt)
    model.edit("是工作稿，不是历史")
    try model.selectProject("第一个项目")
    #expect(try store.read(.prompt, of: second).value == "是工作稿，不是历史")
    #expect(try store.promptVersions(of: second).isEmpty)
    try model.select(first)
    model.edit("快切换资源库")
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
    model.edit("仍在内存的编辑")
    let url = try store.demandURL(item, file: .requirement)
    try Data("Finder/Zed 写入".utf8).write(to: url, options: .atomic)
    #expect(throws: VaultError.conflict("需求.md")) { try model.switchPart(.prompt) }
    #expect(model.dirty && model.demand == item && model.part == .requirement)
    #expect(model.text == "仍在内存的编辑")
    #expect(try store.read(.requirement, of: item).value == "Finder/Zed 写入")
    try model.installExternalReplacement()
    #expect(model.text == "Finder/Zed 写入" && !model.dirty)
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
    try model.switchPart(.prompt)
    model.edit("独立 Prompt")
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
