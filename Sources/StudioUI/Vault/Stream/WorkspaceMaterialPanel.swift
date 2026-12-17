import AppKit
import MarkdownEngine
import StudioCore
import SwiftUI
import UniformTypeIdentifiers

enum WorkspaceMaterialScope: String, CaseIterable, Identifiable {
    case global, project, demand
    var id: Self { self }
    var title: String {
        switch self { case .global: "全局"; case .project: "当前项目"; case .demand: "当前需求" }
    }
}

enum WorkspacePanelPin: String, CaseIterable, Identifiable {
    case normal, application, system
    var id: Self { self }
    var label: String {
        switch self { case .normal: "不置顶"; case .application: "应用内置顶"; case .system: "系统级置顶" }
    }
}

@MainActor @Observable final class WorkspaceMaterialPanel: NSObject, NSWindowDelegate {
    private(set) var visible = false
    var scope = WorkspaceMaterialScope.global
    var pin = WorkspacePanelPin.application
    @ObservationIgnored private var panel: NSPanel?

    func toggle(workspace: StreamWorkspace, theme: ThemeManager) {
        if panel?.isVisible == true { dismiss() } else { present(workspace: workspace, theme: theme) }
    }

    func present(workspace: StreamWorkspace, theme: ThemeManager, scope: WorkspaceMaterialScope? = nil) {
        if let scope { self.scope = scope }
        if let panel, panel.isVisible { panel.makeKeyAndOrderFront(nil); return }
        dismiss()
        let window = NSPanel(contentRect: NSRect(x: 80, y: 100, width: 370, height: 430),
                             styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.title = "资料库"
        window.minSize = NSSize(width: 305, height: 320)
        window.becomesKeyOnlyIfNeeded = true
        window.collectionBehavior.insert(.fullScreenAuxiliary)
        window.contentView = NSHostingView(rootView:
            WorkspaceMaterialView(workspace: workspace, controller: self).modifier(StudioThemeScope(manager: theme)))
        if let defaults = workspace.documents.streamPreferenceStore {
            pin = defaults.string(forKey: "intent-studio.material-panel-pin").flatMap(WorkspacePanelPin.init(rawValue:)) ?? .application
            if !window.setFrameUsingName("IntentStudio.MaterialPanel") { window.center() }
            _ = window.setFrameAutosaveName("IntentStudio.MaterialPanel")
        } else { window.center() }
        panel = window
        setPin(pin, workspace: workspace)
        // App-scoped utility by default; crossing app boundaries is opt-in.
        window.makeKeyAndOrderFront(nil)
        visible = true
    }

    func dismiss() {
        panel?.close()
        panel = nil
        visible = false
    }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSPanel === panel else { return }
        panel?.contentView = nil
        panel = nil
        visible = false
    }

    func setPin(_ setting: WorkspacePanelPin, workspace: StreamWorkspace) {
        pin = setting
        panel?.level = setting == .normal ? .normal : .floating
        panel?.isFloatingPanel = setting != .normal
        panel?.hidesOnDeactivate = setting == .application
        workspace.documents.streamPreferenceStore?.set(setting.rawValue, forKey: "intent-studio.material-panel-pin")
    }
}

struct WorkspaceMaterialView: View {
    let workspace: StreamWorkspace
    let controller: WorkspaceMaterialPanel
    @State private var query = ""
    @State private var limit = 5
    @State private var cursor: WorkspaceMaterialCursor?
    @State private var after: WorkspaceMaterialCursor?
    @State private var files: [WorkspaceMaterial] = []
    @State private var more = false
    @State private var loading = false
    @State private var selected: Set<String> = []
    @State private var issue: String?
    @State private var preview: WorkspaceMaterial?
    @State private var jot: String?
    @State private var request = UUID()

    private var project: String? { workspace.focused?.project ?? workspace.focused?.selection?.demand.project }
    private var demand: VaultDemand? { workspace.focused?.selection?.demand }
    private var vault: VaultStore? { workspace.documents.store }
    private var pick: [WorkspaceMaterial] { files.filter { selected.contains($0.id) } }

