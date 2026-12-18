import AppKit
import Observation
import MarkdownEngine
import StudioCore
import SwiftUI

struct VaultProjectTree: Identifiable {
    let project: VaultProject
    let demands: [VaultDemand]
    var id: String { project.id }
}

enum InlineIntent: Equatable {
    case create
    case renameProject(VaultProject)
    case renameDemand(VaultDemand)
}

struct InlineCreation: Identifiable, Equatable {
    let id = UUID()
    let parent: String?
    var intent: InlineIntent = .create
    var name = ""
    var failure: String?
}

struct PromptReading: Identifiable {
    let version: PromptVersion
    let text: VaultText
    var id: Int { version.number }
}

struct EditorBuffer {
    var revision: UInt64 = 0
    var baseline: VaultText?
    var text = ""
    var dirty = false
    var caret = NSRange(location: 0, length: 0)
    var caretRequest = 0
    var hasCaret = false
    var nativeEdit: MarkdownSourceEdit?
    var explicitCaret = false
}

@MainActor @Observable
public final class VaultSession {
    let usesIntentStream: Bool
    let streamEditorKey = "intent-stream-editor:" + UUID().uuidString
    private(set) var streamRevision = 0
    private(set) var streamMaterialRevision = 0
    private(set) var streamMaterialShelf = false
    private(set) var streamMaterialLoading = false
    @ObservationIgnored private var streamMaterialsTask: Task<Void, Never>?
    @ObservationIgnored private var streamPinnedReference: String?
    @ObservationIgnored private var streamLibraryGeneration = UUID()
    @ObservationIgnored private var parallelEditors = false
    @ObservationIgnored private var initialStreamScroll: [VaultDocument: Double] = [:]
    @ObservationIgnored private var streamDocumentIdentities: [VaultDemand: String] = [:]

    private(set) var store: VaultStore?
    private(set) var tree: [VaultProjectTree] = []
    private(set) var projectID: String?
    private(set) var demand: VaultDemand?
    private(set) var workspaceDraft: VaultWorkspaceDraft?
    @ObservationIgnored var workspaceDraftEdited: (() -> Void)?
    @ObservationIgnored var workspaceDraftImports: (([VaultImport], VaultDocument, NSRange) -> Void)?
    var editorDemand: VaultDemand? { demand ?? workspaceDraft?.entry.demand }

    private(set) var selectionID = UUID()
    private var requirementBuffer: EditorBuffer?
    private var promptBuffer: EditorBuffer?
    private(set) var focused: VaultDocument = .requirement
    private var modes: [VaultDocument: VaultEditorMode] = [:]
    private(set) var layout = VaultLayoutPreferences()
    private(set) var versionRows: [PromptVersion] = []
    private(set) var preview: PromptReading?
    private(set) var assets: [VaultAttachment] = []
    private(set) var materialSizes: [String: Int64] = [:]
    private(set) var materialSearch = ""
    private(set) var selectedGroup: VaultAttachmentGroup?
    private(set) var materialProblem: String?
    private(set) var materialSelection: Set<String> = []
    private(set) var materialReveal: MaterialReveal?
    var materialPreview: MaterialPreviewState?
    var pendingMaterialTransfer: PendingMaterialTransfer?
    var materialReferenceSearch: MaterialUsageSearch?
    var requestedHistoryVersion: PromptVersion?
    private(set) var editorRevealSerial = 0
    private(set) var requestedEditorFocus: VaultDocument?
    private(set) var lastMaterialTarget: VaultDocument = .requirement
    private(set) var errorDocument: VaultDocument?
    public private(set) var progress: String?
    private(set) var importing: VaultDocument?
    var error: String?
    var notice = ""
    var inline: InlineCreation?
    var dockOpen = true
    private(set) var materialToggleSerial = 0
    var attachmentSettings = false

    // Native selection moves are not a source change. Publishing them here
    // would invalidate both SwiftUI representables during the same AppKit edit.
    @ObservationIgnored private var nativeSelections: [VaultDocument: NSRange] = [:]
    @ObservationIgnored private var materialEditors: [VaultDocument: [MaterialEditorTarget]] = [:]
    @ObservationIgnored private var materialInsertTask: Task<Void, Never>?
    @ObservationIgnored private var materialCopyTask: Task<Void, Never>?
    @ObservationIgnored private var materialLocateTask: Task<Void, Never>?
    @ObservationIgnored private var saveTasks: [VaultDocument: Task<Void, Never>] = [:]
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private let defaults: UserDefaults?
    private static let rootKey = "intent-studio.vault"
    private static let locationKey = "intent-studio.vault-current"
    private static let layoutKey = "intent-studio.vault-layout-v1"
    private static let materialTargetKey = "intent-studio.material-target"

    public convenience init(root: URL? = nil, preferences: Bool = true, intentStream: Bool = false) {
        self.init(root: root, defaults: preferences ? .standard : nil, intentStream: intentStream)
    }

    init(root: URL? = nil, defaults: UserDefaults?, intentStream: Bool = false) {
        self.defaults = defaults
        usesIntentStream = intentStream
        if let target = defaults?.string(forKey: Self.materialTargetKey).flatMap(VaultDocument.init(rawValue:)) {
            lastMaterialTarget = target
        }
        for part in VaultDocument.allCases {
            modes[part] = defaults?.string(forKey: "intent-studio.editor.mode." + part.rawValue)
                .flatMap(VaultEditorMode.init(rawValue:)) ?? .live
        }
        if let data = defaults?.data(forKey: Self.layoutKey),
           let saved = try? JSONDecoder().decode(VaultLayoutPreferences.self, from: data) {
            layout = saved
        }
        let savedPath = defaults?.string(forKey: Self.rootKey)
        let location = root ?? savedPath.map { URL(filePath: $0, directoryHint: .isDirectory) }
        if let location { perform { try open(location) } }
    }

    var project: VaultProject? { tree.first { $0.id == projectID }?.project }
    var dirty: Bool { requirementBuffer?.dirty == true || promptBuffer?.dirty == true }
    var failureBuffer: VaultDocument? {
        if let errorDocument, buffer(errorDocument).dirty { return errorDocument }
        return VaultDocument.allCases.first { buffer($0).dirty }
    }
    var materialsInSelectedGroup: [VaultAttachment] {
        let query = materialSearch.trimmed
        guard selectedGroup != nil || !query.isEmpty else { return assets }
        return assets.filter { asset in
            (selectedGroup == nil || asset.group == selectedGroup) &&
            (query.isEmpty || asset.filename.localizedStandardContains(query) ||
             asset.group.label.localizedStandardContains(query))
        }
    }
    private func storedBuffer(_ part: VaultDocument) -> EditorBuffer? {
        part == .requirement ? requirementBuffer : promptBuffer
    }

    private func storeBuffer(_ buffer: EditorBuffer, in part: VaultDocument) {
        if part == .requirement { requirementBuffer = buffer } else { promptBuffer = buffer }
    }

