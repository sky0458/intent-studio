import AppKit
import MarkdownEngine
import StudioCore
import SwiftUI

struct MaterialDragPayload {
    let vaultRoot: URL
    let project: String
    let selection: UUID
    let assets: [VaultAttachment]
}

/// Native list semantics (click/Command/Shift/arrow keys) and a private drag
/// source. A material drag carries no text or file URLs that another project
/// could reinterpret as an import.
@MainActor final class MaterialTableView: NSTableView {
    private struct DragRow {
        let scope: MaterialDragPayload
        let asset: VaultAttachment
        let order: Int
    }
    private var dragRows: [UUID: DragRow] = [:]
    private var cachedDrag: (String, Int, MaterialDragPayload?)?
    private var representedSelection: UUID?
    private var revealID: UUID?
    private var updating = false
    weak var model: VaultSession?
    private(set) var files: [VaultAttachment] = []

    func configure() {
        let column = NSTableColumn(identifier: .init("original-material"))
        column.resizingMask = .autoresizingMask
        addTableColumn(column)
        headerView = nil
        autoresizingMask = [.width]
        rowHeight = 29
        intercellSpacing = NSSize(width: 2, height: 1)
        style = .plain
        backgroundColor = .clear
        allowsMultipleSelection = true
        allowsEmptySelection = true
        columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        setAccessibilityLabel("原始材料列表")
        setAccessibilityIdentifier("vault-original-material-list")
        setDraggingSourceOperationMask(.copy, forLocal: true)
        setDraggingSourceOperationMask([], forLocal: false)
        target = self
        doubleAction = #selector(previewRow(_:))
    }

    func update(files incoming: [VaultAttachment], selection: Set<String>, reveal: MaterialReveal?, model: VaultSession) {
        self.model = model
        updating = true
        defer { updating = false }
        if files != incoming || representedSelection != model.selectionID {
            representedSelection = model.selectionID
            clearDrag()
            files = incoming
            reloadData()
        }
        let rows = IndexSet(files.indices.filter { selection.contains(files[$0].id) })
        if rows != selectedRowIndexes { selectRowIndexes(rows, byExtendingSelection: false) }
        if let reveal, revealID != reveal.id, let row = files.firstIndex(where: { $0.id == reveal.assetID }) {
            revealID = reveal.id
            scrollRowToVisible(row)
        }
    }

    var selectedFiles: [VaultAttachment] { selectedRowIndexes.compactMap { files.indices.contains($0) ? files[$0] : nil } }

    func selectionChanged() {
        if !updating, let model, representedSelection == model.selectionID {
            model.chooseMaterials(Set(selectedFiles.map(\.id)))
        }
    }

    static func copyModifiers(_ flags: NSEvent.ModifierFlags) -> NSEvent.ModifierFlags {
        flags.intersection([.command, .control, .option, .shift])
    }

    func routeShortcut(characters: String?, modifiers: NSEvent.ModifierFlags, board: @autoclosure () -> NSPasteboard) -> Bool {
        guard let model, representedSelection == model.selectionID, let first = window?.firstResponder as? NSView,
              first === self || first.isDescendant(of: self), !selectedFiles.isEmpty else { return false }
        let flags = Self.copyModifiers(modifiers)
        if flags == .command, characters?.lowercased() == "c" {
            model.queueMaterialCopy(selectedFiles, mode: .contents, to: board())
            return true
        }
        if flags == .command, characters == "\r" || characters == "\u{3}" {
            _ = model.insertMaterials(selectedFiles, into: model.lastMaterialTarget, selection: model.selectionID)
            return true
        }
        if flags.isEmpty, characters == " " {
            model.previewMaterials(selectedFiles)
            return true
        }
        return false
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        routeShortcut(characters: event.charactersIgnoringModifiers, modifiers: event.modifierFlags, board: .general)
        || super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if routeShortcut(characters: event.charactersIgnoringModifiers, modifiers: event.modifierFlags, board: .general) { return }
        super.keyDown(with: event)
    }

    @objc private func previewRow(_ sender: Any?) {
        guard let model, representedSelection == model.selectionID, files.indices.contains(clickedRow) else { return }
        model.previewMaterials([files[clickedRow]])
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        guard let model, representedSelection == model.selectionID,
              files.indices.contains(row) else { return super.menu(for: event) }
        if !selectedRowIndexes.contains(row) { selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        let selection = model.selectionID
        let chosen = selectedFiles
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, enabled: Bool = true, _ action: @escaping () -> Void) {
            let item = MaterialMenuItem(title: title, perform: action)
            item.isEnabled = enabled
            menu.addItem(item)
        }
        for part in VaultDocument.allCases {
            add("插入到\(part.materialTargetName)",
                enabled: model.mayInsertMaterials(into: part, selection: selection) && chosen.count <= MaterialLinkEdit.limit) {
                _ = model.insertMaterials(chosen, into: part, selection: selection)
            }
        }
        menu.addItem(.separator())
        add("快速预览") { if model.selectionID == selection { model.previewMaterials(chosen) } }
        add("复制原图或文件") { if model.selectionID == selection { model.queueMaterialCopy(chosen, mode: .contents, to: .general) } }
        add("复制 Markdown 引用") { if model.selectionID == selection { model.queueMaterialCopy(chosen, mode: .markdown, to: .general) } }
        add("复制原始文件") { if model.selectionID == selection { model.queueMaterialCopy(chosen, mode: .files, to: .general) } }
        add("在 Finder 显示原件", enabled: chosen.count == 1) {
            if model.selectionID == selection, let first = chosen.first { model.revealAttachment(first) }
        }
        return menu
    }

