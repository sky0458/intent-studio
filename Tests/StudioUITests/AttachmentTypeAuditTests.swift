import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import MarkdownEngine
import StudioCore
import SwiftUI
import Testing
@testable import StudioUI

@Test func nativeWorkbookReadsNamedSheetsAndCachedCellsWithoutExecutingAnything() throws {
    let files = workbookFiles()
    for deflated in [false, true] {
        let workbook = try WorkbookPreview(workbookZip(files, deflated: deflated))
        #expect(workbook.sheets.map(\.name) == ["原材料", "第二表"])
        let first = try workbook.table(workbook.sheets[0])
        let second = try workbook.table(workbook.sheets[1])
        #expect(first.rows == [["列一", "", "带中文"], ["7", "TRUE"]])
        #expect(PreviewTable.serialized(first.rows, delimiter: "\t") == "列一\t\t带中文\n7\tTRUE")
        #expect(second.rows == [["南", "3"]])
        #expect(second.truncated)
    }
}

@Test func workbookRejectsExternalXMLAndDeflateExceedingDeclaredBudget() throws {
    let files = workbookFiles()
    var poisoned = files
    poisoned[0].1 = "<!DOCTYPE workbook SYSTEM 'file:///synthetic-should-not-be-opened'>\n" + poisoned[0].1
    #expect(throws: (any Error).self) { try WorkbookPreview(workbookZip(poisoned, deflated: false)) }
    var external = files
    external[1].1 = """
        <Relationships><Relationship Id="r1" Type="urn:/worksheet"
        TargetMode="External" Target="https://example.invalid/worksheet.xml"/></Relationships>
        """
    #expect(throws: (any Error).self) { try WorkbookPreview(workbookZip(external, deflated: false)) }
    var overBudget = files
    overBudget[2].1 = "<worksheet>" + String(repeating: " ", count: 3 * 1024 * 1024 + 1) + "</worksheet>"
    let large = try WorkbookPreview(workbookZip(overBudget, deflated: false))
    #expect(throws: (any Error).self) { try large.table(large.sheets[0]) }
    var corrupt = workbookZip(files, deflated: false)
    corrupt[70] ^= 0xff
    #expect(throws: (any Error).self) { try WorkbookPreview(corrupt) }
}

@Test func markdownTableSelectionIncludesBothPartiallySelectedBoundaryCellsAndEmptyCells() throws {
    let source = "intro\n\n| 一列 | 二列 | 三列 |\n|---|---|---|\n| 中间\\|词 || 最右 |\n"
    let table = try #require(StandardMarkdownInspection(source).regions.first { $0.kind == .table })
    let ns = source as NSString
    let body = MarkdownEditorAccess.tableCells(in: source, table: table).filter { $0.row == 1 }
    #expect(body.map { ns.substring(with: $0.range) } == ["中间\\|词", "", "最右"])
    let anchor = body[0].range.location + 1
    let last = body[2].range.location + 1
    let selected = MarkdownEditorAccess.tableSelectedCells(in: source, table: table,
        selection: NSRange(location: anchor, length: last - anchor))
    #expect(selected.map(\.column) == [0, 1, 2])
}

@MainActor
@Test func mediaOwnershipCanReturnToDisplacedPreviewAndReleaseBothVerifiedLeases() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "attachment-audio-audit-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try VaultStore(root: root)
    let project = try store.createProject("合成")
    let demand = try store.createDemand("播放器", in: project.name)
    let source = root.appending(path: "无声设备验证.wav")
    var pcm = Data("RIFF".utf8)
    pcm.le(UInt32(36 + 16_000)); pcm.append(contentsOf: Data("WAVEfmt ".utf8)); pcm.le(UInt32(16))
    pcm.le(UInt16(1)); pcm.le(UInt16(1)); pcm.le(UInt32(8_000)); pcm.le(UInt32(16_000)); pcm.le(UInt16(2)); pcm.le(UInt16(16))
    pcm.append(contentsOf: Data("data".utf8)); pcm.le(UInt32(16_000))
    for i in 0..<8_000 { pcm.le(UInt16(i.isMultiple(of: 2) ? 15_000 : 7_000)) }
    try pcm.write(to: source)
    let pasted = try store.paste([.file(source)], at: NSRange(location: 0, length: 0), into: demand,
                                 expecting: store.read(.requirement, of: demand))
    let link = try #require(StandardMarkdownInspection(pasted.body.value).links.first)
    let info = try store.attachmentInfo(link.reference, demand: demand)
    #expect(info.kind == .audio)
    let a = try AttachmentPreviewLease(info: info, reference: link.reference, vault: store, demand: demand)
    let b = try AttachmentPreviewLease(info: info, reference: link.reference, vault: store, demand: demand)
    #expect(a.url != b.url && a.identity == b.identity)
    let waveA = try AudioPreviewWaveforms.read(a), waveB = try AudioPreviewWaveforms.read(b)
    #expect(!waveA.isEmpty && waveA == waveB && waveA.contains { $0 > 0 })
    let first = AttachmentMediaPlayback(), second = AttachmentMediaPlayback()
    defer { first.close(); second.close() }
    first.player.isMuted = true; second.player.isMuted = true
    let asset = first.prepare(a)
    #expect(try await asset.load(.isPlayable))
    #expect(abs((try await asset.load(.duration)).seconds - 1) < 0.01)
    #expect(first.player.rate == 0 && first.player.currentItem != nil)
    _ = second.prepare(b)
    #expect(first.player.currentItem == nil && second.player.rate == 0)
    first.play(at: 1.25)
    #expect(first.player.currentItem != nil && second.player.currentItem == nil)
    first.close(); second.close()
    #expect(first.lease == nil && second.lease == nil && first.player.currentItem == nil && second.player.currentItem == nil)
}

