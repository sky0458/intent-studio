import AppKit
import Observation
import StudioCore
import SwiftUI

struct VaultProjectTree: Identifiable {
    let project: VaultProject
    let demands: [VaultDemand]
    var id: String { project.id }
}

struct InlineCreation: Identifiable, Equatable {
    let id = UUID()
    let parent: String?
    var name = ""
    var failure: String?
}

struct PromptReading: Identifiable {
    let version: PromptVersion
    let text: VaultText
    var id: Int { version.number }
}

@MainActor @Observable
public final class VaultSession {
    private(set) var store: VaultStore?
    private(set) var tree: [VaultProjectTree] = []
    private(set) var projectID: String?
    private(set) var demand: VaultDemand?
    private(set) var part: VaultDocument = .requirement
    private(set) var text = ""
    private(set) var versionRows: [PromptVersion] = []
    private(set) var preview: PromptReading?
    private(set) var assets: [VaultAttachment] = []
    private(set) var caret = NSRange(location: 0, length: 0)
    private(set) var caretRequest = 0
    private(set) var dirty = false
    public private(set) var progress: String?
    var error: String?
    var notice = ""
    var inline: InlineCreation?
    var materials = false
    var versions = false
    var attachmentSettings = false
    var replacement: Int?

    @ObservationIgnored private var shown: VaultText?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private let preferences: Bool
    private static let rootKey = "intent-studio.vault"
    private static let locationKey = "intent-studio.vault-current"

    public init(root: URL? = nil, preferences: Bool = true) {
        self.preferences = preferences
        let savedPath = preferences ? UserDefaults.standard.string(forKey: Self.rootKey) : nil
        let location = root ?? savedPath.map { URL(filePath: $0, directoryHint: .isDirectory) }
        if let location {
            perform { try open(location) }
        }
    }

    var project: VaultProject? { tree.first { $0.id == projectID }?.project }

    func perform(_ body: () throws -> Void) {
        do { try body() } catch { self.error = error.localizedDescription }
    }

    func open(_ location: URL) throws {
        guard progress == nil else { throw VaultError.invalid("请等待正在进行的操作。") }
        try flush()
        let vault = try VaultStore(root: location)
        let inventory = try Self.scan(vault)
        let last = preferences ? UserDefaults.standard.stringArray(forKey: Self.locationKey) ?? [] : []
        let selected = last.count == 3 && last[0] == vault.root.path
            ? inventory.first(where: { $0.id == last[1] })?.demands.first { $0.name == last[2] }
            : nil
        let loaded = try selected.map { try vault.read(.requirement, of: $0) }
        store = vault
        tree = inventory
        unselect(project: selected?.project)
        if let selected, let loaded {
            demand = selected
            apply(loaded)
        }
        if preferences { UserDefaults.standard.set(vault.root.path, forKey: Self.rootKey) }
    }

    func refresh() throws {
        try flush()
        guard let store else { return }
        let updated = try Self.scan(store)
        if let current = demand {
            if updated.first(where: { $0.id == current.project })?.demands.contains(current) == true {
                // Read first; an invalid external edit never clears the user's buffer.
                let contents = try store.read(part, of: current)
                let results = part == .prompt ? try store.promptVersions(of: current) : []
                apply(contents)
                preview = nil
                versionRows = results
            } else {
                unselect(project: updated.contains(where: { $0.id == current.project }) ? current.project : nil)
            }
        }
        tree = updated
        if materials, let project { assets = try store.attachments(in: project.name) }
    }

    private static func scan(_ store: VaultStore) throws -> [VaultProjectTree] {
        try store.projects().map { VaultProjectTree(project: $0, demands: try store.demands(in: $0.name)) }
    }

    func selectProject(_ id: String) throws {
        try flush()
        unselect(project: id)
    }

    func select(_ item: VaultDemand) throws {
        guard let store else { throw VaultError.missingLibrary }
        try flush()
        let current = try store.read(.requirement, of: item)
        unselect(project: item.project)
        demand = item
        apply(current)
        if preferences { UserDefaults.standard.set([store.root.path, item.project, item.name], forKey: Self.locationKey) }
    }

    func switchPart(_ next: VaultDocument) throws {
        guard let store, let demand, next != part else { return }
        try flush()
        let current = try store.read(next, of: demand)
        let history = next == .prompt ? try store.promptVersions(of: demand) : []
        part = next
        versionRows = history
        preview = nil
        apply(current)
        materials = false
        versions = false
    }

    func beginCreation(in parent: String?) { inline = InlineCreation(parent: parent) }
    func cancelCreation() { inline = nil }

    func finishCreation() {
        guard let inline, let store else { return }
        do {
            try flush()
            if let project = inline.parent {
                let new = try store.createDemand(inline.name, in: project)
                tree = try Self.scan(store)
                try select(new)
            } else {
                let new = try store.createProject(inline.name)
                tree = try Self.scan(store)
                unselect(project: new.id)
            }
            self.inline = nil
        } catch {
            self.inline?.failure = error.localizedDescription
        }
    }

