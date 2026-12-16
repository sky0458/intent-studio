import SwiftUI
import StudioCore

struct EditorDialog: View {
    let dialog: Dialog
    @Environment(StudioSession.self) private var model
    @State private var name = ""
    @State private var projectID: UUID?
    @State private var projectName = "个人项目"
    @State private var content = ""
    @State private var source = ""
    @State private var chosen = true
    @State private var status: Decision.Status = .pending
    @FocusState private var field: Bool

    init(dialog: Dialog) {
        self.dialog = dialog
        switch dialog {
        case .project(let project): _name = State(initialValue: project?.name ?? "")
        case .intent(let projectID, let item):
            _projectID = State(initialValue: projectID)
            _name = State(initialValue: item?.title ?? "")
        case .text(let previous): _name = State(initialValue: previous?.title ?? "")
        case .note(let note):
            _name = State(initialValue: note.title)
            _content = State(initialValue: note.body)
            _chosen = State(initialValue: note.selected)
        case .decision(let decision):
            _name = State(initialValue: decision.text)
            _content = State(initialValue: decision.reason)
            _status = State(initialValue: decision.status)
        default: break
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title).font(.title2.weight(.semibold))
            form
            HStack {
                Spacer()
                Button("取消", role: .cancel) { model.dialog = nil }.keyboardShortcut(.cancelAction)
                Button(confirmation) { apply() }.buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction).disabled(!valid)
            }.controlSize(.large)
        }
        .onAppear { field = true }
        .padding(24).frame(width: 480)
        .textFieldStyle(.roundedBorder)
    }

    @ViewBuilder private var form: some View {
        @Bindable var session = model
        switch dialog {
        case .project:
            TextField("项目名", text: $name).focused($field)
        case .intent(_, let existing):
            TextField("需求标题", text: $name).focused($field)
            if existing == nil {
                Picker("所属项目", selection: $projectID) {
                    ForEach(model.projects) { item in Text(item.name).tag(Optional(item.id)) }
                    Text("新建项目…").tag(UUID?.none)
                }
                if projectID == nil { TextField("新项目名", text: $projectName) }
            }
        case .save:
            if let draft = model.draft {
                Text("将保存草稿、Prompt、\(draft.content.materialVersionIDs.count) 份原件引用、讨论摘录及决策。之后仍可继续编辑工作稿。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                TextField("这版为什么变更？", text: Binding(get: { model.draft?.reason ?? "" }, set: { value in model.editReason(value) }))
                    .focused($field)
                LabeledContent("署名") { TextField("署名", text: $session.author).frame(maxWidth: 190) }
            }
        case .text(let prior):
            TextField("材料名称", text: $name).disabled(prior != nil).focused($field)
            TextField("来源，例如：会议纪要（可选）", text: $source)
            bodyEditor("粘贴或输入原文")
            Text("加入材料库后，手动选择是否引用。").font(.callout).foregroundStyle(.secondary)
        case .note:
            TextField("摘录标题或来源", text: $name).focused($field)
            bodyEditor("讨论或分析原文")
            Toggle("选入上下文", isOn: $chosen)
        case .decision:
            TextField("决策内容", text: $name, axis: .vertical).lineLimit(2...5).focused($field)
            Picker("状态", selection: $status) {
                ForEach(Decision.Status.allCases, id: \.self) { value in Text(value.label).tag(value) }
            }.pickerStyle(.segmented)
            bodyEditor("原因、约束或未决事项")
        case .resume(let version):
            Text("用 V\(version.number) 的内容开始新的工作稿。若目前工作稿有改动，会先自动保存为单独版本，原版本和正式基线不会改变。")
                .fixedSize(horizontal: false, vertical: true)
        case .collaboration: EmptyView()
        case .baseline(let version):
            Text("将 V\(version.number) 标记为当前正式需求。\(model.baseline == nil ? "" : "原基线仍保留在版本历史中。")这不会改写工作稿。")
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func bodyEditor(_ label: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label).foregroundStyle(.secondary)
            TextEditor(text: $content).font(.body).lineSpacing(4).scrollContentBackground(.hidden)
                .accessibilityLabel(label).frame(minHeight: 135, idealHeight: 180).card(padding: 8)
        }
    }

    private var valid: Bool {
        switch dialog {
        case .save: !(model.draft?.reason.trimmed.isEmpty ?? true) && !model.author.trimmed.isEmpty
        case .project: !name.trimmed.isEmpty
        case .intent: !name.trimmed.isEmpty && (projectID != nil || !projectName.trimmed.isEmpty)
        case .note, .text: !name.trimmed.isEmpty && !content.trimmed.isEmpty
        case .decision: !name.trimmed.isEmpty && (status == .pending || !content.trimmed.isEmpty)
        case .resume, .baseline: true
        case .collaboration: false
        }
    }

    private var title: String {
        switch dialog {
        case .project(let existing): existing == nil ? "新建项目" : "重命名项目"
        case .intent(_, let existing): existing == nil ? "新建需求" : "重命名需求"
        case .save: "保存 V\((model.history.first?.number ?? 0) + 1)"
        case .text(let previous): previous == nil ? "添加文本材料" : "添加材料新版本"
        case .decision: "记录决策"
        case .note: "讨论摘录"
        case .resume(let version): "从 V\(version.number) 继续？"
        case .baseline: "确认正式基线"
        case .collaboration: ""
        }
    }

    private var confirmation: String {
        switch dialog {
        case .save: "保存新版本"
        case .project(let existing): existing == nil ? "创建项目" : "保存"
        case .intent(_, let existing): existing == nil ? "创建需求" : "保存"
        case .text: "存入材料库"
        case .resume: "继续编辑"
        case .baseline: "设为基线"
        default: "保存"
        }
    }

    private func apply() {
        guard valid else { return }
        model.attempt {
            switch dialog {
            case .project(let existing):
                if let existing { try model.store.renameProject(existing.id, name: name) }
                else { try model.store.createProject(name) }
                try model.reload()
            case .intent(_, let existing):
                if let existing {
                    try model.store.renameIntent(existing.id, title: name)
                    try model.reload()
                } else { try model.createIntent(name, project: projectID, newProject: projectName) }
            case .save: try model.commit()
            case .text(let previous):
                let text = content, title = name, origin = source
                model.run("保存文本原件") { try await model.importText(text, title: title, source: origin, update: previous) }
            case .note(var note):
                note.title = name
                note.body = content
                note.selected = chosen
                model.edit { draft in
                    if let index = draft.notes.firstIndex(where: { $0.id == note.id }) { draft.notes[index] = note }
                    else { draft.notes.append(note) }
                }
            case .decision(var entry):
                entry.text = name
                entry.reason = content
                entry.status = status
                model.edit { draft in
                    if let index = draft.decisions.firstIndex(where: { $0.id == entry.id }) { draft.decisions[index] = entry }
                    else { draft.decisions.append(entry) }
                }
            case .resume(let version): try model.resume(version)
            case .baseline(let version): try model.baseline(version)
            case .collaboration: break
            }
            model.dialog = nil
        }
    }
}
