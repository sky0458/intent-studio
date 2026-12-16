import AppKit
import Observation
import SwiftUI
import StudioCore

enum Page: String { case draft, history, library, collaboration }
enum CollaborationDialog {
    case prepare(Revision), receipt(UUID), adopt(HandoffReceipt)
}
enum Dialog: Identifiable {
    case project(Project?)
    case intent(UUID?, Intent?)
    case save
    case text(MaterialVersion?)
    case note(ContextNote)
    case decision(Decision)
    case resume(Revision)
    case baseline(Revision)
    case collaboration(CollaborationDialog)

    var id: String {
        switch self {
        case .project: "project"
        case .intent: "intent"
        case .save: "save"
        case .text: "text"
        case .note: "note"
        case .decision: "decision"
        case .resume: "resume"
        case .baseline: "baseline"
        case .collaboration: "collaboration"
        }
    }
}

@MainActor @Observable
public final class StudioSession {
    let store: StudioStore
    private(set) var projects: [Project] = []
    private(set) var intents: [Intent] = []
    private(set) var materials: [MaterialVersion] = []
    private(set) var catalog: [UUID: MaterialVersion] = [:]
    private(set) var current: Intent?
    private(set) var draft: WorkingDraft?
    private(set) var history: [Revision] = []
    var handoffList: [HandoffManifest] = []
    var activeHandoff: HandoffRun?
    var handoffReceipts: [HandoffReceipt] = []
    var receiptID: UUID?
    private(set) var dirty = false
    var revisionID: UUID?
    var comparisonID: UUID?
    var materialID: UUID?
    var page: Page = .draft
    var dialog: Dialog?
    var query = "" { didSet { requestSearch() } }
    var results: [Match] = []
    var searching = false
    var error: String?
    var notice = ""
    public private(set) var progress: String?
    var author = "我"
    @ObservationIgnored private var autosave: Task<Void, Never>?
    @ObservationIgnored private var feedback: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    public init(root: URL? = nil) throws {
        store = try StudioStore(root: root ?? StudioStore.defaultRoot)
        try reload()
        try reloadMaterials()
        let lastID = try store.lastIntentID()
        if let intent = intents.first(where: { $0.id == lastID }) ?? intents.first {
            try select(intent.id)
        }
    }

    var selectedRevision: Revision? { history.first { $0.id == revisionID } }
    var selectedMaterial: MaterialVersion? { materialID.flatMap { catalog[$0] } }
    var projectName: String { projects.first { $0.id == current?.projectID }?.name ?? "个人工作空间" }
    var baseline: Revision? { history.first { $0.id == current?.baselineID } }
    var parent: Revision? { history.first { $0.id == draft?.parentID } }
    var latest: [MaterialVersion] {
        var ids = Set<UUID>()
        return materials.filter { ids.insert($0.materialID).inserted }
    }

    func attempt(_ operation: () throws -> Void) {
        do { try operation() }
        catch {
            dialog = nil
            self.error = error.localizedDescription
        }
    }

