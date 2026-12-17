import AppKit
import Foundation
import Observation
import StudioCore

@MainActor @Observable
final class IntentStreamModel {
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
    private(set) var previews: [String: String] = [:]
    private(set) var history: [PromptVersion] = []
    private(set) var historyTotal = 0
    private(set) var historyNext: Int?
    private(set) var readingHistory = false
    private(set) var comparing: StreamComparison?
    private var matchedIDs: Set<String>?
    @ObservationIgnored private var previewAccess: [String] = []
    @ObservationIgnored private let previewsIO = StreamExcerptReader()
    @ObservationIgnored private var sequence = UUID()
    @ObservationIgnored private var indexRequest = UUID()
    @ObservationIgnored private var historyRequest = UUID()
    @ObservationIgnored private var observedStore: VaultStore?
    @ObservationIgnored private var indexWorker: Task<VaultStreamIndex, Error>?
    @ObservationIgnored private var activationWorker: Task<[VaultDocument: VaultText], Error>?
    @ObservationIgnored private var revisionWorker: Task<VaultText, Error>?

    init(_ documents: VaultSession) { self.documents = documents }

    var rows: [StreamRow] { StreamRow.timeline(entries) }
    var selection: VaultStreamEntry? { index.entries.first { $0.id == activeID } }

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

    func search() async {
        let query = self.query.trimmed
        let selected = self.project
        do { try documents.prepareToLeaveStream() }
        catch { documents.error = error.localizedDescription; return }
        matchedIDs = headerMatches()
        searchLimited = false
        resetPage()
        guard !query.isEmpty, let vault = documents.store else { searching = false; return }
        searching = true
        defer { if query == self.query.trimmed, selected == self.project { searching = false } }
        do { try await Task.sleep(for: .milliseconds(225)) }
        catch { return }
        let index = self.index
        let worker = Task.detached(priority: .utility) { try StreamSearch.find(query, index: index, project: selected, vault: vault) }
        do {
            let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, query == self.query.trimmed, selected == self.project, documents.store === vault else { return }
            matchedIDs = result.ids
            searchLimited = result.limited
            resetPage()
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
        if let activeID, mountedID != nil, entries.count >= Self.mountedRowBudget,
           entries.prefix(5).contains(where: { $0.id == activeID }) {
            // An editor far outside the viewport cannot pin an unbounded list.
            // Commit its active buffer before releasing the native view.
            do { try documents.prepareToLeaveStream() }
            catch { documents.error = error.localizedDescription; return }
            mountedID = nil
        }
        let new = index.page(after: next, project: project, matching: matchedIDs)
        var seen = Set(entries.map(\.id))
        entries += new.entries.filter { seen.insert($0.id).inserted }
        self.next = new.next
        if entries.count > Self.mountedRowBudget {
            entries.removeFirst(entries.count - Self.mountedRowBudget)
            hasNewer = true
            setAnchor(view ?? entries.first.map { "demand:" + $0.id })
        }
    }

    func loadNewer(maintaining view: String? = nil) {
        guard hasNewer, let first = entries.first else { return }
        let more = index.preceding(first.cursor, project: project, matching: matchedIDs)
        guard !more.isEmpty else { hasNewer = false; return }
        let old = entries
        let combined = more + old
        if combined.count > Self.mountedRowBudget, let id = mountedID,
           combined.dropFirst(Self.mountedRowBudget).contains(where: { $0.id == id }) {
            do { try documents.prepareToLeaveStream() }
            catch { documents.error = error.localizedDescription; return }
            mountedID = nil
        }
        entries = Array(combined.prefix(Self.mountedRowBudget))
        if combined.count > Self.mountedRowBudget { next = entries.last?.cursor }
        hasNewer = entries.first.map { !index.preceding($0.cursor, project: project, matching: matchedIDs, limit: 1).isEmpty } ?? false
        setAnchor(view ?? ("demand:" + first.id))
    }

    func showLatest() {
        do { try documents.prepareToLeaveStream() }
        catch { documents.error = error.localizedDescription; return }
        resetPage()
        setAnchor(entries.first.map { "demand:" + $0.id })
    }

    private func resetPage() {
        let first = index.page(project: project, matching: matchedIDs)
        entries = first.entries
        next = first.next
        hasNewer = false
        // The document's source buffer remains owned and was checked before
        // a search/filter change; the presentation can release its host.
        if let activeID, !entries.contains(where: { $0.id == activeID }) { mountedID = nil }
    }

    private func rebuild(count: Int, including requested: String?) {
        let target = requested.flatMap { id in index.entries.first {
            $0.id == id && (project == nil || $0.demand.project == project) && matchedIDs?.contains(id) != false
        } }
        let leading = hasNewer ? entries.first.flatMap { old in index.entries.first { $0.id == old.id } } : nil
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
        items[offset] = .init(id: existing.id, demand: demand, modified: newest.modified)
        index = .init(projects: index.projects, entries: items, unreadable: index.unreadable)
        previews.removeValue(forKey: existing.id)
        rebuild(count: max(5, entries.count), including: activeID)
    }

    func requestExcerpt(_ item: VaultStreamEntry) async {
        if previews[item.id] != nil { rememberPreview(item.id); return }
        guard previewAccess.count < 21, let store = documents.store else { return }
        let value = await previewsIO.read(in: store, demand: item.demand)
        guard !Task.isCancelled, let value, documents.store === store, index.entries.contains(item) else { return }
        previews[item.id] = value
        rememberPreview(item.id)
    }

    private func rememberPreview(_ id: String) {
        previewAccess.removeAll { $0 == id }
        previewAccess.append(id)
        while previewAccess.count > 20 { previews.removeValue(forKey: previewAccess.removeFirst()) }
    }

    @discardableResult
    func activate(_ entry: VaultStreamEntry, part: VaultDocument = .prompt, mount: Bool = true) async -> Bool {
        guard let vault = documents.store else { return false }
        let token = UUID()
        sequence = token
        activationWorker?.cancel()
        revisionWorker?.cancel()
        defer { if sequence == token { activationWorker = nil } }
        do {
            try documents.prepareToLeaveStream()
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
                try documents.selectStream(entry, reading: text)
                historyRequest = UUID()
                history = []; historyTotal = 0; historyNext = nil; readingHistory = false
            } else if mount && (mountedID != entry.id || self.part != part || documents.preview != nil) {
                await parkEditor()
                guard !Task.isCancelled, sequence == token else { return false }
                documents.stopPreview()
            }
            activeID = entry.id
            documents.bindStreamID(entry)
            if mount {
                self.part = part
                mountedID = entry.id
                documents.focusStreamEditor(part)
            }
            return true
        } catch is CancellationError { return false }
        catch { if sequence == token { documents.error = error.localizedDescription }; return false }
    }