    var body: some View {
        @Bindable var controller = controller
        VStack(spacing: StudioMetrics.tight) {
            HStack {
                Label("资料库", systemImage: "paperclip").font(.headline)
                Spacer(minLength: 2)
                Menu {
                    Picker("置顶", selection: Binding(get: { controller.pin }, set: { controller.setPin($0, workspace: workspace) })) {
                        ForEach(WorkspacePanelPin.allCases) { Text($0.label).tag($0) }
                    }
                } label: {
                    Image(systemName: controller.pin == .normal ? "pin.slash" : "pin")
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(controller.pin.label)
                    .accessibilityLabel("资料库置顶方式")
                IconButton("关闭资料库", "xmark", action: controller.dismiss)
            }
            Picker("资料范围", selection: $controller.scope) {
                ForEach(WorkspaceMaterialScope.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            StudioSearchField(prompt: "搜索资料名称或类型", text: $query)
                .onChange(of: query) { _, _ in resetPage() }
            MaterialPasteTarget(enabled: vault != nil && !workspace.panelImporting, acceptsFileDrops: true, acceptsText: true,
                                accepted: save, acceptReference: pasteFiles) {
                HStack {
                    Label("拖入文件、图片，或点击后 ⌘V", systemImage: "square.and.arrow.down")
                        .font(.caption).foregroundStyle(StudioPalette.secondary)
                    Spacer(minLength: 0)
                }.padding(StudioMetrics.tight)
            }.frame(height: 36).background(StudioPalette.canvas, in: RoundedRectangle(cornerRadius: 5))
            if let issue { Text(issue).font(.caption).foregroundStyle(StudioPalette.warning).lineLimit(4) }
            if files.isEmpty {
                if loading { ProgressView("读取本地资料…").controlSize(.small) }
                else {
                    StudioEmptyNotice(title: empty, symbol: "paperclip", detail: "资料从不自动执行或下载。")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                List(selection: $selected) {
                    ForEach(files) { row in
                        materialRow(row).tag(row.id)
                            .onDrag { provider(for: row) }
                    }
                }.listStyle(.plain)
                    .contextMenu(forSelectionType: String.self) { ids in
                        let rows = files.filter { ids.contains($0.id) }
                        if let first = rows.first {
                            Button("预览", systemImage: "eye") { preview = first }
                            Button("在 Finder 显示原件", systemImage: "arrow.up.right.square") { reveal(first) }
                        }
                        Button("复制原始文件", systemImage: "doc.on.doc") { copy(rows, images: false) }.disabled(rows.isEmpty)
                        Button("复制图片", systemImage: "photo.on.rectangle") { copy(rows, images: true) }.disabled(!rows.contains { $0.object.attachment.group == .images })
                        Button("插入正文") { insert(rows, part: .requirement) }.disabled(demand == nil)
                        Button("插入 Prompt 工作稿") { insert(rows, part: .prompt) }.disabled(demand == nil)
                    } primaryAction: { ids in preview = files.first { ids.contains($0.id) } }
                    .accessibilityLabel("最近资料")
            }
            if more {
                Button(limit >= 100 ? "接下来 5 份资料" : "再显示 5 份资料") {
                    if limit >= 100 { after = cursor; limit = 5 } else { limit += 5 }
                }.controlSize(.small).disabled(loading)
            }
            if after != nil {
                Button("回到最近五份") { resetPage() }.controlSize(.small).disabled(loading)
            }
            HStack(spacing: 3) {
                IconButton("选择本地文件", "folder.badge.plus", action: chooseFiles)
                IconButton("从剪贴板添加资料", "clipboard") { if !pasteFiles(.general) { issue = "剪贴板没有可导入的文件、图片或文字。" } }
                IconButton("收集文字或链接", "text.badge.plus") { jot = jot == nil ? "" : nil }
                Spacer(minLength: 3)
                if workspace.panelImporting { ProgressView().controlSize(.mini) }
                else if let first = pick.first { IconButton("预览所选资料", "eye") { preview = first } }
                Menu {
                    Button("插入需求正文") { insert(pick, part: .requirement) }
                    Button("插入 Prompt 工作稿") { insert(pick, part: .prompt) }
                } label: { Image(systemName: "arrow.turn.down.left") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(demand == nil || selected.isEmpty)
                    .help("插入所选资料的相对引用")
            }
            if jot != nil {
                TextEditor(text: Binding(get: { jot ?? "" }, set: { jot = $0 })).font(.callout).frame(height: 58)
                    .accessibilityLabel("原始文字或链接")
                HStack {
                    Text("链接只保存为文字，不会访问。").font(.caption).foregroundStyle(StudioPalette.secondary)
                    Spacer()
                    Button("保存") {
                        guard let text = jot, !text.trimmed.isEmpty else { return }
                        save([.text(text)]); jot = nil
                    }.disabled(jot?.trimmed.isEmpty != false).controlSize(.small)
                }
            }
        }.padding(StudioMetrics.tight)
            .background(StudioPalette.rail)
            .onChange(of: controller.scope) { _, _ in resetPage() }
            .onChange(of: project) { _, _ in if controller.scope != .global { resetPage() } }
            .onChange(of: demand) { _, _ in if controller.scope == .demand { resetPage() } }
            .task(id: Query(vault: vault.map(ObjectIdentifier.init), scope: controller.scope, project: controller.scope == .global ? nil : project,
                            demand: controller.scope == .demand ? demand : nil, query: query, revision: workspace.materialRevision, limit: limit, after: after)) { await load() }
            .sheet(item: $preview) { row in if let context = previewContext(row) {
                AttachmentPreview(request: .init(links: [row.object.attachment.materialPreviewLink], start: 0), context: context)
            } }
    }

    private func resetPage() { selected.removeAll(); limit = 5; after = nil; cursor = nil }

    private var empty: String {
        if controller.scope == .project, project == nil { return "先选择一个项目" }
        if controller.scope == .demand, demand == nil { return "先选择一个需求节点" }
        return query.trimmed.isEmpty ? "还没有原始资料" : "找不到匹配资料"
    }

    private func materialRow(_ row: WorkspaceMaterial) -> some View {
        HStack(spacing: StudioMetrics.tight) {
            Image(systemName: row.object.attachment.group.workspaceSymbol).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.object.attachment.filename).lineLimit(1).font(.callout)
                Text((row.project ?? "共享原件") + " · " + ByteCountFormatter.string(fromByteCount: row.object.bytes, countStyle: .file))
                    .lineLimit(1).font(.caption2).foregroundStyle(StudioPalette.secondary)
            }
            Spacer(minLength: 0)
        }.contentShape(Rectangle())
            .help(row.object.attachment.filename)
    }

    private func load() async {
        guard let vault else { files = []; return }
        let scope = controller.scope, project = self.project, demand = self.demand, count = limit, query = query.trimmed, cutoff = after
        let model = workspace.documents
        let available = demand == model.demand ? [model.buffer(.prompt).text, model.buffer(.requirement).text] : []
        let serial = UUID()
        request = serial
        loading = true; issue = nil
        defer { if request == serial { loading = false } }
        if !query.isEmpty {
            do { try await Task.sleep(for: .milliseconds(165)) } catch { return }
        }
        let worker = Task.detached(priority: .utility) {
            if scope == .demand, let demand {
                var sources = available
                if sources.isEmpty {
                    sources = try VaultDocument.allCases.map { try vault.read($0, of: demand).value }
                }
                let list = try vault.streamMaterials(of: demand, alsoReferenced: StreamReferences.from(sources))
                let found = list.filter { item in
                    if !query.isEmpty, !item.attachment.filename.localizedStandardContains(query),
                       !item.attachment.group.label.localizedStandardContains(query) { return false }
                    if let cutoff {
                        let key = (item.attachment.isWorkspaceOriginal ? "" : demand.project) + "\u{0}" + item.id
                        if item.modified > cutoff.modified || item.modified == cutoff.modified && key <= cutoff.id { return false }
                    }
                    return true
                }.sorted {
                    guard $0.modified == $1.modified else { return $0.modified > $1.modified }
                    if $0.attachment.isWorkspaceOriginal != $1.attachment.isWorkspaceOriginal { return $0.attachment.isWorkspaceOriginal }
                    return $0.id < $1.id
                }
                let entries = found.prefix(count).map { material -> WorkspaceMaterial in
                    let verified = try? vault.attachmentInfo(material.attachment.materialReference, demand: demand)
                    return .init(project: material.attachment.isWorkspaceOriginal ? nil : demand.project, object: material, identity: verified?.contentID)
                }
                return WorkspaceMaterialPage(rows: entries, hasMore: found.count > count, unreadable: 0)
            }
            if scope != .global, scope != .project || project == nil { return WorkspaceMaterialPage(rows: [], hasMore: false, unreadable: 0) }
            return try vault.workspaceMaterialPage(project: scope == .global ? nil : project, query: query, limit: count, after: cutoff)
        }
        do {
            let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, request == serial, workspace.documents.store === vault else { return }
            files = result.rows
            more = result.hasMore
            cursor = result.next
            selected.formIntersection(Set(files.map(\.id)))
            if let locate = workspace.materialLocate, let row = files.first(where: { $0.object.attachment == locate }) {
                selected = [row.id]; workspace.materialLocate = nil
            }
            if result.unreadable > 0 { issue = "\(result.unreadable) 处附件目录未能读取，未修改原件。" }
        } catch is CancellationError {}
        catch { if request == serial { files = []; more = false; issue = error.localizedDescription } }
    }

    private func chooseFiles() {
        let picker = NSOpenPanel()
        picker.canChooseFiles = true
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = true
        picker.resolvesAliases = false
        if picker.runModal() == .OK { save(picker.urls.map(VaultImport.file)) }
    }

    private func pasteFiles(_ board: NSPasteboard) -> Bool {
        if let type = board.availableType(from: [AttachmentClipboard.materialCopyType, AttachmentClipboard.privateType]) {
            guard let ticket = AttachmentClipboard.recognized(on: board, type: type), let vault, ticket.vault === vault,
                  !ticket.references.isEmpty, ticket.references.allSatisfy({ VaultMarkdownPath.referenceID($0.href)?.hasPrefix("../.intent-studio-originals/") == true }),
                  let demand = matchForWrite else {
                issue = "该应用内引用不属于当前需求或资料库。原始文件未复制。"
                return true
            }
            Task {
                let work = Task.detached(priority: .userInitiated) {
                    let assets = try ticket.references.map { try vault.attachmentInfo($0, demand: demand).attachment }
                    _ = try vault.includeStreamMaterials(assets, in: demand)
                }
                do { try await work.value; await workspace.touch(demand); workspace.materialRevision &+= 1 }
                catch { issue = error.localizedDescription }
            }
            return true
        }
        if let values = VaultPasteboard.attachments(from: board) { save(values); return true }
        if let source = board.string(forType: .string), !source.trimmed.isEmpty { save([.text(source)]); return true }
        return false
    }

    private var matchForWrite: VaultDemand? { controller.scope == .demand ? demand : nil }

    private func save(_ imports: [VaultImport]) {
        guard let vault, !workspace.panelImporting else { return }
        let scope = controller.scope
        let receiver = matchForWrite
        let project = self.project
        if scope == .project && project == nil { issue = "先选择项目。"; return }
        if scope == .demand && receiver == nil { issue = "先选中需求，再添加到它的共享资料。"; return }
        workspace.panelImporting = true
        Task {
            defer { workspace.panelImporting = false }
            let work = Task.detached(priority: .userInitiated) {
                let assets = try vault.importWorkspaceMaterials(imports)
                if let receiver { _ = try vault.includeStreamMaterials(assets, in: receiver) }
                else if scope == .project, let project { try vault.includeWorkspaceMaterials(assets, inProject: project) }
                return assets.count
            }
            do {
                let n = try await work.value
                guard workspace.documents.store === vault else { return }
                if let receiver { await workspace.touch(receiver) }
                workspace.materialRevision &+= 1
                workspace.documents.notice = "已收录 \(n) 份资料，未自动外发或插入链接。"
            } catch { if workspace.documents.store === vault { issue = error.localizedDescription } }
        }
    }

    private func context(_ row: WorkspaceMaterial) -> VaultDemand? {
        if let project = row.project { return .init(project: project, name: "") }
        return demand ?? project.map { .init(project: $0, name: "") } ?? workspace.index.projects.first.map { .init(project: $0.name, name: "") }
    }

    private func provider(for row: WorkspaceMaterial) -> NSItemProvider {
        let chosen = selected.contains(row.id) ? pick : [row]
        guard let ticket = ticket(for: chosen) else { return NSItemProvider() }
        return WorkspaceMaterialDrag.provider(ticket)
    }

    private func ticket(for selection: [WorkspaceMaterial]) -> WorkspaceMaterialDrag.Payload? {
        guard let vault, let first = selection.first, let fallback = context(first), selection.count <= MaterialLinkEdit.limit else { return nil }
        let projects = Set(selection.compactMap(\.project))
        guard projects.count <= 1 else {
            issue = "来自不同项目的旧原件，请按来源项目分别操作。共享原件可跨项目使用。"
            return nil
        }
        let source = projects.first.map { VaultDemand(project: $0, name: "") } ?? fallback
        return .init(vault: vault, source: source, objects: selection)
    }

    private func insert(_ rows: [WorkspaceMaterial], part: VaultDocument) {
        guard let pane = workspace.focused, let entry = pane.selection, let payload = ticket(for: rows) else { return }
        Task {
            if part == .prompt, pane.selectedVersion != nil {
                issue = "历史版本只读。先切回工作稿，才可插入。"
                return
            }
            guard await pane.activate(entry, part: part) else { return }
            await payload.insert(into: workspace.documents, part: part, preferCaret: true)
        }
    }

    private func reveal(_ row: WorkspaceMaterial) {
        guard let vault, let demand = context(row) else { return }
        do {
            let url = try vault.revealMarkdownAsset(row.object.attachment.materialReference, demand: demand)
            workspace.documents.reveal(url)
        } catch { issue = error.localizedDescription }
    }

    private func copy(_ rows: [WorkspaceMaterial], images: Bool) {
        guard let payload = ticket(for: rows) else { return }
        let destination = NSPasteboard.general
        let start = destination.changeCount
        Task {
            let work = Task.detached(priority: .userInitiated) {
                try AttachmentClipboard.prepare(payload.assets.map(\.materialReference), vault: payload.vault, demand: payload.source, images: images)
            }
            do {
                let found = try await work.value
                guard workspace.documents.store === payload.vault, destination.changeCount == start else { return }
                guard zip(found, payload.objects).allSatisfy({ $1.identity == nil || $0.file.contentID == $1.identity }) else { throw VaultError.conflict("资料原件") }
                _ = AttachmentClipboard.publish(found, ticket: .init(vault: payload.vault, demand: payload.source,
                    references: payload.assets.map(\.materialReference)), to: destination, type: AttachmentClipboard.materialCopyType)
            } catch { issue = error.localizedDescription }
        }
    }

    private func previewContext(_ row: WorkspaceMaterial) -> AttachmentPreviewContext? {
        guard let vault, let demand = context(row) else { return nil }
        return .init(vault: vault, demand: demand, current: { workspace.documents.store === vault && preview?.id == row.id },
                     reveal: { _ in reveal(row) }, open: { ref in
            do { try VaultSession.openOriginal(vault.attachmentInfo(ref, demand: demand)) }
            catch { issue = error.localizedDescription }
        }, copy: { _, images in copy([row], images: images) }, error: { issue = $0 })
    }

    private struct Query: Equatable {
        let vault: ObjectIdentifier?
        let scope: WorkspaceMaterialScope
        let project: String?
        let demand: VaultDemand?
        let query: String
        let revision: Int
        let limit: Int
        let after: WorkspaceMaterialCursor?
    }
}

@MainActor enum WorkspaceMaterialDrag {
    struct Payload: Sendable {
        let vault: VaultStore
        let source: VaultDemand
        let objects: [WorkspaceMaterial]
        var assets: [VaultAttachment] { objects.map(\.object.attachment) }
        var legacyProject: String? { objects.compactMap(\.project).first }

        @MainActor func insert(into model: VaultSession, part: VaultDocument, preferCaret: Bool) async {
            let selection = model.selectionID
            for _ in 0..<24 {
                guard model.selectionID == selection else { return }
                if let editor = model.materialEditor(in: part, selection: selection),
                   let landing = MarkdownEditorAccess.referenceLanding(in: editor, at: model.attachmentInsertion(in: part).location,
                                                                        block: MaterialLinkEdit.prefersBlock(assets)) {
                    if apply(into: model, part: part, selection: selection, landing: landing) { return }
                    break
                }
                try? await Task.sleep(for: .milliseconds(12))
            }
            model.notice = "目标只读、原件已变化或暂不可编辑，未插入资料。"
        }

        @MainActor func apply(into model: VaultSession, part: VaultDocument, selection: UUID,
                   landing: MarkdownReferenceLanding) -> Bool {
            guard model.store === vault, let destination = model.demand, model.mayInsertMaterials(into: part, selection: selection),
                  !assets.isEmpty, (1...MaterialLinkEdit.limit).contains(assets.count) else { return false }
            let identities = objects.compactMap(\.identity)
            guard identities.count == objects.count else { return false }
            if let legacyProject, legacyProject != destination.project {
                model.pendingMaterialTransfer = .init(source: .init(vault: vault, demand: source,
                    references: assets.map(\.materialReference), identities: identities),
                    destination: destination, part: part, selection: selection, revision: model.buffer(part).revision, landing: landing.index)
                return true
            }
            return model.insertMaterials(assets, into: part, selection: selection, landing: landing, expecting: identities)
        }
    }

    static let type = UTType(exportedAs: AttachmentClipboard.materialDragType.rawValue)
    private static var tickets: [UUID: (Payload, Date)] = [:]
    private static var order: [UUID] = []

    static func provider(_ payload: Payload) -> NSItemProvider {
        let id = issue(payload)
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { completion in
            completion(Data(id.uuidString.utf8), nil); return nil
        }
        return provider
    }

    static func issue(_ payload: Payload) -> UUID {
        let id = UUID()
        order.append(id)
        tickets[id] = (payload, Date())
        if order.count > 24 { tickets[order.removeFirst()] = nil }
        return id
    }

    private static func ticket(_ value: String?) -> Payload? {
        guard let value, let id = UUID(uuidString: value), let (payload, date) = tickets[id],
              Date().timeIntervalSince(date) < 600 else { return nil }
        return payload
    }

    static func recognize(_ board: NSPasteboard) -> Payload? {
        let type = AttachmentClipboard.materialDragType
        guard let item = board.pasteboardItems?.first else { return nil }
        return ticket(item.string(forType: type) ?? item.data(forType: type).flatMap { String(data: $0, encoding: .utf8) })
    }

    static func receive(_ providers: [NSItemProvider], operation: @escaping @MainActor @Sendable (Payload) async -> Void) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(type.identifier) }) else { return false }
        provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
            guard let data, data.count <= 48, let value = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in if let payload = ticket(value) { await operation(payload) } }
        }
        return true
    }
}

private extension VaultAttachmentGroup {
    var workspaceSymbol: String {
        switch self {
        case .images: "photo"
        case .spreadsheets: "tablecells"
        case .slides: "rectangle.on.rectangle"
        case .audio: "waveform"
        case .video: "film"
        case .archives: "archivebox"
        default: "doc"
        }
    }
}
