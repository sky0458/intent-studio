import AppKit
import StudioCore
import SwiftUI

public struct VaultWindow: View {
    @Bindable private var model: VaultSession
    @Environment(\.scenePhase) private var phase
    @State private var discard: VaultDocument?

    public init(session: VaultSession) { model = session }

    public var body: some View {
        HStack(spacing: 0) {
            VaultOutline().frame(width: 248).background(Color.rail).disabled(model.progress != nil)
            Divider()
            VaultWorkArea()
        }
        .environment(model)
        .background(Color.canvas)
        .tint(.brand)
        .frame(minWidth: 820, minHeight: 555)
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
}

private struct VaultOutline: View {
    @Environment(VaultSession.self) private var model
    @State private var collapsed = Set<String>()
    @State private var filter = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                Image(systemName: "square.stack.3d.up.fill").foregroundStyle(.white)
                    .frame(width: 31, height: 31).background(Color.brand, in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Intent Studio").font(.system(size: 15, weight: .bold, design: .rounded))
                    Text(model.store?.root.lastPathComponent ?? "未打开资源库")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .help(model.store?.root.path ?? "选择资源库目录")
                }
                Spacer(minLength: 3)
                Menu {
                    Button("选择资源库…") { model.chooseLibrary() }
                    if let root = model.store?.root { Button("在 Finder 显示资源库") { model.reveal(root) } }
                    Button("刷新文件树") { model.perform { try model.refresh() } }.keyboardShortcut("r")
                } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("资源库操作")
            }.padding(.bottom, 3)
            if model.store != nil {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("查找项目和需求", text: $filter).textFieldStyle(.plain)
                }.card(padding: 7)
                HStack {
                    Text("项目文件夹").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    IconButton("新建项目", "folder.badge.plus") {
                        filter = ""
                        model.beginCreation(in: nil)
                    }
                    IconButton("新建需求", "plus") { begin(model.projectID ?? model.tree.first?.id) }
                        .keyboardShortcut("n")
                }.padding(.top, 4)
                rows
            } else {
                Button("选择资源库…") { model.chooseLibrary() }.buttonStyle(.borderedProminent)
                Spacer()
            }
        }.padding(12)
        .onChange(of: model.inline?.parent) { _, parent in
            if let parent { collapsed.remove(parent) }
        }
    }

    private var rows: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if let creation = model.inline, creation.parent == nil {
                        VaultInlineRow(id: creation.id, project: true).id(creation.id)
                    }
                    ForEach(model.tree) { item in
                        let needle = filter.trimmed
                        let matchAll = needle.isEmpty || item.project.name.localizedCaseInsensitiveContains(needle)
                        let shown = matchAll ? item.demands : item.demands.filter { $0.name.localizedCaseInsensitiveContains(needle) }
                        if matchAll || !shown.isEmpty || model.inline?.parent == item.id {
                            projectRow(item, collapsed: collapsed.contains(item.id) && needle.isEmpty)
                            if !collapsed.contains(item.id) || !needle.isEmpty {
                                if let creation = model.inline, creation.parent == item.id {
                                    VaultInlineRow(id: creation.id, project: false).padding(.leading, 18).id(creation.id)
                                }
                                ForEach(shown) { demand in demandRow(demand) }
                            }
                        }
                    }
                }
            }.onChange(of: model.inline?.id) { _, id in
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
        .padding(4)
        .background(model.projectID == item.id && model.demand == nil ? Color.brand.opacity(0.12) : .clear,
                    in: RoundedRectangle(cornerRadius: 6))
        .contextMenu {
            Button("新建需求") { begin(item.id) }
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
        .buttonStyle(.plain).padding(.leading, 18)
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
                Image(systemName: project ? "folder" : "doc.text").foregroundStyle(Color.brand)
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
                IconButton("取消新建", "xmark") { model.cancelCreation() }
            }.padding(5)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.brand, lineWidth: 1))
            if let failure = model.inline?.failure {
                Text(failure).font(.caption2).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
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
            if let failure { Text(failure).foregroundStyle(.red) }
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
