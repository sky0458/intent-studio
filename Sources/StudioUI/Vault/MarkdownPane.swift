import AppKit
import StudioCore
import SwiftUI

struct RenderedMarkdown: Sendable {
    let document: VaultMarkdown
    let local: [String: MarkdownAsset]
    let shelf: [MarkdownReference]

    static func make(_ text: String, recent: [VaultAttachment], store: VaultStore, demand: VaultDemand) async -> Self? {
        let work = Task.detached(priority: .userInitiated) { () -> Self? in
            let document = VaultMarkdown(text)
            guard !Task.isCancelled else { return nil }
            let referencesByURL = Dictionary(grouping: document.references, by: \.href)
            let preferred = recent.flatMap { referencesByURL[$0.markdownHref] ?? [] }
            var found = Set<String>()
            let candidates = (preferred + document.references).filter {
                $0.href.hasPrefix("../../") && found.insert($0.assetKey).inserted
            }
            var local: [String: MarkdownAsset] = [:]
            var filled = 0
            for reference in candidates.prefix(64) {
                guard !Task.isCancelled else { return nil }
                // Only a bounded set of live thumbnails per document; other valid originals remain links.
                if reference.image, filled >= 16 {
                    let asLink = MarkdownReference(href: reference.href, label: reference.label, image: false)
                    local[reference.assetKey] = try? store.markdownAsset(asLink, demand: demand)
                } else if let asset = try? store.markdownAsset(reference, demand: demand) {
                    local[reference.assetKey] = asset
                    if asset.thumbnail != nil { filled += 1 }
                }
            }
            return Self(document: document, local: local, shelf: Array(candidates.prefix(32)))
        }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }
}

/// One pane owns its renderer and its original native editor. Switching views never reloads the disk draft.
struct VaultMarkdownPane: View {
    let part: VaultDocument
    let preview: Bool
    let focusRequest: Int
    @Environment(VaultSession.self) private var model
    @State private var rendered: RenderedMarkdown?

    private struct Key: Hashable {
        let session: UUID
        let revision: Int
    }

