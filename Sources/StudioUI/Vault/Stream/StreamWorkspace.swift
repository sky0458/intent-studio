import AppKit
import Foundation
import Observation
import StudioCore

enum StreamEditorLayout: String, Codable, CaseIterable, Identifiable {
    case stacked, columns, tabs
    var id: Self { self }
    var title: String {
        switch self {
        case .stacked: "上下"
        case .columns: "左右"
        case .tabs: "标签"
        }
    }
    var icon: String {
        switch self {
        case .stacked: "rectangle.split.1x2"
        case .columns: "rectangle.split.2x1"
        case .tabs: "macwindow"
        }
    }
}

struct StreamEditorBookmark: Codable, Equatable {
    let location: Int
    let length: Int
    let scroll: Double?
}

struct StreamBookmark: Codable, Equatable {
    static let end = "stream-end"
    let id: String
    let inset: Double
}

enum StreamLanePlan: Equatable {
    case insert(project: String?, offset: Int)
    case move(UUID, offset: Int)
    case orderProject(String, before: String)

    var isMove: Bool {
        if case .insert = self { return false }
        return true
    }
}

struct StreamSavedPane: Codable {
    let id: UUID
    var project: String?
    var weight: Double = 1
    var layout = StreamEditorLayout.stacked
    var editorFraction = 0.54
    var query = ""
    var selection: String?
    var version: Int?
    var part = VaultDocument.requirement
    var modes: [VaultDocument: String] = [:]
    var reader: [VaultDocument: StreamEditorBookmark] = [:]
    var bookmark: StreamBookmark?
}

struct StreamSavedWorkspace: Codable {
    var panes: [StreamSavedPane] = []
    var focus: UUID?
    var editing: Bool = false
    var navigator = true
    var navigatorWidth = 220.0
    var projectOrder: [String] = []
    var archived: Set<String> = []
}

@MainActor @Observable
public final class StreamWorkspace {
    let documents: VaultSession
    private(set) var index = VaultStreamIndex(projects: [], entries: [])
    private(set) var panes: [IntentStreamModel] = []
    private(set) var activePane: UUID?
    private(set) var editingPane: UUID?
    private(set) var weights: [UUID: Double] = [:]
    var showNavigation = true
    var navigationWidth = 220.0
    var projectOrder: [String] = []
    var archived: Set<String> = []
    var width = 1100.0
    private(set) var loading = false
    var searchSerial = 0
    var materialRevision = 0
    var materialLocate: VaultAttachment?
    var panelImporting = false

    @ObservationIgnored lazy var pointer = StreamWindowInteraction(workspace: self)
    @ObservationIgnored private weak var observed: VaultStore?
    @ObservationIgnored private var refreshing: Task<VaultStreamIndex, Error>?
    @ObservationIgnored private var refreshToken = UUID()
    @ObservationIgnored private var publishedDuringScan: [String: VaultStreamEntry] = [:]
    @ObservationIgnored private var saver: Task<Void, Never>?
    @ObservationIgnored private var switching = false
    @ObservationIgnored private var firstSave: Task<Void, Never>?
    @ObservationIgnored private var defaults: UserDefaults?
    @ObservationIgnored private let defaultsKey = "intent-studio.parallel-workspace-1"

    public init(session: VaultSession) {
        documents = session
        defaults = session.streamPreferenceStore
        documents.enableParallelEditors()
        documents.workspaceDraftEdited = { [weak self] in self?.scheduleDraftSave() }
        documents.workspaceDraftImports = { [weak self] items, part, range in
            guard let self, let pane = panes.first(where: { $0.id == editingPane }) else { return }
            quickImport(items, part: part, into: pane, at: range)
        }
    }

