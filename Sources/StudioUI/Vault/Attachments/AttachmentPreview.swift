import AppKit
import AVKit
import ImageIO
import MarkdownEngine
import PDFKit
import QuickLookUI
import StudioCore
import SwiftUI
import UniformTypeIdentifiers

/// Verified input streams are published into a disposable directory for native frameworks
/// that only accept filesystem URLs. The original path cannot be swapped under Quick Look.
final class AttachmentPreviewLease: @unchecked Sendable {
    let directory: URL
    let url: URL
    let identity: AttachmentContentID
    init(info: AttachmentInfo, reference: MarkdownReference, vault: VaultStore, demand: VaultDemand,
         limit: Int64 = 256 * 1024 * 1024) throws {
        guard info.bytes <= limit else {
            throw VaultError.invalid("原件超过快速预览预算。可以用系统应用打开原件。")
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "IntentStudio-Preview-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        self.directory = root
        self.url = root.appending(path: info.attachment.filename)
        do { identity = try vault.exportAttachment(reference, demand: demand, to: url, limit: limit, expecting: info.contentID) }
        catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }
    deinit { try? FileManager.default.removeItem(at: directory) }
}

final class PreviewPDFDocument: @unchecked Sendable {
    let pdf: PDFDocument
    init(_ bytes: Data) throws {
        guard let pdf = PDFDocument(data: bytes), pdf.pageCount > 0, !pdf.isLocked else {
            throw VaultError.invalid("PDF 已损坏、受密码保护或没有可预览页。")
        }
        self.pdf = pdf
    }
}

enum AttachmentPreviewContent: Sendable {
    case picture(CGImage, width: Int, height: Int)
    case pdf(PreviewPDFDocument)
    case text(String, truncated: Bool)
    case table(PreviewTable)
    case workbook(WorkbookPreview)
    case quickLook(AttachmentPreviewLease)
    case player(AttachmentPreviewLease)
    case file
}

enum AttachmentPreviewProvider {
    static func load(_ info: AttachmentInfo, reference: MarkdownReference, vault: VaultStore,
                     demand: VaultDemand) throws -> AttachmentPreviewContent {
        try Task.checkCancellation()
        switch info.kind {
        case .image:
            let image = try vault.originalImage(reference, demand: demand)
            let metadata = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithData(image.bytes as CFData, metadata) else { throw VaultError.missing }
            try Task.checkCancellation()
            let full = image.width * image.height <= 16_000_000
            let options = [kCGImageSourceThumbnailMaxPixelSize: 3072, kCGImageSourceCreateThumbnailFromImageAlways: true,
                           kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            let result = full ? CGImageSourceCreateImageAtIndex(source, 0, metadata) : CGImageSourceCreateThumbnailAtIndex(source, 0, options)
            guard let result else { throw VaultError.damaged(info.attachment.filename) }
            return .picture(result, width: image.width, height: image.height)
        case .pdf:
            return .pdf(try PreviewPDFDocument(vault.readAttachment(reference, demand: demand, limit: 48 * 1024 * 1024)))
        case .text:
            let maximum = 128 * 1024
            let bytes = try vault.readAttachment(reference, demand: demand, limit: maximum, prefix: true)
            let text = String(decoding: bytes, as: UTF8.self)
            guard !text.utf8.contains(0) else { throw VaultError.invalid("这个文本文件不是可预览的 UTF-8 文本。") }
            let lines = text.split(separator: "\n", maxSplits: 480, omittingEmptySubsequences: false)
            return .text(lines.prefix(480).joined(separator: "\n"), truncated: info.bytes > bytes.count || lines.count > 480)
        case .table where ["csv", "tsv"].contains(info.url.pathExtension.lowercased()):
            let bytes = try vault.readAttachment(reference, demand: demand, limit: 128 * 1024, prefix: true)
            return .table(try PreviewTable(bytes, delimiter: info.url.pathExtension.lowercased() == "tsv" ? "\t" : ",",
                                           limited: info.bytes > bytes.count))
        case .table where info.url.pathExtension.lowercased() == "xlsx" && info.bytes <= WorkbookPreview.compressedLimit:
            do {
                let data = try vault.readAttachment(reference, demand: demand, limit: WorkbookPreview.compressedLimit)
                return .workbook(try WorkbookPreview(data))
            } catch is CancellationError { throw CancellationError() }
            catch {
                return .quickLook(try AttachmentPreviewLease(info: info, reference: reference, vault: vault, demand: demand))
            }
        case .table, .office:
            return .quickLook(try AttachmentPreviewLease(info: info, reference: reference, vault: vault, demand: demand))
        case .audio, .video:
            return .player(try AttachmentPreviewLease(info: info, reference: reference, vault: vault, demand: demand))
        case .file where supportsSystemPreview(info.url):
            return .quickLook(try AttachmentPreviewLease(info: info, reference: reference, vault: vault, demand: demand))
        case .archive, .file:
            return .file
        }
    }

    static func supportsSystemPreview(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension), !type.isDynamic, type != .data,
              type.conforms(to: .data) else { return false }
        let blocked: [UTType] = [.executable, .application, .bundle, .script, .diskImage, .archive, .html, .internetLocation]
        return !blocked.contains(where: { type.conforms(to: $0) })
    }
}

/// Bounded CSV/TSV, including traditional quoted records and quoted newlines.
/// Incomplete tails from a bounded read are omitted, never mistaken for complete records.
struct PreviewTable: Sendable {
    let rows: [[String]]
    let truncated: Bool

