import SwiftUI
import StudioCore

struct ReceiptEditor: View {
    let runID: UUID
    @Environment(StudioSession.self) private var model
    @State private var input = ReceiptInput()
    @State private var failure: String?
    @State private var showTools = false

    private var valid: Bool {
        !input.source.trimmed.isEmpty && !input.result.trimmed.isEmpty &&
            (input.sentInput != .changedText || !input.sentText.trimmed.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("登记外部结果").font(.title2.bold())
            Text("仅记你在外部实际看到的内容。不会执行、联网或改写需求。")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    TextField("结果来源（模型、外部工具或人员）", text: $input.source)
                    TextField("会话链接或备注（可选，仅保存文本）", text: $input.reference)
                    Picker("实际发送内容", selection: $input.sentInput) {
                        ForEach(SentInput.allCases) { choice in Text(choice.label).tag(choice) }
                    }
                    if input.sentInput == .changedText {
                        SharedTextEditor(title: "实际发送的完整文本", text: $input.sentText, height: 105)
                    }
                    DisclosureGroup("实际看到的工具记录（可选，仅保存文本）", isExpanded: $showTools) {
                        SharedTextEditor(title: "实际工具记录", text: $input.observedTools, height: 74)
                            .padding(.top, 7)
                    }
                    SharedTextEditor(title: "结果正文", text: $input.result, height: 150)
                }.textFieldStyle(.roundedBorder).padding(3)
            }.frame(height: 405)
            if let failure { Text(failure).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { model.dialog = nil }.keyboardShortcut(.cancelAction)
                Button("保存结果") { save() }.buttonStyle(.borderedProminent).disabled(!valid)
            }
        }.padding(22).frame(width: 596)
    }

    private func save() {
        guard valid else { return }
        do {
            try model.record(runID: runID, input: input)
            model.dialog = nil
        } catch { failure = error.localizedDescription }
    }
}

struct AdoptionEditor: View {
    let receipt: HandoffReceipt
    @Environment(StudioSession.self) private var model
    @State private var title: String
    @State private var excerpt: String
    @State private var selected = false
    @State private var failure: String?

    init(receipt: HandoffReceipt) {
        self.receipt = receipt
        _title = State(initialValue: "\(receipt.source) · 外部结果")
        _excerpt = State(initialValue: receipt.result.utf8.count <= 262_144 ? receipt.result : "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("把结果摘录到工作稿").font(.title2.bold())
            Text("选一段连续原文。来源会保留；历史版本、正式基线和原结果不变。默认不自动选入后续交接。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("摘录标题", text: $title).textFieldStyle(.roundedBorder)
            SharedTextEditor(title: "原文片段", text: $excerpt, height: 205)
            Toggle("选入下一版的上下文", isOn: $selected).toggleStyle(.checkbox)
            if let failure { Text(failure).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { model.dialog = nil }.keyboardShortcut(.cancelAction)
                Button("回流到工作稿") { save() }
                    .buttonStyle(.borderedProminent).disabled(title.trimmed.isEmpty || excerpt.trimmed.isEmpty)
            }
        }.padding(22).frame(width: 520)
    }

    private func save() {
        do {
            try model.adopt(result: receipt, title: title, excerpt: excerpt, selected: selected)
            model.dialog = nil
        } catch { failure = error.localizedDescription }
    }
}
