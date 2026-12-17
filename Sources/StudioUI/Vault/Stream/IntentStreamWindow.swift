import AppKit
import StudioCore
import SwiftUI

/// The only regular app scene in V5. The V4 dual-workbench remains a
/// diagnostic fixture for engine behavior; it isn't a separate product mode.
public struct IntentStreamWindow: View {
    @State private var stream: IntentStreamModel
    @State private var searchSerial = 0
    @State private var creation: StreamCreation?
    @State private var rename: StreamRename?
    @State private var discard: VaultDocument?
    @State private var timelineScrollTarget: String?
    @Environment(\.scenePhase) private var phase
    private let theme: ThemeManager

    public init(session: VaultSession, theme: ThemeManager? = nil) {
        _stream = State(initialValue: IntentStreamModel(session))
        self.theme = theme ?? ThemeManager(defaults: nil, controlsApplication: false)
    }

    init(stream: IntentStreamModel, theme: ThemeManager? = nil) {
        _stream = State(initialValue: stream)
        self.theme = theme ?? ThemeManager(defaults: nil, controlsApplication: false)
    }

    public var body: some View {
        @Bindable var model = stream.documents
        VStack(spacing: 0) {
            if model.store != nil {
                filterBar
                Divider()
                content
                Divider()
                status
            } else {
                VStack(spacing: StudioMetrics.regular) {
                    StudioEmptyNotice(title: "选择一个本地资源库", symbol: "folder", detail: "同一条时间线，继续你的全部项目。原文件始终留在所选文件夹。")
                    Button("选择资源库…") { model.chooseLibrary() }.buttonStyle(.borderedProminent)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Intent Studio")
        .navigationSubtitle(model.store?.root.lastPathComponent ?? "")
        .toolbar { controls }
        .background(StudioPalette.window)
        .environment(model)
        .modifier(StudioThemeScope(manager: theme))
        .frame(minWidth: 590, minHeight: 480)
        .task(id: model.store.map(ObjectIdentifier.init)) { await stream.refresh(initial: true) }
        .task(id: StreamSearchIdentity(text: stream.query, project: stream.project)) { await stream.search() }
        .task(id: model.streamRevision) { if let demand = model.demand { await stream.touch(demand) } }
        .onChange(of: phase) { _, phase in
            if phase != .active { model.saveWorkingFiles() }
        }
        .onChange(of: model.editorRevealSerial) { _, _ in
            guard model.requestedHistoryVersion != nil || model.demand != stream.selection?.demand || model.focused != stream.part,
                  model.demand != nil else { return }
            model.requestedHistoryVersion = nil
            Task { await stream.trackReference() }
        }
        .sheet(isPresented: $model.attachmentSettings) {
            if let project = model.project { ProjectAttachmentSettings(project: project).environment(model) }
        }
        .sheet(item: $model.materialReferenceSearch) { search in MaterialReferencesSheet(search: search).environment(model) }
        .sheet(item: $model.materialPreview) { request in
            if let context = model.materialPreviewContext(request) { AttachmentPreview(request: request.request, context: context) }
        }
        .sheet(item: Binding(get: { stream.comparing }, set: { if $0 == nil { stream.closeComparison() } })) { value in
            StreamDiffSheet(comparison: value)
        }
        .alert("操作未完成", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("好的", role: .cancel) { model.error = nil }
            if let affected = model.failureBuffer {
                Button("复制未保存的\(affected.title)") { model.copyBuffer(affected); model.error = nil }
                Button("重新载入…") { model.error = nil; discard = affected }
            }
        } message: { Text(model.error ?? "") }
        .confirmationDialog("放弃内存中的未保存编辑？",
                            isPresented: Binding(get: { discard != nil }, set: { if !$0 { discard = nil } }),
                            titleVisibility: .visible, presenting: discard) { item in
            Button("从磁盘重新载入\(item.title)", role: .destructive) { model.perform { try model.installExternalReplacement(item) } }
        } message: { _ in Text("只重载所选工作稿，不修改独立的历史版本。") }
        .confirmationDialog("导入跨项目原件？",
                            isPresented: Binding(get: { model.pendingMaterialTransfer != nil },
                                                 set: { if !$0 { model.pendingMaterialTransfer = nil } }),
                            titleVisibility: .visible, presenting: model.pendingMaterialTransfer) { request in
            Button("复制原件并插入链接") { model.confirmMaterialTransfer(request) }
            Button("取消", role: .cancel) { model.pendingMaterialTransfer = nil }
        } message: { request in Text(request.explanation) }
    }

    @ToolbarContentBuilder private var controls: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button { beginCreation() } label: { Label("新建需求", systemImage: "plus") }
                .keyboardShortcut("n", modifiers: [.command])
                .help("无需进入项目即可新建需求").disabled(stream.documents.store == nil || stream.documents.progress != nil)
            Button { searchSerial &+= 1 } label: { Label("搜索时间轴", systemImage: "magnifyingglass") }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(stream.documents.store == nil)
            Menu {
                StudioAppearanceCommand(manager: theme)
                Divider()
                Button("刷新时间轴", systemImage: "arrow.clockwise") { Task { await stream.refresh() } }
                    .disabled(stream.documents.store == nil || stream.busy)
                if stream.documents.project != nil {
                    Button("设置当前项目附件目录…", systemImage: "folder.badge.gearshape") {
                        stream.documents.attachmentSettings = true
                    }.disabled(stream.documents.progress != nil)
                }
                Button("选择资源库…", systemImage: "folder") { stream.documents.chooseLibrary() }
                    .disabled(stream.documents.progress != nil)
                if let root = stream.documents.store?.root {
                    Button("在 Finder 显示资源库", systemImage: "arrow.up.right.square") { stream.documents.reveal(root) }
                }
                SettingsLink { Label("设置…", systemImage: "gear") }
            } label: { Label("更多", systemImage: "ellipsis.circle") }.help("外观与资源库")
        }
    }

    private var filterBar: some View {
        HStack(spacing: StudioMetrics.regular) {
            Picker("项目", selection: Binding(get: { stream.project }, set: { stream.setFilter(project: $0) })) {
                Text("全部项目").tag(String?.none)
                ForEach(stream.index.projects) { project in Text(project.name).tag(Optional(project.name)) }
            }.labelsHidden().fixedSize().accessibilityLabel("按项目筛选")
            StudioSearchField(prompt: "搜索需求、Prompt 或材料…",
                              text: Binding(get: { stream.query }, set: { stream.query = $0 }), focusSerial: searchSerial)
            if stream.searching { ProgressView().controlSize(.small).accessibilityLabel("搜索中") }
        }.padding(.horizontal, StudioMetrics.modal).padding(.vertical, StudioMetrics.tight)
            .background(StudioPalette.rail)
    }

    private var content: some View {
        ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: StudioMetrics.regular) {
                        if creation != nil { creationRow }
                        if stream.hasNewer {
                            HStack {
                                Button("回到最新", systemImage: "arrow.up.to.line") { stream.showLatest() }
                                Button("载入较新的 5 个") { stream.loadNewer(maintaining: timelineScrollTarget) }
                            }.controlSize(.small)
                        }
                        if stream.entries.isEmpty {
                            if stream.busy || stream.searching {
                                ProgressView("载入需求…").frame(maxWidth: .infinity).padding(.top, 75)
                            } else {
                                VStack(spacing: StudioMetrics.tight) {
                                    StudioEmptyNotice(title: stream.query.trimmed.isEmpty ? "时间轴还没有需求" : "没有匹配的需求",
                                                      symbol: stream.query.trimmed.isEmpty ? "clock" : "magnifyingglass")
                                    if stream.query.trimmed.isEmpty {
                                        Button("新建需求", action: beginCreation).buttonStyle(.borderedProminent)
                                    }
                                }.frame(maxWidth: .infinity).padding(.top, 54)
                            }
                        }
                        ForEach(stream.rows) { row in
                            switch row {
                            case .day(let date):
                                HStack(spacing: StudioMetrics.tight) {
                                    Text(date, format: .dateTime.year().month().day().weekday()).font(.callout.weight(.semibold))
                                        .accessibilityAddTraits(.isHeader)
                                    Rectangle().frame(height: 1).foregroundStyle(StudioPalette.edge).accessibilityHidden(true)
                                }.padding(.top, 5)
                            case .demand(let entry):
                                StreamDemandCard(entry: entry, stream: stream, rename: {
                                    rename = .init(entry: entry, title: entry.demand.name)
                                })
                                if rename?.entry.id == entry.id { renameRow }
                            }
                        }
                        if stream.next != nil {
                            Button("载入更早的 5 个", systemImage: "arrow.down") { stream.loadMore(maintaining: timelineScrollTarget) }
                                .controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, StudioMetrics.tight)
                        }
                    }
                    .padding(StudioMetrics.modal)
                    .frame(maxWidth: 1000)
                    .background(StreamViewportProbe {
                        if stream.next != nil { stream.loadMore(maintaining: timelineScrollTarget) }
                    })
                    .scrollTargetLayout()
                    .frame(maxWidth: .infinity)
                }
                .coordinateSpace(name: "intent-stream")
                .scrollPosition(id: $timelineScrollTarget)
                .workspaceScrollEdge()
                .onChange(of: stream.anchorSerial) { _, _ in
                    if let id = stream.anchor { proxy.scrollTo(id, anchor: .center) }
                }
                .onChange(of: creation?.id) { _, id in if let id { proxy.scrollTo(id, anchor: .top) } }
        }
    }

    private var creationRow: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.tight) {
            StudioPaneHeader(title: "新建需求", symbol: "plus.circle") {
                Button("取消") { creation = nil }.keyboardShortcut(.cancelAction)
            }
            if let draft = creation {
                TextField("需求标题", text: Binding(get: { creation?.title ?? "" }, set: { creation?.title = $0 }))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(commitCreation)
                    .modifier(StreamInitialFocus())
                Picker("项目", selection: Binding(get: { creation?.project }, set: { creation?.project = $0 })) {
                    Text("新建项目").tag(String?.none)
                    ForEach(stream.index.projects) { Text($0.name).tag(Optional($0.name)) }
                }
                if draft.project == nil {
                    TextField("新项目名称", text: Binding(get: { creation?.newProject ?? "" }, set: { creation?.newProject = $0 }))
                        .textFieldStyle(.roundedBorder).onSubmit(commitCreation)
                }
                Button("创建并开始编辑", action: commitCreation)
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.submitting || draft.title.trimmed.isEmpty || (draft.project == nil && draft.newProject.trimmed.isEmpty))
            }
        }.padding(StudioMetrics.regular).background(StudioPalette.canvas, in: RoundedRectangle(cornerRadius: StudioMetrics.cardRadius))
        .id(creation?.id)
    }

    private var renameRow: some View {
        HStack {
            TextField("需求标题", text: Binding(get: { rename?.title ?? "" }, set: { rename?.title = $0 }))
                .textFieldStyle(.roundedBorder).onSubmit(commitRename).modifier(StreamInitialFocus())
            Button("保存标题", action: commitRename)
            Button("取消") { rename = nil }.keyboardShortcut(.cancelAction)
        }
    }

    private func beginCreation() {
        guard stream.documents.store != nil else { return }
        creation = StreamCreation(project: stream.project ?? stream.selection?.demand.project ?? stream.index.projects.first?.name)
    }

    private func commitCreation() {
        guard let draft = creation, !draft.submitting, !draft.title.trimmed.isEmpty,
              draft.project != nil || !draft.newProject.trimmed.isEmpty else { return }
        creation?.submitting = true
        Task {
            let accepted = await stream.create(title: draft.title, project: draft.project ?? draft.newProject, newProject: draft.project == nil)
            guard creation?.id == draft.id else { return }
            if accepted { creation = nil } else { creation?.submitting = false }
        }
    }

    private func commitRename() {
        guard let edit = rename, !edit.title.trimmed.isEmpty else { return }
        Task { if await stream.rename(edit.entry, to: edit.title) { rename = nil } }
    }

    private var status: some View {
        let model = stream.documents
        return HStack(spacing: StudioMetrics.tight) {
            Label("本地文件", systemImage: "internaldrive")
            if model.dirty { Label("尚未保存", systemImage: "pencil").foregroundStyle(StudioPalette.warning) }
            if stream.searchLimited { Text("全文搜索达到预算，可先筛选项目。").foregroundStyle(StudioPalette.warning) }
            if stream.index.unreadable > 0 { Label("\(stream.index.unreadable) 项无法读取", systemImage: "exclamationmark.circle").foregroundStyle(StudioPalette.warning) }
            Spacer()
            if let progress = model.progress { ProgressView().controlSize(.small); Text(progress).lineLimit(1) }
            else { Text(model.notice).lineLimit(1).help(model.notice) }
        }.font(.caption).foregroundStyle(StudioPalette.secondary).frame(height: 29).padding(.horizontal, StudioMetrics.modal)
        .background(StudioPalette.rail)
    }
}

private struct StreamSearchIdentity: Equatable {
    let text: String
    let project: String?
}

private struct StreamCreation {
    let id = UUID()
    var title = ""
    var project: String?
    var newProject = ""
    var submitting = false
}

private struct StreamRename {
    let entry: VaultStreamEntry
    var title: String
}

private struct StreamInitialFocus: ViewModifier {
    @FocusState private var focused: Bool
    func body(content: Content) -> some View { content.focused($focused).onAppear { focused = true } }
}
