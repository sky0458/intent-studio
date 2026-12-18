import AppKit
import Foundation
import Observation
import StudioCore

@MainActor @Observable
final class IntentStreamModel: Identifiable {
    let id: UUID
    @ObservationIgnored weak var workspace: StreamWorkspace?
    @ObservationIgnored let viewport = StreamViewport()
    @ObservationIgnored private var lastQuery = ""
    @ObservationIgnored private var searchWorker: Task<StreamSearchResult, Error>?
    @ObservationIgnored private var searchGeneration = UUID()
    let documents: VaultSession
    private(set) var index = VaultStreamIndex(projects: [], entries: [])
    private(set) var entries: [VaultStreamEntry] = []
    private(set) var next: VaultStreamCursor?
    private(set) var hasNewer = false
    static let mountedRowBudget = 45
    private(set) var project: String?
    var query = ""
    private(set) var searching = false
    private(set) var searchLimited = false
    private(set) var busy = false
    private(set) var activeID: String?
    private(set) var mountedID: String?
    private(set) var part = VaultDocument.prompt
    private(set) var anchor: String?
    private(set) var anchorSerial = 0
    private(set) var previews: [String: StreamExcerpt] = [:]
    private(set) var history: [PromptVersion] = []
    private(set) var historyTotal = 0
    private(set) var historyNext: Int?
    private(set) var readingHistory = false
    private(set) var comparing: StreamComparison?
    private var matchedIDs: Set<String>?
    @ObservationIgnored private var previewAccess: [String] = []
    @ObservationIgnored private let previewsIO = StreamExcerptReader()
    @ObservationIgnored private var viewportExcerpts: Task<Void, Never>?
    @ObservationIgnored private var viewportWanted: [VaultStreamEntry] = []
    @ObservationIgnored private var sequence = UUID()
    @ObservationIgnored private var indexRequest = UUID()
    @ObservationIgnored private var historyRequest = UUID()
    @ObservationIgnored private var observedStore: VaultStore?
    @ObservationIgnored private var indexWorker: Task<VaultStreamIndex, Error>?
    @ObservationIgnored private var activationWorker: Task<[VaultDocument: VaultText], Error>?
    @ObservationIgnored private var revisionWorker: Task<VaultText, Error>?

    var editorLayout = StreamEditorLayout.stacked
    var editorFraction = 0.54
    var solo: VaultDocument?
    var viewportBookmark: StreamBookmark?
    var readerBookmark: [VaultDocument: StreamEditorBookmark] = [:]
    private(set) var displayMode = VaultEditorMode.live
    var selectedVersion: Int?
    var quick: VaultWorkspaceDraft? {
        guard let draft = documents.workspaceDraft, workspace?.editingPane == id, mountedID == draft.entry.id else { return nil }
        return draft
    }
    var isAtNewest = true

    init(_ documents: VaultSession, id: UUID = UUID(), workspace: StreamWorkspace? = nil) {
        self.documents = documents; self.id = id; self.workspace = workspace
    }

    var rows: [StreamRow] {
        var ordered = Array(entries.reversed())
        if let quick, !ordered.contains(where: { $0.id == quick.entry.id }) { ordered.append(quick.entry) }
        return StreamRow.timeline(ordered)
    }
    var selection: VaultStreamEntry? { activeID.flatMap(index.entry) }
    var isEditing: Bool { workspace?.editingPane == id || workspace == nil }

    func replaceCatalog(_ updated: VaultStreamIndex) { index = updated }

    func apply(_ updated: VaultStreamIndex, initial: Bool = false) {
        let bookmark = isAtNewest || initial ? nil : viewportBookmark
        index = updated
        matchedIDs = query.trimmed.isEmpty ? nil : (matchedIDs ?? []).union(headerMatches() ?? [])
        if let activeID, quick == nil, updated.entry(activeID) == nil, !documents.dirty {
            self.activeID = nil
            if isEditing { try? documents.clearStreamSelection(); mountedID = nil }
        }
        if initial { resetPage(); if let bookmark = viewportBookmark { go(to: bookmark.id, publishAnchor: false) }; return }
        let preserving = bookmark?.id ?? (isEditing ? mountedID : nil)
        rebuild(count: max(5, entries.count), including: preserving)
        if isAtNewest { setAnchor(StreamBookmark.end) }
        else if let bookmark { setAnchor("demand:" + bookmark.id) }
    }

