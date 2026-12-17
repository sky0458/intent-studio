import AppKit
import StudioCore
import SwiftUI

struct StreamMaterialsPopover: View {
    let stream: IntentStreamModel
    let entry: VaultStreamEntry
    let selection: UUID
    @State private var more = false
    @State private var noteOpen = false
    @State private var note = ""
    @State private var projectOpen = false
    @State private var projectFiles: [VaultAttachment] = []
    @State private var projectQuery = ""
    @State private var projectLimit = 15
    @State private var loadingProject = false

    private var model: VaultSession { stream.documents }
    private var list: [VaultAttachment] {
        let found = model.materialsInSelectedGroup
        return more || !model.materialSearch.trimmed.isEmpty || model.materialReveal != nil ? found : Array(found.prefix(5))
    }
    private var canMutate: Bool { selection == model.selectionID && model.progress == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.tight) {
            Heading(label: "共享资料", count: model.assets.count)
            Text(entry.demand.name + " · 所有 Prompt 版本共用").font(.caption).foregroundStyle(StudioPalette.secondary).lineLimit(1)
            StudioSearchField(prompt: "在本需求资料中搜索", text: Binding(get: { model.materialSearch }, set: { model.filterMaterials($0) }))
            if let error = model.materialProblem {
                StudioEmptyNotice(title: "资料未能读取", symbol: "exclamationmark.triangle", detail: error, warning: true)
            }
            MaterialPasteTarget(enabled: canMutate, acceptsFileDrops: true, accepted: save, acceptReference: addPrivate) {
                VStack(alignment: .leading, spacing: StudioMetrics.tight) {
                    MaterialTable(files: list, sizes: model.materialSizes, selection: model.materialSelection,
                                  reveal: model.materialReveal, model: model)
                        .frame(height: CGFloat(max(1, min(list.count, 8))) * 39)
                    if list.isEmpty {
                        if model.streamMaterialLoading { ProgressView("读取资料…").controlSize(.small) }
                        else { Text("拖入文件，或点这里后按 ⌘V 粘贴文件和图片").font(.caption).foregroundStyle(StudioPalette.secondary) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(StudioMetrics.fine)
            }.frame(height: CGFloat(max(1, min(list.count, 8))) * 39 + (list.isEmpty ? 33 : 10))
                .background(StudioPalette.canvas, in: RoundedRectangle(cornerRadius: StudioMetrics.smallRadius))
            if !more, list.count < model.materialsInSelectedGroup.count {
                Button("查看全部 \(model.materialsInSelectedGroup.count) 份资料") { more = true }.controlSize(.small)
            }
            HStack {
                IconButton("导入文件", "square.and.arrow.down", action: chooseFiles).disabled(!canMutate)
                IconButton("粘贴图片或文件", "clipboard") {
                    if addPrivate(.general) { return }
                    if let items = VaultPasteboard.attachments(from: .general) { save(items) }
                    else { model.error = "剪贴板没有本地文件或图片。文本请用「添加文本」。" }
                }.disabled(!canMutate)
                IconButton("添加文本材料", "text.badge.plus") { noteOpen.toggle() }.disabled(!canMutate)
                Spacer(minLength: 2)
                Button("插入到 Prompt", systemImage: "arrow.right") { insertSelected() }
                    .controlSize(.small).disabled(model.selectedMaterials.isEmpty || !canMutate)
            }
            if noteOpen {
                TextEditor(text: $note).font(.callout).frame(height: 65).accessibilityLabel("原始文本材料")
                Button("保存文本材料") {
                    guard !note.trimmed.isEmpty else { return }
                    save([.text(note)])
                    note = ""; noteOpen = false
                }.controlSize(.small).disabled(!canMutate || note.trimmed.isEmpty)
            }
            DisclosureGroup("从当前项目复用原件（不复制）", isExpanded: $projectOpen) {
                if loadingProject { ProgressView().controlSize(.small) }
                else {
                    StudioSearchField(prompt: "搜索项目原件", text: $projectQuery)
                    if filteredProject.isEmpty {
                        Text("没有可复用的项目原件").font(.caption).foregroundStyle(StudioPalette.secondary)
                    }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            ForEach(filteredProject.prefix(projectLimit)) { asset in
                                Button(asset.filename, systemImage: "plus.circle") {
                                    Task {
                                        do { try await model.includeInStreamShelf([asset], selection: selection) }
                                        catch { if selection == model.selectionID { model.error = error.localizedDescription } }
                                    }
                                }.buttonStyle(.plain).font(.callout).lineLimit(1).disabled(!canMutate)
                            }
                        }
                    }.frame(maxHeight: 140)
                    if filteredProject.count > projectLimit { Button("继续显示") { projectLimit += 15 }.controlSize(.small) }
                }
            }.font(.caption)
            .onChange(of: projectOpen) { _, open in if open { loadProject() } }
        }
        .padding(StudioMetrics.regular).frame(width: 335)
        .environment(model)
        .onAppear { if selection == model.selectionID { model.setStreamShelf(true) } }
        .onDisappear { if selection == model.selectionID { model.setStreamShelf(false) } }
    }