private func workbookFiles() -> [(String, String)] {
    [
        ("xl/workbook.xml", """
        <workbook xmlns:r="urn:rels"><sheets><sheet name="原材料" r:id="r1"/><sheet name="第二表" r:id="r2"/></sheets></workbook>
        """),
        ("xl/_rels/workbook.xml.rels", """
        <Relationships><Relationship Id="r1" Type="urn:/worksheet" Target="worksheets/sheet1.xml"/>
        <Relationship Id="r2" Type="urn:/worksheet" Target="/xl/worksheets/sheet2.xml"/></Relationships>
        """),
        ("xl/worksheets/sheet1.xml", """
        <worksheet><sheetData><row r="1"><c r="A1" t="s"><v>0</v></c><c r="C1" t="inlineStr"><is><r><t>带</t></r><r><t>中文</t></r></is></c></row>
        <row r="2"><c r="A2"><f>IGNORED()</f><v>7</v></c><c r="B2" t="b"><v>1</v></c></row></sheetData></worksheet>
        """),
        ("xl/worksheets/sheet2.xml", """
        <worksheet><sheetData><row r="1"><c r="A1" t="s"><v>1</v></c><c r="B1"><v>3</v></c></row>
        <row r="1048576"><c r="A1048576"><v>999</v></c></row></sheetData></worksheet>
        """),
        ("xl/sharedStrings.xml", "<sst><si><t>列一</t></si><si><r><t>南</t></r></si></sst>"),
    ]
}

private func workbookZip(_ parts: [(String, String)], deflated: Bool) -> Data {
    var data = Data(), directory = Data()
    func crc(_ bytes: Data) -> UInt32 {
        var bits = UInt32.max
        for byte in bytes {
            bits ^= UInt32(byte)
            for _ in 0..<8 { bits = bits & 1 == 1 ? (bits >> 1) ^ 0xedb88320 : bits >> 1 }
        }
        return ~bits
    }
    for (name, xml) in parts {
        let plain = Data(xml.utf8), filename = Data(name.utf8)
        var bytes = plain
        if deflated {
            // Test-only single raw DEFLATE stored block within a method-8 ZIP part.
            let length = UInt16(plain.count)
            bytes = Data([1]); bytes.le(length); bytes.le(~length); bytes.append(plain)
        }
        let offset = UInt32(data.count), check = crc(plain), size = UInt32(plain.count), compressed = UInt32(bytes.count)
        let method = UInt16(deflated ? 8 : 0)
        data.le(UInt32(0x04034b50)); data.le(UInt16(20)); data.le(UInt16(0)); data.le(method); data.le(UInt32(0))
        data.le(check); data.le(compressed); data.le(size); data.le(UInt16(filename.count)); data.le(UInt16(0))
        data.append(filename); data.append(bytes)
        directory.le(UInt32(0x02014b50)); directory.le(UInt16(20)); directory.le(UInt16(20)); directory.le(UInt16(0))
        directory.le(method); directory.le(UInt32(0)); directory.le(check); directory.le(compressed); directory.le(size)
        directory.le(UInt16(filename.count)); for _ in 0..<4 { directory.le(UInt16(0)) }
        directory.le(UInt32(0)); directory.le(offset); directory.append(filename)
    }
    let beginning = UInt32(data.count)
    data.append(directory); data.le(UInt32(0x06054b50)); data.le(UInt32(0))
    data.le(UInt16(parts.count)); data.le(UInt16(parts.count)); data.le(UInt32(directory.count)); data.le(beginning)
    data.le(UInt16(0))
    return data
}