    init(rows: [[String]], truncated: Bool) {
        self.rows = rows; self.truncated = truncated
    }

    init(_ bytes: Data, delimiter: Character, limited: Bool = false) throws {
        let raw = String(decoding: bytes, as: UTF8.self)
        guard !raw.utf8.contains(0) else { throw VaultError.invalid("不是可读取的 CSV/TSV。") }
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var records: [[String]] = [], row: [String] = [], field = "", quote = false, cut = limited
        var input = text[...]
        if input.first == "\u{FEFF}" { input.removeFirst() }
        var consumed = 0
        func endField() {
            if row.count < 24 { row.append(field) } else { cut = true }
            field.removeAll(keepingCapacity: true)
            consumed = 0
        }
        while let char = input.popFirst() {
            if records.count >= 100 { cut = true; break }
            if quote {
                if char == "\"" {
                    if input.first == "\"" { input.removeFirst(); if consumed < 4096 { field.append("\""); consumed += 1 } else { cut = true } }
                    else { quote = false }
                } else if consumed < 4096 { field.append(char); consumed += 1 } else { cut = true }
            } else if char == delimiter {
                endField()
            } else if char == "\n" {
                endField(); records.append(row); row.removeAll(keepingCapacity: true)
            } else if char == "\"", field.isEmpty {
                quote = true
            } else if consumed < 4096 {
                field.append(char); consumed += 1
            } else { cut = true }
        }
        if !quote, !limited, records.count < 100, !row.isEmpty || !field.isEmpty {
            endField(); records.append(row)
        } else if quote && !limited && !cut { throw VaultError.invalid("表格包含没有闭合的引号。") }
        rows = records
        truncated = cut
    }

