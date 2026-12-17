import AppKit
import MarkdownEngine
import StudioCore
import SwiftUI

extension MarkdownRegion {
    var presentationReference: PresentationReference {
        .init(range: header, target: kind.rawValue, label: title, kind: "block:" + kind.rawValue)
    }
}

extension AttachmentInteraction {
    func blockToolbar(_ block: MarkdownRegion, in view: NSTextView) -> [MarkdownObjectAction] {
        let style = provider.style(block)
        let collapsed = style?.collapsed == true
        let editable = view.isEditable && version == nil
        if block.kind == .table {
            let copy = [
                action("复制单元格或选区", "doc.on.doc") { $0.copyTable(block, view: view, format: .selection) },
                .init("复制整表", icon: "tablecells", children: [
                    action("Markdown") { $0.copyTable(block, view: view, format: .markdown) },
                    action("TSV") { $0.copyTable(block, view: view, format: .tsv) },
                ]),
            ]
            guard editable else { return copy }
            return copy + [.init("表格操作", icon: "tablecells", children: [
                action("在当前行后插入") { $0.changeTable(block, view: view, operation: .addRow) },
                action("删除当前数据行") { $0.changeTable(block, view: view, operation: .deleteRow) },
                action("在当前列后插入") { $0.changeTable(block, view: view, operation: .addColumn) },
                action("删除当前列") { $0.changeTable(block, view: view, operation: .deleteColumn) },
                .init("列对齐", children: [("左对齐", MarkdownTableEdit.Alignment.left), ("居中", .center), ("右对齐", .right)].map { name, align in
                    action(name) { $0.changeTable(block, view: view, operation: .align(align)) }
                }),
            ])]
        }
        let collapse = action(collapsed ? "展开" : "折叠", collapsed ? "chevron.down" : "chevron.up") {
            $0.configureRegion(block, in: view, collapsed: !collapsed)
        }
        switch block.kind {
        case .code:
            var actions = [
                action("复制纯代码", "doc.on.doc") { $0.copyBlock(block, in: view) }, collapse,
                action("行号", "list.number", active: style?.lineNumbers == true) {
                    $0.configureRegion(block, in: view, numbers: style?.lineNumbers != true)
                },
                action("换行", "text.word.spacing", active: style?.wraps != false) {
                    $0.configureRegion(block, in: view, wrap: style?.wraps == false)
                },
            ]
            if editable {
                let languages = ["", "swift", "rust", "java", "kotlin", "python", "javascript", "typescript", "sql", "json", "yaml", "bash"]
                actions.append(.init(block.title.isEmpty ? "语言" : block.title, children: languages.map { value in
                    action(value.isEmpty ? "无语言" : value, active: value == block.title) {
                        $0.codeLanguage(value, block: block, in: view)
                    }
                } + [action("其他语言…") { owner in
                    let dialog = NSAlert()
                    dialog.messageText = "代码块语言"
                    let text = NSTextField(string: block.title)
                    text.frame = NSRect(x: 0, y: 0, width: 188, height: 24)
                    dialog.accessoryView = text
                    dialog.addButton(withTitle: "确定"); dialog.addButton(withTitle: "取消")
                    if dialog.runModal() == .alertFirstButtonReturn { owner.codeLanguage(text.stringValue, block: block, in: view) }
                }]))
            }
            return actions
        case .heading:
            return [collapse, action("复制完整章节", "doc.on.doc") { $0.copyBlock(block, in: view) },
                    .init("所有章节", icon: "list.bullet.indent", children: [
                        action("展开全部") { $0.setAllFolded(false, in: view) },
                        action("折叠全部") { $0.setAllFolded(true, in: view) },
                    ])]
        case .quote:
            return [collapse, action("复制引用块内容", "doc.on.doc") { $0.copyBlock(block, in: view) }]
        case .table: return []
        }
    }

    private func configureRegion(_ target: MarkdownRegion, in view: NSTextView, collapsed: Bool? = nil,
                                 numbers: Bool? = nil, wrap: Bool? = nil) {
        guard current, !view.hasMarkedText(), let block = currentRegion(target, in: view) else { return }
        provider.reconcile(view.string)
        let old = provider.style(block)
        let final = AttachmentPresentation(.card, collapsed: collapsed ?? old?.collapsed ?? false,
            lineNumbers: numbers ?? old?.lineNumbers ?? false, wraps: wrap ?? old?.wraps ?? true)
        provider.set(!final.collapsed && !final.lineNumbers && final.wraps ? nil : final, for: block)
        if final.collapsed, NSLocationInRange(view.selectedRange().location, block.content) {
            view.setSelectedRange(NSRange(location: block.header.location, length: 0))
        }
        refreshViewport(changed: NSUnionRange(block.range, block.content))
        persistOverrides()
    }

    private func setAllFolded(_ folded: Bool, in view: NSTextView) {
        guard !view.hasMarkedText() else { return }
        let source = view.string
        let tree = StandardMarkdownInspection(source).regions
        provider.reconcile(source)
        for section in tree where section.kind == .heading {
            provider.set(folded ? .init(.card, collapsed: true) : nil, for: section)
        }
        refreshViewport(changed: NSRange(location: 0, length: source.utf16.count))
        persistOverrides()
    }

    private func currentRegion(_ requested: MarkdownRegion, in view: NSTextView) -> MarkdownRegion? {
        StandardMarkdownInspection(view.string).regions.first { $0.kind == requested.kind && $0.header.location == requested.header.location }
    }