    func configure(_ state: StreamSavedPane) {
        project = state.project
        query = state.query
        editorLayout = state.layout
        editorFraction = state.editorFraction.isFinite ? min(0.8, max(0.2, state.editorFraction)) : 0.54
        activeID = state.selection
        selectedVersion = state.version
        part = state.part
        displayMode = state.modes[state.part].flatMap(VaultEditorMode.init(rawValue:)) ?? .live
        readerBookmark = state.reader
        viewportBookmark = state.bookmark
        isAtNewest = state.bookmark == nil
    }

    func archiveSnapshot(weight: Double) -> StreamSavedPane {
        .init(id: id, project: project, weight: weight, layout: editorLayout, editorFraction: editorFraction,
              query: query, selection: quick == nil ? activeID : nil, version: selectedVersion, part: part,
              modes: [part: displayMode.rawValue],
              reader: readerBookmark, bookmark: isAtNewest ? nil : viewportBookmark)
    }

    func changeProject(_ project: String?) async -> Bool {
        guard self.project != project else { return true }
        if isEditing && mountedID != nil {
            await closeEditor()
            guard mountedID == nil else { return false }
            selectedVersion = nil
        }
        self.project = project
        searchWorker?.cancel(); searchGeneration = UUID(); searching = false
        query = ""; lastQuery = ""; matchedIDs = nil; searchLimited = false
        activeID = nil; viewportBookmark = nil; isAtNewest = true
        resetPage()
        setAnchor(StreamBookmark.end)
        return true
    }

    func refresh(initial: Bool = false) async {
        guard let store = documents.store else {
            observedStore = nil
            index = .init(projects: [], entries: [])
            setFilter(project: nil)
            activeID = nil; mountedID = nil
            return
        }
        let fresh = observedStore !== store
        let token = UUID()
        indexRequest = token
        indexWorker?.cancel()
        if fresh {
            sequence = UUID()
            activationWorker?.cancel(); revisionWorker?.cancel()
            historyRequest = UUID()
            activeID = nil; mountedID = nil; part = .prompt
            previews.removeAll(); previewAccess.removeAll()
            index = .init(projects: [], entries: [])
            entries = []; next = nil; matchedIDs = nil; project = nil
            history = []; historyTotal = 0; historyNext = nil
            observedStore = store
        }
        busy = true
        defer { if indexRequest == token { busy = false; indexWorker = nil } }
        let work = Task.detached(priority: initial ? .userInitiated : .utility) { try store.streamIndex() }
        indexWorker = work
        do {
            let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, documents.store === store, indexRequest == token else { return }
            index = result
            documents.refreshStreamProjects(result.projects)
            if let project, !result.projects.contains(where: { $0.name == project }) { self.project = nil }
            if let activeID, !result.entries.contains(where: { $0.id == activeID }) {
                if !documents.dirty { leaveSelection() }
                else { documents.error = "当前需求目录已被移走。保留未保存内容，请先复制。" }
            }
            if fresh || initial { resetPage() }
            else { rebuild(count: max(5, entries.count), including: activeID) }
        } catch is CancellationError {}
        catch { if !Task.isCancelled, documents.store === store, indexRequest == token { documents.error = error.localizedDescription } }
    }

    func setFilter(project: String?) {
        guard self.project != project else { return }
        do { try documents.prepareToLeaveStream() }
        catch { documents.error = error.localizedDescription; return }
        self.project = project
        matchedIDs = headerMatches()
        resetPage()
    }

    func search(full: Bool = false) async {
        let query = self.query.trimmed
        if query.isEmpty && lastQuery.isEmpty { return }
        lastQuery = query
        let generation = UUID()
        searchGeneration = generation
        searchWorker?.cancel()
        searchWorker = nil
        let selected = self.project
        if isEditing {
            do { try documents.prepareToLeaveStream() }
            catch { documents.error = error.localizedDescription; return }
        }
        if !full {
            isAtNewest = true; viewportBookmark = nil
            matchedIDs = headerMatches()
            searchLimited = false
            resetPage()
            setAnchor(StreamBookmark.end)
        }
        guard !query.isEmpty, let vault = documents.store else { searching = false; return }
        searching = true
        defer { if searchGeneration == generation { searching = false; searchWorker = nil } }
        do { try await Task.sleep(for: .milliseconds(225)) }
        catch { return }
        let index = self.index
        let worker = Task.detached(priority: .utility) { try StreamSearch.find(query, index: index, project: selected, vault: vault, full: full) }
        searchWorker = worker
        do {
            let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, searchGeneration == generation, query == self.query.trimmed,
                  selected == self.project, documents.store === vault else { return }
            matchedIDs = result.ids
            searchLimited = result.limited
            resetPage()
            setAnchor(StreamBookmark.end)
        } catch is CancellationError {}
        catch { if !Task.isCancelled, documents.store === vault { documents.error = error.localizedDescription } }
    }