    static func serialized(_ rows: [[String]], delimiter: String) -> String {
        rows.map { row in row.map { cell in
            guard cell.contains(delimiter) || cell.contains("\n") || cell.contains("\r") || cell.contains("\"") else { return cell }
            return "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }.joined(separator: delimiter) }.joined(separator: "\n")
    }
}

@MainActor
struct AttachmentPreviewContext {
    let vault: VaultStore
    let demand: VaultDemand
    let current: () -> Bool
    let reveal: (MarkdownReference) -> Void
    let open: (MarkdownReference) -> Void
    let copy: (MarkdownLinkEvent, Bool) -> Void
    let error: (String) -> Void
}

struct AttachmentPreview: View {
    let request: AttachmentPreviewRequest
    let context: AttachmentPreviewContext
    @Environment(\.dismiss) private var dismiss
    @State private var index: Int
    @State private var content: AttachmentPreviewContent?
    @State private var facts: AttachmentInfo?
    @State private var error: String?
    @State private var fit = true
    @State private var zoom = 1.0
    @State private var pan = CGSize.zero
    @GestureState private var drag = CGSize.zero
    @GestureState private var magnification: CGFloat = 1
    @State private var fullscreen: StillFullscreenWindow?
    @State private var copyTask: Task<Void, Never>?

    init(request: AttachmentPreviewRequest, context: AttachmentPreviewContext) {
        self.request = request; self.context = context
        _index = State(initialValue: request.start)
    }

    init(request: AttachmentPreviewRequest, controller: AttachmentInteraction) {
        let selection = controller.selection
        self.init(request: request, context: .init(vault: controller.vault, demand: controller.demand,
            current: { [weak controller] in controller?.current == true },
            reveal: { [weak controller] in controller?.session?.revealMarkdown($0, selection: selection) },
            open: { [weak controller] in controller?.session?.openMarkdown($0, selection: selection) },
            copy: { [weak controller] link, images in controller?.copy([link], board: .general, images: images) },
            error: { [weak controller] in controller?.session?.error = $0 }))
    }

    private var link: MarkdownLinkEvent { request.links[index] }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(link.title).font(.headline).lineLimit(1)
                    if let facts { Text(ByteCountFormatter.string(fromByteCount: facts.bytes, countStyle: .file)).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if request.links.count > 1 {
                    Button("上一张", systemImage: "chevron.left") { index -= 1 }.labelStyle(.iconOnly).disabled(index == 0)
                    Text("\(index + 1)/\(request.links.count)").font(.caption.monospacedDigit())
                    Button("下一张", systemImage: "chevron.right") { index += 1 }.labelStyle(.iconOnly).disabled(index + 1 == request.links.count)
                }
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(StudioMetrics.regular).background(StudioPalette.rail)
            Divider()
            stage.frame(maxWidth: .infinity, maxHeight: .infinity).background(StudioPalette.canvas)
            Divider()
            HStack {
                Button("在 Finder 中显示") { context.reveal(link.reference) }
                Button("打开原件") { context.open(link.reference) }
                Spacer()
                if link.image {
                    Button("复制原图") { context.copy(link, true) }.disabled(facts == nil)
                }
                Button("复制原始文件") { context.copy(link, false) }.disabled(facts == nil)
            }.padding(StudioMetrics.regular).background(StudioPalette.rail)
        }.frame(minWidth: 590, idealWidth: 820, minHeight: 410, idealHeight: 650)
            .task(id: index) {
                copyTask?.cancel()
                content = nil; facts = nil; error = nil; fit = true; zoom = 1; pan = .zero
                let reference = link.reference, vault = context.vault, demand = context.demand
                let work = Task.detached {
                    let info = try vault.attachmentInfo(reference, demand: demand)
                    let content = try AttachmentPreviewProvider.load(info, reference: reference, vault: vault, demand: demand)
                    return (info, content)
                }
                do {
                    let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                    guard !Task.isCancelled, context.current() else { return }
                    facts = result.0; content = result.1
                } catch is CancellationError {}
                catch {
                    guard !Task.isCancelled, context.current() else { return }
                    self.error = error.localizedDescription
                }
            }
            .onDisappear { fullscreen?.close(); fullscreen = nil; copyTask?.cancel() }
    }

    @ViewBuilder private var stage: some View {
        if let content {
            switch content {
            case .picture(let pixels, let width, let height):
                GeometryReader { bounds in
                    let scale = fit ? max(0.02, min(1, min((bounds.size.width - 18) / CGFloat(width),
                                                        (bounds.size.height - 18) / CGFloat(height)))) : 1
                    let size = min(8, max(0.1, zoom * magnification))
                    Image(decorative: pixels, scale: 1).resizable().scaledToFit()
                        .frame(width: CGFloat(width) * scale * size, height: CGFloat(height) * scale * size)
                        .offset(x: pan.width + drag.width, y: pan.height + drag.height)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                        .gesture(DragGesture().updating($drag) { value, state, _ in state = value.translation }
                            .onEnded { pan.width += $0.translation.width; pan.height += $0.translation.height })
                        .simultaneousGesture(MagnifyGesture().updating($magnification) { value, state, _ in
                            state = value.magnification
                        }.onEnded { zoom = min(8, max(0.1, zoom * $0.magnification)) })
                        .background(WheelZoom { delta in zoom = min(8, max(0.1, zoom * exp(delta * 0.012))) })
                        .accessibilityLabel("\(link.title) · \(width) × \(height)")
                }
                .overlay(alignment: .bottom) {
                    pictureControls(pixels: pixels, width: width, height: height)
                        .padding(.bottom, StudioMetrics.regular)
                }
            case .pdf(let document):
                StatefulPDFPreview(doc: document)
            case .text(let value, let truncated):
                CodeAttachmentPreview(text: value, suffix: facts?.url.pathExtension, truncated: truncated, copyFull: copyText)
            case .table(let table):
                TableAttachmentPreview(table: table)
            case .workbook(let workbook):
                WorkbookAttachmentPreview(workbook: workbook)
            case .quickLook(let url):
                NativeQuickLook(lease: url)
            case .player(let lease):
                MediaAttachmentPreview(lease: lease, video: facts?.kind == .video)
            case .file:
                StudioEmptyNotice(title: facts?.kind == .archive ? "压缩归档" : "文件原件", symbol: facts?.kind == .archive ? "archivebox" : "doc",
                                  detail: "可复制或用系统应用打开原件；工作台不会自动运行或解压。")
            }
        } else if let error {
            StudioEmptyNotice(title: "不能快速预览", symbol: "exclamationmark.triangle", detail: error, warning: true)
        } else {
            ProgressView("读取本地原件…")
        }
    }

    private func pictureControls(pixels: CGImage, width: Int, height: Int) -> some View {
        let sampled = pixels.width != width || pixels.height != height
        return HStack(spacing: StudioMetrics.fine) {
            IconButton("缩小", "minus.magnifyingglass") { zoom = max(0.1, zoom / 1.25) }
            IconButton("放大", "plus.magnifyingglass") { zoom = min(8, zoom * 1.25) }
            Button("适合窗口") { fit = true; zoom = 1; pan = .zero }.buttonStyle(.borderless)
            Button("100%") { fit = false; zoom = 1; pan = .zero }.buttonStyle(.borderless)
                .disabled(sampled)
                .help(sampled ? "这张原图较大，预览经过采样；复制的是原图。" : "按原始分辨率查看")
            Divider().frame(height: 16)
            IconButton("全屏预览", "arrow.up.left.and.arrow.down.right") {
                fullscreen?.close()
                fullscreen = StillFullscreenWindow(pixels)
                fullscreen?.makeKeyAndOrderFront(nil)
            }
        }.padding(.horizontal, StudioMetrics.tight).padding(.vertical, 3)
            .modifier(StudioFloatingSurface())
            .accessibilityElement(children: .contain).accessibilityLabel("图片预览工具栏")
    }

    private func copyText() {
        let vault = context.vault, demand = context.demand, reference = link.reference
        let board = NSPasteboard.general, revision = board.changeCount
        copyTask?.cancel()
        copyTask = Task {
            let worker = Task.detached {
                String(decoding: try vault.readAttachment(reference, demand: demand, limit: 8 * 1024 * 1024), as: UTF8.self)
            }
            do {
                let text = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard !Task.isCancelled, context.current(), board.changeCount == revision else { return }
                AttachmentClipboard.copyText(text, to: board)
            } catch is CancellationError {}
            catch { if !Task.isCancelled, context.current() { context.error(error.localizedDescription) } }
        }
    }
}

private final class StillFullscreenWindow: NSWindow {
    init(_ image: CGImage) {
        let screen = NSScreen.main
        super.init(contentRect: screen?.frame ?? NSRect(x: 50, y: 50, width: 850, height: 600),
                   styleMask: [.borderless], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        backgroundColor = .black
        level = .floating
        let view = NSImageView(image: NSImage(cgImage: image, size: .zero))
        view.imageScaling = .scaleProportionallyUpOrDown
        view.imageAlignment = .alignCenter
        contentView = view
    }
    override var canBecomeKey: Bool { true }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { close() } else { super.keyDown(with: event) }
    }
}

private struct WheelZoom: NSViewRepresentable {
    let update: (CGFloat) -> Void
    func makeNSView(context: Context) -> Tracking { Tracking() }
    func updateNSView(_ nsView: Tracking, context: Context) { nsView.zoom = update }
    final class Tracking: NSView {
        var zoom: ((CGFloat) -> Void)?
        var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            if window != nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                    guard let self, let window, event.window === window, bounds.contains(convert(event.locationInWindow, from: nil)) else { return event }
                    zoom?(event.scrollingDeltaY)
                    return nil
                }
            }
        }
    }
}

