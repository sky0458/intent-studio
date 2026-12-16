import SwiftUI
import StudioCore

struct HistoryView: View {
    @Environment(StudioSession.self) private var model

    var body: some View {
        if let revision = model.selectedRevision {
            VStack(spacing: 0) {
                controls(revision)
                Divider()
                HStack(spacing: 0) {
                    timeline.frame(width: 173)
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            metadata(revision)
                            Divider()
                            if let previous = model.history.first(where: { $0.id == model.comparisonID }) {
                                Differences(before: previous, after: revision, catalog: model.catalog)
                            } else {
                                ReadBlock(title: "需求草稿", text: revision.content.draft, markdown: false)
                                Divider()
                                ReadBlock(title: "Prompt", text: revision.content.prompt, markdown: false)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(20)
                    }.id(revision.id)
                    if model.comparisonID == nil {
                        Divider()
                        Inspector(content: revision.content, editable: false).id(revision.id)
                    }
                }
            }
        } else {
            ContentUnavailableView {
                Label("还没有保存版本", systemImage: "square.stack.3d.up")
            } description: {
                Text("工作稿会自动保存。按 ⌘S 可保留当前材料版本和思考。")
            } actions: {
                Button("返回工作稿") { model.show(.draft) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func controls(_ revision: Revision) -> some View {
        @Bindable var session = model
        return HStack(spacing: 11) {
            Picker("对比起点", selection: $session.comparisonID) {
                Text("查看原文").tag(UUID?.none)
                ForEach(model.history.filter { $0.id != revision.id }) { item in
                    Text("对比 V\(item.number) → V\(revision.number)").tag(Optional(item.id))
                }
            }.labelsHidden().frame(width: 160).disabled(model.history.count < 2)
            Spacer()
            IconButton("复制此版上下文文本", "doc.on.doc") { model.copyContext(revision.content) }
            Button("设为正式基线") { model.dialog = .baseline(revision) }.disabled(revision.id == model.current?.baselineID)
            Button("从此版继续") { model.dialog = .resume(revision) }
            Button { model.dialog = .collaboration(.prepare(revision)) } label: {
                Label("编译交接", systemImage: "square.and.arrow.up")
            }.buttonStyle(.borderedProminent)
        }.frame(height: 47).padding(.horizontal, 16)
    }

    private var timeline: some View {
        ScrollView {
            LazyVStack(spacing: 5) {
                ForEach(model.history) { version in
                    Button {
                        model.comparisonID = nil
                        model.revisionID = version.id
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("V\(version.number)").font(.headline)
                                if let parent = model.history.first(where: { $0.id == version.parentID }) {
                                    Text("← V\(parent.number)").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if version.id == model.current?.baselineID {
                                    Image(systemName: "checkmark.seal.fill").foregroundStyle(.green).help("正式基线")
                                }
                            }
                            Text(version.reason).lineLimit(3)
                            Text(version.created.stamp).font(.caption2).foregroundStyle(.secondary)
                        }.railItem(version.id == model.revisionID)
                    }.buttonStyle(.plain)
                }
            }.padding(9)
        }.background(Color.rail)
    }

    private func metadata(_ revision: Revision) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Chip("V\(revision.number)")
                if model.current?.baselineID == revision.id { Chip("正式基线", color: .green) }
                Text("只读").font(.caption).foregroundStyle(.secondary)
            }
            Text(revision.title).font(.title2.bold()).textSelection(.enabled)
            Text(revision.reason).textSelection(.enabled)
            Text("\(revision.project) · \(revision.author) · \(revision.created.stamp)").font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct Differences: View {
    let before: Revision
    let after: Revision
    let catalog: [UUID: MaterialVersion]

    var body: some View {
        let diff = Comparison(before, after, catalog: catalog)
        VStack(alignment: .leading, spacing: 17) {
            Text("V\(before.number) → V\(after.number)").font(.title3.bold())
            Text("变更原因：\(before.reason) → \(after.reason)").foregroundStyle(.secondary)
            if diff.sections.isEmpty && diff.materials.isEmpty {
                Text("正文、讨论、决策与材料引用没有变化。").foregroundStyle(.secondary)
            }
            ForEach(diff.materials.indices, id: \.self) { index in
                let item = diff.materials[index]
                HStack {
                    Image(systemName: "paperclip")
                    Text(item.before).foregroundStyle(.red)
                    Image(systemName: "arrow.right")
                    Text(item.after).foregroundStyle(.green)
                }.textSelection(.enabled)
            }
            ForEach(diff.sections.indices, id: \.self) { index in
                let section = diff.sections[index]
                VStack(alignment: .leading, spacing: 5) {
                    Text(section.title).font(.headline).padding(.bottom, 6)
                    ForEach(section.lines.indices, id: \.self) { i in
                        let line = section.lines[i]
                        Text(verbatim: line).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                            .foregroundStyle(line.hasPrefix("+ ") ? Color.green : line.hasPrefix("− ") ? Color.red : .secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.card()
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