    func buffer(_ document: VaultDocument) -> EditorBuffer {
        var result = storedBuffer(document) ?? EditorBuffer()
        if let native = nativeSelections[document] {
            result.caret = native
            result.hasCaret = true
        }
        return result
    }

    func perform(_ body: () throws -> Void) {
        errorDocument = nil
        do { try body() } catch { self.error = error.localizedDescription }
    }

    func editorMode(_ part: VaultDocument) -> VaultEditorMode { modes[part] ?? .live }

    func setEditorMode(_ mode: VaultEditorMode, for part: VaultDocument) {
        guard importing != part, editorMode(part) != mode else { return }
        modes[part] = mode
        defaults?.set(mode.rawValue, forKey: "intent-studio.editor.mode." + part.rawValue)
    }

    func direction(_ value: EditorDirection) {
        guard layout.direction != value else { return }
        layout.direction = value
        persistLayout()
    }

    func resize(_ fraction: Double, finished: Bool) {
        layout.setFraction(fraction)
        if finished { persistLayout() }
    }

    private func persistLayout() {
        if let encoded = try? JSONEncoder().encode(layout) { defaults?.set(encoded, forKey: Self.layoutKey) }
    }

    func open(_ location: URL) throws {
        try ensureIdle()
        try flush()
        let vault = try VaultStore(root: location)
        if usesIntentStream {
            store = vault
            tree = []
            streamDocumentIdentities.removeAll(keepingCapacity: true)
            streamLibraryGeneration = UUID()
            unselect(project: nil)
            defaults?.set(vault.root.path, forKey: Self.rootKey)
            return
        }
        let inventory = try Self.scan(vault)
        let last = defaults?.stringArray(forKey: Self.locationKey) ?? []
        let selected = last.count == 3 && last[0] == vault.root.path
            ? inventory.first(where: { $0.id == last[1] })?.demands.first { $0.name == last[2] }
            : nil
        let loaded = try selected.map { try Self.load($0, from: vault) }
        store = vault
        tree = inventory
        unselect(project: selected?.project)
        if let selected, let loaded { install(selected, loaded) }
        defaults?.set(vault.root.path, forKey: Self.rootKey)
    }

    func refresh() throws {
        try ensureIdle()
        try flush()
        guard let store else { return }
        let updated = try Self.scan(store)
        if let current = demand {
            if updated.first(where: { $0.id == current.project })?.demands.contains(current) == true {
                let loaded = try Self.load(current, from: store)
                for (kind, item) in loaded.text {
                    if buffer(kind).baseline != item { apply(item, to: kind, selection: buffer(kind).caret) }
                }
                versionRows = loaded.versions
            } else {
                unselect(project: updated.contains(where: { $0.id == current.project }) ? current.project : nil)
            }
        }
        tree = updated
        loadAttachments()
    }

    private struct LoadedDemand {
        let text: [VaultDocument: VaultText]
        let versions: [PromptVersion]
    }

    private static func load(_ item: VaultDemand, from disk: VaultStore) throws -> LoadedDemand {
        let content = try VaultDocument.allCases.map { ($0, try disk.read($0, of: item)) }
        return LoadedDemand(text: Dictionary(uniqueKeysWithValues: content), versions: try disk.promptVersions(of: item))
    }

    private static func scan(_ disk: VaultStore) throws -> [VaultProjectTree] {
        try disk.projects().map { VaultProjectTree(project: $0, demands: try disk.demands(in: $0.name)) }
    }

    func selectProject(_ id: String) throws {
        try ensureIdle()
        try flush()
        unselect(project: id)
    }

    func select(_ item: VaultDemand) throws {
        try ensureIdle()
        guard let store else { throw VaultError.missingLibrary }
        if demand == item { return }
        try flush()
        let current: LoadedDemand
        if usesIntentStream {
            let values = try VaultDocument.allCases.map { ($0, try store.read($0, of: item)) }
            current = .init(text: Dictionary(uniqueKeysWithValues: values), versions: [])
        } else {
            current = try Self.load(item, from: store)
        }
        unselect(project: item.project)
        install(item, current)
        defaults?.set([store.root.path, item.project, item.name], forKey: Self.locationKey)
    }

    private func install(_ item: VaultDemand, _ current: LoadedDemand) {
        demand = item
        for (part, value) in current.text { apply(value, to: part) }
        versionRows = current.versions
        loadAttachments()
    }

    func beginCreation(in parent: String?) { if progress == nil { inline = InlineCreation(parent: parent) } }
    func beginRename(_ project: VaultProject) {
        if progress == nil { inline = InlineCreation(parent: nil, intent: .renameProject(project), name: project.name) }
    }
    func beginRename(_ demand: VaultDemand) {
        if progress == nil { inline = InlineCreation(parent: demand.project, intent: .renameDemand(demand), name: demand.name) }
    }
    func cancelCreation() { inline = nil }

    func finishCreation() {
        guard let inline, let store else { return }
        do {
            try ensureIdle()
            try flush()
            switch inline.intent {
            case .create:
                if let project = inline.parent {
                    let new = try store.createDemand(inline.name, in: project)
                    tree = try Self.scan(store)
                    try select(new)
                } else {
                    let new = try store.createProject(inline.name)
                    tree = try Self.scan(store)
                    unselect(project: new.id)
                }
            case .renameProject(let old):
                let shown = demand
                let new = try store.renameProject(old, to: inline.name)
                tree = try Self.scan(store)
                if let shown, shown.project == old.name {
                    try select(.init(project: new.name, name: shown.name))
                } else if projectID == old.name { try selectProject(new.name) }
                notify("项目已重命名；相对附件引用未改动。")
            case .renameDemand(let old):
                let new = try store.renameDemand(old, to: inline.name)
                tree = try Self.scan(store)
                if demand == old { try select(new) }
                notify("需求已重命名；正文与 Prompt 历史未改动。")
            }
            self.inline = nil
        } catch {
            self.inline?.failure = error.localizedDescription
        }
    }

