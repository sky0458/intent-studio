import SwiftUI
import AppKit
import Quartz
import StudioCore

struct LibraryView: View {
    @Environment(StudioSession.self) private var model

    var body: some View {
        if let selected = model.selectedMaterial {
            HStack(spacing: 0) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        Heading(label: "全部材料", count: model.latest.count).padding(9)
                        ForEach(model.latest) { item in
                            Button { model.materialID = item.id } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: item.kind.symbol).foregroundStyle(Color.brand)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.title).lineLimit(2)
                                        Text("\(item.number) 个版本 · \(sizeLabel(item))")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }.railItem(item.materialID == selected.materialID)
                            }.buttonStyle(.plain)
                        }
                    }.padding(10)
                }.frame(width: 215).background(Color.rail)
                Divider()
                MaterialPane(item: selected).id(selected.id)
            }
        } else {
            ContentUnavailableView {
                Label("保存第一份原始材料", systemImage: "tray.and.arrow.down")
            } description: {
                Text("拖入图片或附件，也可以直接添加文本。\n原件保存在本机，各需求可按版本引用。")
            } actions: {
                Button("添加文本") { model.dialog = .text(nil) }
                Button("选择文件…") { model.chooseFiles() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private func sizeLabel(_ item: MaterialVersion) -> String {
    ByteCountFormatter.string(fromByteCount: item.byteCount, countStyle: .file)
}

private struct MaterialPane: View {
    let item: MaterialVersion
    @Environment(StudioSession.self) private var model
    @State private var links: [Reference] = []
    @State private var text: String?
    @State private var file: URL?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            header
            HStack(spacing: 9) {
                if let active = model.current {
                    let selected = model.draft?.content.materialVersionIDs.contains(item.id) == true
                    Text("工作稿：\(active.title)").foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Button(selected ? "已引用此版" : "引用此版到工作稿") {
                        model.attempt { try model.attach(item) }
                    }.buttonStyle(.borderedProminent).disabled(selected || failure != nil)
                } else {
                    Text("还没有需求，可先整理材料。").foregroundStyle(.secondary)
                    Spacer()
                    Button("新建需求") { model.dialog = .intent(model.projects.first?.id, nil) }
                }
            }.card(padding: 10)
            preview.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 12) {
                if links.isEmpty {
                    Text("此版暂无引用").font(.callout).foregroundStyle(.secondary)
                } else {
                    Menu("\(links.count) 处引用") {
                        ForEach(links) { link in
                            Button(link.label) { model.attempt { try model.select(link.intentID, revision: link.revisionID) } }
                        }
                    }.fixedSize()
                }
                Spacer()
                Text("SHA-256 \(item.sha256.prefix(12))…").font(.caption.monospaced())
                    .foregroundStyle(.secondary).textSelection(.enabled).help(item.sha256)
                IconButton("另存原件副本", "square.and.arrow.down") { saveCopy() }
            }
        }
        .padding(18)
        .task(id: item.id) { await prepare() }
        .onDisappear {
            if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            file = nil
        }
    }

    private var header: some View {
        @Bindable var session = model
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(item.title).font(.title2.bold()).lineLimit(2).textSelection(.enabled)
                Spacer()
                Picker("材料版本", selection: $session.materialID) {
                    ForEach(model.materials.filter { $0.materialID == item.materialID }) { version in
                        Text("v\(version.number) · \(version.created.stamp)").tag(Optional(version.id))
                    }
                }.labelsHidden().frame(width: 182).accessibilityLabel("材料版本")
                Menu("新增版本") {
                    Button("从文件…") { model.chooseFiles(update: item) }
                    Button("从文本…") { model.dialog = .text(item) }
                }.fixedSize()
            }
            Text("\(item.filename) · \(sizeLabel(item)) · \(item.source.isEmpty ? "未填写来源" : item.source)")
                .font(.callout).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
        }
    }

    @ViewBuilder private var preview: some View {
        if let failure {
            ContentUnavailableView("无法预览原件", systemImage: "exclamationmark.triangle", description: Text(failure))
        } else if let text {
            ScrollView {
                Text(verbatim: text).font(.system(size: 14, design: .monospaced)).lineSpacing(4)
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }.card()
        } else if let file {
            QuickPreview(url: file)
        } else { ProgressView("正在校验原件…") }
    }

    private func prepare() async {
        do {
            links = try model.store.references(to: item.id)
            let files = model.store.files
            let version = item
            if item.kind == .text && item.byteCount < 300_000 {
                let data = try await Task.detached { try files.read(version) }.value
                try Task.checkCancellation()
                if let value = String(data: data, encoding: .utf8) {
                    text = value
                    return
                }
            }
            let directory = FileManager.default.temporaryDirectory.appending(path: "IntentPreview-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            do {
                let target = directory.appending(path: item.filename)
                try await Task.detached { try files.copy(version, to: target) }.value
                try Task.checkCancellation()
                file = target
            } catch {
                try? FileManager.default.removeItem(at: directory)
                throw error
            }
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private func saveCopy() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "另存到此处"
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        let target = parent.appending(path: item.filename)
        let files = model.store.files
        let version = item
        model.run("保存原件副本") {
            try await Task.detached { try files.copy(version, to: target) }.value
            model.notify("已另存 \(item.filename)")
        }
    }
}

/// Quick Look only ever sees a disposable, verified copy of the file, never the content-addressed blob.
private struct QuickPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ nsView: QLPreviewView, context: Context) {}

    static func dismantleNSView(_ nsView: QLPreviewView, coordinator: ()) {
        nsView.close()
    }
}
