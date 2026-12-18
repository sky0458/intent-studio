import AppKit
import StudioCore
import SwiftUI

struct StreamTimelinePane: View {
    var pane: IntentStreamModel
    let workspace: StreamWorkspace
    let openMaterials: () -> Void
    @State private var searchOpen = false
    @State private var rename: StreamTitleEdit?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            feed
        }
        .background(StudioPalette.window)
        .accessibilityIdentifier("intent-stream-pane-" + (pane.project ?? "all"))
        .task(id: pane.query) { await pane.search() }
        .onChange(of: workspace.searchSerial) { _, _ in if workspace.activePane == pane.id { searchOpen = true } }
    }

    private var header: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Button { workspace.focus(pane) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: pane.project == nil ? "square.stack.3d.up" : "folder")
                        Text(pane.project ?? "全部项目").lineLimit(1)
                    }.font(.callout.weight(.semibold)).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .foregroundStyle(workspace.activePane == pane.id ? StudioPalette.accent : StudioPalette.primary)
                    .background(StreamLaneDragSource(interaction: workspace.pointer, source: .pane(pane.id), label: pane.project ?? "全部项目"))
                    .help("拖动分屏标题可以排序")
                Spacer(minLength: 2)
                if pane.searching { ProgressView().controlSize(.mini).accessibilityLabel("正在查找需求") }
                IconButton(searchOpen ? "关闭搜索" : "搜索项目时间轴", "magnifyingglass") {
                    workspace.focus(pane); searchOpen.toggle()
                    if !searchOpen { pane.query = "" }
                }
                if workspace.panes.count > 1 {
                    IconButton("关闭分屏（不删除项目）", "xmark") { Task { await workspace.close(pane) } }
                }
            }.padding(.horizontal, 18).frame(height: 35)
            if searchOpen {
                StudioSearchField(prompt: "搜正文、Prompt、历史或资料", text: .init(get: { pane.query }, set: { pane.query = $0; workspace.changed() }),
                                  focusSerial: workspace.searchSerial)
                    .padding(.horizontal, 15).padding(.bottom, 5)
                if pane.searchLimited && !pane.searching {
                    Button("读取该范围的完整正文与历史") { Task { await pane.search(full: true) } }
                        .buttonStyle(.borderless).font(.caption).padding(.bottom, 4)
                }
            }
        }.background(StudioPalette.rail)
    }

    private var feed: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // The metadata window is capped. Lay out its inexpensive
                // rows once so a LazyVStack estimate cannot move the real
                // native anchor; read excerpt bytes only for visible rows.
                VStack(alignment: .leading, spacing: StudioMetrics.tight) {
                    if pane.next != nil {
                        Button("载入更早的 5 条", systemImage: "arrow.up") { page(.older, proxy: proxy) }
                            .buttonStyle(.plain).font(.caption).frame(maxWidth: .infinity)
                    }
                    if pane.entries.isEmpty && pane.quick == nil {
                        if workspace.loading || pane.searching {
                            ProgressView("读取需求…").controlSize(.small).frame(maxWidth: .infinity).padding(.top, 28)
                        } else {
                            StudioEmptyNotice(title: pane.query.trimmed.isEmpty ? "写下第一条需求" : "没有匹配的需求",
                                              symbol: pane.query.trimmed.isEmpty ? "square.and.pencil" : "magnifyingglass")
                                .frame(maxWidth: .infinity).padding(.top, 24)
                        }
                    }
                    ForEach(pane.rows) { row in
                        switch row {
                        case .day(let date):
                            HStack(spacing: StudioMetrics.fine) {
                                Text(date, format: .dateTime.year().month().day().weekday()).font(.caption.weight(.semibold))
                                    .foregroundStyle(StudioPalette.secondary).accessibilityAddTraits(.isHeader)
                                Rectangle().frame(height: 1).foregroundStyle(StudioPalette.edge).accessibilityHidden(true)
                            }.padding(.vertical, 2)
                                .id(row.id)
                        case .demand(let entry):
                            VStack(spacing: 2) {
                                StreamDemandCard(entry: entry, stream: pane, rename: { rename = .init(entry: entry, title: entry.title ?? "") },
                                                 openMaterials: openMaterials)
                                if rename?.entry.id == entry.id { editTitle }
                            }.id(row.id)
                                .background(StreamViewportMarker(viewport: pane.viewport, id: row.id))
                        }
                    }
                    if pane.hasNewer {
                        Button("载入较新的 5 条", systemImage: "arrow.down") { page(.newer, proxy: proxy) }
                            .buttonStyle(.plain).font(.caption).frame(maxWidth: .infinity)
                    }
                    if pane.quick == nil && !pane.hasNewer && workspace.quickProject(for: pane) != nil {
                        Color.clear.frame(height: 34)
                            .background(StreamTimelineBlankRegion(interaction: workspace.pointer, pane: pane.id))
                            .accessibilityHidden(true)
                    }
                    Color.clear.frame(height: 1).id(StreamBookmark.end).accessibilityHidden(true)
                }.padding(.horizontal, 14).padding(.vertical, StudioMetrics.tight)
                    .frame(maxWidth: pane.editorLayout == .columns ? 1200 : 970)
                    .background(StreamViewportProbe(viewport: pane.viewport))
                    .frame(maxWidth: .infinity)
            }.workspaceScrollEdge()
                .accessibilityIdentifier("intent-stream-timeline-" + (pane.project ?? "all"))
                .task {
                    pane.viewport.paging = { page($0, proxy: proxy) }
                    pane.viewport.visible = { pane.readVisibleExcerpts($0) }
                    pane.viewport.sampled = { mark, bottom in
                        // Reaching the bottom of an older 45-row window is
                        // not the same as reaching the current timeline end.
                        let newest = bottom && !pane.hasNewer
                        if newest != pane.isAtNewest || mark?.id != pane.viewportBookmark?.id ||
                            abs((mark?.inset ?? 0) - (pane.viewportBookmark?.inset ?? 0)) > 2 {
                            pane.isAtNewest = newest
                            pane.viewportBookmark = newest ? nil : mark
                            workspace.changed()
                        }
                    }
                    target(pane.viewportBookmark.map(StreamViewport.Target.bookmark) ?? .latest, proxy: proxy)
                }
                .onChange(of: pane.anchorSerial) { _, _ in
                    guard let anchor = pane.anchor else { return }
                    if anchor == StreamBookmark.end { target(.latest, proxy: proxy) }
                    else if let bookmark = pane.viewportBookmark, anchor == "demand:" + bookmark.id {
                        target(.bookmark(bookmark), proxy: proxy)
                    } else { target(.row(anchor), proxy: proxy) }
                }
                .onDisappear {
                    pane.viewport.paging = nil; pane.viewport.sampled = nil; pane.viewport.visible = nil
                    pane.stopVisibleExcerpts()
                }
                .onChange(of: pane.mountedID) { previous, current in
                    if let current, current != previous, pane.viewport.bookmark?.id == nil {
                        target(.row("demand:" + current), proxy: proxy)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !pane.isAtNewest && pane.quick == nil {
                        Button("返回最新", systemImage: "arrow.down.to.line") { pane.showLatest() }
                            .buttonStyle(.borderedProminent).controlSize(.small).padding(10)
                    }
                }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if pane.quick != nil {
                HStack {
                    Image(systemName: "square.and.pencil")
                    Text("快速记录").lineLimit(1)
                    Spacer(minLength: 0)
                }.font(.caption).foregroundStyle(StudioPalette.secondary)
                    .padding(.horizontal, 16).frame(height: 35).background(StudioPalette.rail)
                    .accessibilityHidden(true)
            } else if workspace.quickProject(for: pane) != nil {
                Button {
                    Task { await workspace.beginQuick(pane) }
                } label: {
                    HStack {
                        Image(systemName: "square.and.pencil")
                        Text(pane.project == nil ? "快速记录到 " + (workspace.quickProject(for: pane) ?? "") : "快速记录").lineLimit(1)
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).controlSize(.small).foregroundStyle(StudioPalette.secondary)
                    .padding(.horizontal, 16).frame(height: 35).background(StudioPalette.rail)
                    .help("也可双击此分屏时间轴下方的留白").accessibilityIdentifier("intent-quick-draft")
            }
        }
    }

    private func target(_ target: StreamViewport.Target, proxy: ScrollViewProxy) {
        pane.viewport.request(target) {
            switch target {
            case .latest: proxy.scrollTo(StreamBookmark.end, anchor: .bottom)
            case .row(let id): proxy.scrollTo(id, anchor: .top)
            case .bookmark(let mark): proxy.scrollTo("demand:" + mark.id, anchor: .top)
            }
        }
    }

    private func page(_ edge: StreamViewport.Edge, proxy: ScrollViewProxy) {
        let before = pane.viewport.bookmark ?? pane.viewportBookmark
        let old = pane.entries.first?.id
        let tail = pane.entries.last?.id
        switch edge {
        case .older: pane.loadMore(maintaining: nil)
        case .newer: pane.loadNewer(maintaining: nil)
        }
        if (old != pane.entries.first?.id || tail != pane.entries.last?.id), let before,
           pane.entries.contains(where: { $0.id == before.id }) {
            target(.bookmark(before), proxy: proxy)
        }
    }

    private var editTitle: some View {
        HStack {
            TextField("可选标题", text: Binding(get: { rename?.title ?? "" }, set: { rename?.title = $0 }))
                .textFieldStyle(.roundedBorder).onSubmit(commitEdit).modifier(StreamInitialFocus())
            IconButton("保存标题", "checkmark", action: commitEdit)
            IconButton("取消标题编辑", "xmark") { rename = nil }
        }
    }

    private func commitEdit() {
        guard let edit = rename else { return }
        Task { if await workspace.setTitle(edit.title, for: edit.entry) { rename = nil } }
    }

}

private struct StreamTitleEdit {
    let entry: VaultStreamEntry
    var title: String
}