    func edit(_ value: String, in part: VaultDocument) {
        guard editorDemand != nil, !editorInputBlocked(part), editorMode(part) != .reading,
              var current = storedBuffer(part), !current.text.utf8.elementsEqual(value.utf8) else { return }
        current.text = value
        current.revision &+= 1
        current.nativeEdit = nil
        current.dirty = true
        storeBuffer(current, in: part)
        if workspaceDraft != nil { workspaceDraftEdited?(); return }
        saveTasks[part]?.cancel()
        saveTasks[part] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(360))
            guard !Task.isCancelled, let self, self.progress == nil else { return }
            // This is the pending autosave itself. Detach it before flush
            // cancels any queued timer, or cancellable vault reads abort.
            self.saveTasks.removeValue(forKey: part)
            self.perform { try self.flush(part) }
        }
    }

    func setCaret(_ value: NSRange, in part: VaultDocument) {
        guard storedBuffer(part) != nil, nativeSelections[part] != value else { return }
        nativeSelections[part] = value
    }

    func requestCaret(_ range: NSRange, in part: VaultDocument) {
        guard var current = storedBuffer(part) else { return }
        setCaret(range, in: part)
        current.caret = range
        current.explicitCaret = true
        current.caretRequest += 1
        storeBuffer(current, in: part)
    }

    func attachmentInsertion(in part: VaultDocument) -> NSRange {
        let current = buffer(part)
        let point = current.hasCaret ? min(current.text.utf16.count, current.caret.location + current.caret.length)
                                     : current.text.utf16.count
        return NSRange(location: max(0, point), length: 0)
    }
    func toggleMaterialsFromToolbar() { materialToggleSerial &+= 1 }

    func focus(_ part: VaultDocument) { if focused != part { focused = part } }

    public func saveWorkingFiles() { perform { try flush() } }

    /// Try both independent files before reporting a conflict, so the healthy editor still makes progress.
    public func flush() throws {
        guard progress == nil else { return }
        var first: (VaultDocument, Error)?
        for part in VaultDocument.allCases {
            do { try flush(part) }
            catch { if first == nil { first = (part, error) } }
        }
        if let (part, error) = first {
            errorDocument = part
            throw error
        }
    }

    func flush(_ part: VaultDocument) throws {
        saveTasks.removeValue(forKey: part)?.cancel()
        guard let store, let demand, var current = storedBuffer(part), current.dirty, let shown = current.baseline else { return }
        do {
            current.baseline = try store.save(current.text, to: part, of: demand, expecting: shown)
            current.dirty = false
            storeBuffer(current, in: part)
            if usesIntentStream, current.baseline != shown { streamRevision &+= 1 }
        } catch {
            errorDocument = part
            throw error
        }
    }

    func installExternalReplacement(_ part: VaultDocument) throws {
        guard let store, let demand else { return }
        apply(try store.read(part, of: demand), to: part, selection: buffer(part).caret)
        if part == .prompt { preview = nil }
        notify("已从磁盘重新载入\(part.title)")
    }

    func copyBuffer(_ part: VaultDocument) {
        copySource(buffer(part).text, to: .general)
        notify("已复制\(part.title) Markdown 原文")
    }

    @discardableResult
    func copySource(_ source: String, to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(source, forType: .string)
    }

    private func apply(_ data: VaultText, to part: VaultDocument, selection: NSRange = NSRange(location: 0, length: 0)) {
        saveTasks.removeValue(forKey: part)?.cancel()
        var current = storedBuffer(part) ?? EditorBuffer()
        current.explicitCaret = (current.baseline != nil && (current.hasCaret || nativeSelections[part] != nil))
            || selection.location > 0 || selection.length > 0
        current.baseline = data
        current.nativeEdit = nil
        if !current.text.utf8.elementsEqual(data.value.utf8) { current.revision &+= 1 }
        current.text = data.value
        current.dirty = false
        let location = max(0, min(selection.location, data.value.utf16.count))
        current.caret = NSRange(location: location, length: max(0, min(selection.length, data.value.utf16.count - location)))
        if nativeSelections[part] != nil { nativeSelections[part] = current.caret }
        current.caretRequest += 1
        storeBuffer(current, in: part)
    }

    private func unselect(project: String?) {
        for task in saveTasks.values { task.cancel() }
        saveTasks.removeAll()
        projectID = project
        demand = nil
        workspaceDraft = nil
        requirementBuffer = nil
        promptBuffer = nil
        nativeSelections.removeAll()
        initialStreamScroll.removeAll()
        materialEditors.removeAll()
        materialInsertTask?.cancel(); materialInsertTask = nil
        materialCopyTask?.cancel(); materialCopyTask = nil
        materialLocateTask?.cancel(); materialLocateTask = nil
        streamMaterialsTask?.cancel(); streamMaterialsTask = nil
        streamPinnedReference = nil
        streamMaterialShelf = false
        streamMaterialLoading = false
        materialSelection = []
        materialReveal = nil
        materialPreview = nil
        pendingMaterialTransfer = nil
        materialReferenceSearch = nil
        requestedHistoryVersion = nil
        requestedEditorFocus = nil
        focused = .requirement
        selectionID = UUID()
        versionRows = []
        assets = []
        materialSizes = [:]
        materialSearch = ""
        selectedGroup = nil
        materialProblem = nil
        preview = nil
        inline = nil
    }

    func saveVersion() throws {
        try ensureIdle()
        guard let store, let demand else { return }
        try flush(.prompt)
        guard let shown = buffer(.prompt).baseline else { throw VaultError.missingLibrary }
        let value = try store.savePromptVersion(of: demand, expecting: shown)
        versionRows = try store.promptVersions(of: demand)
        notify("已保存 Prompt V\(value.number)")
    }

    func showVersion(_ version: PromptVersion) throws {
        try ensureIdle()
        guard let store, let demand else { return }
        preview = PromptReading(version: version, text: try store.readPromptVersion(version, of: demand))
    }

    func usePreview() throws {
        try ensureIdle()
        guard let store, let demand, let shown = buffer(.prompt).baseline, let preview else { return }
        do {
            let next = try store.save(preview.text.value, to: .prompt, of: demand, expecting: shown)
            self.preview = nil
            apply(next, to: .prompt)
            notify("已替换 Prompt 工作稿，历史未改变")
        } catch {
            errorDocument = .prompt
            throw error
        }
    }

    func stopPreview() { preview = nil }

    func loadAttachments() {
        if usesIntentStream {
            reloadStreamMaterials()
            return
        }
        guard progress == nil, let project, let store, demand != nil else { return }
        do {
            let materials = try store.materials(in: project.name)
            assets = materials.map(\.attachment)
            materialSizes = Dictionary(uniqueKeysWithValues: materials.map { ($0.id, $0.bytes) })
            materialProblem = nil
            if let selectedGroup, !assets.contains(where: { $0.group == selectedGroup }) { self.selectedGroup = nil }
            chooseMaterials(materialSelection)
        } catch {
            assets = []
            materialSizes = [:]
            selectedGroup = nil
            materialSelection = []
            materialProblem = error.localizedDescription
        }
    }

    func chooseGroup(_ group: VaultAttachmentGroup?) {
        selectedGroup = group
        chooseMaterials(materialSelection)
    }

    func filterMaterials(_ value: String) {
        materialSearch = value
        chooseMaterials(materialSelection)
    }

    func setAttachmentDirectory(_ relative: String, project: String) throws {
        try ensureIdle()
        guard let store else { throw VaultError.missingLibrary }
        try flush()
        _ = try store.setAttachmentDirectory(relative, for: project)
        if usesIntentStream { refreshStreamProjects(try store.projects()) }
        else { tree = try Self.scan(store) }
        loadAttachments()
        notify("新附件将保存到「\(relative)」，旧链接未更改")
    }

    func paste(_ items: [VaultImport], at range: NSRange, into part: VaultDocument = .requirement, replacing: Bool = false) async throws {
        guard editorMode(part) != .reading, let store, let demand else {
            throw VaultError.invalid("该目标是只读的，无法导入附件。")
        }
        try flush(part)
        guard let shown = buffer(part).baseline else { throw VaultError.missingLibrary }
        let captured = selectionID
        do {
            let shared = parallelEditors
            let value = try await Task.detached {
                try store.paste(items, at: range, into: demand, document: part, expecting: shown, replacingReference: replacing,
                                workspaceOriginals: shared)
            }.value
            guard self.store === store, selectionID == captured else { return }
            applyAttachment(value, previous: shown, to: part)
            if usesIntentStream {
                streamRevision &+= value.insertedLinks > 0 ? 1 : 0
                try await recordStreamLinks(value.assets, into: demand, on: store)
            }
            loadAttachments()
            notify(value.insertedLinks == 0 ? "已复用附件；\(part.title)已有相同链接" : "已在\(part.title)插入 \(value.insertedLinks) 个附件链接")
        } catch {
            errorDocument = part
            throw error
        }
    }

    private func applyAttachment(_ result: VaultPaste, previous: VaultText, to part: VaultDocument) {
        guard result.insertedLinks > 0 else { return }
        apply(result.body, to: part, selection: NSRange(location: result.caret, length: 0))
        setCaret(NSRange(location: result.caret, length: 0), in: part)
        guard var current = storedBuffer(part) else { return }
        current.nativeEdit = MarkdownSourceEdit(expected: previous.value,
            mutation: MarkdownTextMutation(range: result.editRange, replacement: result.insertion))
        storeBuffer(current, in: part)
    }

    func chooseLibrary() {
        guard progress == nil else { return }
        let panel = Self.directoryPanel("使用这个资源库")
        panel.message = "选择一个本地文件夹。项目、Markdown 和附件将实际写入此处。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform { try open(url) }
    }

    func chooseFiles() {
        let selected = selectionID
        guard mayInsertMaterials(into: .requirement, selection: selected) else { return }
        let picker = NSOpenPanel()
        picker.canChooseDirectories = false
        picker.canChooseFiles = true
        picker.allowsMultipleSelection = true
        picker.resolvesAliases = false
        picker.prompt = "复制文件并链接到正文"
        guard picker.runModal() == .OK, !picker.urls.isEmpty else { return }
        startMaterialPaste(picker.urls.map(VaultImport.file), selection: selected)
    }

    func startMaterialPaste(_ items: [VaultImport], selection: UUID) {
        guard mayInsertMaterials(into: .requirement, selection: selection) else { return }
        startPaste(items, at: attachmentInsertion(in: .requirement), into: .requirement, selection: selection)
    }

    func startReplacement(_ file: URL, range: NSRange, in part: VaultDocument, selection: UUID) {
        startPaste([.file(file)], at: range, into: part, selection: selection, replacing: true)
    }

    func startPaste(_ items: [VaultImport], at range: NSRange, into part: VaultDocument = .requirement, selection: UUID,
                    replacing: Bool = false) {
        let drafting = workspaceDraft != nil
        if drafting {
            guard selectionID == selection, progress == nil, editorMode(part) != .reading, !replacing else { return }
        } else if !mayInsertMaterials(into: part, selection: selection) { return }
        let length = buffer(part).text.utf16.count
        let start = max(0, min(range.location, length))
        let end = start + max(0, min(range.length, length - start))
        let insertion = replacing ? range : NSRange(location: end, length: 0)
        if drafting { workspaceDraftImports?(items, part, insertion); return }
        importing = part
        progress = "正在为\(part.title)落盘附件"
        Task {
            do { try await paste(items, at: insertion, into: part, replacing: replacing) }
            catch { self.error = error.localizedDescription }
            importing = nil
            progress = nil
            loadAttachments()
            do { try flush() }
            catch where self.error == nil { self.error = error.localizedDescription }
            catch { /* Keep the attachment failure visible; unsaved buffers remain dirty. */ }
        }
    }

    /// Headless sample builder still exercises the portable storage API.
    func linkFromProject(_ file: VaultAttachment, to part: VaultDocument, selection: UUID) throws {
        guard mayInsertMaterials(into: part, selection: selection), let store, let demand else {
            throw VaultError.invalid("当前需求已切换。请在当前编辑器重新选择附件。")
        }
        try ensureIdle()
        try flush(part)
        guard let previous = buffer(part).baseline else { throw VaultError.missingLibrary }
        do {
            let inserted = try store.link(file, at: attachmentInsertion(in: part).location,
                                          to: part, of: demand, expecting: previous)
            applyAttachment(inserted, previous: previous, to: part)
            notify(inserted.insertedLinks > 0 ? "已将原件链接插入\(part.title)" : "\(part.title)已有此链接")
        } catch {
            errorDocument = part
            throw error
        }
    }

    func openMarkdown(_ reference: MarkdownReference, selection: UUID) {
        guard selection == selectionID, let demand, let store, progress == nil else { return }
        perform {
            try Self.openOriginal(try store.attachmentInfo(reference, demand: demand))
        }
    }

    static func openOriginal(_ original: AttachmentInfo) throws {
            let url = original.url
            // A code file is opened for editing, not handed to a possibly
            // executable/default script association (such as Python Launcher).
            if original.kind == .text {
                guard let textEdit = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") else {
                    throw VaultError.unsupported("没有可用的纯文本编辑器，可在 Finder 定位原件")
                }
                NSWorkspace.shared.open([url], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
                return
            }
            // Launch is always a separate explicit user action, never a render
            // or automatic URL callback. Refuse executable/application types.
            let ext = url.pathExtension.lowercased()
            guard !["app", "command", "sh", "zsh", "bash", "pkg", "dmg", "workflow",
                     "terminal", "url", "webloc", "desktop", "exe", "lnk", "html", "htm", "svg",
                     "js", "mjs", "scpt", "applescript", "jar", "mobileconfig"].contains(ext),
                  (try url.resourceValues(forKeys: [.isExecutableKey])).isExecutable != true else {
                throw VaultError.unsupported("不直接打开可执行附件，请在 Finder 检查原件")
            }
            if !NSWorkspace.shared.open(url) { throw VaultError.unsupported("没有可用的应用打开此文件") }
    }

    func revealMarkdown(_ reference: MarkdownReference, selection: UUID) {
        guard selection == selectionID, let demand, let store, progress == nil else { return }
        perform { reveal(try store.revealMarkdownAsset(reference, demand: demand)) }
    }

    private func ensureIdle() throws {
        guard progress == nil else { throw VaultError.invalid("附件正在落盘，请稍后再切换。") }
    }

    func reveal(_ url: URL?) {
        guard let url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func revealAttachment(_ asset: VaultAttachment) {
        guard progress == nil, let projectID, let store else { return }
        perform { reveal(try store.attachmentURL(asset, project: projectID)) }
    }

    private static func directoryPanel(_ label: String) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.resolvesAliases = false
        panel.prompt = label
        return panel
    }

    private func notify(_ label: String) {
        notice = label
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.notice = ""
        }
    }
}