    private func headerMatches() -> Set<String>? {
        let query = self.query.trimmed
        guard !query.isEmpty else { return nil }
        return Set(index.entries.lazy.filter { StreamSearch.headerMatches($0, query: query) }.map(\.id))
    }

    func loadMore(maintaining view: String? = nil) {
        guard let next else { return }
        if let activeID, isEditing, mountedID != nil, entries.count >= Self.mountedRowBudget,
           entries.prefix(5).contains(where: { $0.id == activeID }) {
            // An editor far outside the viewport cannot pin an unbounded list.
            // Commit its active buffer before releasing the native view.
            do { try documents.prepareToLeaveStream() }
            catch { documents.error = error.localizedDescription; return }
            rememberReader()
            mountedID = nil
        }
        let new = index.page(after: next, project: project, matching: matchedIDs)
        var seen = Set(entries.map(\.id))
        entries += new.entries.filter { seen.insert($0.id).inserted }
        self.next = new.next
        if entries.count > Self.mountedRowBudget {
            entries.removeFirst(entries.count - Self.mountedRowBudget)
            hasNewer = true
            if workspace == nil || view != nil { setAnchor(view ?? entries.first.map { "demand:" + $0.id }) }
        }
    }

    func loadNewer(maintaining view: String? = nil) {
        guard hasNewer, let first = entries.first else { return }
        let more = index.preceding(first.cursor, project: project, matching: matchedIDs)
        guard !more.isEmpty else { hasNewer = false; return }
        let old = entries
        let combined = more + old
        if combined.count > Self.mountedRowBudget, isEditing, let id = mountedID,
           combined.dropFirst(Self.mountedRowBudget).contains(where: { $0.id == id }) {
            do { try documents.prepareToLeaveStream() }
            catch { documents.error = error.localizedDescription; return }
            rememberReader()
            mountedID = nil
        }
        entries = Array(combined.prefix(Self.mountedRowBudget))
        if combined.count > Self.mountedRowBudget { next = entries.last?.cursor }
        hasNewer = entries.first.map { !index.preceding($0.cursor, project: project, matching: matchedIDs, limit: 1).isEmpty } ?? false
        if workspace == nil || view != nil { setAnchor(view ?? ("demand:" + first.id)) }
    }

    func showLatest() {
        if isEditing {
            do { try documents.prepareToLeaveStream() }
            catch { documents.error = error.localizedDescription; return }
        }
        isAtNewest = true
        viewportBookmark = nil
        resetPage()
        setAnchor(StreamBookmark.end)
    }

    private func resetPage() {
        let first = index.page(project: project, matching: matchedIDs)
        entries = first.entries
        next = first.next
        hasNewer = false
        // The document's source buffer remains owned and was checked before
        // a search/filter change; the presentation can release its host.
        if quick == nil, let activeID, !entries.contains(where: { $0.id == activeID }) { mountedID = nil }
    }

    private func rebuild(count: Int, including requested: String?) {
        let target = requested.flatMap { id in index.entries.first {
            $0.id == id && (project == nil || $0.demand.project == project) && matchedIDs?.contains(id) != false
        } }
        let leading = !isAtNewest && hasNewer ? entries.first.flatMap { index.entry($0.id) } : nil
        let previous = leading.flatMap { index.preceding($0.cursor, project: project, matching: matchedIDs, limit: 1).last?.cursor }
        fill(after: previous, count: count)
        if let target, !entries.contains(where: { $0.id == target.id }) {
            let earlier = index.preceding(target.cursor, project: project, matching: matchedIDs, limit: 3)
            // Keep two newer neighbors in context without mounting every row
            // between the newest timestamp and a direct historical jump.
            let cut = earlier.count == 3 ? earlier.first?.cursor : nil
            fill(after: cut, count: count)
        }
    }

    private func fill(after start: VaultStreamCursor?, count: Int) {
        let rows = max(5, min(count, Self.mountedRowBudget))
        var window: [VaultStreamEntry] = []
        var cursor = start
        repeat {
            let page = index.page(after: cursor, project: project, matching: matchedIDs, limit: min(5, rows - window.count))
            window += page.entries
            cursor = page.next
        } while cursor != nil && window.count < rows
        entries = window
        next = cursor
        hasNewer = start != nil
    }

