import AppKit
import StudioCore
import SwiftUI

public struct VaultWindow: View {
    @Bindable private var model: VaultSession
    @Environment(\.scenePhase) private var phase
    @State private var discard: VaultDocument?
    @State private var visibility: NavigationSplitViewVisibility = .all
    @State private var searchSerial = 0
    private let theme: ThemeManager

    public init(session: VaultSession, theme: ThemeManager? = nil) {
        model = session
        self.theme = theme ?? ThemeManager(defaults: nil, controlsApplication: false)
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            VaultOutline(searchSerial: searchSerial)
                .navigationSplitViewColumnWidth(min: 200, ideal: StudioMetrics.sidebarWidth, max: 320)
                .disabled(model.progress != nil)
        } detail: {
            VaultWorkArea()
                .navigationTitle(model.demand?.name ?? model.project?.name ?? "Intent Studio")
                .navigationSubtitle(model.demand?.project ?? "")
                .toolbar { workspaceToolbar }
        }
        .navigationSplitViewStyle(.balanced)
        .environment(model)
        .background(StudioPalette.window)
        .modifier(StudioThemeScope(manager: theme))
        .frame(minWidth: 795, minHeight: 540)
        .sheet(isPresented: $model.attachmentSettings) {
            if let project = model.project { ProjectAttachmentSettings(project: project).environment(model) }
        }
        .alert("操作未完成", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("好的", role: .cancel) { model.error = nil }
            if let affected = model.failureBuffer {
                Button("复制未保存的\(affected.title)") { model.copyBuffer(affected); model.error = nil }
                Button("重新载入…") { model.error = nil; discard = affected }
            }
        } message: { Text(model.error ?? "") }
        .confirmationDialog("导入跨项目原件？",
                            isPresented: Binding(get: { model.pendingMaterialTransfer != nil },
                                                 set: { if !$0 { model.pendingMaterialTransfer = nil } }),
                            titleVisibility: .visible, presenting: model.pendingMaterialTransfer) { request in
            Button("复制原件并插入链接", role: nil) { model.confirmMaterialTransfer(request) }
            Button("取消", role: .cancel) { model.pendingMaterialTransfer = nil }
        } message: { request in
            Text(request.explanation)
        }
        .confirmationDialog("放弃内存中的未保存编辑？",
                            isPresented: Binding(get: { discard != nil }, set: { if !$0 { discard = nil } }),
                            titleVisibility: .visible, presenting: discard) { item in
            Button("从磁盘重新载入\(item.title)", role: .destructive) {
                model.perform { try model.installExternalReplacement(item) }
            }
        } message: { item in
            Text("仅丢弃 \(item.title) 的未保存编辑，另一个编辑器不受影响。若需要保留，请先复制。")
        }
        .onChange(of: phase) { _, phase in
            if phase != .active { model.perform { try model.flush() } }
        }
    }

    @ToolbarContentBuilder private var workspaceToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                visibility = .all
                searchSerial &+= 1
            } label: {
                Label("查找项目或需求", systemImage: "magnifyingglass")
            }.help("在项目与需求中查找").keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(model.store == nil || model.progress != nil)
            if model.demand != nil {
                Button { model.toggleMaterialsFromToolbar() } label: {
                    Label("原始材料", systemImage: "paperclip")
                }.help("展开或收起原始材料")
                Menu {
                    Picker("编辑区布局", selection: Binding(get: { model.layout.direction }, set: { direction in model.direction(direction) })) {
                        ForEach(EditorDirection.allCases) { direction in
                            Label(direction.label, systemImage: direction.symbol).tag(direction)
                        }
                    }
                } label: {
                    Label("分栏布局", systemImage: model.layout.direction.symbol)
                }.help("在上下和左右编辑区布局之间切换").accessibilityIdentifier("editor-split-direction")
                Button { model.perform { try model.saveVersion() } } label: {
                    Label("保存 Prompt 版本", systemImage: "clock.badge.plus")
                }.help("只保存 Prompt 工作稿为独立版本")
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(model.buffer(.prompt).text.trimmed.isEmpty || model.progress != nil)
            }
            Menu {
                StudioAppearanceCommand(manager: theme)
                Divider()
                SettingsLink { Label("设置…", systemImage: "gear") }
                Button("设置项目附件目录…", systemImage: "folder.badge.gearshape") { model.attachmentSettings = true }
                    .disabled(model.project == nil || model.progress != nil)
                Button("选择资源库…", systemImage: "folder") { model.chooseLibrary() }
                    .disabled(model.progress != nil)
                Button("刷新文件树", systemImage: "arrow.clockwise") { model.perform { try model.refresh() } }
                    .disabled(model.store == nil || model.progress != nil)
            } label: {
                Label("更多", systemImage: "ellipsis.circle")
            }.help("外观与资源库选项")
        }
    }
}

