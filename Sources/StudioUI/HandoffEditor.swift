import SwiftUI
import StudioCore

struct HandoffEditor: View {
    let revision: Revision
    @Environment(StudioSession.self) private var model
    @State private var plan: HandoffPlan
    @State private var preview: HandoffPreview?
    @State private var previewedPlan: HandoffPlan?
    @State private var compiling = false
    @State private var failure: String?

    init(revision: Revision) {
        self.revision = revision
        _plan = State(initialValue: HandoffPlan(revision: revision))
    }

    private var exact: HandoffPreview? { previewedPlan == plan ? preview : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("编译交接").font(.title2.bold())
                Chip("V\(revision.number) · 只读")
                Spacer()
                Label("仅在本机准备，不发送", systemImage: "internaldrive").foregroundStyle(.secondary)
            }
            Text(revision.title).font(.headline).lineLimit(1)
            HStack(spacing: 12) {
                selection
                    .frame(width: 302)
                Divider()
                rendered
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }.frame(height: 430)
            if let failure { Text(failure).font(.callout).foregroundStyle(.red) }
            HStack {
                Text("只保存你看到的文本和附件清单。附件可另存到交接包。")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("取消", role: .cancel) { model.dialog = nil }.keyboardShortcut(.cancelAction)
                Button("生成预览") { generate() }.disabled(compiling)
                Button("保存准备记录") {
                    guard let exact else { return }
                    do {
                        try model.archive(exact)
                        model.dialog = nil
                    } catch { failure = error.localizedDescription }
                }
                .buttonStyle(.borderedProminent).disabled(exact == nil || compiling)
            }
        }.padding(22).frame(width: 880)
    }

    private var selection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                Picker("用途", selection: $plan.purpose) {
                    ForEach(HandoffPurpose.allCases) { item in Text(item.label).tag(item) }
                }
                TextField("追加要求（可选）", text: $plan.focus, axis: .vertical)
                    .lineLimit(2...5).textFieldStyle(.roundedBorder)
                Divider()
                Text("包含内容").font(.headline)
                Toggle("V\(revision.number) 的需求草稿", isOn: $plan.includeDraft)
                Toggle("V\(revision.number) 的手写 Prompt", isOn: $plan.includePrompt)
                Toggle("V\(revision.number) 的决策", isOn: $plan.includeDecisions)
                let notes = revision.content.notes.filter(\.selected)
                if !notes.isEmpty {
                    Divider()
                    Text("已选的讨论摘录").font(.headline)
                    ForEach(notes) { item in
                        Toggle(item.title, isOn: Binding(get: { plan.noteIDs.contains(item.id) }, set: { on in
                            if on { plan.noteIDs.insert(item.id) } else { plan.noteIDs.remove(item.id) }
                        })).lineLimit(2)
                    }
                }
                if !plan.materials.isEmpty {
                    Divider()
                    Text("此版固定的材料").font(.headline)
                    Text("可仅列出名称，也可加入提取文本或原件；默认不附文件，也不加提取文本。")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach($plan.materials) { $choice in
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle(model.catalog[choice.id]?.displayName ?? "材料不可用", isOn: $choice.included)
                                .help("包含此版材料信息")
                            if choice.included {
                                Toggle("加入提取文本", isOn: $choice.includeText).font(.callout)
                                    .disabled(model.catalog[choice.id].map { $0.kind != .text && $0.kind != .pdf } ?? true)
                                Toggle("在交接包中附原件", isOn: $choice.includeOriginal).font(.callout)
                            }
                        }.card(padding: 9)
                    }
                }
            }.toggleStyle(.checkbox).padding(.trailing, 6).padding(.vertical, 2)
        }
    }

    @ViewBuilder private var rendered: some View {
        if compiling { ProgressView("正在编译精确请求…") }
        else if let exact {
            VStack(alignment: .leading, spacing: 10) {
                Text("请求原文").font(.headline)
                Text("将保存以下文本；若导出交接包，另附 \(exact.run.manifest.attachmentCount) 份选定原件。")
                    .font(.caption).foregroundStyle(.secondary)
                ScrollView { LiteralBody(value: exact.run.request) }.card()
            }.padding(.leading, 3)
        } else {
            ContentUnavailableView("尚未生成当前选择的预览", systemImage: "doc.text.magnifyingglass",
                                   description: Text("按「生成预览」确认准确范围后再保存。更改选择会使旧预览失效。"))
        }
    }

    private func generate() {
        guard !compiling else { return }
        let value = plan
        compiling = true
        failure = nil
        preview = nil
        previewedPlan = nil
        Task {
            defer { compiling = false }
            do {
                let output = try await model.compile(revision.id, plan: value)
                guard value == plan else { return }
                preview = output
                previewedPlan = value
            } catch { failure = error.localizedDescription }
        }
    }
}

struct LiteralBody: View {
    let value: String
    var body: some View {
        Text(verbatim: value)
            .font(.system(.body, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SharedTextEditor: View {
    let title: String
    @Binding var text: String
    var height: CGFloat = 100
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.callout.weight(.medium)).foregroundStyle(.secondary)
            TextEditor(text: $text).accessibilityLabel(title)
                .font(.body).scrollContentBackground(.hidden).disableAutocorrection(true)
                .frame(height: height).card(padding: 7)
        }
    }
}