    private func parkEditor() async {
        guard mountedID != nil else { return }
        mountedID = nil
        // Let SwiftUI dismantle the outgoing native host before creating the
        // next. The one parked TextKit view then resumes its own Undo history.
        for _ in 0..<14 {
            await Task.yield()
            if documents.streamMountedEditorCount == 0 { break }
            try? await Task.sleep(for: .milliseconds(9))
        }
    }

    func closeEditor() async {
        do {
            try documents.prepareToLeaveStream()
            sequence = UUID()
            activationWorker?.cancel(); revisionWorker?.cancel()
            await parkEditor()
            documents.stopPreview()
            documents.setStreamShelf(false)
        } catch { documents.error = error.localizedDescription }
    }

    private func leaveSelection() {
        do {
            try documents.clearStreamSelection()
            activeID = nil; mountedID = nil
        } catch { documents.error = error.localizedDescription }
    }

    func create(title: String, project: String, newProject: Bool) async -> Bool {
        guard let vault = documents.store, !title.trimmed.isEmpty, !project.trimmed.isEmpty else { return false }
        do {
            try documents.prepareToLeaveStream()
            let work = Task.detached(priority: .userInitiated) {
                if newProject { return try vault.createProjectWithDemand(project, title: title) }
                return try vault.createDemand(title, in: project)
            }
            let created = try await work.value
            guard documents.store === vault, !Task.isCancelled else { return false }
            self.project = nil; query = ""; matchedIDs = nil
            await refresh()
            guard let item = index.entries.first(where: { $0.demand == created }) else { throw VaultError.missing }
            resetPage()
            _ = await activate(item)
            go(to: item.id)
            return true
        } catch { if !Task.isCancelled, documents.store === vault { documents.error = error.localizedDescription }; return false }
    }

    func rename(_ entry: VaultStreamEntry, to title: String) async -> Bool {
        guard let vault = documents.store else { return false }
        do {
            try documents.prepareToLeaveStream()
            let wasOpen = documents.demand == entry.demand
            if wasOpen { await parkEditor() }
            let new = try vault.renameDemand(entry.demand, to: title)
            guard documents.store === vault else { return false }
            await refresh()
            if let item = index.entries.first(where: { $0.demand == new }) {
                if wasOpen { _ = await activate(item, part: part) }
                go(to: item.id)
            }
            return true
        } catch { if documents.store === vault { documents.error = error.localizedDescription }; return false }
    }

    func go(to id: String) {
        if !entries.contains(where: { $0.id == id }), let item = index.entries.first(where: { $0.id == id }) {
            if project != nil, project != item.demand.project { project = nil }
            if matchedIDs?.contains(id) == false { query = ""; matchedIDs = nil }
            rebuild(count: max(5, entries.count), including: id)
        }
        setAnchor("demand:" + id)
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
        guard let demand = documents.demand else { return }
        do {
            _ = try await documents.saveStreamVersion()
            guard documents.demand == demand else { return }
            await touch(demand)
            if activeID != nil { await loadHistory() }
        } catch { documents.error = error.localizedDescription }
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
            await parkEditor()
            guard !Task.isCancelled, sequence == token, documents.selectionID == selection else { return }
            documents.showStreamHistory(version, text)
            part = .prompt
            activeID = entry.id
            mountedID = entry.id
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
        do {
            try documents.restoreStreamHistory(reading)
            _ = await activate(entry)
            await touch(entry.demand)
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