private struct VaultOutline: View {
    @Environment(VaultSession.self) private var model
    let searchSerial: Int
    @State private var collapsed = Set<String>()
    @State private var filter = ""

    var body: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.tight) {
            HStack(spacing: StudioMetrics.tight) {
                Label(model.store?.root.lastPathComponent ?? "资源库",
                      systemImage: "folder").font(.callout.weight(.semibold))
                    .lineLimit(1).accessibilityAddTraits(.isHeader)
                    .help(model.store?.root.path ?? "未打开资源库")
                Spacer(minLength: StudioMetrics.fine)
                Menu {
                    Button("选择资源库…") { model.chooseLibrary() }
                    if let root = model.store?.root { Button("在 Finder 显示资源库") { model.reveal(root) } }
                    Button("刷新文件树") { model.perform { try model.refresh() } }.keyboardShortcut("r")
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("资源库操作").accessibilityLabel("资源库操作")
            }
            if model.store != nil {
                StudioSearchField(prompt: "查找项目和需求", text: $filter, focusSerial: searchSerial)
                HStack(spacing: StudioMetrics.fine) {
                    Text("项目").font(.caption.weight(.semibold)).foregroundStyle(StudioPalette.secondary)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    IconButton("新建项目", "folder.badge.plus") {
                        filter = ""
                        model.beginCreation(in: nil)
                    }
                    IconButton("新建需求", "plus") { begin(model.projectID ?? model.tree.first?.id) }
                        .keyboardShortcut("n")
                }
                rows
            } else {
                StudioEmptyNotice(title: "未选择资源库", symbol: "folder.badge.questionmark",
                                  detail: "选择一个本地目录后，这里会显示项目和需求。")
                Button("选择资源库…") { model.chooseLibrary() }.buttonStyle(.borderedProminent)
                Spacer()
            }
        }.padding(StudioMetrics.regular)
        .onChange(of: model.inline?.parent) { _, parent in
            if let parent { collapsed.remove(parent) }
        }
    }

    private var rows: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if let creation = model.inline, creation.parent == nil, creation.intent == .create {
                        VaultInlineRow(id: creation.id, project: true).id(creation.id)
                    }
                    ForEach(model.tree) { item in
                        let needle = filter.trimmed
                        let matchAll = needle.isEmpty || item.project.name.localizedCaseInsensitiveContains(needle)
                        let shown = matchAll ? item.demands : item.demands.filter { $0.name.localizedCaseInsensitiveContains(needle) }
                        if matchAll || !shown.isEmpty || model.inline?.parent == item.id {
                            if let line = model.inline, line.intent == .renameProject(item.project) {
                                VaultInlineRow(id: line.id, project: true).id(line.id)
                            } else {
                                projectRow(item, collapsed: collapsed.contains(item.id) && needle.isEmpty)
                            }
                            if !collapsed.contains(item.id) || !needle.isEmpty {
                                if let creation = model.inline, creation.parent == item.id, creation.intent == .create {
                                    VaultInlineRow(id: creation.id, project: false).padding(.leading, StudioMetrics.wide).id(creation.id)
                                }
                                ForEach(shown) { demand in
                                    if let line = model.inline, line.intent == .renameDemand(demand) {
                                        VaultInlineRow(id: line.id, project: false).padding(.leading, StudioMetrics.wide).id(line.id)
                                    } else { demandRow(demand) }
                                }
                            }
                        }
                    }
                }
            }.workspaceScrollEdge()
                .onMoveCommand(perform: navigate)
                .onChange(of: model.inline?.id) { _, id in
                if let id { scroll.scrollTo(id) }
            }
        }
    }

    private func projectRow(_ item: VaultProjectTree, collapsed closed: Bool) -> some View {
        HStack(spacing: 4) {
            Button {
                if closed { collapsed.remove(item.id) } else { collapsed.insert(item.id) }
            } label: {
                Image(systemName: closed ? "chevron.right" : "chevron.down").font(.caption2)
                    .frame(width: 17, height: 20).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(closed ? "展开项目" : "折叠项目")
            Button {
                model.perform { try model.selectProject(item.id) }
                collapsed.remove(item.id)
            } label: {
                Label(item.project.name, systemImage: "folder").font(.callout.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()).lineLimit(1)
            }.buttonStyle(.plain)
            IconButton("在 \(item.project.name) 下新建需求", "plus") { begin(item.id) }
        }
        .railItem(model.projectID == item.id && model.demand == nil)
        .contextMenu {
            Button("新建需求") { begin(item.id) }
            Button("重命名项目…") { filter = ""; model.beginRename(item.project) }
                .disabled(model.progress != nil)
            Button("附件目录设置…") {
                model.perform {
                    try model.selectProject(item.id)
                    model.attachmentSettings = true
                }
            }
            Button("在 Finder 显示项目") {
                model.perform { model.reveal(try model.store?.folderURL(for: item.project)) }
            }
        }
    }

    private func demandRow(_ item: VaultDemand) -> some View {
        Button {
            model.perform { try model.select(item) }
        } label: {
            Label(item.name, systemImage: "doc.text").lineLimit(1)
                .railItem(model.demand == item)
        }
        .buttonStyle(.plain).padding(.leading, StudioMetrics.wide)
        .contextMenu {
            Button("重命名需求…") { filter = ""; collapsed.remove(item.project); model.beginRename(item) }
                .disabled(model.progress != nil)
            Button("在 Finder 显示需求") {
                model.perform { model.reveal(try model.store?.demandURL(item, file: .requirement).deletingLastPathComponent()) }
            }
        }
    }

    private func navigate(_ direction: MoveCommandDirection) {
        guard model.progress == nil, model.inline == nil else { return }
        let needle = filter.trimmed
        if direction == .left, let project = model.projectID { collapsed.insert(project); return }
        if direction == .right, let project = model.projectID { collapsed.remove(project); return }
        guard direction == .up || direction == .down else { return }
        let visible = model.tree.flatMap { item -> [VaultDemand] in
            let matchAll = needle.isEmpty || item.project.name.localizedCaseInsensitiveContains(needle)
            if !needle.isEmpty { return matchAll ? item.demands : item.demands.filter { $0.name.localizedCaseInsensitiveContains(needle) } }
            return collapsed.contains(item.id) ? [] : item.demands
        }
        guard !visible.isEmpty else { return }
        let current = model.demand.flatMap { visible.firstIndex(of: $0) }
        let next = current.map { min(visible.count - 1, max(0, $0 + (direction == .down ? 1 : -1))) }
            ?? (direction == .down ? 0 : visible.count - 1)
        model.perform { try model.select(visible[next]) }
    }

    private func begin(_ parent: String?) {
        filter = ""
        if let parent { collapsed.remove(parent) }
        model.beginCreation(in: parent)
    }
}