    func writer(for row: Int) -> NSPasteboardItem? {
        guard files.indices.contains(row), selectedRowIndexes.count <= MaterialLinkEdit.limit, let model,
              let store = model.store, let demand = model.demand,
              representedSelection == model.selectionID else { return nil }
        if dragRows.count >= MaterialLinkEdit.limit * 4 { clearDrag() }
        let id = UUID()
        let scope = MaterialDragPayload(vaultRoot: store.root, project: demand.project, selection: model.selectionID, assets: [])
        dragRows[id] = .init(scope: scope, asset: files[row], order: row)
        let item = NSPasteboardItem()
        item.setString(id.uuidString, forType: AttachmentClipboard.materialDragType)
        return item
    }

    func payload(on board: NSPasteboard) -> MaterialDragPayload? {
        if let cached = cachedDrag, cached.0 == board.name.rawValue, cached.1 == board.changeCount { return cached.2 }
        let payload: MaterialDragPayload? = {
            guard let items = board.pasteboardItems, !items.isEmpty, items.count <= MaterialLinkEdit.limit else { return nil }
            let rows = items.compactMap { item in
                item.string(forType: AttachmentClipboard.materialDragType).flatMap(UUID.init(uuidString:)).flatMap { dragRows[$0] }
            }.sorted { $0.order < $1.order }
            guard rows.count == items.count, let first = rows.first, let model,
                  first.scope.selection == model.selectionID,
                  rows.allSatisfy({ $0.scope.selection == first.scope.selection && $0.scope.project == first.scope.project &&
                      $0.scope.vaultRoot == first.scope.vaultRoot }) else { return nil }
            var seen = Set<String>()
            let selected = rows.map(\.asset).filter { seen.insert($0.id).inserted }
            return .init(vaultRoot: first.scope.vaultRoot, project: first.scope.project,
                         selection: first.scope.selection, assets: selected)
        }()
        cachedDrag = (board.name.rawValue, board.changeCount, payload)
        return payload
    }

    func clearDrag() {
        dragRows.removeAll(keepingCapacity: true)
        cachedDrag = nil
    }
}

private final class MaterialMenuItem: NSMenuItem {
    private let perform: () -> Void
    init(title: String, perform: @escaping () -> Void) {
        self.perform = perform
        super.init(title: title, action: #selector(invoke(_:)), keyEquivalent: "")
        target = self
    }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }
    @objc private func invoke(_ sender: Any?) { perform() }
}

struct MaterialTable: NSViewRepresentable {
    let files: [VaultAttachment]
    let selection: Set<String>
    let reveal: MaterialReveal?
    let model: VaultSession

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        func numberOfRows(in tableView: NSTableView) -> Int { (tableView as? MaterialTableView)?.files.count ?? 0 }
        func tableViewSelectionDidChange(_ notification: Notification) {
            (notification.object as? MaterialTableView)?.selectionChanged()
        }
        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            (tableView as? MaterialTableView)?.writer(for: row)
        }
        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
                       operation: NSDragOperation) {
            (tableView as? MaterialTableView)?.clearDrag()
        }
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let table = tableView as? MaterialTableView, table.files.indices.contains(row) else { return nil }
            let identifier = NSUserInterfaceItemIdentifier("material-cell")
            let cell = table.makeView(withIdentifier: identifier, owner: nil) as? MaterialCell ?? MaterialCell()
            cell.identifier = identifier
            cell.show(table.files[row])
            return cell
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSScrollView {
        let table = MaterialTableView()
        table.configure()
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        (scroll.documentView as? MaterialTableView)?.update(files: files, selection: selection, reveal: reveal, model: model)
    }
}

private final class MaterialCell: NSTableCellView {
    init() {
        super.init(frame: .zero)
        let image = NSImageView()
        let title = NSTextField(labelWithString: "")
        title.lineBreakMode = .byTruncatingMiddle
        title.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let stack = NSStackView(views: [image, title])
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            image.widthAnchor.constraint(equalToConstant: 14),
            image.heightAnchor.constraint(equalToConstant: 15),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        imageView = image
        textField = title
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(_ asset: VaultAttachment) {
        textField?.stringValue = asset.filename
        imageView?.image = NSImage(systemSymbolName: asset.group == .images ? "photo" : "doc", accessibilityDescription: nil)
        toolTip = asset.filename
        setAccessibilityLabel(asset.filename)
    }
}