    private func setAnchor(_ id: String?) {
        guard let id else { return }
        anchor = id
        anchorSerial &+= 1
    }

    func touch(_ demand: VaultDemand) async {
        guard let vault = documents.store, let existing = index.entries.first(where: { $0.demand == demand }) else { return }
        let work = Task.detached(priority: .utility) { try vault.streamEntry(for: demand) }
        guard let newest = try? await work.value, documents.store === vault, !Task.isCancelled else { return }
        guard let offset = index.entries.firstIndex(where: { $0.id == existing.id && $0.demand == newest.demand }),
              index.entries[offset].modified <= newest.modified else { return }
        var items = index.entries
        items[offset] = .init(id: existing.id, demand: demand, modified: newest.modified, title: newest.title)
        index = .init(projects: index.projects, entries: items, unreadable: index.unreadable)
        previews.removeValue(forKey: existing.id)
        rebuild(count: max(5, entries.count), including: activeID)
    }

    func readVisibleExcerpts(_ ids: [String]) {
        let rows = ids.prefix(14).compactMap(index.entry)
        guard rows != viewportWanted else { return }
        viewportWanted = rows
        viewportExcerpts?.cancel()
        viewportExcerpts = Task { [weak self] in
            for row in rows {
                guard !Task.isCancelled, let self else { return }
                await requestExcerpt(row)
            }
        }
    }

    func stopVisibleExcerpts() {
        viewportWanted = []
        viewportExcerpts?.cancel()
        viewportExcerpts = nil
    }

    func requestExcerpt(_ item: VaultStreamEntry) async {
        if previews[item.id] != nil { rememberPreview(item.id); return }
        guard previewAccess.count < 21, let store = documents.store else { return }
        let value = await previewsIO.read(in: store, demand: item.demand)
        guard !Task.isCancelled, let value, documents.store === store, index.entry(item.id) == item else { return }
        previews[item.id] = value
        rememberPreview(item.id)
    }

    func invalidateExcerpt(_ id: String) { previews.removeValue(forKey: id) }

    private func rememberPreview(_ id: String) {
        previewAccess.removeAll { $0 == id }
        previewAccess.append(id)
        while previewAccess.count > 20 { previews.removeValue(forKey: previewAccess.removeFirst()) }
    }

    func startDraft(_ draft: VaultWorkspaceDraft) {
        sequence = UUID()
        activationWorker?.cancel()
        revisionWorker?.cancel()
        searchWorker?.cancel()
        searchGeneration = UUID()
        query = ""; lastQuery = ""; matchedIDs = nil; searching = false; searchLimited = false
        historyRequest = UUID()
        history = []; historyTotal = 0; historyNext = nil; readingHistory = false
        readerBookmark = [:]
        selectedVersion = nil
        activeID = draft.entry.id
        mountedID = draft.entry.id
        showLatest()
    }

    func forgetEmptyDraft() {
        activeID = nil
        readerBookmark = [:]
        selectedVersion = nil
    }

    func chooseDisplayMode(_ mode: VaultEditorMode) {
        guard displayMode != mode else { return }
        if isEditing {
            guard documents.progress == nil, !documents.hasStreamComposition else {
                documents.notice = "请先完成输入法组字或附件导入，再切换展示。"
                return
            }
            documents.applyStreamMode(mode)
        }
        displayMode = mode
        workspace?.changed()
    }

    func chooseEditorLayout(_ layout: StreamEditorLayout) {
        guard editorLayout != layout || solo != nil else { return }
        if isEditing && documents.hasStreamComposition {
            documents.notice = "请先完成输入法组字，再调整布局。"
            return
        }
        editorLayout = layout
        solo = nil
        workspace?.changed()
    }

    func showPart(_ part: VaultDocument) {
        guard self.part != part else { return }
        if isEditing && mountedID != nil {
            guard !documents.hasStreamComposition else {
                documents.notice = "请先完成输入法组字，再切换标签。"
                return
            }
            documents.focusStreamEditor(part)
        }
        self.part = part
        workspace?.changed()
    }