private struct StatefulPDFPreview: View {
    let doc: PreviewPDFDocument
    @State private var page = 1
    @State private var pageEntry = "1"
    @State private var thumbnails = true
    @State private var zoom: CGFloat? = nil
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: StudioMetrics.tight) {
                IconButton("缩略图", "rectangle.leftthird.inset.filled") { thumbnails.toggle() }
                Spacer()
                IconButton("上一页", "chevron.left") { page -= 1 }.disabled(page <= 1)
                TextField("页码", text: $pageEntry).textFieldStyle(.roundedBorder).frame(width: 46)
                    .multilineTextAlignment(.trailing).accessibilityLabel("PDF 页码")
                    .onSubmit {
                        page = Int(pageEntry).map { min(doc.pdf.pageCount, max(1, $0)) } ?? page
                        pageEntry = String(page)
                    }.onChange(of: page) { _, page in pageEntry = String(page) }
                Text("/ \(doc.pdf.pageCount)").monospacedDigit().foregroundStyle(StudioPalette.secondary)
                IconButton("下一页", "chevron.right") { page += 1 }.disabled(page >= doc.pdf.pageCount)
                Spacer()
                IconButton("缩小 PDF", "minus.magnifyingglass") { zoom = max(0.2, (zoom ?? 1) / 1.2) }
                IconButton("放大 PDF", "plus.magnifyingglass") { zoom = min(5, (zoom ?? 1) * 1.2) }
            }.padding(.horizontal, StudioMetrics.tight).frame(height: StudioMetrics.control)
                .background(StudioPalette.rail)
            Divider()
            PDFPane(doc: doc, page: $page, zoom: zoom, showThumbnails: thumbnails)
        }
    }
}

