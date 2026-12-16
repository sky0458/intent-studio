import SwiftUI
import StudioCore

struct CollaborationView: View {
    @Environment(StudioSession.self) private var model

    var body: some View {
        if let active = model.activeHandoff {
            HStack(spacing: 0) {
                timeline.frame(width: 192).background(Color.rail)
                Divider()
                detail(active).id(active.id)
            }
        } else {
            ContentUnavailableView {
                Label("还没有交接记录", systemImage: "arrow.triangle.branch")
            } description: {
                Text("选择一个历史版本，编译并检查准备交付的请求。外部获得结果后，可手动登记并摘录回工作稿。")
            } actions: {
                if let revision = model.selectedRevision ?? model.history.first {
                    Button("从 V\(revision.number) 编译交接") { model.dialog = .collaboration(.prepare(revision)) }
                        .buttonStyle(.borderedProminent)
                    Button("选择其他版本") { model.show(.history) }
                } else { Button("先保存一个版本") { model.show(.draft) } }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var timeline: some View {
        VStack(alignment: .leading, spacing: 7) {
            Heading(label: "交接记录", count: model.handoffList.count).padding(.horizontal, 10).padding(.top, 13)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(model.handoffList) { item in
                        Button {
                            model.attempt { try model.showHandoffs(runID: item.id) }
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("V\(item.revisionNumber) · \(item.purpose.label)").font(.headline)
                                Text(item.created.stamp).font(.caption).foregroundStyle(.secondary)
                                if !item.focus.isEmpty { Text(item.focus).font(.caption).lineLimit(2) }
                            }.railItem(item.id == model.activeHandoff?.id)
                        }.buttonStyle(.plain)
                    }
                }.padding(.horizontal, 7)
            }
            Button("从历史版本编译…") { model.show(.history) }.buttonStyle(.borderless).padding(10)
        }
    }

    private func detail(_ run: HandoffRun) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("V\(run.manifest.revisionNumber) · \(run.manifest.purpose.label)").font(.title3.bold())
                Spacer()
                Button("复制请求") { model.copyHandoff(run) }
                Button("导出交接包") { model.exportHandoff(run) }
                Button("登记结果") { model.dialog = .collaboration(.receipt(run.id)) }
                    .buttonStyle(.borderedProminent)
            }
            HStack(spacing: 6) {
                Chip("本地准备记录")
                Text("没有自动发送；请求中的附件需在外部界面手动选择。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    DisclosureGroup("准确请求 · \(run.manifest.attachmentCount) 份附带原件") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("SHA-256 \(run.manifest.requestSHA256)")
                                .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                            ForEach(run.manifest.materials) { item in
                                Label(item.material.displayName + (item.attachmentPath == nil ? " · 不附原件" : " · 交接包附原件"),
                                      systemImage: item.material.kind.symbol).font(.callout)
                            }
                            LiteralBody(value: run.request)
                        }.padding(.top, 10)
                    }.card()
                    receipts(run)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(14)
    }

    @ViewBuilder private func receipts(_ run: HandoffRun) -> some View {
        @Bindable var session = model
        Heading(label: "外部结果", count: model.handoffReceipts.count)
        if let result = model.activeReceipt {
            if model.handoffReceipts.count > 1 {
                Picker("结果", selection: $session.receiptID) {
                    ForEach(model.handoffReceipts) { item in
                        Text("\(item.source) · \(item.created.stamp)").tag(Optional(item.id))
                    }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    Text(result.source).font(.headline)
                    Text(result.created.stamp).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    let adopted = model.isAdopted(result.id)
                    Button(adopted ? "已摘录到工作稿" : "摘录到工作稿") {
                        model.dialog = .collaboration(.adopt(result))
                    }.disabled(adopted)
                }
                Chip("人工登记", color: .secondary)
                if !result.reference.isEmpty { Text(verbatim: result.reference).foregroundStyle(.secondary).textSelection(.enabled) }
                Text(result.sentInput.label).font(.callout).foregroundStyle(.secondary)
                if let digest = result.sentTextSHA256 {
                    Text("输入 SHA-256 \(digest)").font(.caption.monospaced()).textSelection(.enabled)
                }
                if let input = result.sentText ?? (result.sentInput == .matchesPrepared ? run.request : nil) {
                    DisclosureGroup("查看登记的输入文本") { LiteralBody(value: input).padding(.vertical, 6) }
                }
                if !result.observedTools.isEmpty {
                    DisclosureGroup("查看登记的工具记录（仅文本）") {
                        LiteralBody(value: result.observedTools).padding(.vertical, 6)
                    }
                }
                Divider()
                LiteralBody(value: result.result)
            }.card()
        } else {
            Text("尚未登记外部结果。你可在外部工具得到结果后，将已观察到的输入和输出带回这里。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
