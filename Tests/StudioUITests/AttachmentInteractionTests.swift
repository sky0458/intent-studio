import AppKit
import Foundation
import MarkdownEngine
import Testing
@testable import StudioUI

@MainActor
@Test func nativeAttachmentCandidatePath() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "v41-native-test-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let result = try await NativeAttachmentDiagnostics.run(in: root)
    #expect(result.selectionCount == 2)
    #expect(result.fullPixels == [1200, 680])
    #expect(result.originalBytes)
    #expect(result.oneOriginal)
    #expect(result.readingMIMEClipboard)
    #expect(result.persistedSize)
    #expect(result.historyUnchanged)
    #expect(result.localSourceOnly)
}

@Test func boundedDelimitedPreviewPreservesQuotedFieldsAndEscapes() throws {
    let raw = #"列一,列二"# + "\n\"中文,并保留\",\"第一段\n第二段\"\n\"双\"\"引号\",=不执行\n"
    let table = try PreviewTable(Data(raw.utf8), delimiter: ",")
    #expect(table.rows.count == 3)
    #expect(table.rows[1] == ["中文,并保留", "第一段\n第二段"])
    #expect(table.rows[2] == ["双\"引号", "=不执行"])
    #expect(PreviewTable.serialized(table.rows, delimiter: ",") + "\n" == raw)
    let big = try PreviewTable(Data(String(repeating: "1,2\n", count: 150).utf8), delimiter: ",")
    #expect(big.rows.count == 100 && big.truncated)
}

@Test func markdownStructuralTableAndSectionOperationsUseParserOffsets() throws {
    let sample = "## 一\n\n### 子\n\n~~~swift\nprint(1)\n~~~\n\n| 名 | 值 |\n|---|---:|\n| a\\|b | 2 |\n\n## 二\n\n结尾"
    let document = StandardMarkdownInspection(sample)
    let first = try #require(document.regions.first)
    #expect(first.kind == .heading && first.level == 2)
    #expect((sample as NSString).substring(with: first.content).contains("### 子"))
    #expect(!(sample as NSString).substring(with: first.content).contains("## 二"))
    let code = try #require(document.regions.first(where: { $0.kind == .code }))
    #expect((sample as NSString).substring(with: code.content) == "print(1)\n")
    #expect(code.settingLanguage("rust", in: sample)?.replacement == "~~~rust\n")
    let block = try #require(document.regions.first(where: { $0.kind == .table }))
    let raw = (sample as NSString).substring(with: block.range)
    var table = try #require(MarkdownTableEdit(raw))
    #expect(table.rows.last == ["a|b", "2"])
    #expect(MarkdownEditorAccess.tableCellPositions(in: sample, table: block).count == 4)
    table.alignments[1] = .center
    #expect(table.markdown.contains("a\\|b"))
    #expect(MarkdownTableEdit(table.markdown)?.alignments.last == .center)
}

@MainActor
@Test func unissuedPrivateClipboardTicketDoesNotBecomeAVaultPath() {
    let board = NSPasteboard(name: .init("V41.foreign.\(UUID())"))
    defer { board.clearContents() }
    board.declareTypes([AttachmentClipboard.privateType], owner: nil)
    board.setString(UUID().uuidString, forType: AttachmentClipboard.privateType)
    #expect(AttachmentClipboard.recognized(on: board) == nil)
}

@MainActor
@Test func displayObserversUseAScalarRevisionThatIgnoresCaretOnlyUpdates() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "v41-revision-test-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = VaultSession(root: root, preferences: false)
    let store = try #require(model.store)
    let project = try store.createProject("修订号")
    let demand = try store.createDemand("测试", in: project.name)
    try model.select(demand)
    let base = model.buffer(.requirement).revision
    model.setCaret(NSRange(location: 1, length: 0), in: .requirement)
    #expect(model.buffer(.requirement).revision == base)
    model.edit("本地 Markdown 与 e\u{301} 👩‍💻", in: .requirement)
    let edited = model.buffer(.requirement)
    #expect(edited.revision == base &+ 1)
    model.edit(edited.text, in: .requirement)
    try model.flush()
    #expect(model.buffer(.requirement).revision == edited.revision)
    #expect(try store.read(.requirement, of: demand).value.utf8.elementsEqual(edited.text.utf8))
}
