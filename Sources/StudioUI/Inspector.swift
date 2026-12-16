import SwiftUI
import StudioCore

struct Inspector: View {
    let content: Composition
    let editable: Bool
    @Environment(StudioSession.self) private var model
    @State private var removal: Removal?

    private enum Removal {
        case note(UUID), decision(UUID)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                materials
                Divider()
                notes
                Divider()
                decisions
            }.padding(16)
        }
        .frame(width: 272).background(Color.rail)
        .confirmationDialog("仅从工作稿移除这条记录？历史版本不受影响。",
                            isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
                            titleVisibility: .visible, presenting: removal) { item in
            Button("从工作稿移除", role: .destructive) {
                model.edit { content in
                    switch item {
                    case .note(let id): content.notes.removeAll { $0.id == id }
                    case .decision(let id): content.decisions.removeAll { $0.id == id }
                    }
                }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private var materials: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Heading(label: "引用材料", count: content.materialVersionIDs.count)
                Spacer()
                if editable {
                    Menu {
                        Button("从材料库选取") { model.show(.library) }
                        Button("新增文本材料") { model.dialog = .text(nil) }
                        Button("导入文件…") { model.chooseFiles() }
                    } label: { Image(systemName: "plus") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("添加材料")
                }
            }
            if content.materialVersionIDs.isEmpty {
                if editable {
                    Button { model.show(.library) } label: {
                        Label("从材料库选取", systemImage: "tray.full")
                            .frame(maxWidth: .infinity).padding(.vertical, 12)
                            .background(Color.mist, in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.borderless)
                } else { hint("未引用材料") }
            }
            ForEach(content.materialVersionIDs, id: \.self) { id in
                if let item = model.catalog[id] {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 6) {
                            Image(systemName: item.kind.symbol).foregroundStyle(Color.brand)
                            Button(item.title) { model.show(.library, material: item.id) }
                                .buttonStyle(.plain).lineLimit(2).help("查看此版原件")
                            Spacer()
                            if editable {
                                IconButton("仅解除此工作稿的引用", "xmark") {
                                    model.edit { $0.materialVersionIDs.removeAll { $0 == id } }
                                }
                            }
                        }
                        HStack(spacing: 7) {
                            Chip("v\(item.number)")
                            if editable, let newest = model.latest.first(where: { $0.materialID == item.materialID }),
                               newest.id != item.id {
                                Button("改用 v\(newest.number)") { model.attempt { try model.attach(newest) } }
                                    .buttonStyle(.borderless).font(.caption)
                            }
                            Spacer()
                            Text(String(item.sha256.prefix(8))).font(.caption.monospaced()).foregroundStyle(.tertiary)
                        }
                    }.card(padding: 10)
                } else { Text("材料版本不可用").foregroundStyle(.red) }
            }
            if editable { hint("新材料不会自动替换已引用的版本。") }
        }
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Heading(label: "讨论摘录", count: content.notes.filter(\.selected).count)
                Spacer()
                if editable { IconButton("新增摘录", "plus") { model.dialog = .note(.init()) } }
            }
            if content.notes.isEmpty { hint(editable ? "保留对话片段，勾选后加入上下文。" : "无讨论摘录") }
            ForEach(content.notes) { note in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        if editable {
                            Toggle("引用", isOn: Binding(get: { note.selected }, set: { value in
                                model.edit { content in
                                    if let i = content.notes.firstIndex(where: { $0.id == note.id }) { content.notes[i].selected = value }
                                }
                            })).labelsHidden().toggleStyle(.checkbox).help("选入上下文")
                        } else { Chip(note.selected ? "已引用" : "未选", color: note.selected ? .brand : .secondary) }
                        Text(note.title).fontWeight(.semibold).lineLimit(2)
                        Spacer()
                        if editable {
                            IconButton("编辑摘录", "pencil") { model.dialog = .note(note) }
                            IconButton("移除摘录", "xmark") { removal = .note(note.id) }
                        }
                    }
                    if let origin = note.receiptOrigin {
                        Button {
                            model.attempt { try model.showHandoffs(runID: origin.runID, resultID: origin.receiptID) }
                        } label: {
                            Label("来源：V\(origin.revisionNumber) · \(origin.source)", systemImage: "link")
                                .font(.caption).lineLimit(1)
                        }.buttonStyle(.borderless).help("查看原始结果；摘录可能已由你编辑")
                    }
                    Text(verbatim: note.body).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }.card(padding: 10)
            }
        }
    }

    private var decisions: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Heading(label: "决策", count: content.decisions.count)
                Spacer()
                if editable { IconButton("新增决策", "plus") { model.dialog = .decision(.init()) } }
            }
            if content.decisions.isEmpty { hint(editable ? "记录采纳、否决或待定的原因。" : "无决策") }
            ForEach(content.decisions) { entry in
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 5) {
                        Chip(entry.status.label, color: entry.status.color)
                        Spacer()
                        if editable {
                            IconButton("编辑决策", "pencil") { model.dialog = .decision(entry) }
                            IconButton("移除决策", "xmark") { removal = .decision(entry.id) }
                        }
                    }
                    Text(verbatim: entry.text).fontWeight(.medium).textSelection(.enabled)
                    if !entry.reason.isEmpty {
                        Text(verbatim: entry.reason).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }.card(padding: 10)
            }
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
