import AppKit
import StudioCore
import SwiftUI

struct VaultWorkArea: View {
    @Environment(VaultSession.self) private var model
    private let splitSpace = "intent-editor-split"

    var body: some View {
        VStack(spacing: 0) {
            if let demand = model.demand {
                header(demand)
                Divider()
                editors.id(model.selectionID)
            } else { welcome }
            Divider()
            status
        }
        .sheet(item: Binding(get: { model.materialPreview }, set: { model.materialPreview = $0 })) { state in
            if let context = model.materialPreviewContext(state) {
                AttachmentPreview(request: state.request, context: context)
            }
        }
    }

    private func header(_ item: VaultDemand) -> some View {
        HStack(spacing: 11) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.project + " / 需求").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(item.name).font(.title2.bold()).lineLimit(1)
            }
            Spacer(minLength: 5)
            Text("分屏").font(.caption).foregroundStyle(.secondary)
            Picker("分屏方向", selection: Binding(get: { model.layout.direction }, set: { model.direction($0) })) {
                ForEach(EditorDirection.allCases) { direction in
                    Label(direction.label, systemImage: direction.symbol).tag(direction)
                }
            }.pickerStyle(.segmented).labelsHidden().frame(width: 148).accessibilityIdentifier("editor-split-direction")
        }.padding(.horizontal, 17).frame(height: 57)
    }

    private var editors: some View {
        GeometryReader { bounds in
            let direction = model.layout.direction
            let geometry = DualEditorLayout(direction: direction, fraction: model.layout.fraction)
            geometry {
                RequirementPane()
                DividerHandle(direction: direction)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(splitSpace))
                        .onChanged { change in resize(change.location, geometry: geometry, size: bounds.size, finished: false) }
                        .onEnded { change in resize(change.location, geometry: geometry, size: bounds.size, finished: true) })
                    .accessibilityAdjustableAction { change in
                        switch change {
                        case .increment: model.resize(model.layout.fraction + 0.05, finished: true)
                        case .decrement: model.resize(model.layout.fraction - 0.05, finished: true)
                        @unknown default: break
                        }
                    }
                PromptPane()
            }
            .coordinateSpace(name: splitSpace)
        }
    }

    private func resize(_ point: CGPoint, geometry: DualEditorLayout, size: CGSize, finished: Bool) {
        let offset = geometry.direction == .stacked ? point.y : point.x
        model.resize(geometry.fraction(at: offset, in: size), finished: finished)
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
                Text("正文和 Prompt 同屏。项目、Markdown 和附件都是 Finder 可见的文件。")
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
        HStack(spacing: 8) {
            Label("本地文件", systemImage: "internaldrive")
            if model.demand != nil {
                Divider().frame(height: 12)
                Text(model.dirty ? "尚未保存" : "已保存到磁盘")
                IconButton("在 Finder 显示当前文件", "arrow.up.right.square") {
                    if let demand = model.demand {
                        model.perform { model.reveal(try model.store?.demandURL(demand, file: model.focused)) }
                    }
                }.disabled(model.progress != nil)
            }
            Spacer()
            if let progress = model.progress {
                ProgressView().controlSize(.small)
                Text(progress + " · 另一编辑区仍可使用").lineLimit(1)
            } else {
                Text(model.notice.isEmpty ? "正文、Prompt 和原始材料可直接粘贴图片／文件" : model.notice)
                    .foregroundStyle(model.notice.isEmpty ? Color.secondary : Color.green).lineLimit(1)
            }
        }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 13)
            .frame(height: 29).background(Color.rail)
    }
}

private struct DividerHandle: View {
    let direction: EditorDirection
    @State private var hover = false
    var body: some View {
        ZStack {
            Rectangle().fill(hover ? Color.brand.opacity(0.12) : Color.rail)
            Capsule().fill(hover ? Color.brand : Color.stroke)
                .frame(width: direction == .stacked ? 31 : 3, height: direction == .stacked ? 3 : 31)
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .accessibilityLabel("调整正文与 Prompt 的分隔")
    }
}

private struct RequirementPane: View {
    @Environment(VaultSession.self) private var model
    @State private var compactMaterials = false