    var body: some View {
        let current = model.buffer(part)
        let selection = model.selectionID
        GeometryReader { bounds in
            VStack(spacing: 0) {
                ZStack {
                    VaultTextEditor(
                        text: current.text, caret: current.caret, caretRequest: current.caretRequest,
                        editable: !preview && model.importing != part, accessibility: part.title,
                        edited: { model.edit($0, in: part) }, selected: { model.setCaret($0, in: part) },
                        focused: { model.focus(part) }, onPaste: { files, range in
                            model.startPaste(files, at: range, into: part, selection: selection)
                        }, focusRequest: focusRequest
                    )
                    .opacity(preview ? 0 : 1)
                    .accessibilityHidden(preview)
                    .allowsHitTesting(!preview)
                    if preview {
                        if let rendered {
                            MarkdownReadingView(rendered: rendered, reveal: { model.revealMarkdown($0, selection: selection) })
                        } else { ProgressView("渲染本地 Markdown…").controlSize(.small) }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                if !preview, let rendered, !rendered.shelf.isEmpty {
                    Divider()
                    MarkdownAttachmentShelf(rendered: rendered, height: min(78, max(36, bounds.size.height * 0.33)),
                                            reveal: { model.revealMarkdown($0, selection: selection) })
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !preview, model.progress == nil, !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
            model.startPaste(urls.map(VaultImport.file), at: model.attachmentInsertion(in: part), into: part, selection: selection)
            return true
        }
        .task(id: Key(session: selection, revision: current.renderRevision)) {
            guard let store = model.store, let demand = model.demand else { return }
            // Defer background parsing until the current burst of native edits has settled.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let data = await RenderedMarkdown.make(current.text, recent: current.recentAssets, store: store, demand: demand)
            guard !Task.isCancelled, selection == model.selectionID else { return }
            rendered = data
        }
    }
}

struct HistoryMarkdownPane: View {
    let reading: PromptReading
    @Environment(VaultSession.self) private var model
    @State private var rendered: RenderedMarkdown?

    var body: some View {
        let selection = model.selectionID
        ZStack {
            if let rendered {
                MarkdownReadingView(rendered: rendered, reveal: { model.revealMarkdown($0, selection: selection) })
            } else { ProgressView("渲染历史 Markdown…").controlSize(.small) }
        }
        .task(id: reading.id) {
            rendered = nil
            guard let store = model.store, let demand = model.demand else { return }
            let data = await RenderedMarkdown.make(reading.text.value, recent: [], store: store, demand: demand)
            guard !Task.isCancelled, selection == model.selectionID else { return }
            rendered = data
        }
    }
}

private struct MarkdownAttachmentShelf: View {
    let rendered: RenderedMarkdown
    let height: CGFloat
    let reveal: (MarkdownReference) -> Void

    var body: some View {
        ScrollViewReader { guide in
            ScrollView(.horizontal) {
                HStack(spacing: 7) {
                    ForEach(rendered.shelf, id: \.assetKey) { ref in
                        let local = rendered.local[ref.assetKey]
                        Button { reveal(ref) } label: {
                            HStack(spacing: 5) {
                                if let thumbnail = local?.thumbnail {
                                    VaultPixelThumbnail(thumbnail: thumbnail, label: local?.attachment.filename ?? ref.label)
                                        .frame(width: min(86, height * 1.2), height: height - 12)
                                        .background(Color.mist, in: RoundedRectangle(cornerRadius: 5))
                                } else {
                                    Image(systemName: ref.image ? "photo" : "link").foregroundStyle(.secondary)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(local?.attachment.filename ?? ref.label).font(.caption.weight(.medium)).lineLimit(1)
                                    if ref.image && local?.thumbnail == nil {
                                        Text(local == nil ? "原件不可用" : "不可预览").font(.caption2).foregroundStyle(.secondary)
                                    }
                                }.frame(maxWidth: 110, alignment: .leading)
                            }.padding(.horizontal, 4)
                        }.buttonStyle(.plain).disabled(local == nil).help("在 Finder 显示原件").id(ref.assetKey)
                    }
                }.padding(.horizontal, 8).frame(minHeight: height)
            }
            .onChange(of: rendered.shelf.first?.assetKey) { _, first in
                if let first { guide.scrollTo(first, anchor: .leading) }
            }
        }
        .scrollIndicators(.never)
        .frame(height: height)
        .background(Color.rail)
        .accessibilityLabel("本地附件预览")
    }
}

struct MarkdownReadingView: View {
    let rendered: RenderedMarkdown
    let reveal: (MarkdownReference) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 13) {
                ForEach(rendered.document.blocks) { block in blockView(block) }
                if rendered.document.truncated {
                    Text("只预览前 2 MiB；磁盘原文未改变。").font(.caption).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(13)
        }
        .textSelection(.enabled)
    }

    @ViewBuilder private func blockView(_ block: MarkdownBlock) -> some View {
        switch block.kind {
        case .divider: Divider()
        case .heading(let level):
            flow(block.spans).font(.system(size: level == 1 ? 22 : level == 2 ? 18 : 15, weight: .semibold))
        case .item(let ordinal, let depth):
            HStack(alignment: .top, spacing: 7) {
                Text(ordinal.map { "\($0)." } ?? "•").foregroundStyle(.secondary)
                flow(block.spans)
            }.padding(.leading, CGFloat(min(depth - 1, 5)) * 11)
        case .quote:
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1).fill(Color.stroke).frame(width: 3)
                flow(block.spans).foregroundStyle(.secondary)
            }
        case .code(let language):
            VStack(alignment: .leading, spacing: 4) {
                if let language, !language.isEmpty { Text(language).font(.caption2).foregroundStyle(.secondary) }
                ScrollView(.horizontal) { Text(joined(block.spans).text).font(.system(.callout, design: .monospaced)) }
            }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.mist, in: RoundedRectangle(cornerRadius: 6))
        case .table(let header):
            let chunks = Dictionary(grouping: block.spans, by: { $0.column ?? 0 })
            HStack(alignment: .top, spacing: 9) {
                ForEach(chunks.keys.sorted(), id: \.self) { column in
                    flow(chunks[column] ?? []).font(header ? .callout.weight(.semibold) : .callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(6).background(header ? Color.mist : Color.clear)
        case .paragraph: flow(block.spans)
        }
    }

    private enum Piece {
        case text([MarkdownSpan])
        case image(MarkdownReference)
    }

    private func pieces(_ spans: [MarkdownSpan]) -> [Piece] {
        var result = [Piece]()
        var text = [MarkdownSpan]()
        for span in spans {
            if let ref = span.reference, ref.image {
                if !text.isEmpty { result.append(.text(text)); text = [] }
                result.append(.image(ref))
            } else { text.append(span) }
        }
        if !text.isEmpty { result.append(.text(text)) }
        return result
    }

    private func flow(_ spans: [MarkdownSpan]) -> some View {
        let parts = pieces(spans)
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(parts.indices, id: \.self) { index in
                switch parts[index] {
                case .text(let spans): richText(spans)
                case .image(let reference): image(reference)
                }
            }
        }
    }

    private func richText(_ spans: [MarkdownSpan]) -> some View {
        let result = joined(spans)
        return Text(result.text)
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "intent-studio-preview", let index = Int(url.host ?? ""),
                      result.links.indices.contains(index) else { return .discarded }
                reveal(result.links[index])
                return .handled
            })
    }

