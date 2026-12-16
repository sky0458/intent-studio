import StudioCore
import SwiftUI

struct VaultWorkArea: View {
    @Environment(VaultSession.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            if let demand = model.demand {
                header(demand)
                Divider()
                HStack(spacing: 0) {
                    editor(demand)
                    if model.part == .requirement && model.materials {
                        Divider()
                        attachmentPanel
                    } else if model.part == .prompt && model.versions {
                        Divider()
                        promptPanel
                    }
                }
            } else { welcome }
            Divider()
            status
        }
        .confirmationDialog("用 V\(model.replacement ?? 0) 替换 Prompt 工作稿？",
                            isPresented: Binding(get: { model.replacement != nil }, set: { if !$0 { model.replacement = nil } }),
                            titleVisibility: .visible) {
            Button("替换工作稿", role: .destructive) { model.perform { try model.usePreview() } }
        } message: {
            Text("当前工作稿会被替换；历史版本、正文、原件不受影响。若要保留现有工作稿，请先显式保存一版。")
        }
    }

    private func header(_ item: VaultDemand) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.project + " / 需求").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(item.name).font(.title2.bold()).lineLimit(1)
            }
            Spacer(minLength: 8)
            Picker("文档", selection: Binding(get: { model.part }, set: { next in
                model.perform { try model.switchPart(next) }
            })) {
                ForEach(VaultDocument.allCases) { file in Text(file.title).tag(file) }
            }.pickerStyle(.segmented).labelsHidden().frame(width: 164)
            if model.part == .requirement {
                Button { model.perform { try model.panel() } } label: { Label("项目附件", systemImage: "paperclip") }
                IconButton("导入文件并插入链接", "square.and.arrow.down") { model.chooseFiles() }.keyboardShortcut("i")
            } else {
                Button { model.versions.toggle() } label: { Label("版本 \(model.versionRows.count)", systemImage: "clock") }
                Button("保存版本") { model.perform { try model.saveVersion() } }
                    .buttonStyle(.borderedProminent).keyboardShortcut("s")
                    .disabled(model.text.trimmed.isEmpty || model.preview != nil)
            }
        }.padding(.horizontal, 18).frame(height: 67)
    }

    private func editor(_ demand: VaultDemand) -> some View {
        VStack(spacing: 0) {
            if let old = model.preview {
                HStack {
                    Chip("Prompt V\(old.version.number) · 只读")
                    Text(old.version.created.stamp).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("替换工作稿…") { model.replacement = old.version.number }
                    Button("返回工作稿") { model.backToDraft() }
                }.padding(11).background(Color.rail)
            }
            VaultTextEditor(
                text: model.preview?.text.value ?? model.text,
                caret: model.caret, caretRequest: model.caretRequest,
                editable: model.preview == nil && model.progress == nil,
                accessibility: model.preview == nil ? model.part.title : "历史 Prompt",
                edited: { model.edit($0) }, selected: { model.setCaret($0) },
                onPaste: model.part == .requirement ? { files, range in model.startPaste(files, at: range) } : nil
            )
            .id(EditorIdentity(demand: demand, part: model.part, version: model.preview?.version.number))
            .dropDestination(for: URL.self) { urls, _ in
                guard model.part == .requirement, model.progress == nil, !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
                model.startPaste(urls.map(VaultImport.file), at: model.caret)
                return true
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var attachmentPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Heading(label: "项目附件", count: model.assets.count)
                Spacer()
                IconButton("设置项目附件目录", "gearshape") { model.attachmentSettings = true }
            }
            if let project = model.project {
                Text(project.attachmentDirectory).foregroundStyle(.secondary).font(.caption)
                    .lineLimit(2).textSelection(.enabled)
            }
            if model.assets.isEmpty {
                Text("把截图或 Finder 文件直接粘贴到需求正文；原件会落盘，正文插入相对链接。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(VaultAttachmentGroup.allCases) { group in
                        let values = model.assets.filter { $0.group == group }
                        if !values.isEmpty {
                            Text("\(group.label) / \(group.rawValue)").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                            ForEach(values) { file in
                                Button { model.revealAttachment(file) } label: {
                                    Label(file.filename, systemImage: group == .images ? "photo" : "doc.text")
                                        .lineLimit(2).railItem(false)
                                }.buttonStyle(.plain).help("在 Finder 显示")
                            }
                        }
                    }
                }
            }
            Button("导入文件…") { model.chooseFiles() }.buttonStyle(.borderless)
        }.padding(12).frame(width: 228).background(Color.rail)
    }

    private var promptPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Heading(label: "Prompt 历史", count: model.versionRows.count)
            Text("只保存此需求的提示词，不包含正文或附件。").font(.caption).foregroundStyle(.secondary)
            Button("工作稿") { model.backToDraft() }.buttonStyle(.borderless)
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(model.versionRows) { item in
                        Button { model.perform { try model.showVersion(item) } } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("V\(item.number)").font(.headline)
                                Text(item.created.stamp).font(.caption).foregroundStyle(.secondary)
                                if !item.reason.isEmpty { Text(item.reason).font(.caption).lineLimit(2) }
                            }.railItem(model.preview?.version.id == item.id)
                        }.buttonStyle(.plain)
                    }
                }
            }
        }.padding(12).frame(width: 192).background(Color.rail)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 13) {
            Image(systemName: "folder").font(.system(size: 35, weight: .light)).foregroundStyle(Color.brand)
            Text(model.project?.name ?? "把需求放进你的资源库").font(.system(size: 25, weight: .semibold))
            if let project = model.project {
                Text("从左侧展开项目并选择需求。在项目下新建时，输入名称，回车即可建档。")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("新建需求") { model.beginCreation(in: project.id) }.buttonStyle(.borderedProminent)
                    Button("附件目录…") { model.attachmentSettings = true }
                }
            } else {
                Text("一个项目一个目录。正文、Prompt 和附件都是 Finder 可见的文件。")
                    .foregroundStyle(.secondary)
                if model.store == nil {
                    Button("选择资源库…") { model.chooseLibrary() }.buttonStyle(.borderedProminent)
                } else if model.tree.isEmpty {
                    Button("新建项目") { model.beginCreation(in: nil) }.buttonStyle(.borderedProminent)
                }
            }
        }.frame(maxWidth: 390, alignment: .leading)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var status: some View {
        HStack(spacing: 9) {
            Label("本地文件", systemImage: "internaldrive")
            if model.demand != nil {
                Divider().frame(height: 12)
                Text(model.dirty ? "尚未保存" : "已保存到磁盘")
                IconButton("在 Finder 显示文件", "arrow.up.right.square") {
                    if let demand = model.demand {
                        model.perform { model.reveal(try model.store?.demandURL(demand, file: model.part)) }
                    }
                }
            }
            Spacer()
            Text(model.notice.isEmpty ? (model.part == .requirement ? "截图、文件可直接粘贴" : "⌘S 显式保存 Prompt 版本") : model.notice)
                .foregroundStyle(model.notice.isEmpty ? Color.secondary : Color.green).lineLimit(1)
        }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 13)
            .frame(height: 29).background(Color.rail)
    }

    private struct EditorIdentity: Hashable {
        let demand: VaultDemand
        let part: VaultDocument
        let version: Int?
    }
}