    var body: some View {
        GeometryReader { size in
            let dockFits = size.size.width >= 493 && size.size.height >= 174
            let selection = model.selectionID
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Label("需求正文", systemImage: "doc.plaintext").font(.headline).lineLimit(1)
                    Spacer(minLength: 2)
                    Button {
                        model.loadAttachments()
                        if dockFits { model.dockOpen.toggle() } else { compactMaterials.toggle() }
                    } label: {
                        Label("原始材料", systemImage: "paperclip").lineLimit(1)
                    }.help("拖动已选原件到正文或 Prompt；空格快速预览")
                        .popover(isPresented: $compactMaterials) {
                            materialTarget(selection: selection).frame(width: 285, height: 350)
                        }
                    EditorModeMenu(part: .requirement)
                    IconButton("导入文件到正文", "square.and.arrow.down") { model.chooseFiles() }
                        .keyboardShortcut("i").disabled(!model.mayInsertMaterials(into: .requirement, selection: selection))
                }.padding(.horizontal, 11).frame(height: 38).background(Color.rail)
                Divider()
                HStack(spacing: 0) {
                    LiveMarkdownEditor(part: .requirement)
                    if dockFits && model.dockOpen {
                        Divider()
                        materialTarget(selection: selection).frame(width: 193)
                    }
                }
            }
            .onChange(of: model.materialReveal) { _, reveal in
                if reveal != nil && !dockFits { compactMaterials = true }
            }
        }
    }

    private func materialTarget(selection: UUID) -> some View {
        let acceptReference: (NSPasteboard) -> Bool = { board in
            model.pasteCopiedMaterials(board, at: model.attachmentInsertion(in: .requirement), into: .requirement, selection: selection)
        }
        return MaterialPasteTarget(enabled: model.mayInsertMaterials(into: .requirement, selection: selection), accepted: {
            model.startMaterialPaste($0, selection: selection)
        }, acceptReference: acceptReference) {
            OriginalMaterialsBoard(paste: {
                let board = NSPasteboard.general
                if acceptReference(board) { return }
                if let data = VaultPasteboard.attachments(from: board) {
                    model.startMaterialPaste(data, selection: selection)
                } else {
                    model.error = "剪贴板没有可粘贴的图片或本地文件。普通文本请粘贴到编辑器。"
                }
            }).environment(model)
        }
    }
}

private struct OriginalMaterialsBoard: View {
    @Environment(VaultSession.self) private var model
    let paste: () -> Void

    var body: some View {
        let shownSelection = model.selectionID
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 3) {
                Heading(label: "原始材料", count: model.assets.count)
                Spacer(minLength: 1)
                IconButton("设置项目附件目录", "gearshape") { model.attachmentSettings = true }
                    .disabled(model.progress != nil)
            }
            Picker("材料分类", selection: Binding(get: { model.selectedGroup }, set: { model.chooseGroup($0) })) {
                Text("全部").tag(Optional<VaultAttachmentGroup>.none)
                ForEach(VaultAttachmentGroup.allCases) { group in
                    let count = model.assets.count { $0.group == group }
                    if count > 0 { Text("\(group.label) \(count)").tag(Optional(group)) }
                }
            }.controlSize(.small)
            if let problem = model.materialProblem {
                Text(problem).foregroundStyle(.red).font(.caption).lineLimit(3)
            } else if model.assets.isEmpty {
                Text("还没有原件。粘贴后会保存文件并把链接写进需求正文。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            MaterialTable(files: model.materialsInSelectedGroup, selection: model.materialSelection,
                reveal: model.materialReveal, model: model)
                .frame(minHeight: 32, maxHeight: .infinity)

            let chosen = model.selectedMaterials
            if chosen.count == 1, let item = chosen.first, item.group == .images {
                RawMaterialThumbnail(file: item).id(item.id)
            }
            if !chosen.isEmpty {
                HStack(spacing: 4) {
                    Text("已选 \(chosen.count) 项").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 1)
                    Menu("插入") {
                        ForEach(VaultDocument.allCases) { part in
                            Button("插入到\(part.materialTargetName)") {
                                _ = model.insertMaterials(chosen, into: part, selection: shownSelection)
                            }.disabled(!model.mayInsertMaterials(into: part, selection: shownSelection))
                        }
                    }
                    .fixedSize()
                    .controlSize(.small)
                    .disabled(chosen.count > MaterialLinkEdit.limit || VaultDocument.allCases.allSatisfy {
                        !model.mayInsertMaterials(into: $0, selection: model.selectionID)
                    })
                    .help("⌘↩ 插入到\(model.lastMaterialTarget.materialTargetName) · 空格预览")
                    .accessibilityHint("⌘回车插入到\(model.lastMaterialTarget.materialTargetName)")
                }
            }
            Button(action: paste) {
                Label("粘贴图片／文件到正文", systemImage: "clipboard")
                    .lineLimit(1)
            }.controlSize(.small)
                .disabled(!model.mayInsertMaterials(into: .requirement, selection: model.selectionID))
                .help("可点击材料区后按 ⌘V；已入库的材料可直接拖到两栏")
        }.padding(9).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.rail)
    }
}