    @discardableResult
    func activate(_ entry: VaultStreamEntry, part: VaultDocument = .prompt, mount: Bool = true) async -> Bool {
        guard let vault = documents.store else { return false }
        if let workspace, !(await workspace.takeEditor(self)) { return false }
        let token = UUID()
        sequence = token
        activationWorker?.cancel()
        revisionWorker?.cancel()
        defer { if sequence == token { activationWorker = nil } }
        do {
            try documents.prepareToLeaveStream()
            if quick != nil, let workspace { try workspace.settleDraft(in: self) }
            if documents.demand != entry.demand {
                let work = Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    return try Dictionary(uniqueKeysWithValues: VaultDocument.allCases.map {
                        ($0, try vault.read($0, of: entry.demand))
                    })
                }
                activationWorker = work
                let text = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                guard !Task.isCancelled, sequence == token, documents.store === vault else { return false }
                try documents.prepareToLeaveStream()
                await parkEditor()
                guard !Task.isCancelled, sequence == token, documents.store === vault else { return false }
                let changeSelection = activeID != entry.id
                try documents.selectStream(entry, reading: text)
                if changeSelection { readerBookmark = [:]; selectedVersion = nil }
                else { documents.restoreStreamReaders(readerBookmark) }
                if workspace != nil { documents.applyStreamMode(displayMode) }
                historyRequest = UUID()
                history = []; historyTotal = 0; historyNext = nil; readingHistory = false
            } else if mount {
                if workspace == nil && (mountedID != entry.id || self.part != part || documents.preview != nil) {
                    await parkEditor()
                    guard !Task.isCancelled, sequence == token else { return false }
                }
                if part == .prompt { documents.stopPreview(); selectedVersion = nil }
            }
            activeID = entry.id
            documents.bindStreamID(entry)
            if mount {
                self.part = part
                if solo != nil { solo = part }
                mountedID = entry.id
                documents.focusStreamEditor(part)
            }
            workspace?.changed()
            return true
        } catch is CancellationError { return false }
        catch { if sequence == token { documents.error = error.localizedDescription }; return false }
    }

    func rememberReader() {
        guard isEditing else { return }
        if mountedID != nil { readerBookmark = documents.streamReaders() }
        if mountedID != nil { part = documents.focused }
    }

    func hideEditorsAfterSaving() throws {
        try documents.prepareToLeaveStream()
        if quick != nil { try workspace?.settleDraft(in: self) }
        sequence = UUID()
        activationWorker?.cancel(); revisionWorker?.cancel()
        historyRequest = UUID(); readingHistory = false
        rememberReader()
        mountedID = nil
        documents.stopPreview()
        documents.setStreamShelf(false)
    }

    func yieldEditor() async throws {
        let wasMounted = mountedID != nil
        try hideEditorsAfterSaving()
        if wasMounted { await waitForEditorRemoval() }
    }

    func waitForEditorRemoval() async {
        // Give SwiftUI a chance to dismantle the outgoing host so each
        // parked native editor can retain its own Undo/selection history.
        for _ in 0..<14 {
            await Task.yield()
            if documents.streamMountedEditorCount == 0 { break }
            try? await Task.sleep(for: .milliseconds(9))
        }
    }

    private func parkEditor() async {
        guard mountedID != nil else { return }
        mountedID = nil
        await waitForEditorRemoval()
    }

    func closeEditor() async {
        if let workspace { workspace.closeEditorIfCurrent(self); return }
        do { try await yieldEditor() }
        catch { documents.error = error.localizedDescription }
    }

    private func leaveSelection() {
        do {
            try documents.clearStreamSelection()
            activeID = nil; mountedID = nil
        } catch { documents.error = error.localizedDescription }
    }

    func go(to id: String, publishAnchor: Bool = true) {
        if !entries.contains(where: { $0.id == id }), let item = index.entries.first(where: { $0.id == id }) {
            if project != nil, project != item.demand.project { project = nil }
            if matchedIDs?.contains(id) == false { query = ""; matchedIDs = nil }
            rebuild(count: max(5, entries.count), including: id)
        }
        if publishAnchor { setAnchor("demand:" + id) }
    }

    func copyWorkingPrompt(_ item: VaultStreamEntry, to board: NSPasteboard) async {
        if documents.demand == item.demand {
            _ = documents.copySource(documents.buffer(.prompt).text, to: board)
            return
        }
        guard let vault = documents.store else { return }
        let revision = board.changeCount
        let work = Task.detached(priority: .userInitiated) { try vault.read(.prompt, of: item.demand).value }
        do {
            let text = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            if !Task.isCancelled, documents.store === vault, board.changeCount == revision { _ = documents.copySource(text, to: board) }
        } catch is CancellationError {}
        catch { if !Task.isCancelled, documents.store === vault { documents.error = error.localizedDescription } }
    }

    func loadHistory(more: Bool = false) async {
        guard let vault = documents.store, let demand = documents.demand, !readingHistory else { return }
        let cursor = more ? historyNext : nil
        if more && cursor == nil { return }
        let selection = documents.selectionID
        let request = UUID()
        historyRequest = request
        readingHistory = true
        defer { if historyRequest == request { readingHistory = false } }
        let work = Task.detached(priority: .userInitiated) { try vault.streamVersionPage(of: demand, before: cursor) }
        do {
            let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, historyRequest == request, documents.selectionID == selection else { return }
            history = more ? history + result.rows : result.rows
            historyTotal = result.total
            historyNext = result.next
        } catch is CancellationError {}
        catch { if !Task.isCancelled, documents.selectionID == selection { documents.error = error.localizedDescription } }
    }

    func saveVersion() async {
        if quick != nil, workspace?.saveQuick(self) != true { return }
        guard let demand = documents.demand else { return }
        do {
            _ = try await documents.saveStreamVersion()
            guard documents.demand == demand else { return }
            if let workspace { await workspace.touch(demand) }
            else { await touch(demand) }
            if activeID != nil { await loadHistory() }
        } catch { documents.error = error.localizedDescription }
    }

    func followEditorFocus(_ target: VaultDocument) {
        guard mountedID != nil, part != target else { return }
        part = target
        workspace?.changed()
    }

    func openVersion(_ version: PromptVersion, entry: VaultStreamEntry) async {
        do {
            guard let vault = documents.store, documents.demand == entry.demand else { return }
            try documents.prepareToLeaveStream()
            let selection = documents.selectionID
            let token = UUID()
            sequence = token
            activationWorker?.cancel()
            revisionWorker?.cancel()
            defer { if sequence == token { revisionWorker = nil } }
            let work = Task.detached(priority: .userInitiated) { try vault.readPromptVersion(version, of: entry.demand) }
            revisionWorker = work
            let text = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, sequence == token, documents.selectionID == selection else { return }
            try documents.prepareToLeaveStream()
            if workspace == nil {
                await parkEditor()
                guard !Task.isCancelled, sequence == token, documents.selectionID == selection else { return }
            }
            selectedVersion = version.number
            documents.showStreamHistory(version, text)
            part = .prompt
            activeID = entry.id
            mountedID = entry.id
            workspace?.changed()
        } catch is CancellationError {}
        catch { if !Task.isCancelled { documents.error = error.localizedDescription } }
    }

    func compare(_ saved: PromptReading, against version: PromptVersion? = nil) async {
        guard let vault = documents.store, let demand = documents.demand else { return }
        let current = documents.buffer(.prompt).text
        let selection = documents.selectionID
        let work = Task.detached(priority: .userInitiated) {
            let target = try version.map { try vault.readPromptVersion($0, of: demand).value } ?? current
            try Task.checkCancellation()
            return StreamDiff.make(from: saved.text.value, to: target)
        }
        do {
            let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, documents.selectionID == selection else { return }
            comparing = .init(version: saved.version, against: version, diff: result)
        } catch is CancellationError {}
        catch { if !Task.isCancelled, documents.selectionID == selection { documents.error = error.localizedDescription } }
    }

    func closeComparison() { comparing = nil }

    func restore(_ reading: PromptReading, entry: VaultStreamEntry) async {
        guard isEditing, documents.demand == entry.demand, activeID == entry.id,
              documents.preview?.version == reading.version else {
            documents.notice = "当前需求已变化，未恢复该版本。"; return
        }
        do {
            try documents.restoreStreamHistory(reading)
            _ = await activate(entry)
            if let workspace { await workspace.touch(entry.demand) } else { await touch(entry.demand) }
        } catch { documents.error = error.localizedDescription }
    }

    func trackReference() async {
        guard let demand = documents.demand, let entry = index.entries.first(where: { $0.demand == demand }) else { return }
        part = documents.focused
        if let history = documents.preview {
            activeID = entry.id; mountedID = entry.id
            await openVersion(history.version, entry: entry)
        } else { _ = await activate(entry, part: part) }
        go(to: entry.id)
    }
}

struct StreamComparison: Identifiable {
    let version: PromptVersion
    let against: PromptVersion?
    let diff: StreamDiff
    var id: Int { version.number }
}