    func notify(_ message: String) {
        feedback?.cancel()
        notice = message
        feedback = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.notice = ""
        }
    }

    func reload() throws {
        projects = try store.projects()
        intents = try store.intents()
        if let current { self.current = intents.first { $0.id == current.id } }
    }

    func reloadMaterials() throws {
        materials = try store.materials()
        catalog = Dictionary(uniqueKeysWithValues: materials.map { ($0.id, $0) })
    }

    func select(_ id: UUID, revision: UUID? = nil) throws {
        try flush()
        let item = try store.intent(id)
        let content = try store.draft(id)
        let versions = try store.history(id)
        try store.setLastIntent(id)
        current = item
        draft = content
        history = versions
        revisionID = revision ?? versions.first?.id
        comparisonID = nil
        handoffList = []
        activeHandoff = nil
        handoffReceipts = []
        receiptID = nil
        query = ""
        page = revision == nil ? .draft : .history
    }

    func createIntent(_ title: String, project: UUID?, newProject: String = "个人项目") throws {
        try flush()
        let id = try project ?? store.createProject(newProject).id
        let item = try store.createIntent(title, in: id)
        try reload()
        try select(item.id)
    }

    func show(_ newPage: Page, material: UUID? = nil) {
        if newPage == .collaboration {
            attempt { try showHandoffs(runID: activeHandoff?.id) }
            return
        }
        attempt {
            try flush()
            if newPage == .library {
                materialID = material ?? materialID ?? materials.first?.id
            }
            if newPage == .history { revisionID = revisionID ?? history.first?.id }
            query = ""
            page = newPage
        }
    }

    func edit(_ mutate: (inout Composition) throws -> Void) rethrows {
        guard var copy = draft else { return }
        try mutate(&copy.content)
        guard draft != copy else { return }
        draft = copy
        markEdited()
    }

    func editReason(_ reason: String) {
        guard draft != nil, draft?.reason != reason else { return }
        draft?.reason = reason
        markEdited()
    }

    private func markEdited() {
        dirty = true
        autosave?.cancel()
        autosave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled, let self else { return }
            self.attempt { try self.flush() }
        }
    }

    public func flush() throws {
        autosave?.cancel()
        guard dirty, let draft else { return }
        self.draft = try store.save(draft)
        dirty = false
    }

    func commit() throws {
        guard let draft else { throw StudioError.missing }
        let version = try store.commit(draft, author: author)
        autosave?.cancel()
        dirty = false
        try select(version.intentID)
        notify("V\(version.number) 已保存 · 工作稿可继续编辑")
    }

    func resume(_ revision: Revision) throws {
        guard let draft else { throw StudioError.missing }
        let before = history.count
        let next = try store.continueFrom(revision.id, replacing: draft, author: author)
        autosave?.cancel()
        dirty = false
        try select(next.intentID)
        notify((history.count > before ? "已留存原工作稿 · " : "") + "正在从 V\(revision.number) 继续")
    }

    func baseline(_ revision: Revision) throws {
        guard let current else { throw StudioError.missing }
        try store.setBaseline(revision.id, for: current.id)
        try reload()
        notify("V\(revision.number) 已设为正式基线")
    }

    func attach(_ item: MaterialVersion) throws {
        guard draft != nil else { throw StudioError.missing }
        try edit { $0 = try store.attaching(item.id, to: $0) }
        try flush()
        page = .draft
        notify("已引用 \(item.displayName)")
    }

    @discardableResult
    func register(_ data: Original, title: String, source: String, update: MaterialVersion?) throws -> MaterialVersion {
        let version = try store.register(data, title: title, source: source, updating: update?.id)
        try reloadMaterials()
        materialID = version.id
        show(.library, material: version.id)
        notify("已加入材料库 · 工作稿引用未改变")
        return version
    }

    func importText(_ text: String, title: String, source: String, update: MaterialVersion?) async throws {
        let files = store.files
        let blob = try await Task.detached { try files.prepareText(text) }.value
        try register(blob, title: title, source: source, update: update)
    }

    func importFiles(_ urls: [URL], update: MaterialVersion? = nil) async throws {
        let files = store.files
        for url in urls {
            let blob = try await Task.detached { try files.prepareFile(url) }.value
            try register(blob, title: url.lastPathComponent, source: "本地文件", update: update)
        }
        if urls.count > 1 { notify("已加入 \(urls.count) 份材料 · 任选版本引用") }
    }

    func run(_ label: String, operation: @escaping @MainActor () async throws -> Void) {
        guard progress == nil else { return }
        progress = label
        Task {
            defer { progress = nil }
            do { try await operation() }
            catch { self.error = error.localizedDescription }
        }
    }

    func chooseFiles(update: MaterialVersion? = nil) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = update == nil
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = update == nil ? "导入材料库" : "新增材料版本"
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        run("正在导入") { try await self.importFiles(urls, update: update) }
    }

    func export(_ version: Revision? = nil) {
        let panel = NSOpenPanel()
        panel.canCreateDirectories = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "导出到此处"
        panel.message = version.map { "仅导出 V\($0.number) 的快照和原件，包括保留但未选的摘录。" }
            ?? "导出全部工作稿、版本、材料、交接请求及人工登记的外部结果。分享前请检查隐私。"
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        let tag = version.map { "V\($0.number)" } ?? "Workspace"
        let destination = parent.appending(path: "Intent-\(tag)-\(UUID().uuidString.prefix(8))")
        run("正在校验并导出") {
            try await self.writeExport(to: destination, version: version)
            self.notify("已导出 \(destination.lastPathComponent)")
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        }
    }

    func writeExport(to folder: URL, version: Revision?) async throws {
        try flush()
        let root = store.root
        try await Task.detached {
            try StudioStore(root: root).export(revisionID: version?.id).write(to: folder)
        }.value
    }

    func copyContext(_ content: Composition) {
        attempt {
            let value = try store.handoff(content)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            notify("已复制上下文文本 · 图片及文件需另附")
        }
    }

    private func requestSearch() {
        searchTask?.cancel()
        results = []
        let term = query.trimmed
        searching = !term.isEmpty
        guard searching else { return }
        let root = store.root
        searchTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(170))
                guard let self, !Task.isCancelled else { return }
                try self.flush()
                let hits = try await Task.detached { try StudioStore(root: root).search(term) }.value
                guard !Task.isCancelled, self.query.trimmed == term else { return }
                self.results = hits
                self.searching = false
            } catch {
                guard !Task.isCancelled else { return }
                self?.searching = false
                self?.error = error.localizedDescription
            }
        }
    }

    func visit(_ result: Match) {
        attempt {
            switch result.kind {
            case .material: show(.library, material: result.id)
            case .draft, .revision:
                guard let intent = result.intentID else { throw StudioError.missing }
                try select(intent, revision: result.kind == .revision ? result.id : nil)
            case .handoff, .receipt:
                guard let intent = result.intentID else { throw StudioError.missing }
                let id = result.kind == .handoff ? result.id : try store.receipt(result.id).runID
                if current?.id != intent { try select(intent) }
                try showHandoffs(runID: id, resultID: result.kind == .receipt ? result.id : nil)
            }
        }
    }
}