private extension Data {
    mutating func le<T: FixedWidthInteger>(_ number: T) {
        var little = number.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}

@Test func PDFPreviewReallyDecodesTwoPagesAndUnsupportedProgramsAreNotQuickLookInputs() throws {
    let pdf = NSMutableData()
    let consumer = try #require(CGDataConsumer(data: pdf as CFMutableData))
    var bounds = CGRect(x: 0, y: 0, width: 200, height: 250)
    let context = try #require(CGContext(consumer: consumer, mediaBox: &bounds, nil))
    for _ in 1...2 { context.beginPDFPage(nil); context.endPDFPage() }
    context.closePDF()
    let document = try PreviewPDFDocument(pdf as Data)
    #expect(document.pdf.pageCount == 2)
    #expect(document.pdf.page(at: 1) != nil)
    #expect(!AttachmentPreviewProvider.supportsSystemPreview(URL(fileURLWithPath: "/example.sh")))
    #expect(!AttachmentPreviewProvider.supportsSystemPreview(URL(fileURLWithPath: "/example.dmg")))
    #expect(!AttachmentPreviewProvider.supportsSystemPreview(URL(fileURLWithPath: "/example.unknowntestextension")))
}

@MainActor
@Test func crossPaneDragTransfersOnlyMovedPresentationAndUndoRestoresIt() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "v41-cross-present-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = VaultSession(root: root, preferences: false)
    let store = try #require(model.store)
    let project = try store.createProject("跨栏")
    let demand = try store.createDemand("合成需求", in: project.name)
    let file = root.appending(path: "有 空格.txt")
    try Data("不改磁盘原件".utf8).write(to: file)
    let pasted = try store.paste([.file(file)], at: NSRange(location: 0, length: 0), into: demand,
                                 expecting: store.read(.requirement, of: demand))
    try model.select(demand)
    let link = try #require(StandardMarkdownInspection(pasted.body.value).links.first)
    let source = AttachmentInteraction(vault: store, demand: demand, part: .requirement,
        version: nil, selection: model.selectionID, session: model, defaultSize: .medium)
    let target = AttachmentInteraction(vault: store, demand: demand, part: .prompt,
        version: nil, selection: model.selectionID, session: model, defaultSize: .medium)

    var cfg = MarkdownEditorConfiguration.default
    cfg.standardMarkdownOnly = true; cfg.interactiveObjects = true
    let original = "前文\n\n\(pasted.body.value)\n\n末尾"
    let firstTarget = "Prompt 工作稿\n"
    var prior = original, incoming = firstTarget
    var sourceView: NSTextView?, targetView: NSTextView?
    var first = NativeTextViewWrapper(text: Binding(get: { prior }, set: { prior = $0 }),
                                      configuration: cfg, documentId: "cross-left")
    var second = NativeTextViewWrapper(text: Binding(get: { incoming }, set: { incoming = $0 }),
                                       configuration: cfg, documentId: "cross-right")
    var firstHost = MarkdownEditorHost(), secondHost = MarkdownEditorHost()
    firstHost.mounted = { sourceView = $0; source.mount($0) }
    secondHost.mounted = { targetView = $0; target.mount($0) }
    firstHost.objects = source.routing(); secondHost.objects = target.routing()
    first.standardHost = firstHost; second.standardHost = secondHost

    let frame = NSRect(x: 0, y: 0, width: 940, height: 460)
    let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { source.stop(); target.stop(); window.close() }
    let host = NSHostingView(rootView: HStack { first; second })
    window.contentView = host; host.frame = frame
    host.layoutSubtreeIfNeeded()
    let left = try #require(sourceView), right = try #require(targetView)
    let moved = try #require(StandardMarkdownInspection(left.string).links.first)
    source.provider.reconcile(left.string)
    source.provider.set(.init(.title), for: moved)
    let identity = try #require(source.provider.catalog.entries.first?.id)

    let board = NSPasteboard(name: .init("v41-cross-\(UUID())"))
    defer { board.clearContents() }
    let drag = try source.stageDrag([moved], view: left)
    #expect(board.writeObjects(drag.map(\.1)))
    let sender = AttachmentDragProbe(board, location: .zero, source: source, window: window)
    #expect(target.drop(sender, at: NSRange(location: right.string.utf16.count, length: 0), modifiers: .shift) == .accepted)
    for _ in 0..<80 {
        if StandardMarkdownInspection(right.string).links.count == 1 { break }
        try await Task.sleep(for: .milliseconds(5))
    }
    let arrived = try #require(StandardMarkdownInspection(right.string).links.first)
    #expect(source.provider.catalog.entries.isEmpty)
    #expect(arrived.href == link.href)
    #expect(target.provider.style(arrived)?.mode == .title)
    #expect(target.provider.catalog.entries.first?.id == identity)
    let undo = try #require(right.undoManager)
    undo.undo()
    #expect(left.string == original && right.string == firstTarget)
    #expect(source.provider.catalog.entries.first?.id == identity)
    #expect(target.provider.catalog.entries.isEmpty)
    undo.redo()
    #expect(target.provider.catalog.entries.first?.id == identity)
    #expect(source.provider.catalog.entries.isEmpty)
}
