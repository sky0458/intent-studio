import AppKit
import MarkdownEngine
import StudioCore
import SwiftUI

/// The only provider installed in Intent Studio. Rendering asks synchronously
/// for a cache hit, never for filesystem data. All I/O and decoding use the
/// store's open-descriptor and raster-only boundary on a bounded worker queue.
final class VaultVisibleImages: EmbeddedImageProvider, @unchecked Sendable {
    private static let workers: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "intent-studio.visible-image-decode"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 2
        return queue
    }()

    private final class Pixels {
        let image: NSImage
        init(_ image: NSImage) { self.image = image }
    }

    private let vault: VaultStore
    private let demand: VaultDemand
    private let id = UUID()
    private let cache = NSCache<NSString, Pixels>()
    private let lock = NSLock()
    private var pending: Set<String> = []
    private var retryViewport = false
    private var geometry: [String: NSSize] = [:]
    private var unavailable: [String: TimeInterval] = [:]
    @MainActor private weak var editor: NSTextView?

    init(vault: VaultStore, demand: VaultDemand) {
        self.vault = vault
        self.demand = demand
        cache.totalCostLimit = 12 * 1024 * 1024
        cache.countLimit = 16
    }

    func fingerprint() -> AnyHashable { id }
    @MainActor func mount(_ editor: NSTextView) { self.editor = editor }

    func image(for reference: EmbeddedImageRequest) -> NSImage? {
        guard let link = reference.standardLink, link.image, link.href.hasPrefix("../../") else { return nil }
        let href = link.href
        if let image = cache.object(forKey: href as NSString)?.image { return image }
        let now = ProcessInfo.processInfo.systemUptime
        let shouldQueue = lock.withLock {
            if let retry = unavailable[href], retry > now { return false }
            guard !pending.contains(href) else { return false }
            if pending.count >= 20 { retryViewport = true; return false }
            pending.insert(href)
            return true
        }
        guard shouldQueue else { return nil }
        Self.workers.addOperation { [weak self] in
            guard let self else { return }
            let result = autoreleasepool {
                try? self.vault.markdownAsset(MarkdownReference(href: href, label: link.label, image: true),
                                              demand: self.demand).thumbnail
            }
            var geometryChanged = false
            if let result {
                let image = NSImage(cgImage: result, size: NSSize(width: result.width, height: result.height))
                geometryChanged = self.lock.withLock {
                    let old = self.geometry.updateValue(image.size, forKey: href) ?? NSSize(width: 1024, height: 576)
                    return old != image.size
                }
                self.cache.setObject(Pixels(image), forKey: href as NSString, cost: result.bytesPerRow * result.height)
            }
            let retry = self.lock.withLock {
                self.pending.remove(href)
                if result == nil {
                    if self.unavailable.count >= 192 { self.unavailable.removeAll(keepingCapacity: true) }
                    self.unavailable[href] = ProcessInfo.processInfo.systemUptime + 15
                } else {
                    self.unavailable[href] = nil
                }
                let retry = self.retryViewport
                self.retryViewport = false
                return retry
            }
            DispatchQueue.main.async { [weak self, geometryChanged] in
                guard let self, let editor = self.editor else { return }
                MarkdownEditorAccess.refreshLocalImage(href, in: editor, provider: self.id,
                                                       resized: geometryChanged, resumeDeferredWork: retry)
            }
        }
        return nil
    }

    func retainedImageSize(for link: MarkdownLinkEvent) -> NSSize? {
        lock.withLock { geometry[link.href] }
    }

    func placeholderStatus(for link: MarkdownLinkEvent) -> String {
        guard link.href.hasPrefix("../../") else { return "不加载外部图片" }
        return lock.withLock { unavailable[link.href] == nil ? "正在载入" : "图片不可预览" }
    }
}

struct VaultLargeImagePreview: View {
    let link: MarkdownLinkEvent
    let selection: UUID
    let edit: (() -> Void)?
    @Environment(VaultSession.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var asset: MarkdownAsset?
    @State private var waiting = true
    @State private var zoom: CGFloat = 1

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(asset?.attachment.filename ?? link.label).font(.headline).lineLimit(1)
                Spacer(minLength: 5)
                Button("缩小", systemImage: "minus.magnifyingglass") { zoom = max(0.25, zoom / 1.25) }.labelStyle(.iconOnly)
                Button("适合窗口") { zoom = 1 }
                Button("放大", systemImage: "plus.magnifyingglass") { zoom = min(4, zoom * 1.25) }.labelStyle(.iconOnly)
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(12).background(Color.rail)
            Divider()
            GeometryReader { bounds in
                if let pixels = asset?.thumbnail {
                    let px = CGFloat(pixels.width), py = CGFloat(pixels.height)
                    let fit = max(0.05, min(min(bounds.size.width - 24, px) / px, (bounds.size.height - 24) / py))
                    ScrollView([.horizontal, .vertical]) {
                        Image(decorative: pixels, scale: 1).resizable().scaledToFit()
                            .frame(width: px * fit * zoom, height: py * fit * zoom)
                            .padding(9).frame(minWidth: bounds.size.width, minHeight: bounds.size.height)
                            .accessibilityLabel(asset?.attachment.filename ?? link.label)
                    }.background(Color.canvas)
                } else {
                    VStack(spacing: 7) {
                        if waiting { ProgressView("读取本地图片…") }
                        else {
                            Label("图片不可预览", systemImage: "exclamationmark.triangle")
                            Text("可能已移走、损坏、超出解码预算，或不属于项目附件。原文链接不会被改动。")
                                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 360)
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.canvas)
                }
            }
            Divider()
            HStack {
                if let edit { Button("编辑链接") { dismiss(); edit() } }
                Spacer()
                Button("定位原件") { model.revealMarkdown(reference, selection: selection) }
                Button("复制图片") {
                    guard let pixels = asset?.thumbnail else { return }
                    let image = NSImage(cgImage: pixels, size: NSSize(width: pixels.width, height: pixels.height))
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([image])
                }.disabled(asset?.thumbnail == nil)
            }.padding(12).background(Color.rail)
        }.frame(minWidth: 590, idealWidth: 790, minHeight: 410, idealHeight: 630)
            .task(id: link.href) {
                waiting = true
                asset = nil
                defer { waiting = false }
                guard selection == model.selectionID, let vault = model.store, let demand = model.demand else { return }
                let request = reference
                let worker = Task.detached(priority: .userInitiated) { try? vault.displayImage(request, demand: demand) }
                let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                guard !Task.isCancelled, selection == model.selectionID else { return }
                asset = result
            }
    }

    private var reference: MarkdownReference { MarkdownReference(href: link.href, label: link.label, image: true) }
}