    var focused: IntentStreamModel? { panes.first { $0.id == activePane } ?? panes.first }
    var allowedSplits: Int {
        let available = width - (showNavigation ? navigationWidth : 0)
        // Width decides the useful maximum. Hard safety ceiling only
        // guards corrupt preferences or exceptionally large desktops.
        // A compact window can still open the requested second split.
        // Its new lane will be revealed in the horizontal viewport.
        return max(2, min(16, Int(available / 286)))
    }
    var orderedProjects: [VaultProject] {
        let rank = Dictionary(projectOrder.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        return index.projects.sorted {
            let a = rank[$0.name] ?? .max, b = rank[$1.name] ?? .max
            return a == b ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : a < b
        }
    }

    func refresh() async {
        guard let vault = documents.store else {
            observed = nil; index = .init(projects: [], entries: [])
            panes = []; activePane = nil; editingPane = nil; weights = [:]
            return
        }
        let fresh = observed !== vault
        if fresh {
            observed = vault
            index = .init(projects: [], entries: [])
            panes = []; activePane = nil; editingPane = nil; weights = [:]
            materialRevision &+= 1
        }
        let token = UUID()
        refreshToken = token
        publishedDuringScan.removeAll(keepingCapacity: true)
        refreshing?.cancel()
        loading = true
        defer { if refreshToken == token { loading = false; refreshing = nil } }
        let work = Task.detached(priority: .userInitiated) { try vault.streamIndex() }
        refreshing = work
        do {
            let found = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, documents.store === vault, refreshToken == token else { return }
            if fresh || panes.isEmpty { await restore(found, root: vault.root) }
            else {
                // A scan can overlap a known local publication. Keep a
                // newer generation from the same demand instead of reverting.
                var touched = publishedDuringScan
                let all = found.entries.map { row in
                    if let known = touched.removeValue(forKey: row.id), known.demand == row.demand, known.modified > row.modified { return known }
                    return row
                } + Array(touched.values)
                publish(.init(projects: found.projects, entries: all, unreadable: found.unreadable))
                publishedDuringScan.removeAll(keepingCapacity: true)
            }
        } catch is CancellationError {}
        catch { if refreshToken == token { documents.error = error.localizedDescription } }
    }

    private func restore(_ found: VaultStreamIndex, root: URL) async {
        index = found
        documents.refreshStreamProjects(found.projects)
        let previous = load(at: root)
        showNavigation = previous.navigator
        navigationWidth = min(360, max(145, previous.navigatorWidth.isFinite ? previous.navigatorWidth : 220))
        projectOrder = previous.projectOrder
        archived = previous.archived
        let available = Set(found.projects.map(\.name))
        var unique = Set<UUID>()
        let choices = previous.panes.filter { state in
            (state.project.map(available.contains) ?? true) && unique.insert(state.id).inserted
        }.prefix(16)
        let saved = choices.isEmpty ? [StreamSavedPane(id: UUID(), project: nil)] : Array(choices)
        panes = saved.map { state in
            let pane = IntentStreamModel(documents, id: state.id, workspace: self)
            pane.configure(state)
            pane.apply(found, initial: true)
            weights[pane.id] = max(0.10, min(10, state.weight.isFinite ? state.weight : 1))
            return pane
        }
        activePane = panes.first(where: { $0.id == previous.focus })?.id ?? panes.first?.id
        if previous.editing, let pane = focused, let item = pane.selection {
            let version = pane.selectedVersion
            if await pane.activate(item, part: pane.part), let version, let vault = documents.store {
                let work = Task.detached(priority: .utility) { try vault.streamVersionPage(of: item.demand, before: version + 1, limit: 1).rows.first }
                if let saved = try? await work.value, saved.number == version, activePane == pane.id {
                    await pane.openVersion(saved, entry: item)
                }
            }
        }
    }

    func focus(_ pane: IntentStreamModel) {
        guard panes.contains(where: { $0 === pane }), activePane != pane.id else { return }
        activePane = pane.id
        changed()
    }

    func takeEditor(_ pane: IntentStreamModel) async -> Bool {
        guard panes.contains(where: { $0 === pane }), !switching else { return false }
        if editingPane == pane.id { focus(pane); return true }
        switching = true
        defer { switching = false }
        do {
            if let old = panes.first(where: { $0.id == editingPane }) { try await old.yieldEditor() }
            else {
                try documents.prepareToLeaveStream()
                if documents.streamMountedEditorCount > 0 { await pane.waitForEditorRemoval() }
            }
            guard panes.contains(where: { $0 === pane }), !Task.isCancelled else { return false }
            editingPane = pane.id
            focus(pane)
            return true
        } catch { documents.error = error.localizedDescription; return false }
    }

    func externalEditor(at point: NSPoint, window: NSWindow) -> StreamEditorFocusStamp? {
        guard let id = editingPane, let pane = panes.first(where: { $0.id == id }),
              let demand = pane.mountedID, !pane.viewport.contains(point, in: window, marker: "demand:" + demand) else { return nil }
        return .init(pane: id, demand: demand, selection: documents.selectionID)
    }

    func finishOutsideClick(editor: StreamEditorFocusStamp) {
        if editor.pane == editingPane, editor.selection == documents.selectionID,
           let pane = panes.first(where: { $0.id == editor.pane }), pane.mountedID == editor.demand {
            closeEditorIfCurrent(pane)
        }
    }

    func closeEditorIfCurrent(_ pane: IntentStreamModel) {
        guard editingPane == pane.id, !switching else { return }
        do {
            try pane.hideEditorsAfterSaving()
            editingPane = nil
            changed()
        } catch { documents.error = error.localizedDescription }
    }

    func validLaneSource(_ source: StreamLaneSource) -> Bool {
        switch source {
        case .project(let name): index.projects.contains { $0.name == name }
        case .pane(let id): panes.contains { $0.id == id }
        }
    }

    /// Resolve before/after into one checked slot before showing feedback
    /// or changing model state. No-op gaps around the source are not targets.
    func laneDropPlan(_ source: StreamLaneSource, _ destination: StreamLaneDestination) -> StreamLanePlan? {
        switch destination {
        case .beforeProject(let target):
            guard case .project(let name) = source, name != target, validLaneSource(source),
                  index.projects.contains(where: { $0.name == target }) else { return nil }
            return .orderProject(name, before: target)
        case .insertion(let gap):
            let order = panes.map(\.id)
            guard !order.isEmpty, gap.belongs(to: order) else { return nil }
            switch source {
            case .pane(let id): return relocation(id, gap: gap)
            case .project(let name):
                if let existing = panes.first(where: { $0.project == name }) {
                    return relocation(existing.id, gap: gap)
                }
                return panes.count < allowedSplits && validLaneSource(source) ? .insert(project: name, offset: gap.index) : nil
            }
        }
    }

    private func relocation(_ id: UUID, gap: StreamLaneGap) -> StreamLanePlan? {
        guard let from = panes.firstIndex(where: { $0.id == id }), let offset = gap.insertingAfterRemoval(of: from) else { return nil }
        return .move(id, offset: offset)
    }

    @discardableResult
    func applyLaneDrop(_ plan: StreamLanePlan) -> Bool {
        switch plan {
        case .insert(let project, let offset):
            guard (0...panes.count).contains(offset) else { return false }
            let pane = IntentStreamModel(documents, workspace: self)
            pane.configure(.init(id: pane.id, project: project))
            pane.apply(index, initial: true)
            panes.insert(pane, at: offset)
            weights[pane.id] = 1
            focus(pane)
        case .move(let id, let offset):
            guard let from = panes.firstIndex(where: { $0.id == id }), panes.indices.contains(offset), from != offset else { return false }
            let item = panes.remove(at: from)
            panes.insert(item, at: offset)
            focus(item)
        case .orderProject(let source, let target): orderProject(source, before: target)
        }
        changed()
        return true
    }

    func openProject(_ project: String?) async {
        guard let pane = focused else { return }
        guard documents.progress == nil, !panelImporting else { return }
        if let existing = panes.first(where: { $0.project == project }), existing !== pane {
            if let item = existing.selection { await activateRemembered(existing, entry: item) }
            else { focus(existing) }
        } else if await pane.changeProject(project) {
            changed()
        }
    }

    func activateRemembered(_ pane: IntentStreamModel, entry: VaultStreamEntry) async {
        let version = pane.activeID == entry.id ? pane.selectedVersion : nil
        guard await pane.activate(entry, part: pane.part) else { return }
        if let version, let vault = documents.store {
            let work = Task.detached(priority: .utility) { try vault.streamVersionPage(of: entry.demand, before: version + 1, limit: 1).rows.first }
            if let row = try? await work.value, row.number == version, activePane == pane.id { await pane.openVersion(row, entry: entry) }
        }
    }

    @discardableResult
    func split(project: String?, beside target: UUID, after: Bool, permitExistingLayout: Bool = false) -> Bool {
        let order = panes.map(\.id)
        guard let indexOfTarget = order.firstIndex(of: target) else { return false }
        let gap = StreamLaneGap(indexOfTarget + (after ? 1 : 0), in: order)
        if let existing = panes.first(where: { $0.project == project }) {
            if let plan = relocation(existing.id, gap: gap) { return applyLaneDrop(plan) }
            return false
        }
        guard panes.count < (permitExistingLayout ? 16 : allowedSplits) else {
            documents.notice = "请加宽窗口或先关闭一个分屏。现有项目和草稿不变。"
            return false
        }
        guard project == nil || index.projects.contains(where: { $0.name == project }) else { return false }
        return applyLaneDrop(.insert(project: project, offset: gap.index))
    }

    func move(_ id: UUID, beside target: UUID, after: Bool) {
        let order = panes.map(\.id)
        guard let target = order.firstIndex(of: target),
              let plan = relocation(id, gap: .init(target + (after ? 1 : 0), in: order)) else { return }
        _ = applyLaneDrop(plan)
    }

    func close(_ pane: IntentStreamModel) async {
        guard panes.count > 1, !switching, !panelImporting, documents.progress == nil,
              let offset = panes.firstIndex(where: { $0 === pane }) else { return }
        if editingPane == pane.id {
            do { try await pane.yieldEditor() } catch { documents.error = error.localizedDescription; return }
            editingPane = nil
        }
        weights[pane.id] = nil
        panes.removeAll { $0 === pane }
        if activePane == pane.id { activePane = panes[min(offset, panes.count - 1)].id }
        changed()
    }

    func selectAdjacent(by delta: Int) {
        guard let offset = panes.firstIndex(where: { $0.id == activePane }), !panes.isEmpty else { return }
        let pane = panes[(offset + delta + panes.count) % panes.count]
        if let item = pane.selection { Task { await activateRemembered(pane, entry: item) } }
        else { focus(pane) }
    }

    func spreadEvenly() {
        for pane in panes { weights[pane.id] = 1 }
        changed()
    }

    func fitWidths(_ available: Double) -> [UUID: Double] {
        let minimum = 255.0
        var available = max(available, minimum * Double(panes.count))
        guard available.isFinite else { return [:] }
        var remaining = panes.map(\.id)
        var widths: [UUID: Double] = [:]
        while !remaining.isEmpty {
            let total = remaining.reduce(0) { $0 + (weights[$1] ?? 1) }
            let small = remaining.filter { available * (weights[$0] ?? 1) / max(total, 0.001) < minimum }
            if small.isEmpty {
                for id in remaining { widths[id] = available * (weights[id] ?? 1) / max(total, 0.001) }
                break
            }
            for id in small { widths[id] = minimum; available -= minimum }
            remaining.removeAll { small.contains($0) }
        }
        return widths
    }

    func resize(_ first: UUID, _ second: UUID, firstWidth: Double, secondWidth: Double, base: [UUID: Double]) {
        guard firstWidth.isFinite, secondWidth.isFinite else { return }
        var widths = base
        widths[first] = firstWidth
        widths[second] = secondWidth
        let total = widths.values.reduce(0, +)
        guard total > 0 else { return }
        for (pane, width) in widths { weights[pane] = width * Double(panes.count) / total }
        changed()
    }

    func orderProject(_ source: String, before target: String) {
        guard source != target, index.projects.contains(where: { $0.name == source }) else { return }
        var current = orderedProjects.map(\.name).filter { $0 != source }
        guard let offset = current.firstIndex(of: target) else { return }
        current.insert(source, at: offset)
        projectOrder = current
        changed()
    }

    func renameProject(_ project: VaultProject, to title: String) async -> Bool {
        guard let vault = documents.store, !switching, !panelImporting else { return false }
        let involved = panes.filter { $0.project == project.name }
        do {
            try documents.prepareToLeaveStream()
            if documents.editorDemand?.project == project.name {
                if let pane = panes.first(where: { $0.id == editingPane }) { try await pane.yieldEditor() }
                try documents.clearStreamSelection()
            }
            let renamed = try vault.renameProject(project, to: title)
            for pane in involved { _ = await pane.changeProject(renamed.name) }
            if archived.remove(project.name) != nil { archived.insert(renamed.name) }
            projectOrder = projectOrder.map { $0 == project.name ? renamed.name : $0 }
            changed()
            await refresh()
            return true
        } catch { documents.error = error.localizedDescription; return false }
    }

    func createProject(_ title: String) async -> Bool {
        guard let vault = documents.store, !title.trimmed.isEmpty else { return false }
        do {
            let task = Task.detached(priority: .userInitiated) { try vault.createProject(title) }
            let project = try await task.value
            guard documents.store === vault else { return false }
            await refresh()
            await openProject(project.name)
            return true
        } catch { documents.error = error.localizedDescription; return false }
    }

    func setTitle(_ title: String, for entry: VaultStreamEntry) async -> Bool {
        guard let vault = documents.store else { return false }
        do {
            let job = Task.detached(priority: .userInitiated) { try vault.setWorkspaceTitle(title, for: entry.demand) }
            let renamed = try await job.value
            guard documents.store === vault else { return false }
            update(renamed)
            return true
        } catch { documents.error = error.localizedDescription; return false }
    }

    func quickProject(for pane: IntentStreamModel) -> String? {
        pane.project ?? orderedProjects.first(where: { !archived.contains($0.name) })?.name
    }

    func beginQuick(_ pane: IntentStreamModel) async {
        guard let vault = documents.store, let project = quickProject(for: pane), !panelImporting else { return }
        if pane.quick != nil, editingPane == pane.id {
            guard documents.progress == nil else { return }
            focus(pane)
            documents.focusStreamEditor(pane.part)
            pane.showLatest()
            return
        }
        guard !switching, panes.contains(where: { $0 === pane }) else { return }
        switching = true
        defer { switching = false }
        do {
            if let owner = panes.first(where: { $0.id == editingPane }) { try await owner.yieldEditor() }
            else { try documents.prepareToLeaveStream() }
            guard documents.store === vault, panes.contains(where: { $0 === pane }), !Task.isCancelled else { return }
            let draft = VaultWorkspaceDraft(project: project)
            try documents.beginStreamDraft(draft)
            editingPane = pane.id
            pane.startDraft(draft)
            focus(pane)
            documents.applyStreamMode(pane.displayMode)
            documents.focusStreamEditor(pane.part)
            changed()
        } catch { documents.error = error.localizedDescription }
    }

    private func scheduleDraftSave() {
        firstSave?.cancel()
        guard let draft = documents.workspaceDraft else { return }
        firstSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(360)) } catch { return }
            guard let self, documents.workspaceDraft == draft, let pane = panes.first(where: { $0.id == editingPane }) else { return }
            firstSave = nil
            // The protected native composition-end event retries; never
            // poll or persist an unfinished candidate string.
            guard documents.progress == nil, !documents.hasStreamComposition else { return }
            _ = saveQuick(pane)
        }
    }

    @discardableResult
    func saveQuick(_ pane: IntentStreamModel) -> Bool {
        do { return try persistQuick(pane) }
        catch { documents.error = error.localizedDescription; return false }
    }

    @discardableResult
    private func persistQuick(_ pane: IntentStreamModel) throws -> Bool {
        guard let draft = pane.quick, documents.draftHasContent, let vault = documents.store else { return false }
        try documents.prepareToLeaveStream()
        firstSave?.cancel(); firstSave = nil
        let created = try vault.publishWorkspaceDraft(draft, requirement: documents.buffer(.requirement).text,
                                                      prompt: documents.buffer(.prompt).text)
        documents.finishStreamDraft(created)
        update(created.entry)
        return true
    }

    /// Called only after the editor has passed the native IME / save checks.
    /// On a CAS/creation error the same two buffers and native views stay open.
    func settleDraft(in pane: IntentStreamModel) throws {
        guard pane.quick != nil else { return }
        if documents.draftHasContent { _ = try persistQuick(pane) }
        else {
            firstSave?.cancel(); firstSave = nil
            documents.discardStreamDraft()
            pane.forgetEmptyDraft()
        }
    }

    func quickImport(_ items: [VaultImport], part: VaultDocument, into pane: IntentStreamModel, at selection: NSRange? = nil) {
        guard !items.isEmpty, let draft = pane.quick, let vault = documents.store,
              documents.startStreamDraftImport(into: part) else { return }
        firstSave?.cancel(); firstSave = nil
        let requirement = documents.buffer(.requirement).text, prompt = documents.buffer(.prompt).text
        Task {
            defer {
                documents.endStreamDraftImport()
                if documents.workspaceDraft == draft { scheduleDraftSave() }
            }
            let work = Task.detached(priority: .userInitiated) {
                try vault.publishWorkspaceDraft(draft, requirement: requirement, prompt: prompt,
                                                imports: items, into: part, at: selection)
            }
            do {
                let created = try await work.value
                guard documents.store === vault, documents.workspaceDraft == draft else { return }
                documents.finishStreamDraft(created, attachmentIn: part)
                materialRevision &+= 1
                update(created.entry)
            } catch { documents.error = error.localizedDescription }
        }
    }

    public func saveCurrentWorkingFiles() {
        do { try saveBeforeClosing() } catch { documents.error = error.localizedDescription }
    }

    public var canSaveCurrentPromptVersion: Bool {
        guard let pane = panes.first(where: { $0.id == editingPane }), pane.mountedID != nil,
              documents.preview == nil, documents.progress == nil else { return false }
        return !documents.buffer(.prompt).text.trimmed.isEmpty
    }

    public func saveCurrentPromptVersion() async {
        if canSaveCurrentPromptVersion, let pane = panes.first(where: { $0.id == editingPane }) { await pane.saveVersion() }
    }

    func touch(_ demand: VaultDemand) async {
        guard let vault = documents.store else { return }
        let job = Task.detached(priority: .utility) { try vault.streamEntry(for: demand) }
        guard let row = try? await job.value, documents.store === vault, !Task.isCancelled else { return }
        update(row)
    }

    private func update(_ row: VaultStreamEntry) {
        let before = index.entry(row.id)
        guard before == nil || (before != row && before!.modified <= row.modified) else { return }
        if refreshing != nil { publishedDuringScan[row.id] = row }
        let updated = index.replacing(row)
        index = updated
        for pane in panes {
            if pane.project == nil || pane.project == row.demand.project {
                pane.invalidateExcerpt(row.id)
                pane.apply(updated)
            } else { pane.replaceCatalog(updated) }
        }
        changed()
    }

    private func publish(_ found: VaultStreamIndex) {
        index = found
        documents.refreshStreamProjects(found.projects)
        for pane in panes { pane.apply(found) }
    }

    func changed() {
        saver?.cancel()
        guard defaults != nil else { return }
        saver = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(320)) } catch { return }
            self?.persist()
        }
    }

    private func load(at root: URL) -> StreamSavedWorkspace {
        guard let values = defaults?.dictionary(forKey: defaultsKey) as? [String: Data],
              let bytes = values[root.path], bytes.count <= 262_144,
              let saved = try? JSONDecoder().decode(StreamSavedWorkspace.self, from: bytes) else { return .init() }
        return saved
    }

    func persist() {
        guard let vault = documents.store, let defaults, !panes.isEmpty else { return }
        if let pane = panes.first(where: { $0.id == editingPane }) { pane.rememberReader() }
        let saved = StreamSavedWorkspace(panes: panes.map { $0.archiveSnapshot(weight: weights[$0.id] ?? 1) },
            focus: activePane, editing: panes.first(where: { $0.id == activePane })?.mountedID != nil,
            navigator: showNavigation, navigatorWidth: navigationWidth, projectOrder: projectOrder, archived: archived)
        guard let bytes = try? JSONEncoder().encode(saved), bytes.count <= 262_144 else { return }
        var values = defaults.dictionary(forKey: defaultsKey) as? [String: Data] ?? [:]
        if values.count >= 12, values[vault.root.path] == nil, let inactive = values.keys.sorted().first { values[inactive] = nil }
        values[vault.root.path] = bytes
        defaults.set(values, forKey: defaultsKey)
    }

    public func saveBeforeClosing() throws {
        guard !panelImporting else {
            throw VaultError.invalid("正在保存资料，请完成后退出。")
        }
        try documents.prepareToLeaveStream()
        if let pane = panes.first(where: { $0.id == editingPane }), documents.draftHasContent {
            _ = try persistQuick(pane)
        }
        persist()
    }
}