    private func copyBlock(_ requested: MarkdownRegion, in view: NSTextView) {
        guard let block = currentRegion(requested, in: view) else { return }
        let source = view.string as NSString
        let span: NSRange
        switch block.kind {
        case .code: span = block.content
        case .heading: span = NSUnionRange(block.range, block.content)
        default: span = block.range
        }
        guard NSMaxRange(span) <= source.length else { return }
        let exact = source.substring(with: span)
        let value = block.kind == .quote ? exact.replacingOccurrences(of: #"(?m)^[ \t]{0,3}> ?"#, with: "", options: .regularExpression) : exact
        AttachmentClipboard.copyText(value, to: .general)
    }

    private func codeLanguage(_ language: String, block: MarkdownRegion, in view: NSTextView) {
        guard view.isEditable, version == nil, let active = currentRegion(block, in: view),
              let mutation = active.settingLanguage(language, in: view.string) else { return }
        let expected = (view.string as NSString).substring(with: mutation.range)
        _ = MarkdownEditorAccess.replaceObjectSource(in: view, range: mutation.range, expected: expected,
                                                      replacement: mutation.replacement, action: "更改代码块语言")
    }

    private enum TableOperation {
        case addRow, deleteRow, addColumn, deleteColumn, align(MarkdownTableEdit.Alignment)
    }

    private func cellAtCaret(_ block: MarkdownRegion, in view: NSTextView) -> (row: Int, column: Int) {
        let index = view.selectedRange().location
        guard NSLocationInRange(index, block.range) else { return (0, 0) }
        let cells = MarkdownEditorAccess.tableCellPositions(in: view.string, table: block)
        let chosen = cells.last { $0.offset <= index } ?? cells.first
        return (chosen?.row ?? 0, chosen?.column ?? 0)
    }

    private func changeTable(_ requested: MarkdownRegion, view: NSTextView, operation: TableOperation) {
        guard view.isEditable, version == nil, let block = currentRegion(requested, in: view) else { return }
        let expected = (view.string as NSString).substring(with: block.range)
        guard var parsed = MarkdownTableEdit(expected), !parsed.rows.isEmpty, !parsed.alignments.isEmpty else {
            session?.error = "表格结构不规则，未改动原文。请在源码模式修正。"; return
        }
        let point = cellAtCaret(block, in: view)
        let row = min(point.row, parsed.rows.count - 1), column = min(point.column, parsed.alignments.count - 1)
        switch operation {
        case .addRow: parsed.rows.insert(Array(repeating: "", count: parsed.alignments.count), at: row + 1)
        case .deleteRow:
            guard row > 0 else { session?.error = "标题行不能删除。"; return }
            parsed.rows.remove(at: row)
        case .addColumn:
            parsed.alignments.insert(.left, at: column + 1)
            for r in parsed.rows.indices { parsed.rows[r].insert("", at: column + 1) }
        case .deleteColumn:
            guard parsed.alignments.count > 1 else { session?.error = "至少保留一列。"; return }
            parsed.alignments.remove(at: column)
            for r in parsed.rows.indices { parsed.rows[r].remove(at: column) }
        case .align(let desired): parsed.alignments[column] = desired
        }
        _ = MarkdownEditorAccess.replaceObjectSource(in: view, range: block.range, expected: expected,
                                                       replacement: parsed.markdown, action: "编辑 Markdown 表格")
    }

    private enum TableCopy { case selection, markdown, tsv }

    private func copyTable(_ requested: MarkdownRegion, view: NSTextView, format: TableCopy) {
        guard let block = currentRegion(requested, in: view) else { return }
        let exact = (view.string as NSString).substring(with: block.range)
        if format == .markdown { AttachmentClipboard.copyText(exact, to: .general); return }
        guard let table = MarkdownTableEdit(exact) else { return }
        if format == .tsv {
            AttachmentClipboard.copyText(PreviewTable.serialized(table.rows, delimiter: "\t"), to: .general)
            return
        }
        let selection = view.selectedRange()
        let hit = MarkdownEditorAccess.tableSelectedCells(in: view.string, table: block, selection: selection)
        if let minR = hit.map(\.row).min(), let maxR = hit.map(\.row).max(),
           let minC = hit.map(\.column).min(), let maxC = hit.map(\.column).max() {
            guard maxR < table.rows.count, maxC < table.alignments.count else { return }
            let values = (minR...maxR).map { Array(table.rows[$0][minC...maxC]) }
            AttachmentClipboard.copyText(PreviewTable.serialized(values, delimiter: "\t"), to: .general)
        } else {
            let position = cellAtCaret(block, in: view)
            if table.rows.indices.contains(position.row), table.rows[position.row].indices.contains(position.column) {
                AttachmentClipboard.copyText(table.rows[position.row][position.column], to: .general)
            }
        }
    }
}

public struct IntentStudioPreferences: View {
    @AppStorage("IntentStudio.ImageDefaultSize") private var size = AttachmentDisplayMode.medium.rawValue
    public init() {}
    public var body: some View {
        Form {
            Picker("默认图片展示大小", selection: $size) {
                Text("大 · 100%").tag(AttachmentDisplayMode.large.rawValue)
                Text("中 · 65%").tag(AttachmentDisplayMode.medium.rawValue)
                Text("小 · 30%").tag(AttachmentDisplayMode.small.rawValue)
                Text("仅标题").tag(AttachmentDisplayMode.title.rawValue)
            }
            Text("对已有引用设置的独立尺寸不变。所有设置均不写入 Markdown。")
                .font(.callout).foregroundStyle(.secondary)
        }.padding(20).frame(width: 404)
    }
}
