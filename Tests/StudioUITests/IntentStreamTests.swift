import Foundation
import StudioCore
import Testing
@testable import StudioUI

@Test func streamDiffWorksAcrossReplacementsAndBoundsUnusuallyLongInputs() {
    let exact = StreamDiff.make(from: "需求\n旧内容\n不变", to: "需求\n新内容\n不变")
    #expect(exact.complete)
    #expect(exact.lines.map(\.text) == ["需求", "旧内容", "新内容", "不变"])
    #expect(exact.lines.map { String(describing: $0.change) } == ["original", "removed", "added", "original"])
    let over = StreamDiff.make(from: String(repeating: "巨型旧字\n", count: 10_000), to: "新文案")
    #expect(!over.complete)
    #expect(over.lines.count <= 141)
}

@Test @MainActor func streamRendersBoundedPagesAndKeepsDraftsAcrossNavigation() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "IntentStreamUI-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try VaultStore(root: root)
    let first = try fixture.createProjectWithDemand("项目一", title: "含售后流转")
    _ = try fixture.createProject("项目二")
    let marker = "并行需求立即找到比对词"
    let seeded = try fixture.save(marker, to: .prompt, of: first, expecting: fixture.read(.prompt, of: first))
    _ = try fixture.savePromptVersion(of: first, expecting: seeded)
    _ = try fixture.importStreamMaterials([.text("测试原始文件")], into: first)
    for i in 0..<51 {
        _ = try fixture.createDemand("快速测试 \(i)", in: i.isMultiple(of: 2) ? "项目一" : "项目二")
    }
    let docs = VaultSession(root: root, preferences: false, intentStream: true)
    let stream = IntentStreamModel(docs)
    await stream.refresh(initial: true)
    #expect(stream.entries.count == 5)
    #expect(docs.demand == nil && docs.assets.isEmpty && docs.streamMountedEditorCount == 0)
    while stream.next != nil {
        stream.loadMore()
        #expect(stream.entries.count <= 45)
    }
    #expect(stream.hasNewer)
    let tail = try #require(stream.entries.first)
    stream.loadNewer()
    #expect(stream.entries.first != tail)
    stream.showLatest()
    #expect(stream.entries.count == 5 && !stream.hasNewer)
    stream.query = marker
    await stream.search()
    #expect(stream.entries.map(\.demand) == [first])
    stream.query = ""
    await stream.search()
    let entry = try #require(stream.index.entries.first { $0.demand == first })
    #expect(await stream.activate(entry))
    docs.edit("没有切换也应自动保存", in: .prompt)
    for _ in 0..<40 {
        if try fixture.read(.prompt, of: first).value == "没有切换也应自动保存" { break }
        try await Task.sleep(for: .milliseconds(30))
    }
    #expect(try fixture.read(.prompt, of: first).value == "没有切换也应自动保存")
    #expect(docs.error == nil)
    docs.edit("快速切换时的草稿", in: .prompt)
    let other = try #require(stream.index.entries.first { $0.demand.project == "项目二" })
    #expect(await stream.activate(other))
    #expect(try fixture.read(.prompt, of: first).value == "快速切换时的草稿")
    #expect(await stream.activate(entry, mount: false))
    #expect(docs.demand == first)
    #expect(stream.mountedID == nil)
    await stream.loadHistory()
    #expect(stream.history.count == 1)
    let history = try #require(stream.history.first)
    #expect(try fixture.readPromptVersion(history, of: first).value == marker)
}