    private func joined(_ spans: [MarkdownSpan]) -> (text: AttributedString, links: [MarkdownReference]) {
        var result = AttributedString()
        var links = [MarkdownReference]()
        for span in spans {
            var text = span.text
            if let reference = span.reference {
                if let original = rendered.local[reference.assetKey] {
                    if text.characters.isEmpty { text = AttributedString(original.attachment.filename) }
                    text.link = URL(string: "intent-studio-preview://\(links.count)")
                    links.append(reference)
                } else {
                    // Even Markdown autolinks from untrusted user text are display-only.
                    text.link = nil
                    text.foregroundColor = .secondary
                }
            }
            result.append(text)
        }
        return (result, links)
    }

    @ViewBuilder private func image(_ ref: MarkdownReference) -> some View {
        if let asset = rendered.local[ref.assetKey], let pixels = asset.thumbnail {
            let ratio = CGFloat(pixels.width) / CGFloat(pixels.height)
            VStack(alignment: .leading, spacing: 4) {
                VaultPixelThumbnail(thumbnail: pixels, label: asset.attachment.filename)
                    .frame(height: min(340, max(64, 530 / max(0.1, ratio))))
                    .frame(maxWidth: .infinity)
                    .background(Color.mist, in: RoundedRectangle(cornerRadius: 6))
                Text(ref.label.isEmpty ? asset.attachment.filename : ref.label).font(.caption).foregroundStyle(.secondary)
            }
        } else if let asset = rendered.local[ref.assetKey] {
            Button { reveal(ref) } label: { Label("\(asset.attachment.filename) · 不可预览", systemImage: "photo") }
                .buttonStyle(.link)
        } else {
            Label(ref.label.isEmpty ? "图片未加载" : "\(ref.label) · 图片未加载", systemImage: "photo")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct VaultPixelThumbnail: NSViewRepresentable {
    let thumbnail: CGImage
    let label: String

    final class PixelView: NSImageView {
        var decoded: CGImage?
    }

    func makeNSView(context: Context) -> PixelView {
        let view = PixelView()
        view.imageScaling = .scaleProportionallyUpOrDown
        return view
    }

    func updateNSView(_ view: PixelView, context: Context) {
        view.setAccessibilityLabel(label)
        view.setAccessibilityIdentifier("markdown-rendered-image")
        if view.decoded !== thumbnail {
            view.decoded = thumbnail
            view.image = NSImage(cgImage: thumbnail, size: .zero)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PixelView, context: Context) -> CGSize? {
        let width = proposal.width ?? min(530, CGFloat(thumbnail.width))
        let height = proposal.height ?? width * CGFloat(thumbnail.height) / CGFloat(thumbnail.width)
        return CGSize(width: width, height: height)
    }
}

struct RawMaterialThumbnail: View {
    let file: VaultAttachment
    @Environment(VaultSession.self) private var model
    @State private var loaded: MarkdownAsset?
    @State private var finished = false

    var body: some View {
        ZStack {
            if let image = loaded?.thumbnail {
                VaultPixelThumbnail(thumbnail: image, label: file.filename)
            } else {
                Text(finished ? "原图不可预览" : "读取本地图像…").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity).frame(height: 58)
        .background(Color.mist, in: RoundedRectangle(cornerRadius: 6))
        .task(id: file.id) {
            guard let store = model.store, let demand = model.demand else { return }
            let ref = MarkdownReference(href: file.markdownHref, label: file.filename, image: true)
            let transfer = Task.detached(priority: .userInitiated) { try? store.markdownAsset(ref, demand: demand) }
            let preview = await withTaskCancellationHandler { await transfer.value } onCancel: { transfer.cancel() }
            guard !Task.isCancelled else { return }
            loaded = preview
            finished = true
        }
    }
}