private struct PDFPane: NSViewRepresentable {
    let doc: PreviewPDFDocument
    @Binding var page: Int
    let zoom: CGFloat?
    let showThumbnails: Bool

    @MainActor final class Layout: NSView {
        let pdf = PDFView()
        let thumbnails = PDFThumbnailView()
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            pdf.displayMode = .singlePageContinuous
            pdf.autoScales = true
            thumbnails.pdfView = pdf
            thumbnails.thumbnailSize = NSSize(width: 74, height: 92)
            thumbnails.setAccessibilityLabel("PDF 缩略图")
            addSubview(pdf)
            addSubview(thumbnails)
        }
        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout()
            let sidebar: CGFloat = thumbnails.isHidden ? 0 : 102
            thumbnails.frame = NSRect(x: bounds.minX, y: bounds.minY, width: sidebar, height: bounds.height)
            pdf.frame = NSRect(x: bounds.minX + sidebar, y: bounds.minY,
                               width: max(0, bounds.width - sidebar), height: bounds.height)
        }
    }

    @MainActor final class Coordinator: NSObject {
        var changed: ((Int) -> Void)?
        var appliedZoom: CGFloat?
        var commandedPage = 1

        @objc func pageChanged(_ event: Notification) {
            guard let view = event.object as? PDFView, let current = view.currentPage,
                  let document = view.document else { return }
            let actual = document.index(for: current) + 1
            guard actual != commandedPage else { return }
            commandedPage = actual
            DispatchQueue.main.async { [weak self] in
                if let self, commandedPage == actual { changed?(actual) }
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> Layout {
        let view = Layout(frame: .zero)
        view.pdf.document = doc.pdf
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.pageChanged(_:)),
                                               name: .PDFViewPageChanged, object: view.pdf)
        return view
    }
    func updateNSView(_ layout: Layout, context: Context) {
        let view = layout.pdf
        let coordinator = context.coordinator
        coordinator.changed = { next in if page != next { page = next } }
        if view.document !== doc.pdf { view.document = doc.pdf }
        if layout.thumbnails.isHidden == showThumbnails {
            layout.thumbnails.isHidden = !showThumbnails
            layout.needsLayout = true
        }
        if coordinator.commandedPage != page, let pdfPage = doc.pdf.page(at: page - 1) {
            coordinator.commandedPage = page
            if view.currentPage !== pdfPage { view.go(to: pdfPage) }
        }
        if let zoom, coordinator.appliedZoom != zoom {
            coordinator.appliedZoom = zoom
            view.scaleFactor = max(view.minScaleFactor, min(zoom, view.maxScaleFactor))
        }
    }

    static func dismantleNSView(_ view: Layout, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator, name: .PDFViewPageChanged, object: view.pdf)
        coordinator.changed = nil
        view.thumbnails.pdfView = nil
        view.pdf.document = nil
    }
}

private struct NativeQuickLook: NSViewRepresentable {
    let lease: AttachmentPreviewLease
    final class Item: NSObject, QLPreviewItem {
        let lease: AttachmentPreviewLease
        init(_ lease: AttachmentPreviewLease) { self.lease = lease }
        var previewItemURL: URL? { lease.url }
    }
    final class Coordinator { var item: Item? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> QLPreviewView { QLPreviewView(frame: .zero, style: .normal) }
    func updateNSView(_ view: QLPreviewView, context: Context) {
        if context.coordinator.item?.lease.url != lease.url {
            context.coordinator.item = Item(lease)
            view.previewItem = context.coordinator.item
        }
    }
    static func dismantleNSView(_ view: QLPreviewView, coordinator: Coordinator) {
        view.previewItem = nil
        coordinator.item = nil
    }
}

/// One allocated AVPlayerItem at a time, including paused previews. Leaving one
/// pane frees its decoder; deliberately returning to it resumes its saved time.
@MainActor final class AttachmentMediaPlayback {
    private static weak var active: AttachmentMediaPlayback?
    let player = AVPlayer()
    private var position = CMTime.zero
    private(set) var lease: AttachmentPreviewLease?
    private var asset: AVURLAsset?

