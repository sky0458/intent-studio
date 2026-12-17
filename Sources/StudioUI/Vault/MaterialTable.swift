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
    private(set) var sizes: [String: Int64] = [:]

    func configure() {
        let column = NSTableColumn(identifier: .init("original-material"))
        column.resizingMask = .autoresizingMask
        addTableColumn(column)
        headerView = nil
        autoresizingMask = [.width]
        rowHeight = 38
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

    func update(files incoming: [VaultAttachment], sizes incomingSizes: [String: Int64], selection: Set<String>,
                reveal: MaterialReveal?, model: VaultSession) {
        self.model = model
        updating = true
        defer { updating = false }
        if files != incoming || sizes != incomingSizes || representedSelection != model.selectionID {
            representedSelection = model.selectionID
            clearDrag()
            files = incoming
            sizes = incomingSizes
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
        add("插入到当前编辑器",
            enabled: model.mayInsertMaterials(into: model.focused, selection: selection) && chosen.count <= MaterialLinkEdit.limit) {
            _ = model.insertMaterials(chosen, into: model.focused, selection: selection)
        }
        menu.addItem(.separator())
        add("快速预览") { if model.selectionID == selection { model.previewMaterials(chosen) } }
        add("复制原图或文件") { if model.selectionID == selection { model.queueMaterialCopy(chosen, mode: .contents, to: .general) } }
        add("复制 Markdown 引用") { if model.selectionID == selection { model.queueMaterialCopy(chosen, mode: .markdown, to: .general) } }
        add("复制原始文件") { if model.selectionID == selection { model.queueMaterialCopy(chosen, mode: .files, to: .general) } }
        add("查看引用情况…", enabled: chosen.count == 1) {
            if model.selectionID == selection, let first = chosen.first { model.inspectMaterialReferences(first) }
        }
        add("打开原件", enabled: chosen.count == 1) {
            if model.selectionID == selection, let first = chosen.first { model.openMarkdown(first.materialReference, selection: selection) }
        }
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
    let sizes: [String: Int64]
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
            let file = table.files[row]
            cell.show(file, bytes: table.sizes[file.id], model: table.model)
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
        (scroll.documentView as? MaterialTableView)?.update(files: files, sizes: sizes, selection: selection, reveal: reveal, model: model)
    }
}

@MainActor
private final class MaterialCell: NSTableCellView {
    private let detail = NSTextField(labelWithString: "")
    private var request: BlockOperation?
    private var key: String?

    init() {
        super.init(frame: .zero)
        let image = NSImageView()
        image.imageScaling = .scaleProportionallyUpOrDown
        let title = NSTextField(labelWithString: "")
        title.lineBreakMode = .byTruncatingMiddle
        title.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize - 2)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let labels = NSStackView(views: [title, detail])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 1
        let stack = NSStackView(views: [image, labels])
        stack.orientation = .horizontal
        stack.spacing = 7
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            image.widthAnchor.constraint(equalToConstant: 26),
            image.heightAnchor.constraint(equalToConstant: 25),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        imageView = image
        textField = title
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        request?.cancel()
        request = nil
        key = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { request?.cancel(); request = nil; key = nil }
    }

    func show(_ asset: VaultAttachment, bytes: Int64?, model: VaultSession?) {
        textField?.stringValue = asset.filename
        let label = asset.group.label
        detail.stringValue = bytes.map { label + " · " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? label
        toolTip = asset.filename + " · " + detail.stringValue
        setAccessibilityLabel(toolTip)
        let scope = model?.selectionID.uuidString ?? ""
        let key = scope + ":" + asset.id + ":" + String(bytes ?? 0)
        guard self.key != key else { return }
        self.key = key
        request?.cancel()
        request = nil
        let symbol: String = switch asset.group {
        case .images: "photo"
        case .docs: "doc.text"
        case .spreadsheets: "tablecells"
        case .slides: "rectangle.on.rectangle"
        case .audio: "waveform"
        case .video: "film"
        case .archives: "archivebox"
        case .others: "doc"
        }
        imageView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        guard asset.group == .images, let model, let vault = model.store, let demand = model.demand,
              VaultVisibleImages.workers.operationCount < 20 else { return }
        let reference = asset.materialReference
        let work = BlockOperation()
        work.qualityOfService = .utility
        work.addExecutionBlock { [weak self, weak work] in
            guard let work, !work.isCancelled else { return }
            let data = try? vault.markdownAsset(reference, demand: demand, thumbnailMaximum: 56,
                                                isCancelled: { work.isCancelled })
            guard !work.isCancelled, let pixels = data?.thumbnail else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.key == key else { return }
                self.imageView?.image = NSImage(cgImage: pixels, size: .zero)
            }
        }
        request = work
        VaultVisibleImages.workers.addOperation(work)
    }
}