private struct PromptPane: View {
    @Environment(VaultSession.self) private var model
    @State private var files: PickerTarget?
    @State private var versionsOpen = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Text("Prompt").font(.headline).lineLimit(1)
                Spacer(minLength: 0)
                ViewThatFits(in: .horizontal) {
                    Button { chooseLinks() } label: {
                        Label("插入附件链接", systemImage: "paperclip").fixedSize()
                    }.controlSize(.small)
                    IconButton("插入附件链接到 Prompt", "paperclip") { chooseLinks() }
                }.disabled(!model.mayInsertMaterials(into: .prompt, selection: model.selectionID))
                    .popover(item: $files) { target in
                        PromptAssetPicker(files: model.assets, failure: model.materialProblem) { asset in
                            _ = model.insertMaterials([asset], into: .prompt, selection: target.id)
                            files = nil
                        }
                    }
                EditorModeMenu(part: .prompt)
                IconButton("复制 Prompt 原文", "document.on.document") { model.copyBuffer(.prompt) }
                IconButton("Prompt 历史 \(model.versionRows.count)", "clock.arrow.circlepath") {
                    model.stopPreview()
                    versionsOpen.toggle()
                }.disabled(model.progress != nil)
                    .popover(isPresented: $versionsOpen) { PromptHistoryView() }
                Button("保存版本") { model.perform { try model.saveVersion() } }
                    .controlSize(.small).buttonStyle(.borderedProminent).lineLimit(1)
                    .disabled(model.buffer(.prompt).text.trimmed.isEmpty || model.progress != nil)
                    .help("只保存 Prompt 工作稿，不保存正文或原件")
            }.padding(.horizontal, 11).frame(height: 38).background(Color.rail)
            Divider()
            LiveMarkdownEditor(part: .prompt)
        }
    }

    private func chooseLinks() {
        guard model.mayInsertMaterials(into: .prompt, selection: model.selectionID) else { return }
        model.loadAttachments()
        files = PickerTarget(id: model.selectionID)
    }

    private struct PickerTarget: Identifiable { let id: UUID }
}

private struct PromptAssetPicker: View {
    let files: [VaultAttachment]
    let failure: String?
    let select: (VaultAttachment) -> Void
    @State private var filter = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("插入原件链接").font(.headline)
            Text("共享本项目的原件，不复制文件。").font(.caption).foregroundStyle(.secondary)
            if let failure {
                Text(failure).font(.callout).foregroundStyle(.red)
            } else if files.isEmpty {
                Text("请先在正文的「原始材料」导入附件。").font(.callout).foregroundStyle(.secondary)
            } else {
                TextField("搜索文件名", text: $filter).textFieldStyle(.roundedBorder)
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(files.filter { filter.trimmed.isEmpty || $0.filename.localizedStandardContains(filter.trimmed) }) { file in
                            Button { select(file) } label: {
                                Label(file.filename, systemImage: file.group == .images ? "photo" : "doc")
                                    .lineLimit(2).railItem(false)
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }.padding(13).frame(width: 270, height: 286, alignment: .topLeading)
    }
}

private struct PromptHistoryView: View {
    @Environment(VaultSession.self) private var model
    @State private var confirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Heading(label: "Prompt 历史", count: model.versionRows.count)
            if let previous = model.preview {
                HStack {
                    Chip("V\(previous.version.number) · 只读")
                    Spacer()
                    Button("返回列表") { model.stopPreview() }
                }
                LiveMarkdownEditor(part: .prompt, history: previous)
                Button("复制历史 Markdown 原文") { model.copySource(previous.text.value, to: .general) }
                Button("用作 Prompt 工作稿…") { confirm = true }
                    .disabled(model.progress != nil)
            } else if model.versionRows.isEmpty {
                Text("点击「保存版本」后，这里才有 Prompt 快照。").font(.callout).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(model.versionRows) { item in
                            Button {
                                model.perform { try model.showVersion(item) }
                            } label: {
                                Label("V\(item.number) · \(item.created.stamp)", systemImage: "clock")
                                    .railItem(false)
                            }.buttonStyle(.plain).disabled(model.progress != nil)
                        }
                    }
                }
            }
        }.padding(13).frame(width: 360, height: 310, alignment: .topLeading)
            .confirmationDialog("替换当前 Prompt 工作稿？", isPresented: $confirm, titleVisibility: .visible) {
                Button("替换工作稿", role: .destructive) { model.perform { try model.usePreview() } }
            } message: {
                Text("当前工作稿未另存版本的内容将被替换。要保留这些修改，请先取消并保存版本。正文、原件和已有历史不会改变。")
            }
    }
}
