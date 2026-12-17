//
//  TableCellSourceTests.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 18.08.26.
//
//  What a GFM row can and cannot hold: the delimiter is escapable, and `<br>`
//  is the only line break a cell has — a row IS one source line.
//

import AppKit
import SwiftUI
import Testing
@testable import MarkdownEngine

@Suite("Table cell source")
@MainActor
struct TableCellSourceTests {

    // MARK: - Escaped delimiters

    @Test func escapedPipeKeepsTheRowInOneCell() throws {
        let source = """
        | Statement | Verdict |
        |---|---|
        | `P(k)` does not depend on `z̄` | **TRUE**. `Var[x(1) \\| z(1:3)]`-style claims go by *index* |
        """
        let parsed = try #require(MarkdownStyler.parseTableSource(source))
        let row = try #require(parsed.rows.first)
        #expect(row.count == 2)
        // Everything past the first `\|` used to be dropped on the floor.
        #expect(row[1].hasSuffix("by *index*"))
        // …and the escape resolves to the literal character GFM promises.
        #expect(row[1].contains("Var[x(1) | z(1:3)]"))
        #expect(!row[1].contains("\\|"))
    }

    // MARK: - In-cell line breaks

    @Test func brRendersAsALineBreakInsteadOfLiteralText() {
        let cell = MarkdownStyler.formattedCellString(
            "first<br>second",
            baseFont: .systemFont(ofSize: 15),
            header: false,
            theme: MarkdownEditorConfiguration.default.theme,
            codeBackgroundColor: .windowBackgroundColor,
            latex: NoOpLatexRenderer()
        )
        #expect(cell.string == "first\nsecond")
    }

    @Test func aCellBrokenByBrMakesItsRowTaller() throws {
        func height(_ source: String) throws -> CGFloat {
            let parsed = try #require(MarkdownStyler.parseTableSource(source))
            let font = NSFont.systemFont(ofSize: 15)
            var ctx = MarkdownStyler.StylingContext(
                nsText: source as NSString,
                tokens: [], codeTokens: [], activeTokenIndices: [],
                baseFont: font, layoutBridge: nil, baseDefaultLineHeight: 18,
                codeBackgroundColor: .windowBackgroundColor, latexMarkerFont: font,
                configuration: .default, wikiLinkIDProvider: { _ in nil }
            )
            ctx.scopeBounds = nil
            let aqua = try #require(NSAppearance(named: .aqua))
            return MarkdownStyler.tableImage(
                for: source, parsed: parsed, ctx: ctx, appearance: aqua, availableWidth: 650
            ).image.size.height
        }
        let flat = try height("| A | B |\n|---|---|\n| one | two |")
        let broken = try height("| A | B |\n|---|---|\n| one | two<br>three |")
        #expect(broken > flat + 5)
    }

    // MARK: - Return inside a row

    private func textView(_ text: String) -> NSTextView {
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        tv.string = text
        return tv
    }

    @Test func returnInsideARowInsertsABreakInsteadOfSplittingIt() throws {
        let source = "| A | B |\n|---|---|\n| one | two |"
        let tv = textView(source)
        let tables = MarkdownTokenizer.parseTokensViaAST(in: source).filter { $0.kind == .table }
        let caret = (source as NSString).range(of: "two").upperBound

        let handled = MarkdownInputHandler.handleTableCellNewline(
            textView: tv,
            affectedCharRange: NSRange(location: caret, length: 0),
            replacementString: "\n",
            tableTokens: tables
        )
        #expect(handled)
        #expect(tv.string == "| A | B |\n|---|---|\n| one | two<br> |")
        #expect(tv.selectedRange().location == caret + 4)
    }

    /// The table's outer edges stay a plain newline — otherwise a table that
    /// reaches the end of the document has no way out.
    @Test func returnAtTheTableEdgesStaysANormalNewline() {
        let source = "| A | B |\n|---|---|\n| one | two |"
        let tables = MarkdownTokenizer.parseTokensViaAST(in: source).filter { $0.kind == .table }
        for caret in [0, (source as NSString).length] {
            let tv = textView(source)
            let handled = MarkdownInputHandler.handleTableCellNewline(
                textView: tv,
                affectedCharRange: NSRange(location: caret, length: 0),
                replacementString: "\n",
                tableTokens: tables
            )
            #expect(!handled)
            #expect(tv.string == source)
        }
    }

    @Test func returnOutsideAnyTableIsUntouched() {
        let source = "just prose\n\n| A | B |\n|---|---|\n| one | two |"
        let tv = textView(source)
        let tables = MarkdownTokenizer.parseTokensViaAST(in: source).filter { $0.kind == .table }
        let handled = MarkdownInputHandler.handleTableCellNewline(
            textView: tv,
            affectedCharRange: NSRange(location: 4, length: 0),
            replacementString: "\n",
            tableTokens: tables
        )
        #expect(!handled)
        #expect(tv.string == source)
    }
}

extension TableCellSourceTests {
    @Test func paintedWideTableHitUsesScrolledCellRatherThanSourceAnchor() throws {
        _ = NSApplication.shared
        let name = "触发横向滚动的中文无空格表头"
        let labels = (0..<6).map { name + String(repeating: "Q", count: 18) + String($0) }
        let source = "# 标题\n\n| " + labels.joined(separator: " | ") + " |\n|---|---|---|---|---|---|\n"
            + "| 第零 | 第一 | 第二 | 第三 | 第四 | 第五 |\n\n尾部\n"
        var cfg = MarkdownEditorConfiguration.default
        cfg.standardMarkdownOnly = true
        cfg.interactiveObjects = true
        let frame = NSRect(x: 0, y: 0, width: 620, height: 440)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let housing = NSHostingView(rootView: NativeTextViewWrapper(text: .constant(source), configuration: cfg, documentId: "wide-hit"))
        window.contentView = housing
        housing.frame = frame
        housing.layoutSubtreeIfNeeded()
        func find(_ view: NSView) -> NativeTextView? {
            if let text = view as? NativeTextView { return text }
            return view.subviews.lazy.compactMap(find).first
        }
        let editor = try #require(find(housing))
        editor.ensureVisibleLayout()
        editor.updateWideTableOverlays(immediately: true)
        let overlay = try #require(editor.wideTableOverlays.values.first)
        let geometry = try #require(overlay.cellGeometry)
        let imageView = try #require(overlay.documentView as? WideTableImageView)
        let point = NSPoint(x: (geometry.columns[4] + geometry.columns[5]) / 2,
                            y: (geometry.rows[1] + geometry.rows[2]) / 2)
        #expect(point.x > overlay.bounds.width)
        overlay.horizontalOffset = point.x - 120
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: imageView.convert(point, to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
        imageView.mouseDown(with: click)
        #expect(editor.selectedRange().location == (source as NSString).range(of: "第四").location)
        #expect(editor.string == source)
        let forward = try #require(editor.delegate)
        #expect(forward.textView?(editor, doCommandBy: #selector(NSResponder.insertTab(_:))) == true)
        #expect(editor.selectedRange().location == (source as NSString).range(of: "第五").location)
        #expect(forward.textView?(editor, doCommandBy: #selector(NSResponder.insertBacktab(_:))) == true)
        #expect(editor.selectedRange().location == (source as NSString).range(of: "第四").location)
    }
}