    func prepare(_ lease: AttachmentPreviewLease) -> AVURLAsset {
        if self.lease?.url != lease.url {
            unload(remember: false)
            self.lease = lease
            asset = AVURLAsset(url: lease.url)
            position = .zero
        }
        let asset = asset ?? AVURLAsset(url: lease.url)
        self.asset = asset
        Self.active?.unload(remember: true, except: self)
        Self.active = self
        if player.currentItem == nil {
            player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
            if position.isNumeric, position.seconds > 0 { player.seek(to: position) }
        }
        return asset
    }

    func play(at rate: Float) {
        guard let lease else { return }
        _ = prepare(lease)
        if let end = player.currentItem?.duration.seconds, end.isFinite, player.currentTime().seconds >= end {
            player.seek(to: .zero)
        }
        player.rate = rate
    }

    func suspend() { unload(remember: true) }

    func close() {
        unload(remember: false)
        lease = nil; asset = nil; position = .zero
        if Self.active === self { Self.active = nil }
    }

    private func unload(remember: Bool, except next: AttachmentMediaPlayback? = nil) {
        guard self !== next else { return }
        player.pause()
        if remember, player.currentItem != nil {
            let clock = player.currentTime()
            if clock.isNumeric { position = clock }
        }
        player.replaceCurrentItem(with: nil)
    }
}

private struct MediaAttachmentPreview: View {
    let lease: AttachmentPreviewLease
    let video: Bool
    @State private var playback = AttachmentMediaPlayback()
    private var player: AVPlayer { playback.player }
    @State private var speed: Float = 1
    @State private var volume: Float = 0.7
    @State private var duration: Double = 0
    @State private var mediaError: String?
    @State private var waveform: [CGFloat] = []
    @State private var waveformTask: Task<Void, Never>?
    var body: some View {
        VStack {
            if let mediaError {
                ContentUnavailableView("不能播放", systemImage: "play.slash", description: Text(mediaError))
            } else { NativePlayer(player: player, fullScreen: video) }
            if !video, !waveform.isEmpty {
                Canvas { context, size in
                    let step = size.width / CGFloat(waveform.count)
                    for (i, value) in waveform.enumerated() {
                        let height = max(1, value * size.height)
                        let line = CGRect(x: CGFloat(i) * step, y: (size.height - height) / 2, width: max(1, step - 2), height: height)
                        context.fill(Path(roundedRect: line, cornerRadius: 1), with: .color(StudioPalette.accent))
                    }
                }.frame(height: 43).padding(.horizontal, 10).accessibilityLabel("音频波形")
            }
            HStack {
                Button("播放") { playback.play(at: speed) }.disabled(mediaError != nil)
                Button("暂停") { player.pause() }.disabled(mediaError != nil)
                if duration.isFinite && duration > 0 { Text(Duration.seconds(duration).formatted(.time(pattern: .minuteSecond))) }
                if !video && waveform.isEmpty { Button("显示波形", action: computeWaveform) }
                Picker("倍速", selection: $speed) {
                    ForEach([Float(0.5), 1, 1.25, 1.5, 2], id: \.self) { Text("\($0, specifier: "%g")×").tag($0) }
                }.frame(maxWidth: 125).onChange(of: speed) { _, new in if player.rate != 0 { player.rate = new } }
                Slider(value: $volume, in: 0...1).frame(width: 100).accessibilityLabel("音量")
                    .onChange(of: volume) { _, new in player.volume = new }
            }.padding(8)
        }.task(id: lease.url) {
            mediaError = nil
            let asset = playback.prepare(lease)
            player.volume = volume
            do {
                guard try await asset.load(.isPlayable) else { throw VaultError.unsupported("系统不支持此媒体格式，可打开原件。") }
                let length = try await asset.load(.duration)
                if !Task.isCancelled { duration = length.seconds }
            } catch {
                guard !Task.isCancelled else { return }
                playback.close(); mediaError = error.localizedDescription
            }
        }.onDisappear { playback.close(); waveformTask?.cancel() }
    }