extension VaultSession {
    var selectedMaterials: [VaultAttachment] { materialsInSelectedGroup.filter { materialSelection.contains($0.id) } }

    func chooseMaterials(_ ids: Set<String>) {
        let available = Set(materialsInSelectedGroup.lazy.map(\.id))
        let scoped = ids.intersection(available)
        if scoped != materialSelection { materialSelection = scoped }
    }

    func mayInsertMaterials(into part: VaultDocument, selection: UUID) -> Bool {
        selectionID == selection && demand != nil && progress == nil && editorMode(part) != .reading
            && (!usesIntentStream || part != .prompt || preview == nil)
    }

    func mountMaterialEditor(_ view: NSTextView, in part: VaultDocument, selection: UUID) {
        guard selection == selectionID, materialEditors[part]?.contains(where: { $0.view === view }) != true else { return }
        materialEditors[part, default: []].removeAll { $0.view == nil }
        materialEditors[part, default: []].append(.init(view, selection: selection))
    }

    func unmountMaterialEditor(_ view: NSTextView, in part: VaultDocument, selection: UUID) {
        guard selection == selectionID else { return }
        materialEditors[part]?.removeAll { $0.view == nil || $0.view === view }
    }

    func materialEditor(in part: VaultDocument, selection: UUID) -> NSTextView? {
        guard mayInsertMaterials(into: part, selection: selection), let views = materialEditors[part] else { return nil }
        // During an identity swap SwiftUI can mount two views for the same
        // document and dismantle the newer one after it has rendered a sizing
        // pass. The remaining view does not have to receive another update.
        var installed: NSTextView?
        for target in views.reversed() where target.selection == selection {
            guard let view = target.view, MarkdownEditorAccess.acceptsReferences(in: view) else { continue }
            if view.window?.firstResponder === view { return view }
            if installed == nil { installed = view }
        }
        return installed
    }

