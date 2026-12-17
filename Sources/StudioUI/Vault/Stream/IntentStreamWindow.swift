import AppKit
import StudioCore
import SwiftUI
import UniformTypeIdentifiers

public struct IntentStreamWindow: View {
    @State private var workspace: StreamWorkspace
    @State private var materials = WorkspaceMaterialPanel()
    @State private var projectEdit: WorkspaceProjectEdit?
    @State private var showArchived = false
    @State private var navResize: Double?
    @State private var projectFinder = false
    @State private var projectQuery = ""
    @FocusState private var projectSearchFocused: Bool
    @Environment(\.scenePhase) private var phase
    private let theme: ThemeManager

    public init(session: VaultSession, theme: ThemeManager? = nil) {
        self.init(workspace: StreamWorkspace(session: session), theme: theme)
    }

    public init(workspace: StreamWorkspace, theme: ThemeManager? = nil) {
        _workspace = State(initialValue: workspace)
        self.theme = theme ?? ThemeManager(defaults: nil, controlsApplication: false)
    }

    public var body: some View {
        surface
            .modifier(StreamWindowDialogs(workspace: workspace))
            .onDisappear { materials.dismiss(); workspace.persist() }
    }

    private var surface: some View {
        let model = workspace.documents
        return VStack(spacing: 0) {
            if model.store != nil {
                content
                Divider()
                status
            } else {
                VStack(spacing: StudioMetrics.regular) {
                    StudioEmptyNotice(title: "选择一个本地资源库", symbol: "folder",
                                      detail: "项目同时打开，正文、Prompt 和原始资料都留在你选择的文件夹。")
                    Button("选择资源库…") { chooseLibrary() }.buttonStyle(.borderedProminent)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Intent Studio")
        .navigationSubtitle(model.store?.root.lastPathComponent ?? "")
        .toolbar { controls }
        .environment(model)
        .modifier(StudioThemeScope(manager: theme))
        .background(StudioPalette.window)
        .frame(minWidth: 590, minHeight: 470)
        .task(id: model.store.map(ObjectIdentifier.init)) { await workspace.refresh() }
        .task(id: model.streamRevision) { if let demand = model.demand { await workspace.touch(demand) } }
        .onChange(of: model.streamMaterialRevision) { _, _ in workspace.materialRevision &+= 1 }
        .onChange(of: phase) { _, phase in
            if phase != .active, model.progress == nil { try? workspace.saveBeforeClosing() }
        }
        .onChange(of: model.focused) { _, focused in
            workspace.panes.first(where: { $0.id == workspace.editingPane })?.followEditorFocus(focused)
        }
        .onChange(of: model.editorRevealSerial) { _, _ in
            guard let pane = workspace.panes.first(where: { $0.id == workspace.editingPane }), model.demand != nil,
                  model.requestedHistoryVersion != nil || model.demand != pane.selection?.demand else { return }
            model.requestedHistoryVersion = nil
            Task { await pane.trackReference() }
        }
        .onChange(of: model.materialReveal) { _, reveal in
            if let reveal, let asset = model.assets.first(where: { $0.id == reveal.assetID }) {
                workspace.materialLocate = asset
                materials.present(workspace: workspace, theme: theme)
            }
        }
    }

    @ToolbarContentBuilder private var controls: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            IconButton(workspace.showNavigation ? "隐藏项目导航" : "显示项目导航", "sidebar.left") { toggleNavigation() }
                .keyboardShortcut("0", modifiers: [.command, .option])
        }
        ToolbarItemGroup(placement: .primaryAction) {
            IconButton("在当前项目快速记录", "square.and.pencil") {
                if workspace.index.projects.isEmpty { beginProject() }
                else if let pane = workspace.focused { workspace.beginQuick(pane) }
            }.keyboardShortcut("n", modifiers: [.command]).disabled(workspace.documents.store == nil)
            IconButton("独立资料库", "paperclip") { materials.toggle(workspace: workspace, theme: theme) }
                .keyboardShortcut("l", modifiers: [.command, .shift]).disabled(workspace.documents.store == nil)
            IconButton("搜索当前分屏", "magnifyingglass") { workspace.searchSerial &+= 1 }
                .keyboardShortcut("f", modifiers: [.command, .shift]).disabled(workspace.focused == nil)
            Menu {
                StudioAppearanceCommand(manager: theme)
                Divider()
                Button("下一个分屏", systemImage: "arrow.right") { workspace.selectAdjacent(by: 1) }
                    .keyboardShortcut("]", modifiers: [.command, .option])
                Button("上一个分屏", systemImage: "arrow.left") { workspace.selectAdjacent(by: -1) }
                    .keyboardShortcut("[", modifiers: [.command, .option])
                Button("均分分屏", systemImage: "rectangle.split.2x1") { workspace.spreadEvenly() }.disabled(workspace.panes.count < 2)
                Button("快速切换项目…", systemImage: "folder") {
                    workspace.showNavigation = true
                    projectFinder = true
                    projectSearchFocused = true
                    workspace.changed()
                }.keyboardShortcut("p", modifiers: [.command, .shift])
                Button("显示或隐藏项目导航", systemImage: "sidebar.left", action: toggleNavigation)
                Divider()
                Button("刷新项目时间轴", systemImage: "arrow.clockwise") { Task { await workspace.refresh() } }
                    .disabled(workspace.documents.store == nil || workspace.loading)
                if workspace.documents.project != nil {
                    Button("设置当前项目附件目录…", systemImage: "folder.badge.gearshape") { workspace.documents.attachmentSettings = true }
                        .disabled(workspace.documents.progress != nil)
                }
                Button("选择资源库…", systemImage: "folder", action: chooseLibrary)
                if let root = workspace.documents.store?.root {
                    Button("在 Finder 显示资源库", systemImage: "arrow.up.right.square") { workspace.documents.reveal(root) }
                }
                SettingsLink { Label("设置…", systemImage: "gear") }
            } label: { Label("工作空间", systemImage: "ellipsis.circle") }.help("工作空间、外观与资源库")
        }
    }

    private func toggleNavigation() { workspace.showNavigation.toggle(); workspace.changed() }

    private func beginProject() {
        workspace.showNavigation = true
        projectEdit = .init(original: nil, title: "")
        workspace.changed()
    }

    private func chooseLibrary() {
        do {
            try workspace.saveBeforeClosing()
            workspace.documents.chooseLibrary()
        } catch { workspace.documents.error = error.localizedDescription }
    }

    private var content: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                if workspace.showNavigation {
                    navigator.frame(width: workspace.navigationWidth)
                    StreamResizeHandle(vertical: true, changed: { delta in
                        if navResize == nil { navResize = workspace.navigationWidth }
                        workspace.navigationWidth = min(360, max(145, (navResize ?? workspace.navigationWidth) + delta))
                    }, completed: {
                        navResize = nil; workspace.changed()
                    }, reset: {
                        workspace.navigationWidth = 220; workspace.changed()
                    }).accessibilityLabel("调整项目导航宽度")
                }
                let available = max(250, geometry.size.width - (workspace.showNavigation ? workspace.navigationWidth + 6 : 0) - Double(max(0, workspace.panes.count - 1)) * 6)
                if workspace.panes.isEmpty || workspace.index.projects.isEmpty {
                    VStack(spacing: StudioMetrics.regular) {
                        if workspace.loading { ProgressView("读取项目…") }
                        else {
                            StudioEmptyNotice(title: "新建一个项目", symbol: "folder.badge.plus",
                                              detail: "项目是资料库中的独立文件夹。需求可以无标题，写下内容才保存。")
                            Button("新建项目…", action: beginProject).buttonStyle(.borderedProminent)
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    lanes(available: available, height: geometry.size.height)
                }
            }
            .onAppear { workspace.width = geometry.size.width }
            .onChange(of: geometry.size.width) { _, width in workspace.width = width }
        }
    }

