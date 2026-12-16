import SwiftUI
import StudioCore

public struct StudioWindow: View {
    @Bindable var model: StudioSession
    @Environment(\.scenePhase) private var phase
    @State private var dropping = false
    @FocusState private var searching: Bool

    public init(session: StudioSession) { model = session }

    public var body: some View {
        HStack(spacing: 0) {
            Sidebar(searching: $searching).frame(width: 228).background(Color.rail)
            Divider()
            VStack(spacing: 0) {
                WorkspaceBar()
                Divider()
                if model.page == .library {
                    LibraryView()
                } else if let item = model.current {
                    switch model.page {
                    case .draft: EditorView(item: item).id(item.id)
                    case .history: HistoryView().id(item.id)
                    case .collaboration: CollaborationView().id(item.id)
                    case .library: EmptyView()
                    }
                } else { Welcome() }
                Divider()
                StatusBar()
            }
        }
        .background(Color.canvas)
        .tint(.brand)
        .frame(minWidth: 1080, minHeight: 650)
        .disabled(model.progress != nil)
        .overlay {
            if let progress = model.progress {
                HStack { ProgressView().controlSize(.small); Text(progress) }.card(padding: 18).shadow(radius: 8)
            } else if dropping {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.brand, style: StrokeStyle(lineWidth: 3, dash: [9, 5]))
                    .background(Color.brand.opacity(0.06)).padding(6).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard model.progress == nil, model.dialog == nil, !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
            model.run("正在导入文件") { try await model.importFiles(urls) }
            return true
        } isTargeted: { dropping = $0 }
        .sheet(item: $model.dialog) { dialog in
            Group {
                if case .collaboration(let form) = dialog {
                    switch form {
                    case .prepare(let revision): HandoffEditor(revision: revision)
                    case .receipt(let id): ReceiptEditor(runID: id)
                    case .adopt(let receipt): AdoptionEditor(receipt: receipt)
                    }
                } else { EditorDialog(dialog: dialog) }
            }.environment(model)
        }
        .alert("操作未完成", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("知道了") { model.error = nil }
        } message: { Text(model.error ?? "") }
        .onChange(of: phase) { _, state in
            if state != .active { model.attempt { try model.flush() } }
        }
        .background {
            Button("搜索") { searching = true }.keyboardShortcut("f").frame(width: 0, height: 0).opacity(0)
        }
        .environment(model)
    }
}

private struct Sidebar: View {
    @Environment(StudioSession.self) private var model
    var searching: FocusState<Bool>.Binding
    @State private var collapsed = Set<UUID>()