    private func computeWaveform() {
        let lease = self.lease
        waveformTask?.cancel()
        waveformTask = Task {
            let work = Task.detached(priority: .utility) {
                try AudioPreviewWaveforms.read(lease)
            }
            let bars = try? await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            if !Task.isCancelled { waveform = bars ?? [] }
        }
    }
}

enum AudioPreviewWaveforms {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [(AttachmentContentID, [CGFloat])] = []
    static func read(_ lease: AttachmentPreviewLease) throws -> [CGFloat] {
        if let previous = lock.withLock({ cache.first { $0.0 == lease.identity }?.1 }) { return previous }
        let file = try AVAudioFile(forReading: lease.url)
        guard file.length > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                             frameCapacity: 1536) else { return [] }
        let count = min(96, Int(file.length))
        var values: [CGFloat] = []
        for i in 0..<count {
            try Task.checkCancellation()
            let position = (file.length / Int64(count)) * Int64(i)
            file.framePosition = position
            try file.read(into: buffer, frameCount: min(buffer.frameCapacity, AVAudioFrameCount(min(file.length - position, 1536))))
            guard let channels = buffer.floatChannelData else { return [] }
            var peak: Float = 0
            for channel in 0..<min(2, Int(buffer.format.channelCount)) {
                let n = min(Int(buffer.frameLength), 1536)
                for frame in stride(from: 0, to: n, by: 4) { peak = max(peak, abs(channels[channel][frame])) }
            }
            values.append(CGFloat(min(1, peak)))
        }
        lock.withLock {
            cache.removeAll { $0.0 == lease.identity }
            cache.append((lease.identity, values))
            if cache.count > 8 { cache.removeFirst() }
        }
        return values
    }
}

private struct NativePlayer: NSViewRepresentable {
    let player: AVPlayer; let fullScreen: Bool
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = fullScreen
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) { if view.player !== player { view.player = player } }
    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) { view.player = nil }
}

private struct CodeAttachmentPreview: View {
    let text: String; let suffix: String?; let truncated: Bool; let copyFull: () -> Void
    @State private var numbers = true
    @State private var wraps = false
    @State private var expanded = true
    var body: some View {
        VStack(spacing: 5) {
            HStack {
                Button(expanded ? "折叠预览" : "展开预览", systemImage: expanded ? "chevron.down" : "chevron.right") { expanded.toggle() }
                Toggle("行号", isOn: $numbers).toggleStyle(.checkbox).disabled(!expanded)
                Toggle("自动换行", isOn: $wraps).toggleStyle(.checkbox).disabled(!expanded)
                if truncated { Text("仅展示文件前部").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("复制全部文本", action: copyFull)
            }.padding(.horizontal, 10)
            if expanded { CodePane(text: text, suffix: suffix, numbers: numbers, wraps: wraps) }
            else { Spacer() }
        }
    }
}

private extension NSAttributedString.Key {
    static let previewLineLabel = NSAttributedString.Key("IntentStudio.PreviewLineLabel")
}

private final class SelectableCodeText: NSTextView {
    override func copy(_ sender: Any?) {
        let selection = selectedRange()
        guard selection.length > 0, let store = textStorage else { return }
        var values = ""
        store.enumerateAttribute(.previewLineLabel, in: selection) { prefix, range, _ in
            if prefix == nil { values.append((store.string as NSString).substring(with: range)) }
        }
        AttachmentClipboard.copyText(values, to: .general)
    }
}

private struct CodePane: NSViewRepresentable {
    let text: String; let suffix: String?; let numbers: Bool; let wraps: Bool
    final class Coordinator { var text = ""; var suffix: String?; var numbers = false; var wraps = false }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        let editor = SelectableCodeText(frame: .zero)
        editor.isEditable = false
        editor.isSelectable = true
        editor.backgroundColor = .textBackgroundColor
        editor.textColor = .labelColor
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.minSize = .zero
        editor.maxSize = NSSize(width: 120_000, height: 120_000)
        editor.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        scroll.hasVerticalScroller = true
        scroll.documentView = editor
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? NSTextView else { return }
        if context.coordinator.text == text, context.coordinator.suffix == suffix,
           context.coordinator.numbers == numbers, context.coordinator.wraps == wraps { return }
        context.coordinator.text = text; context.coordinator.suffix = suffix
        context.coordinator.numbers = numbers; context.coordinator.wraps = wraps
        scroll.hasHorizontalScroller = !wraps
        editor.isHorizontallyResizable = !wraps
        editor.textContainer?.widthTracksTextView = wraps
        editor.textContainer?.containerSize = NSSize(width: wraps ? scroll.bounds.width : 120_000, height: .greatestFiniteMagnitude)
        let painted = NativePromptHighlight().highlight(code: text, language: suffix)
        let style: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)]
        let output = NSMutableAttributedString()
        if numbers {
            let ns = text as NSString
            var pos = 0, line = 1
            while pos < ns.length {
                let range = ns.lineRange(for: NSRange(location: pos, length: 0))
                output.append(NSAttributedString(string: String(format: "%4d  ", line),
                                                 attributes: style.merging([.foregroundColor: NSColor.secondaryLabelColor, .previewLineLabel: true]) { $1 }))
                output.append(painted?.attributedSubstring(from: range) ?? NSAttributedString(string: ns.substring(with: range), attributes: style))
                pos = NSMaxRange(range); line += 1
            }
        } else { output.append(painted ?? NSAttributedString(string: text, attributes: style)) }
        output.addAttributes(style, range: NSRange(location: 0, length: output.length))
        editor.textStorage?.setAttributedString(output)
    }
}