    private func lanes(available: Double, height: Double) -> some View {
        let sizes = workspace.fitWidths(available)
        return ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(Array(workspace.panes.enumerated()), id: \.element.id) { index, pane in
                    StreamTimelinePane(pane: pane, workspace: workspace, openMaterials: {
                        if let entry = pane.selection {
                            Task {
                                if workspace.documents.demand != entry.demand, !(await pane.activate(entry, mount: false)) { return }
                                materials.present(workspace: workspace, theme: theme, scope: .demand)
                            }
                        } else { materials.present(workspace: workspace, theme: theme, scope: .project) }
                    }).frame(width: sizes[pane.id] ?? 255, height: height)
                    if workspace.panes.indices.contains(index + 1) {
                        StreamLaneDivider(workspace: workspace, first: pane.id, second: workspace.panes[index + 1].id, sizes: sizes)
                    }
                }
            }
        }.scrollBounceBehavior(.basedOnSize)
            .accessibilityIdentifier("intent-workspace-splits")
    }

    private var navigator: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("项目", systemImage: "sidebar.left").font(.callout.weight(.semibold))
                Spacer()
                IconButton("新建项目", "folder.badge.plus", action: beginProject)
            }.padding(StudioMetrics.tight)
            if projectFinder {
                HStack(spacing: 0) {
                    TextField("查找项目", text: $projectQuery).textFieldStyle(.roundedBorder).focused($projectSearchFocused)
                        .onSubmit { if let project = filteredProjects.first {
                            Task { await workspace.openProject(project.name); projectFinder = false; projectQuery = "" }
                        } }
                    IconButton("关闭项目查找", "xmark") { projectFinder = false; projectQuery = "" }
                }.padding(.horizontal, StudioMetrics.tight).padding(.bottom, StudioMetrics.fine)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    Button { Task { await workspace.openProject(nil) } } label: {
                        Label("全部项目", systemImage: "square.stack.3d.up").frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain).padding(StudioMetrics.tight)
                        .background(workspace.focused?.project == nil ? StudioPalette.selectionWash : .clear, in: RoundedRectangle(cornerRadius: 6))
                    ForEach(filteredProjects) { project in
                        projectRow(project)
                    }
                    if !workspace.archived.isEmpty {
                        DisclosureGroup("已归档", isExpanded: $showArchived) {
                            ForEach(workspace.orderedProjects.filter { workspace.archived.contains($0.name) }) { project in projectRow(project) }
                        }.font(.caption)
                    }
                    if projectEdit?.original == nil, projectEdit != nil { projectField }
                }.padding(.horizontal, StudioMetrics.tight)
            }
            if let project = workspace.focused?.project {
                Label(project, systemImage: "folder.fill").font(.caption).lineLimit(1)
                    .padding(StudioMetrics.tight).foregroundStyle(StudioPalette.secondary)
            }
        }.background(StudioPalette.rail)
            .accessibilityIdentifier("intent-project-navigator")
    }

    private var filteredProjects: [VaultProject] {
        workspace.orderedProjects.filter {
            !workspace.archived.contains($0.name) && (projectQuery.trimmed.isEmpty || $0.name.localizedStandardContains(projectQuery.trimmed))
        }
    }

    @ViewBuilder private func projectRow(_ project: VaultProject) -> some View {
        if projectEdit?.original == project { projectField }
        else {
            Button { Task { await workspace.openProject(project.name) } } label: {
                HStack {
                    Label(project.name, systemImage: "folder").lineLimit(1)
                    Spacer(minLength: 0)
                    if workspace.panes.contains(where: { $0.project == project.name }) {
                        Image(systemName: "rectangle.split.2x1").font(.caption2).foregroundStyle(StudioPalette.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .padding(StudioMetrics.tight)
                .background(workspace.focused?.project == project.name ? StudioPalette.selectionWash : .clear, in: RoundedRectangle(cornerRadius: 6))
                .onDrag { StreamLaneDrag.provider(.project(project.name)) }
                .onDrop(of: [StreamLaneDrag.type], isTargeted: nil) { providers in
                    StreamLaneDrag.resolve(providers) { type in if case .project(let source) = type {
                        workspace.orderProject(source, before: project.name)
                    } }
                }
                .contextMenu {
                    if let focus = workspace.focused?.id {
                        Button("在左侧分屏打开", systemImage: "rectangle.lefthalf.inset.filled") { _ = workspace.split(project: project.name, beside: focus, after: false) }
                        Button("在右侧分屏打开", systemImage: "rectangle.righthalf.inset.filled") { _ = workspace.split(project: project.name, beside: focus, after: true) }
                    }
                    Button("重命名项目…") { projectEdit = .init(original: project, title: project.name) }
                    Button(workspace.archived.contains(project.name) ? "取消归档" : "归档到导航栏") {
                        if workspace.archived.remove(project.name) == nil { workspace.archived.insert(project.name) }
                        workspace.changed()
                    }
                    Button("在 Finder 显示") { workspace.documents.perform { workspace.documents.reveal(try workspace.documents.store?.folderURL(for: project)) } }
                }
                .accessibilityIdentifier("intent-open-project-" + project.name)
        }
    }

    private var projectField: some View {
        HStack(spacing: 3) {
            TextField("项目名称", text: Binding(get: { projectEdit?.title ?? "" }, set: { projectEdit?.title = $0 }))
                .textFieldStyle(.roundedBorder).onSubmit(commitProject).modifier(StreamInitialFocus())
            IconButton("取消", "xmark") { projectEdit = nil }
        }.padding(.vertical, StudioMetrics.fine)
    }

    private func commitProject() {
        guard let edit = projectEdit, !edit.title.trimmed.isEmpty, !edit.busy else { return }
        projectEdit?.busy = true
        Task {
            let completed: Bool
            if let project = edit.original { completed = await workspace.renameProject(project, to: edit.title) }
            else { completed = await workspace.createProject(edit.title) }
            guard projectEdit?.id == edit.id else { return }
            if completed { projectEdit = nil } else { projectEdit?.busy = false }
        }
    }

    private var status: some View {
        let model = workspace.documents
        return HStack(spacing: StudioMetrics.tight) {
            Label("本地文件", systemImage: "internaldrive")
            if workspace.panes.count > 1 { Text("\(workspace.panes.count) 个分屏") }
            if model.dirty { Label("尚未保存", systemImage: "pencil").foregroundStyle(StudioPalette.warning) }
            if workspace.focused?.searchLimited == true { Text("已搜索近期正文及历史；可先缩小项目范围。").foregroundStyle(StudioPalette.warning) }
            if workspace.index.unreadable > 0 { Label("\(workspace.index.unreadable) 项无法读取", systemImage: "exclamationmark.circle").foregroundStyle(StudioPalette.warning) }
            Spacer()
            if let progress = model.progress { ProgressView().controlSize(.small); Text(progress).lineLimit(1) }
            else { Text(model.notice).lineLimit(1).help(model.notice) }
        }.font(.caption).foregroundStyle(StudioPalette.secondary).frame(height: 28).padding(.horizontal, StudioMetrics.regular)
            .background(StudioPalette.rail)
    }
}

private struct WorkspaceProjectEdit {
    let id = UUID()
    let original: VaultProject?
    var title: String
    var busy = false
}

struct StreamInitialFocus: ViewModifier {
    @FocusState private var focused: Bool
    func body(content: Content) -> some View { content.focused($focused).onAppear { focused = true } }
}

@MainActor enum StreamLaneDrag {
    enum Source: Sendable { case project(String), pane(UUID) }
    static let type = UTType(exportedAs: "com.sky0458.intent-studio.workspace-lane-token")
    private static var tickets: [UUID: Source] = [:]
    private static var recent: [UUID] = []

    static func provider(_ value: Source) -> NSItemProvider {
        let id = UUID()
        tickets[id] = value
        recent.append(id)
        if recent.count > 16 { tickets[recent.removeFirst()] = nil }
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { completion in
            completion(Data(id.uuidString.utf8), nil); return nil
        }
        return provider
    }

    static func resolve(_ providers: [NSItemProvider], action: @escaping @MainActor @Sendable (Source) -> Void) -> Bool {
        guard let item = providers.first(where: { $0.hasItemConformingToTypeIdentifier(type.identifier) }) else { return false }
        item.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
            guard let data, data.count == 36, let nonce = UUID(uuidString: String(decoding: data, as: UTF8.self)) else { return }
            Task { @MainActor in
                if let value = tickets.removeValue(forKey: nonce) { action(value) }
            }
        }
        return true
    }
}

struct StreamResizeHandle: View {
    let vertical: Bool
    let changed: (Double) -> Void
    let completed: () -> Void
    let reset: () -> Void
    @State private var hovered = false

    var body: some View {
        ZStack {
            Rectangle().fill(StudioPalette.edge)
                .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
            if hovered {
                Rectangle().fill(StudioPalette.accent)
                    .frame(width: vertical ? 2 : nil, height: vertical ? nil : 2)
            }
        }.frame(width: vertical ? 6 : nil, height: vertical ? nil : 6)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { value in changed(vertical ? value.translation.width : value.translation.height) }
                .onEnded { _ in completed() })
            .onTapGesture(count: 2, perform: reset)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { reset() }
            .help("拖动调整 · 双击均分")
    }
}

private struct StreamLaneDivider: View {
    let workspace: StreamWorkspace
    let first: UUID
    let second: UUID
    let sizes: [UUID: Double]
    @State private var dragSizes: [UUID: Double]?
    var body: some View {
        StreamResizeHandle(vertical: true, changed: { delta in
            if dragSizes == nil { dragSizes = sizes }
            guard let base = dragSizes, let a = base[first], let b = base[second] else { return }
            let cut = min(max(a + delta, 255), a + b - 255)
            workspace.resize(first, second, firstWidth: cut, secondWidth: a + b - cut, base: base)
        }, completed: { dragSizes = nil; workspace.changed() }, reset: { workspace.spreadEvenly() })
            .accessibilityLabel("调整分屏宽度")
    }
}

private struct StreamWindowDialogs: ViewModifier {
    let workspace: StreamWorkspace
    @State private var discard: VaultDocument?
    private var discarding: Binding<Bool> { Binding(get: { discard != nil }, set: { if !$0 { discard = nil } }) }
    private var confirmingTransfer: Binding<Bool> {
        Binding(get: { workspace.documents.pendingMaterialTransfer != nil },
                set: { if !$0 { workspace.documents.pendingMaterialTransfer = nil } })
    }

    func body(content: Content) -> some View {
        @Bindable var model = workspace.documents
        content
        .sheet(isPresented: $model.attachmentSettings) {
            if let project = model.project { ProjectAttachmentSettings(project: project).environment(model) }
        }
        .sheet(item: $model.materialReferenceSearch) { search in MaterialReferencesSheet(search: search).environment(model) }
        .sheet(item: $model.materialPreview) { request in
            if let context = model.materialPreviewContext(request) { AttachmentPreview(request: request.request, context: context) }
        }
        .sheet(item: Binding(get: { workspace.focused?.comparing }, set: { if $0 == nil { workspace.focused?.closeComparison() } })) {
            StreamDiffSheet(comparison: $0)
        }
        .alert("操作未完成", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("好的", role: .cancel) { model.error = nil }
            if let affected = model.failureBuffer {
                Button("复制未保存的\(affected.title)") { model.copyBuffer(affected); model.error = nil }
                Button("重新载入…") { model.error = nil; discard = affected }
            }
        } message: { Text(model.error ?? "") }
        .confirmationDialog("放弃内存中的未保存编辑？",
                            isPresented: discarding,
                            titleVisibility: .visible, presenting: discard) { item in
            Button("从磁盘重新载入\(item.title)", role: .destructive) { model.perform { try model.installExternalReplacement(item) } }
        } message: { _ in Text("只重载所选工作稿，不改历史版本。") }
        .confirmationDialog("导入跨项目原件？",
                            isPresented: confirmingTransfer,
                            titleVisibility: .visible, presenting: model.pendingMaterialTransfer) { request in
            Button("确认导入并插入链接") { model.confirmMaterialTransfer(request) }
            Button("取消", role: .cancel) { model.pendingMaterialTransfer = nil }
        } message: { request in Text(request.explanation) }
    }
}