    var body: some View {
        @Bindable var session = model
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 10) {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(LinearGradient(colors: [.indigo, .blue], startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Intent Studio").font(.system(size: 16, weight: .bold, design: .rounded))
                    Text("个人工作空间").font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 5).padding(.top, 7)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索工作空间", text: $session.query)
                    .textFieldStyle(.plain).focused(searching)
                if !model.query.isEmpty {
                    Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清空搜索")
                } else { Text("⌘F").font(.caption).foregroundStyle(.tertiary) }
            }.card(padding: 8)
            if model.query.trimmed.isEmpty {
                projectTree
            } else { searchResults }
            Spacer(minLength: 0)
            Divider()
            HStack {
                Button { model.dialog = .project(nil) } label: { Label("新建项目", systemImage: "folder.badge.plus") }
                Spacer()
                IconButton("导出整个工作空间", "square.and.arrow.up") { model.export() }
            }.buttonStyle(.borderless).padding(.horizontal, 5)
        }
        .padding(13)
    }

    private var projectTree: some View {
        VStack(alignment: .leading, spacing: 9) {
            Button { model.dialog = .intent(model.current?.projectID ?? model.projects.first?.id, nil) } label: {
                Label("新建需求", systemImage: "plus")
                    .frame(maxWidth: .infinity).padding(.vertical, 4)
            }.buttonStyle(.borderedProminent).keyboardShortcut("n")
            Button { model.show(.library) } label: {
                HStack {
                    Label("材料库", systemImage: "tray.full")
                    Spacer()
                    Text("\(model.latest.count)").font(.caption.monospacedDigit())
                }.railItem(model.page == .library)
            }.buttonStyle(.plain)
            Divider().padding(.vertical, 3)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(model.projects) { project in
                        let closed = collapsed.contains(project.id)
                        HStack(spacing: 6) {
                            Button {
                                if closed { collapsed.remove(project.id) } else { collapsed.insert(project.id) }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: closed ? "chevron.right" : "chevron.down").font(.caption2)
                                    Text(project.name).font(.headline).lineLimit(1)
                                }
                            }.buttonStyle(.plain)
                            Spacer()
                            IconButton("在此项目新建需求", "plus") {
                                collapsed.remove(project.id)
                                model.dialog = .intent(project.id, nil)
                            }
                        }
                        .contextMenu { Button("重命名项目") { model.dialog = .project(project) } }
                        .foregroundStyle(.secondary).padding(.leading, 5).padding(.top, 8)
                        if !closed {
                            ForEach(model.intents.filter { $0.projectID == project.id }) { item in
                                let active = item.id == model.current?.id && model.page != .library
                                Button {
                                    model.attempt { try model.select(item.id) }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: item.baselineID == nil ? "doc.text" : "checkmark.seal")
                                            .foregroundStyle(item.baselineID == nil ? Color.secondary : .green)
                                        Text(item.title).lineLimit(2)
                                            .fontWeight(active ? .semibold : .regular)
                                    }.railItem(active)
                                }.buttonStyle(.plain)
                                    .contextMenu { Button("重命名需求") { model.dialog = .intent(project.id, item) } }
                            }
                        }
                    }
                }
            }
        }
    }

    private var searchResults: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                if model.searching { ProgressView().controlSize(.small) }
                else if model.results.isEmpty { Text("未找到匹配内容").foregroundStyle(.secondary) }
                else {
                    Text("搜索结果 · \(model.results.count)").foregroundStyle(.secondary).font(.caption)
                    ForEach(model.results) { result in
                        Button { model.visit(result) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Label(result.title, systemImage: result.kind.symbol)
                                    .fontWeight(.medium).lineLimit(2)
                                Text(result.excerpt).foregroundStyle(.secondary).font(.caption).lineLimit(3)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).card(padding: 9)
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

private struct WorkspaceBar: View {
    @Environment(StudioSession.self) private var model

    var body: some View {
        HStack(spacing: 16) {
            if model.page == .library {
                if let current = model.current {
                    IconButton("返回工作稿", "arrow.left") { model.show(.draft) }
                    Text(current.title).foregroundStyle(.secondary).lineLimit(1)
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                }
                Text("材料库").font(.title3.bold())
                Spacer()
                Button { model.dialog = .text(nil) } label: { Label("添加文本", systemImage: "text.badge.plus") }
                Button { model.chooseFiles() } label: { Label("导入文件", systemImage: "plus") }
                    .buttonStyle(.borderedProminent).keyboardShortcut("i")
            } else if let item = model.current {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text(model.projectName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        if let baseline = model.baseline { Chip("基线 V\(baseline.number)", color: .green) }
                    }
                    Text(item.title).font(.title3.bold()).lineLimit(1)
                }.contextMenu { Button("重命名需求") { model.dialog = .intent(item.projectID, item) } }
                Spacer()
                Picker("工作区", selection: Binding(get: { model.page }, set: { model.show($0) })) {
                    Text("工作稿").tag(Page.draft)
                    Text("版本历史 \(model.history.count)").tag(Page.history)
                    Text("协作记录").tag(Page.collaboration)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 260)
                if model.page == .draft {
                    IconButton("导入文件至材料库", "paperclip") { model.chooseFiles() }.keyboardShortcut("i")
                    Button { model.dialog = .save } label: { Label("保存新版本", systemImage: "square.stack") }
                        .buttonStyle(.borderedProminent).keyboardShortcut("s")
                        .disabled(model.draft?.content.isEmpty != false)
                } else if model.page == .history {
                    Button("导出此版") { if let revision = model.selectedRevision { model.export(revision) } }
                        .disabled(model.selectedRevision == nil)
                }
            } else {
                Text("工作台").font(.headline)
                Spacer()
            }
        }.padding(.horizontal, 20).frame(height: 70)
    }
}

private struct Welcome: View {
    @Environment(StudioSession.self) private var model
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Image(systemName: "square.stack.3d.up").font(.system(size: 38, weight: .light)).foregroundStyle(Color.brand)
            Text("从一个需求开始").font(.system(size: 29, weight: .semibold))
            Text("把原件、想法和 Prompt 放在一起。收到新材料时，保存下一版，随时回到当时的上下文。")
                .font(.title3).foregroundStyle(.secondary).lineSpacing(5).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button("新建需求") { model.dialog = .intent(model.projects.first?.id, nil) }
                    .buttonStyle(.borderedProminent)
                Button("先整理材料") { model.show(.library) }
            }.controlSize(.large)
        }.frame(maxWidth: 426, alignment: .leading)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct StatusBar: View {
    @Environment(StudioSession.self) private var model
    var body: some View {
        HStack(spacing: 9) {
            Label("仅存本机", systemImage: "internaldrive")
            if let work = model.draft, model.page == .draft {
                Divider().frame(height: 12)
                Text(model.dirty ? "等待保存…" : "已保存 · \(work.updated.formatted(date: .omitted, time: .standard))")
                if let base = model.parent { Text("基于 V\(base.number)") }
            }
            Spacer()
            if !model.notice.isEmpty {
                Label(model.notice, systemImage: "checkmark.circle.fill").foregroundStyle(.green).lineLimit(1)
            } else if model.page == .library { Text("拖入文件即可保存本地副本") }
            else if model.page == .history { Text("历史快照只读") }
            else if model.page == .collaboration { Text("全程本地 · 不发送、不执行") }
            else { Text("⌘ S  保存新版本") }
        }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 18).frame(height: 32)
            .background(Color.rail)
    }
}