    func edit(_ value: String) {
        guard demand != nil, preview == nil, progress == nil, !text.utf8.elementsEqual(value.utf8) else { return }
        text = value
        dirty = true
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(360))
            guard !Task.isCancelled, let self else { return }
            self.perform { try self.flush() }
        }
    }

    func setCaret(_ value: NSRange) { caret = value }

    public func flush() throws {
        saveTask?.cancel()
        guard dirty, let store, let shown, let demand else { return }
        self.shown = try store.save(text, to: part, of: demand, expecting: shown)
        dirty = false
    }

    func installExternalReplacement() throws {
        guard let store, let demand else { return }
        apply(try store.read(part, of: demand))
        preview = nil
        notify("已重新载入磁盘文档")
    }

    func copyBuffer() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func apply(_ data: VaultText, selected: Int = 0) {
        saveTask?.cancel()
        shown = data
        text = data.value
        dirty = false
        caret = NSRange(location: selected, length: 0)
        caretRequest += 1
    }

    private func unselect(project: String?) {
        projectID = project
        demand = nil
        part = .requirement
        text = ""
        shown = nil
        dirty = false
        versionRows = []
        assets = []
        preview = nil
        materials = false
        versions = false
        inline = nil
        caret = NSRange(location: 0, length: 0)
        caretRequest += 1
    }

    func saveVersion() throws {
        guard part == .prompt, preview == nil, let store, let demand else { return }
        try flush()
        guard let shown else { throw VaultError.missingLibrary }
        let value = try store.savePromptVersion(of: demand, expecting: shown)
        versionRows = try store.promptVersions(of: demand)
        versions = true
        notify("Prompt V\(value.number) 已保存；需求正文和附件没有生成版本")
    }

    func showVersion(_ version: PromptVersion) throws {
        guard part == .prompt, let store, let demand else { return }
        try flush()
        preview = PromptReading(version: version, text: try store.readPromptVersion(version, of: demand))
    }

    func usePreview() throws {
        guard part == .prompt, let store, let demand, let shown, let preview else { return }
        let next = try store.save(preview.text.value, to: .prompt, of: demand, expecting: shown)
        self.preview = nil
        apply(next)
        notify("已替换 Prompt 工作稿，已保存版本未改变")
    }

    func backToDraft() { preview = nil }

    func panel() throws {
        materials.toggle()
        if materials { try loadAttachments() }
    }

    private func loadAttachments() throws {
        if let project, let store { assets = try store.attachments(in: project.name) }
    }

    func setAttachmentDirectory(_ relative: String, project: String) throws {
        guard let store else { throw VaultError.missingLibrary }
        try flush()
        _ = try store.setAttachmentDirectory(relative, for: project)
        tree = try Self.scan(store)
        if materials { try loadAttachments() }
        notify("新附件将保存到「\(relative)」，旧链接未更改")
    }

    func paste(_ items: [VaultImport], at range: NSRange) async throws {
        guard let store, let demand, part == .requirement, preview == nil else { return }
        try flush()
        guard let shown else { throw VaultError.missingLibrary }
        let value = try await Task.detached {
            try store.paste(items, at: range, into: demand, expecting: shown)
        }.value
        apply(value.body, selected: value.caret)
        if materials { try loadAttachments() }
        notify(value.insertedLinks == 0 ? "已复用附件；正文已有相同链接" : "已保存附件并插入 \(value.insertedLinks) 个链接")
    }

    func chooseLibrary() {
        let panel = Self.directoryPanel("使用这个资源库")
        panel.message = "选择一个本地文件夹。项目、Markdown 和附件将实际写入此处。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform { try open(url) }
    }

    func chooseFiles() {
        guard part == .requirement, demand != nil else { return }
        let picker = NSOpenPanel()
        picker.canChooseDirectories = false
        picker.canChooseFiles = true
        picker.allowsMultipleSelection = true
        picker.resolvesAliases = false
        picker.prompt = "复制文件并插入链接"
        guard picker.runModal() == .OK, !picker.urls.isEmpty else { return }
        startPaste(picker.urls.map(VaultImport.file), at: caret)
    }

    func startPaste(_ items: [VaultImport], at range: NSRange) {
        guard part == .requirement, demand != nil else { return }
        work("正在落盘附件") { try await self.paste(items, at: range) }
    }

    func reveal(_ url: URL?) {
        guard let url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func revealAttachment(_ asset: VaultAttachment) {
        guard let projectID, let store else { return }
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

    private func work(_ label: String, _ action: @escaping @MainActor () async throws -> Void) {
        guard progress == nil else { return }
        progress = label
        Task {
            defer { progress = nil }
            do { try await action() } catch { self.error = error.localizedDescription }
        }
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