private struct WorkbookAttachmentPreview: View {
    let workbook: WorkbookPreview
    @State private var selected: String
    @State private var table: PreviewTable?
    @State private var failed = false

    init(workbook: WorkbookPreview) {
        self.workbook = workbook
        _selected = State(initialValue: workbook.sheets.first?.id ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("工作表", selection: $selected) {
                ForEach(workbook.sheets) { sheet in Text(sheet.name).tag(sheet.id) }
            }.padding(8)
            if let table {
                TableAttachmentPreview(table: table).id(selected)
            } else if failed {
                ContentUnavailableView("无法读取此工作表", systemImage: "tablecells",
                                       description: Text("工作表损坏、超出预览预算或格式不受支持。可以打开原件。"))
            } else { ProgressView("读取工作表…").frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .task(id: selected) {
            table = nil; failed = false
            guard let sheet = workbook.sheets.first(where: { $0.id == selected }) else { return }
            let workbook = self.workbook
            let worker = Task.detached { try workbook.table(sheet) }
            do {
                let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                if !Task.isCancelled, selected == sheet.id { table = result }
            } catch is CancellationError {}
            catch { if !Task.isCancelled, selected == sheet.id { failed = true } }
        }
    }
}

private struct TableAttachmentPreview: View {
    struct Cell: Hashable { let r: Int; let c: Int }
    let table: PreviewTable
    @State private var selected: Set<Cell> = []
    @State private var anchor: Cell?
    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text(table.truncated ? "仅预览前 100 行、24 列及有限单元格大小" : "\(table.rows.count) 行")
                    .foregroundStyle(.secondary).font(.caption)
                Spacer()
                Button("复制 TSV") { copy("\t") }
                Button("复制 CSV") { copy(",") }
            }.padding(.horizontal, 10)
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(table.rows.indices, id: \.self) { row in
                        HStack(spacing: 1) {
                            ForEach(table.rows[row].indices, id: \.self) { col in
                                let cell = Cell(r: row, c: col)
                                Text(table.rows[row][col]).lineLimit(1)
                                    .frame(width: 132, height: 22, alignment: .leading).padding(.horizontal, 5)
                                    .background(selected.contains(cell) ? StudioPalette.selectionWash : StudioPalette.hover)
                                    .onTapGesture { pick(cell) }
                                    .accessibilityAddTraits(selected.contains(cell) ? .isSelected : [])
                            }
                        }
                    }
                }.padding(6)
            }
        }
    }
    private func pick(_ cell: Cell) {
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        if flags.contains(.shift), let anchor {
            selected = Set((min(cell.r, anchor.r)...max(cell.r, anchor.r)).flatMap { row in
                (min(cell.c, anchor.c)...max(cell.c, anchor.c)).map { Cell(r: row, c: $0) }
            })
        } else if flags.contains(.command) {
            if !selected.insert(cell).inserted { selected.remove(cell) }
            anchor = cell
        } else { selected = [cell]; anchor = cell }
    }
    private func copy(_ delimiter: String) {
        var values = table.rows
        if let top = selected.map(\.r).min(), let bottom = selected.map(\.r).max(),
           let left = selected.map(\.c).min(), let right = selected.map(\.c).max() {
            values = (top...bottom).map { row in
                (left...right).map { col in
                    selected.contains(Cell(r: row, c: col)) && table.rows[row].indices.contains(col) ? table.rows[row][col] : ""
                }
            }
        }
        AttachmentClipboard.copyText(PreviewTable.serialized(values, delimiter: delimiter), to: .general)
    }
}