private struct VaultInlineRow: View {
    let id: UUID
    let project: Bool
    @Environment(VaultSession.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Image(systemName: project ? "folder" : "doc.text").foregroundStyle(StudioPalette.accent)
                VaultInlineName(
                    value: model.inline?.name ?? "",
                    placeholder: project ? "项目名" : "需求名",
                    edited: { value in
                        guard model.inline?.id == id else { return }
                        model.inline?.name = value
                        model.inline?.failure = nil
                    },
                    submit: { model.finishCreation() }, cancel: { model.cancelCreation() }
                ).frame(height: 20)
                IconButton("取消名称编辑", "xmark") { model.cancelCreation() }
            }.padding(5)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(StudioPalette.accent, lineWidth: 1))
            if let failure = model.inline?.failure {
                Text(failure).font(.caption2).foregroundStyle(StudioPalette.error).fixedSize(horizontal: false, vertical: true)
            }
        }.onExitCommand { model.cancelCreation() }
    }
}

struct ProjectAttachmentSettings: View {
    let project: VaultProject
    @Environment(VaultSession.self) private var model
    @State private var relative: String
    @State private var failure: String?

    init(project: VaultProject) {
        self.project = project
        _relative = State(initialValue: project.attachmentDirectory)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("附件目录").font(.title2.bold())
            Text("相对于项目「\(project.name)」。例如「资料/附件」。新粘贴按类型创建子目录，未知类型放 others；旧附件位置及链接不变。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("项目内相对路径", text: $relative).textFieldStyle(.roundedBorder)
            if let failure { Text(failure).foregroundStyle(StudioPalette.error) }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { model.attachmentSettings = false }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do {
                        try model.setAttachmentDirectory(relative.trimmed, project: project.name)
                        model.attachmentSettings = false
                    } catch { failure = error.localizedDescription }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 460)
    }
}