    @discardableResult
    func insertMaterials(_ assets: [VaultAttachment], into part: VaultDocument, selection: UUID,
                         landing requested: MarkdownReferenceLanding? = nil,
                         expecting identities: [AttachmentContentID]? = nil) -> Bool {
        guard mayInsertMaterials(into: part, selection: selection), let store, let demand else {
            if selectionID == selection { notify("目标不可编辑，未插入材料。") }; return false
        }
        guard !assets.isEmpty, assets.count <= MaterialLinkEdit.limit else {
            notify("请选择 1–\(MaterialLinkEdit.limit) 项原件。"); return false
        }
        guard let editor = materialEditor(in: part, selection: selection) else {
            notify("目标编辑区尚未就绪，或正在输入法组字。"); return false
        }
        let snapshot = buffer(part)
        let landing = requested ?? MarkdownEditorAccess.referenceLanding(in: editor,
            at: attachmentInsertion(in: part).location, block: MaterialLinkEdit.prefersBlock(assets))
        guard let landing, snapshot.text.utf8.elementsEqual(editor.string.utf8) else {
            notify("光标位置已失效，请重新插入。")
            return false
        }
        // Competing operations never reuse a stale offset and never mix batches.
        materialInsertTask?.cancel()
        materialInsertTask = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                guard identities == nil || identities?.count == assets.count else { throw VaultError.missing }
                for (offset, asset) in assets.enumerated() {
                    try Task.checkCancellation()
                    let verified = try store.attachmentInfo(asset.materialReference, demand: demand)
                    guard verified.attachment == asset, identities == nil || identities?[offset] == verified.contentID else {
                        throw VaultError.invalid("资料在拖放期间已更改，请刷新后重试。")
                    }
                }
                let disk = try store.read(part, of: demand)
                guard disk == snapshot.baseline || disk.value.utf8.elementsEqual(snapshot.text.utf8) else {
                    throw VaultError.conflict(part.filename)
                }
                return try MaterialLinkEdit.plan(assets, into: snapshot.text, at: landing)
            }
            do {
                let edit = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                guard !Task.isCancelled, let self, self.selectionID == selection else { return }
                // SwiftUI can replace the native view while the file check runs.
                // Reacquire the editor for exactly this demand, never a retained
                // view whose NSTextView delegate belonged to the old coordinator.
                guard let editor = materialEditor(in: part, selection: selection) else {
                    notify("目标编辑区已变化，未插入材料。"); return
                }
                guard buffer(part).revision == snapshot.revision,
                      editor.string.utf8.elementsEqual(snapshot.text.utf8) else {
                    notify("编辑内容在插入期间已变化，未插入材料。"); return
                }
                guard let edit else { notify("这里已引用所选材料"); return }
                if MarkdownEditorAccess.replaceObjectSource(in: editor, range: edit.mutation.range,
                    expected: "", replacement: edit.mutation.replacement, action: "插入材料引用") {
                    lastMaterialTarget = part
                    defaults?.set(part.rawValue, forKey: Self.materialTargetKey)
                    editor.window?.makeFirstResponder(editor)
                    editor.scrollRangeToVisible(editor.selectedRange())
                    notify("已在\(part.materialTargetName)插入 \(edit.count) 个引用，原件未复制")
                    if usesIntentStream { try await recordStreamLinks(assets, into: demand, on: store) }
                } else { notify("编辑区拒绝了这次插入，原件未变。") }
            } catch is CancellationError {}
            catch {
                guard !Task.isCancelled, let self, selectionID == selection else { return }
                errorDocument = part; self.error = error.localizedDescription
            }
        }
        return true
    }

    /// A private marker is terminal, including expired tokens and other
    /// projects. Its file URLs are for other apps and never imported implicitly.
    func pasteCopiedMaterials(_ board: NSPasteboard, at range: NSRange, into part: VaultDocument, selection: UUID,
                              includeEditorCopies: Bool = false) -> Bool {
        let types = [AttachmentClipboard.materialCopyType, AttachmentClipboard.privateType]
        guard let type = board.availableType(from: types) else { return false }
        guard mayInsertMaterials(into: part, selection: selection),
              let store, let demand, let editor = materialEditor(in: part, selection: selection) else {
            if selectionID == selection { notify("目标编辑区尚未就绪或只读，未粘贴。") }
            return true
        }
        guard let ticket = AttachmentClipboard.recognized(on: board, type: type),
              (1...MaterialLinkEdit.limit).contains(ticket.references.count) else {
            notify("材料剪贴板已失效，请重新复制。")
            return true
        }
        let shared = ticket.references.allSatisfy { VaultMarkdownPath.referenceID($0.href)?.hasPrefix("../.intent-studio-originals/") == true }
        guard ticket.vault.root == store.root, ticket.demand.project == demand.project || shared else {
            guard let ids = ticket.identities, ids.count == ticket.references.count,
                  let landing = MarkdownEditorAccess.referenceLanding(in: editor, at: NSMaxRange(range), block: true),
                  buffer(part).text.utf8.elementsEqual(editor.string.utf8) else {
                notify("跨项目粘贴需要重新复制并验证原件，未导入。")
                return true
            }
            pendingMaterialTransfer = .init(
                source: .init(vault: ticket.vault, demand: ticket.demand, references: ticket.references, identities: ids),
                destination: demand, part: part, selection: selection,
                revision: buffer(part).revision, landing: landing.index
            )
            return true
        }
        // Native object paste preserves the source spelling. On the material
        // shelf use the canonical relative link instead.
        if type == AttachmentClipboard.privateType && !includeEditorCopies { return false }
        let known: [VaultAttachment]
        if usesIntentStream {
            let patterns = ticket.references.compactMap { VaultMarkdownPath.referenceID($0.href) }
            known = (try? store.streamMaterials(of: demand, alsoReferenced: patterns).map(\.attachment)) ?? []
        } else { known = assets }
        let files = Dictionary(uniqueKeysWithValues: known.map { ($0.id, $0) })
        let chosen = ticket.references.compactMap { VaultMarkdownPath.referenceID($0.href).flatMap { files[$0] } }
        guard chosen.count == ticket.references.count, !chosen.isEmpty,
              let landing = MarkdownEditorAccess.referenceLanding(in: editor, at: NSMaxRange(range),
                                                                  block: MaterialLinkEdit.prefersBlock(chosen)) else {
            notify("材料或光标位置已变化，未插入。"); return true
        }
        _ = insertMaterials(chosen, into: part, selection: selection, landing: landing)
        return true
    }

    func confirmMaterialTransfer(_ request: PendingMaterialTransfer) {
        if let pendingMaterialTransfer, pendingMaterialTransfer.id != request.id { return }
        pendingMaterialTransfer = nil
        let part = request.part
        guard demand == request.destination, let store, let editor = materialEditor(in: part, selection: request.selection),
              buffer(part).revision == request.revision, buffer(part).text.utf8.elementsEqual(editor.string.utf8) else {
            notify("确认期间需求或文字已变化，请重新粘贴。"); return
        }
        do { try flush(part) }
        catch { self.error = error.localizedDescription; return }
        guard let shown = buffer(part).baseline else { return }
        importing = part
        progress = "正在校验并导入跨项目附件"
        Task { [weak self] in
            guard let self else { return }
            let work = Task.detached(priority: .userInitiated) {
                try request.source.copy(to: store, demand: request.destination, document: part,
                                        at: request.landing, expecting: shown)
            }
            do {
                let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                guard !Task.isCancelled, self.store === store, selectionID == request.selection else {
                    importing = nil; progress = nil; return
                }
                applyAttachment(result, previous: shown, to: part)
                if usesIntentStream {
                    streamRevision &+= result.insertedLinks > 0 ? 1 : 0
                    try await recordStreamLinks(result.assets, into: request.destination, on: store)
                }
                notify(result.insertedLinks == 0 ? "已有相同附件引用；没有重复导入。" : "已导入并链接 \(result.insertedLinks) 项材料")
            } catch is CancellationError {}
            catch { errorDocument = part; self.error = error.localizedDescription }
            importing = nil; progress = nil
            loadAttachments()
        }
    }

    func queueMaterialCopy(_ assets: [VaultAttachment], mode: MaterialCopy, to board: NSPasteboard) {
        let selection = selectionID
        materialCopyTask?.cancel()
        materialCopyTask = Task { [weak self] in await self?.copyMaterials(assets, mode: mode, selection: selection, to: board) }
    }

    func copyMaterials(_ assets: [VaultAttachment], mode: MaterialCopy, selection: UUID, to board: NSPasteboard) async {
        guard selection == selectionID, let store, let demand, !assets.isEmpty, assets.count <= MaterialLinkEdit.limit else {
            if selection == selectionID { notify("请选择 1–\(MaterialLinkEdit.limit) 项材料后复制。") }; return
        }
        let refs = assets.map(\.materialReference)
        let change = board.changeCount
        do {
            let work = Task.detached(priority: .userInitiated) {
                try AttachmentClipboard.prepare(refs, vault: store, demand: demand, images: mode == .contents)
            }
            let payload = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, self.store === store, selectionID == selection, board.changeCount == change,
                  payload.map(\.file.attachment) == assets else { return }
            if mode == .markdown {
                guard copySource(assets.map(\.markdown).joined(separator: "\n"), to: board) else {
                    throw VaultError.invalid("无法写入剪贴板。")
                }
                notify("已复制 \(assets.count) 个 Markdown 相对引用")
            } else {
                let ticket = AttachmentClipboard.Ticket(vault: store, demand: demand, references: refs)
                guard AttachmentClipboard.publish(payload, ticket: ticket, to: board, type: AttachmentClipboard.materialCopyType) else {
                    throw VaultError.invalid("无法写入剪贴板。")
                }
                notify("已复制 \(assets.count) 项原件")
            }
        } catch is CancellationError {}
        catch { if !Task.isCancelled, selectionID == selection { self.error = error.localizedDescription } }
    }

    func inspectMaterialReferences(_ asset: VaultAttachment) {
        guard demand != nil, assets.contains(asset) else { return }
        materialReferenceSearch = .init(asset: asset, selection: selectionID)
    }

    func openMaterialReference(_ entry: MaterialReferenceLocation, asset: VaultAttachment, selection: UUID) throws {
        guard selectionID == selection, let store, let demand, entry.demand.project == demand.project else { return }
        try ensureIdle()
        _ = try store.attachmentInfo(asset.materialReference, demand: entry.demand)
        try select(entry.demand)
        if let version = entry.version {
            // On another demand the Prompt pane remounts. It consumes this
            // request in onAppear, not via a stale popover action.
            try showVersion(version)
            requestedHistoryVersion = version
            editorRevealSerial &+= 1
        } else {
            let source = buffer(entry.part).text
            let verified = StandardMarkdownInspection.links(in: source).filter { VaultMarkdownPath.referenceID($0.href) == asset.id }
            guard let hit = verified.first(where: { $0.range == entry.range }) ??
                verified.min(by: { abs($0.range.location - entry.range.location) < abs($1.range.location - entry.range.location) }) else {
                notify("引用在查找后已更改。"); return
            }
            requestCaret(hit.range, in: entry.part)
            focus(entry.part)
            requestedEditorFocus = entry.part
            editorRevealSerial &+= 1
        }
    }

    func previewMaterials(_ assets: [VaultAttachment]) {
        guard demand != nil, let first = assets.first else { return }
        let shown = assets.allSatisfy { $0.group == .images } ? assets : [first]
        materialPreview = .init(request: .init(links: shown.map(\.materialPreviewLink), start: 0), selection: selectionID)
    }

    func locateOriginalMaterial(_ reference: MarkdownReference, selection: UUID) {
        guard selectionID == selection, let store, let demand else { return }
        materialLocateTask?.cancel()
        materialLocateTask = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                try store.attachmentInfo(reference, demand: demand).attachment
            }
            do {
                let asset = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                guard !Task.isCancelled, let self, self.store === store, selectionID == selection else { return }
                if usesIntentStream, !assets.contains(asset) {
                    streamPinnedReference = asset.id
                    setStreamShelf(true)
                    materialReveal = .init(assetID: asset.id)
                    return
                }
                if !assets.contains(asset) { loadAttachments() }
                guard assets.contains(asset) else { throw VaultError.missing }
                if let selectedGroup, selectedGroup != asset.group { self.selectedGroup = nil }
                if !materialsInSelectedGroup.contains(asset) { materialSearch = "" }
                chooseMaterials([asset.id])
                dockOpen = true
                materialReveal = .init(assetID: asset.id)
            } catch is CancellationError {}
            catch { if !Task.isCancelled, self?.selectionID == selection { self?.error = error.localizedDescription } }
        }
    }

    /// V5 delegates physical storage to the same CAS Session, but never loads
    /// the old project tree, history lists or project-wide materials on boot.
    func refreshStreamProjects(_ projects: [VaultProject]) {
        guard usesIntentStream else { return }
        tree = projects.map { .init(project: $0, demands: []) }
    }

    var streamPreferenceStore: UserDefaults? { defaults }

    func enableParallelEditors() { parallelEditors = true }

    func streamParkingKey(_ part: VaultDocument) -> String {
        parallelEditors ? streamEditorKey + ":" + part.rawValue : streamEditorKey
    }

    func applyStreamMode(_ mode: VaultEditorMode) {
        let selected: [VaultDocument: VaultEditorMode] = [.requirement: mode, .prompt: mode]
        if modes != selected { modes = selected }
    }

    var hasStreamComposition: Bool {
        materialEditors.values.contains { $0.contains { $0.view?.hasMarkedText() == true } }
    }

    var draftHasContent: Bool {
        workspaceDraft != nil && VaultDocument.allCases.contains { !buffer($0).text.trimmed.isEmpty }
    }

    func editorInputBlocked(_ part: VaultDocument) -> Bool {
        importing == part || (workspaceDraft != nil && importing != nil)
    }

    func beginStreamDraft(_ draft: VaultWorkspaceDraft) throws {
        try prepareToLeaveStream()
        unselect(project: draft.entry.demand.project)
        workspaceDraft = draft
        requirementBuffer = .init()
        promptBuffer = .init()
        bindStreamID(draft.entry)
    }

    func discardStreamDraft() {
        guard let draft = workspaceDraft else { return }
        unselect(project: draft.entry.demand.project)
    }

    func draftCompositionEnded() {
        if draftHasContent { workspaceDraftEdited?() }
    }

    func startStreamDraftImport(into part: VaultDocument) -> Bool {
        guard workspaceDraft != nil, progress == nil, !hasStreamComposition, editorMode(part) != .reading else { return false }
        importing = part
        progress = "正在为\(part.title)落盘附件"
        return true
    }

    func endStreamDraftImport() {
        importing = nil
        progress = nil
        loadAttachments()
    }

    func finishStreamDraft(_ result: VaultWorkspacePublication, attachmentIn part: VaultDocument? = nil) {
        guard workspaceDraft?.entry.id == result.entry.id else { return }
        // Promote in place: the native identity/selection/undo owner is not
        // reinstalled or switched. Adopt CAS baselines for both files.
        if let part, let insertion = result.attachmentEdit, insertion.insertedLinks > 0 {
            let original = buffer(part).text
            apply(insertion.body, to: part, selection: .init(location: insertion.caret, length: 0))
            setCaret(.init(location: insertion.caret, length: 0), in: part)
            if var edited = storedBuffer(part) {
                edited.nativeEdit = MarkdownSourceEdit(expected: original,
                    mutation: MarkdownTextMutation(range: insertion.editRange, replacement: insertion.insertion))
                storeBuffer(edited, in: part)
            }
        }
        for (role, baseline) in [(VaultDocument.requirement, result.requirement), (.prompt, result.prompt)] {
            var current = storedBuffer(role) ?? EditorBuffer()
            current.baseline = baseline
            current.dirty = false
            storeBuffer(current, in: role)
        }
        demand = result.entry.demand
        workspaceDraft = nil
        loadAttachments()
    }

    func streamReaders() -> [VaultDocument: StreamEditorBookmark] {
        Dictionary(uniqueKeysWithValues: VaultDocument.allCases.map { part in
            let caret = buffer(part).caret
            let native = materialEditors[part]?.last?.view
            let scroll = native?.enclosingScrollView?.contentView.bounds.minY
            return (part, .init(location: caret.location, length: caret.length, scroll: scroll.map { Double($0) }))
        })
    }

    func restoreStreamReaders(_ values: [VaultDocument: StreamEditorBookmark]) {
        for (part, value) in values where value.location >= 0 && value.length >= 0 {
            let total = buffer(part).text.utf16.count
            let loc = min(total, value.location)
            requestCaret(NSRange(location: loc, length: min(total - loc, value.length)), in: part)
            if let y = value.scroll, y.isFinite, y >= 0 { initialStreamScroll[part] = y }
        }
    }

    func applyStreamScroll(_ part: VaultDocument, view: NSTextView, selection: UUID) {
        guard let y = initialStreamScroll.removeValue(forKey: part), view.window != nil || view.superview != nil else { return }
        Task { @MainActor [weak self, weak view] in
            for _ in 0..<15 {
                guard let self, self.selectionID == selection, let view else { return }
                if let scroll = view.enclosingScrollView, let doc = scroll.documentView,
                   doc.bounds.height > scroll.contentView.bounds.height || y < 1 {
                    let clip = scroll.contentView
                    clip.scroll(to: clip.constrainBoundsRect(.init(x: clip.bounds.minX, y: y, width: clip.bounds.width, height: clip.bounds.height)).origin)
                    scroll.reflectScrolledClipView(clip)
                    return
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
    }

    func prepareToLeaveStream() throws {
        try ensureIdle()
        if hasStreamComposition {
            throw VaultError.invalid("请先完成或取消输入法组字，再切换需求。")
        }
        try flush()
    }

    var streamMountedEditorCount: Int {
        materialEditors.values.flatMap { $0 }.filter { $0.view?.window != nil }.count
    }

    func selectStream(_ entry: VaultStreamEntry, reading staged: [VaultDocument: VaultText]) throws {
        try prepareToLeaveStream()
        if demand == entry.demand { return }
        unselect(project: entry.demand.project)
        // Only the active semantic identity is required by SwiftUI. The parked
        // native view owns an independent, bounded per-document undo store.
        bindStreamID(entry)
        install(entry.demand, .init(text: staged, versions: []))
        focused = .prompt
        lastMaterialTarget = .prompt
    }

    func bindStreamID(_ entry: VaultStreamEntry) {
        streamDocumentIdentities.removeAll(keepingCapacity: true)
        streamDocumentIdentities[entry.demand] = entry.id
    }

    func clearStreamSelection() throws {
        try prepareToLeaveStream()
        unselect(project: nil)
    }

    func streamDocumentID(_ part: VaultDocument, history: PromptVersion?) -> String? {
        guard usesIntentStream, let store, let demand = editorDemand else { return nil }
        let identity = streamDocumentIdentities[demand] ?? (demand.project + "/" + demand.name)
        return streamLibraryGeneration.uuidString + "|" + store.root.path + "|" + identity + "|" + part.rawValue +
            (history.map { "|V" + String($0.number) + "|" + $0.sha256 } ?? "")
    }

    func focusStreamEditor(_ part: VaultDocument) {
        focus(part)
        if preview == nil { lastMaterialTarget = part }
        requestedEditorFocus = part
        editorRevealSerial &+= 1
    }

    func showStreamHistory(_ version: PromptVersion, _ text: VaultText) {
        preview = .init(version: version, text: text)
    }

    func saveStreamVersion() async throws -> PromptVersion {
        try ensureIdle()
        guard let store, let demand else { throw VaultError.missing }
        try prepareToLeaveStream()
        guard let saved = buffer(.prompt).baseline else { throw VaultError.missing }
        let body = buffer(.requirement).text
        let prompt = saved.value
        let selection = selectionID
        progress = "正在保存 Prompt 版本"
        defer {
            progress = nil
            if selectionID == selection { perform { try flush() } }
        }
        let task = Task.detached(priority: .userInitiated) {
            let paths = StreamReferences.from([body, prompt])
            return try store.savePromptVersion(of: demand, expecting: saved, streamReferences: paths)
        }
        let version = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        guard selectionID == selection else { return version }
        streamRevision &+= 1
        notify("已保存 Prompt V\(version.number)")
        return version
    }

    func restoreStreamHistory(_ history: PromptReading) throws {
        try prepareToLeaveStream()
        let saved = buffer(.prompt).baseline
        let old = saved?.value
        preview = history
        try usePreview()
        if old != buffer(.prompt).baseline?.value { streamRevision &+= 1 }
    }

    func setStreamShelf(_ visible: Bool) {
        guard usesIntentStream, streamMaterialShelf != visible else { return }
        streamMaterialShelf = visible
        if visible { reloadStreamMaterials() }
        else {
            streamMaterialsTask?.cancel(); streamMaterialsTask = nil
            streamMaterialLoading = false
            streamPinnedReference = nil
            materialReveal = nil
        }
    }

    private func reloadStreamMaterials() {
        guard streamMaterialShelf, progress == nil, let store, let demand else { return }
        streamMaterialsTask?.cancel()
        let selection = selectionID
        let sources = [buffer(.prompt).text, buffer(.requirement).text] + (preview.map { [$0.text.value] } ?? [])
        let pinned = streamPinnedReference
        streamMaterialLoading = true
        materialProblem = nil
        streamMaterialsTask = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                let refs = StreamReferences.from(sources) + (pinned.map { [$0] } ?? [])
                return try store.streamMaterials(of: demand, alsoReferenced: refs)
            }
            do {
                let found = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                guard !Task.isCancelled, let self, selectionID == selection, streamMaterialShelf else { return }
                assets = found.map(\.attachment)
                materialSizes = Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0.bytes) })
                streamMaterialLoading = false
                if let selectedGroup, !assets.contains(where: { $0.group == selectedGroup }) { self.selectedGroup = nil }
                if let pinned, assets.contains(where: { $0.id == pinned }) {
                    self.selectedGroup = nil
                    materialSearch = ""
                    chooseMaterials([pinned])
                    materialReveal = .init(assetID: pinned)
                } else { chooseMaterials(materialSelection) }
            } catch is CancellationError {}
            catch {
                guard !Task.isCancelled, let self, selectionID == selection, streamMaterialShelf else { return }
                assets = []
                materialSizes = [:]
                materialProblem = error.localizedDescription
                streamMaterialLoading = false
            }
        }
    }

    func importIntoStreamShelf(_ items: [VaultImport], selection: UUID) async throws {
        guard usesIntentStream, selection == selectionID, let store, let demand else { return }
        try ensureIdle()
        progress = "正在验证并保存原始材料"
        defer {
            progress = nil
            if selection == selectionID { reloadStreamMaterials(); perform { try flush() } }
        }
        let before = try? store.streamEntry(for: demand).modified
        let work = Task.detached(priority: .userInitiated) { try store.importStreamMaterials(items, into: demand) }
        let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled, selection == selectionID else { return }
        if before != (try? store.streamEntry(for: demand).modified) { streamRevision &+= 1; streamMaterialRevision &+= 1 }
        notify("已入池 \(result.count) 项，未改动工作稿")
    }

    func includeInStreamShelf(_ assets: [VaultAttachment], selection: UUID) async throws {
        guard usesIntentStream, selection == selectionID, let store, let demand else { return }
        try ensureIdle()
        try await recordStreamLinks(assets, into: demand, on: store)
        if selection == selectionID { reloadStreamMaterials() }
    }

    private func recordStreamLinks(_ assets: [VaultAttachment], into item: VaultDemand, on store: VaultStore) async throws {
        guard !assets.isEmpty else { return }
        let worker = Task.detached(priority: .userInitiated) { try store.includeStreamMaterials(assets, in: item) }
        let count = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        if count > 0, self.store === store, demand == item { streamRevision &+= 1; streamMaterialRevision &+= 1 }
    }

    func materialPreviewContext(_ state: MaterialPreviewState) -> AttachmentPreviewContext? {
        guard state.selection == selectionID, let store, let demand else { return nil }
        let selection = state.selection
        return .init(vault: store, demand: demand,
            current: { [weak self] in self?.selectionID == selection && self?.materialPreview?.id == state.id },
            reveal: { [weak self] in self?.revealMarkdown($0, selection: selection) },
            open: { [weak self] in self?.openMarkdown($0, selection: selection) },
            copy: { [weak self] link, images in
                guard let self, selectionID == selection, let id = VaultMarkdownPath.referenceID(link.href),
                      let asset = assets.first(where: { $0.id == id }) else { return }
                queueMaterialCopy([asset], mode: images ? .contents : .files, to: .general)
            }, error: { [weak self] in self?.error = $0 })
    }
}

extension VaultDocument {
    var materialTargetName: String { self == .requirement ? "需求正文" : "Prompt 工作稿" }
}
