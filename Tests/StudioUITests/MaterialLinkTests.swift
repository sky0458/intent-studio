import AppKit
import Foundation
import MarkdownEngine
import Testing
@testable import StudioCore
@testable import StudioUI

@Test func materialLinkPlacementEscapesNamesKeepsBytesAndDeduplicatesOnlyTheSameLocation() throws {
    let asset = VaultAttachment(group: .images, filename: "图片 [例] (一) %.png",
                                relativePath: "原件 %/合法空间/images/图片 [例] (一) %.png")
    let file = VaultAttachment(group: .docs, filename: "文本 ] (示例).txt",
                                relativePath: "原件 %/合法空间/docs/文本 ] (示例).txt")
    let source = "保留 👩🏽‍💻\n\n这另一段可重复引用。\n"
    let first = try #require(try MaterialLinkEdit.plan([asset, file, asset], into: source, at: .init(index: 0, block: true)))
    let composed = first.mutation.replacement + source
    let links = StandardMarkdownInspection(composed).links
    #expect(first.count == 2 && first.mutation.range.length == 0)
    #expect(links.map(\.image) == [true, false])
    #expect(links.map(\.href) == [asset.markdownHref, file.markdownHref])
    #expect(composed.hasSuffix(source))
    #expect(asset.markdownHref.contains("%25") && VaultMarkdownPath.referenceID(asset.markdownHref) == asset.id)
    #expect(try MaterialLinkEdit.plan([asset, file], into: composed, at: .init(index: 0, block: true)) == nil)

    let recaptioned = composed.replacingOccurrences(of: asset.markdown, with: "![重新命名](\(asset.markdownHref))")
    #expect(try MaterialLinkEdit.plan([asset], into: recaptioned, at: .init(index: 0, block: true)) == nil)
    let repeated = try #require(try MaterialLinkEdit.plan([asset], into: recaptioned,
        at: .init(index: recaptioned.utf16.count, block: true)))
    #expect(repeated.count == 1)
    #expect(repeated.mutation.replacement.contains(asset.markdown))
    let caret = (source as NSString).range(of: "保留").location + 1
    let inline = try #require(try MaterialLinkEdit.plan([file], into: source, at: .init(index: caret, block: false)))
    #expect(inline.mutation.replacement == " \(file.markdown) ")
}

@MainActor
@Test func nativeOriginalMaterialsThroughTheRealWorkspaceAndPrivateBoards() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "material-workspace-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let report = try await NativeMaterialDiagnostics.run(in: root)
    #expect(report.requirementAtPointer && report.promptAtPointer && report.atomicUndo)
    #expect(report.reuseAcrossDemands && report.crossProjectRefused && report.staleRefused)
    #expect(report.readonlyRefused && report.historicalRefused && report.historyUnchanged)
    #expect(report.originalsUnchanged && report.originalClipboard && report.reverseLocate)
    #expect(report.clipboardMarkdown && report.unfinishedFence)
}