    private var filteredProject: [VaultAttachment] {
        let query = projectQuery.trimmed
        let present = Set(model.assets.map(\.id))
        return projectFiles.filter { !present.contains($0.id) && (query.isEmpty || $0.filename.localizedStandardContains(query)) }
    }

    private func save(_ items: [VaultImport]) {
        guard canMutate else { return }
        Task {
            do { try await model.importIntoStreamShelf(items, selection: selection) }
            catch { if selection == model.selectionID { model.error = error.localizedDescription } }
        }
    }

    private func chooseFiles() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = false
        picker.canChooseFiles = true
        picker.allowsMultipleSelection = true
        picker.resolvesAliases = false
        picker.prompt = "添加到共享资料"
        guard picker.runModal() == .OK else { return }
        save(picker.urls.map(VaultImport.file))
    }

    private func addPrivate(_ board: NSPasteboard) -> Bool {
        let types = [AttachmentClipboard.materialCopyType, AttachmentClipboard.privateType]
        guard canMutate, let kind = board.availableType(from: types) else { return false }
        guard let vault = model.store, let ticket = AttachmentClipboard.recognized(on: board, type: kind),
              ticket.vault.root == vault.root, ticket.demand.project == entry.demand.project else {
            model.error = "旧票据或跨项目原件不能直接入池。若需跨项目复用，可在 Prompt 里确认后导入。"
            return true
        }
        let paths = ticket.references.compactMap { VaultMarkdownPath.referenceID($0.href) }
        Task {
            let cell = entry.demand
            let work = Task.detached(priority: .userInitiated) {
                try vault.streamMaterials(of: cell, alsoReferenced: paths).map(\.attachment)
            }
            do {
                let wanted = Set(paths)
                let items = try await work.value.filter { wanted.contains($0.id) }
                guard Set(items.map(\.id)) == wanted else { throw VaultError.missing }
                try await model.includeInStreamShelf(items, selection: selection)
            } catch { if selection == model.selectionID { model.error = error.localizedDescription } }
        }
        return true
    }

    private func loadProject() {
        guard let vault = model.store, !loadingProject else { return }
        loadingProject = true
        let project = entry.demand.project
        Task {
            defer { loadingProject = false }
            let work = Task.detached(priority: .utility) { try vault.attachments(in: project) }
            do {
                let result = try await work.value
                if selection == model.selectionID, projectOpen { projectFiles = result }
            } catch { if selection == model.selectionID { model.error = error.localizedDescription } }
        }
    }

    private func insertSelected() {
        let picked = model.selectedMaterials
        Task {
            guard !picked.isEmpty, await stream.activate(entry) else { return }
            for _ in 0..<18 {
                if model.streamMountedEditorCount > 0 {
                    _ = model.insertMaterials(picked, into: .prompt, selection: selection)
                    return
                }
                try? await Task.sleep(for: .milliseconds(12))
            }
            model.error = "Prompt 编辑区尚未就绪，未插入链接。"
        }
    }
}
