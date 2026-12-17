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

struct StreamQuickDraft: Equatable {
    let id = UUID()
    var text = StreamExcerpt()
    var editing = VaultDocument.requirement
    var caret: [VaultDocument: NSRange] = [:]
    var busy = false
    var composing = false
    var revision = 0
    var effective: Bool { !text.requirement.trimmed.isEmpty || !text.prompt.trimmed.isEmpty }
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
    @ObservationIgnored private var defaults: UserDefaults?
    @ObservationIgnored private let defaultsKey = "intent-studio.parallel-workspace-1"

    public init(session: VaultSession) {
        documents = session
        defaults = session.streamPreferenceStore
        documents.enableParallelEditors()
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
        for owner in panes where owner.quick != nil {
            if owner.quick?.busy == true || owner.quick?.composing == true {
                documents.notice = "请先完成快速记录的输入或资料导入。"; return false
            }
            if owner.quick?.effective == true {
                guard saveQuick(owner, activate: false) else { return false }
            } else { owner.quick = nil }
        }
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

    func externalQuick(at point: NSPoint, window: NSWindow) -> StreamQuickFocusStamp? {
        guard let pane = focused, let draft = pane.quick,
              !pane.viewport.contains(point, in: window, marker: "quick:" + draft.id.uuidString) else { return nil }
        return .init(pane: pane.id, id: draft.id)
    }

    func finishOutsideClick(editor: StreamEditorFocusStamp?, quick: StreamQuickFocusStamp?) {
        if let editor, editor.pane == editingPane, editor.selection == documents.selectionID,
           let pane = panes.first(where: { $0.id == editor.pane }), pane.mountedID == editor.demand {
            closeEditorIfCurrent(pane)
        }
        if let quick, let pane = panes.first(where: { $0.id == quick.pane }), let draft = pane.quick,
           draft.id == quick.id, !draft.busy, !draft.composing {
            if draft.effective { _ = saveQuick(pane, activate: false) }
            else { pane.quick = nil }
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

    func canDropLane(_ source: StreamLaneSource, on destination: StreamLaneDestination, after: Bool) -> Bool {
        guard validLaneSource(source) else { return false }
        switch (source, destination) {
        case (.project(let source), .beforeProject(let target)):
            return source != target && index.projects.contains { $0.name == target }
        case (.pane(let from), .pane(let target)):
            return from != target && panes.contains { $0.id == target }
        case (.project(let name), .pane(let target)):
            guard let pane = panes.first(where: { $0.id == target }), pane.project != name else { return false }
            return panes.count < allowedSplits || panes.contains { $0.project == name }
        default: return false
        }
    }

    @discardableResult
    func acceptLane(_ source: StreamLaneSource, on destination: StreamLaneDestination, after: Bool) -> Bool {
        guard canDropLane(source, on: destination, after: after) else { return false }
        switch (source, destination) {
        case (.project(let name), .pane(let target)): return split(project: name, beside: target, after: after)
        case (.pane(let id), .pane(let target)):
            move(id, beside: target, after: after)
            if let lane = panes.first(where: { $0.id == id }) { focus(lane) }
            return true
        case (.project(let source), .beforeProject(let target)):
            orderProject(source, before: target)
            return true
        default: return false
        }
    }

    func openProject(_ project: String?) async {
        guard let pane = focused else { return }
        if let quick = pane.quick, quick.effective, !saveQuick(pane, activate: false) { return }
        guard pane.quick?.busy != true, !panelImporting else { return }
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
        if let existing = panes.first(where: { $0.project == project }) {
            move(existing.id, beside: target, after: after)
            focus(existing)
            return true
        }
        guard panes.count < (permitExistingLayout ? 16 : allowedSplits) else {
            documents.notice = "请加宽窗口或先关闭一个分屏。现有项目和草稿不变。"
            return false
        }
        guard project == nil || index.projects.contains(where: { $0.name == project }),
              let offset = panes.firstIndex(where: { $0.id == target }) else { return false }
        let pane = IntentStreamModel(documents, workspace: self)
        pane.configure(.init(id: pane.id, project: project))
        pane.apply(index, initial: true)
        panes.insert(pane, at: after ? offset + 1 : offset)
        weights[pane.id] = 1
        focus(pane)
        changed()
        return true
    }

    func move(_ id: UUID, beside target: UUID, after: Bool) {
        guard id != target, let from = panes.firstIndex(where: { $0.id == id }), panes.contains(where: { $0.id == target }) else { return }
        let item = panes.remove(at: from)
        guard let offset = panes.firstIndex(where: { $0.id == target }) else { return }
        panes.insert(item, at: after ? offset + 1 : offset)
        changed()
    }

    func close(_ pane: IntentStreamModel) async {
        guard panes.count > 1, !switching, !panelImporting, pane.quick?.busy != true,
              let offset = panes.firstIndex(where: { $0 === pane }) else { return }
        if pane.quick?.effective == true, !saveQuick(pane, activate: false) { return }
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
        guard !involved.contains(where: { $0.quick?.busy == true }) else { return false }
        for pane in involved where pane.quick?.effective == true {
            if !saveQuick(pane, activate: false) { return false }
        }
        do {
            try documents.prepareToLeaveStream()
            if documents.demand?.project == project.name {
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

    func beginQuick(_ pane: IntentStreamModel) {
        guard documents.store != nil, pane.project != nil || index.projects.first != nil else { return }
        focus(pane)
        if pane.quick == nil { pane.quick = .init() }
        pane.quickFocus &+= 1
    }

    @discardableResult
    func saveQuick(_ pane: IntentStreamModel, activate: Bool = true) -> Bool {
        guard let draft = pane.quick, draft.effective, !draft.busy, !draft.composing, let vault = documents.store,
              let project = pane.project ?? orderedProjects.first(where: { !archived.contains($0.name) })?.name else { return false }
        do {
            // Two small, atomic source writes are committed before publishing
            // its node; never writes disposable empty drafts to Finder.
            let created = try vault.createWorkspaceDemand(in: project, requirement: draft.text.requirement, prompt: draft.text.prompt)
            pane.quick = nil
            update(created)
            if activate { Task { await pane.adopt(created, part: draft.editing, selection: draft.caret[draft.editing]) } }
            return true
        } catch { documents.error = error.localizedDescription; return false }
    }

    func quickImport(_ items: [VaultImport], part: VaultDocument, into pane: IntentStreamModel) {
        guard !items.isEmpty, let draft = pane.quick, !draft.busy, !draft.composing,
              let vault = documents.store, let project = pane.project ?? orderedProjects.first(where: { !archived.contains($0.name) })?.name else { return }
        pane.quick?.busy = true
        Task {
            defer { if pane.quick?.id == draft.id { pane.quick?.busy = false } }
            let work = Task.detached(priority: .userInitiated) {
                try vault.createWorkspaceDemand(in: project, requirement: draft.text.requirement, prompt: draft.text.prompt,
                                               imports: items, into: part)
            }
            do {
                let created = try await work.value
                guard documents.store === vault, pane.quick?.id == draft.id else { return }
                pane.quick = nil
                materialRevision &+= 1
                update(created)
                await pane.adopt(created, part: part)
            } catch { documents.error = error.localizedDescription }
        }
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
        guard !panelImporting, !panes.contains(where: { $0.quick?.busy == true || $0.quick?.composing == true }) else {
            throw VaultError.invalid("正在保存资料，请完成后退出。")
        }
        try documents.prepareToLeaveStream()
        for pane in panes where pane.quick?.effective == true {
            guard saveQuick(pane, activate: false) else { throw VaultError.invalid(documents.error ?? "底部草稿还没有保存。") }
        }
        persist()
    }
}
