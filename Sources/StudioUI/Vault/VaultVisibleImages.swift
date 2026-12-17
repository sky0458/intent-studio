import AppKit
import MarkdownEngine
import QuickLookThumbnailing
import StudioCore
import SwiftUI

/// The only provider installed in Intent Studio. Rendering asks synchronously
/// for a cache hit, never for filesystem data. All I/O and decoding use the
/// store's open-descriptor and raster-only boundary on a bounded worker queue.
final class VaultVisibleImages: EmbeddedImageProvider, @unchecked Sendable {
    static let workers: OperationQueue = {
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

    private final class VisiblePixels {
        weak var image: NSImage?
        init(_ image: NSImage) { self.image = image }
    }

    private let vault: VaultStore
    private let demand: VaultDemand
    private let id = UUID()
    private let cache = NSCache<NSString, Pixels>()
    private let lock = NSLock()
    private var pending: Set<String> = []
    // NSTextStorage retains the currently painted pixels independently of
    // NSCache. If AppKit evicts an optimization entry under memory pressure,
    // reuse that still-live raster instead of reading/decoding it again.
    private var paintedPixels: [String: VisiblePixels] = [:]
    private var retryViewport = false
    private var ledger = PresentationReferenceLedger()
    private var earlierCatalogs: [PresentationCatalog] = []
    private var defaultMode = AttachmentDisplayMode.medium
    private var closed = false
    private var generation = 0
    private var assetInfo: [String: AttachmentInfo] = [:]
    private var checking: Set<String> = []
    private var failedAccess: [String: TimeInterval] = [:]
    private var thumbnails: Set<String> = []
    private var thumbnailJobs: [String: QLThumbnailGenerator.Request] = [:]
    private var noThumbnail: Set<String> = []
    private var problem: [String: String] = [:]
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
    @MainActor func unmount() {
        editor = nil
        let requests = lock.withLock {
            closed = true
            generation &+= 1
            pending.removeAll(keepingCapacity: true)
            checking.removeAll(keepingCapacity: true)
            thumbnails.removeAll(keepingCapacity: true)
            let requests = Array(thumbnailJobs.values)
            thumbnailJobs.removeAll()
            return requests
        }
        for request in requests { QLThumbnailGenerator.shared.cancel(request) }
    }

    @MainActor func resume() { lock.withLock { closed = false } }
    var defaultSize: AttachmentDisplayMode { lock.withLock { defaultMode } }
    var catalog: PresentationCatalog { lock.withLock { ledger.catalog } }
    var hasPresentationHistory: Bool { lock.withLock { ledger.hasOverrides || !earlierCatalogs.isEmpty } }
    func discard(_ ids: Set<UUID>) { lock.withLock { ledger.discard(ids) } }
    var hasBlockPresentation: Bool { lock.withLock { ledger.hasBlockPresentation } }

    func setDefault(_ mode: AttachmentDisplayMode) { lock.withLock { defaultMode = mode } }
    func style(_ link: MarkdownLinkEvent) -> AttachmentPresentation? { lock.withLock { ledger.presentation(for: link.presentationReference) } }
    func set(_ style: AttachmentPresentation?, for link: MarkdownLinkEvent) {
        lock.withLock { ledger.set(style, for: link.presentationReference) }
    }
    func reconcile(_ text: String, references: [PresentationReference]? = nil, saved: PresentationCatalog? = nil) {
        if saved == nil, lock.withLock({ ledger.isCurrent(text) }) { return }
        let refs = references ?? Self.references(text)
        lock.withLock {
            let old = ledger.catalog
            if !old.sourceSHA256.isEmpty, !old.entries.isEmpty {
                if earlierCatalogs.count >= 10 { earlierCatalogs.removeFirst() }
                earlierCatalogs.append(old)
            }
            let revision = earlierCatalogs.isEmpty ? "" : PresentationReferenceLedger.revision(text)
            let restore = saved ?? earlierCatalogs.last { $0.sourceSHA256 == revision }
            ledger.reconcile(text, references: refs, saved: restore)
        }
    }

    func move(_ entries: [(PresentationCatalog.Entry, Int)], in source: String) {
        let refs = Self.references(source)
        reconcile(source, references: refs)
        lock.withLock {
            for (old, offset) in entries {
                if let new = refs.first(where: { $0.range.location == offset && $0.kind == old.kind && $0.target == old.target }) {
                    ledger.transfer(old, to: new)
                }
            }
        }
    }

    static func references(_ text: String) -> [PresentationReference] {
        let inspection = StandardMarkdownInspection(text)
        return inspection.links.map(\.presentationReference) + inspection.regions.map(\.presentationReference)
    }

    func style(_ region: MarkdownRegion) -> AttachmentPresentation? {
        lock.withLock { ledger.presentation(for: region.presentationReference) }
    }

    func set(_ style: AttachmentPresentation?, for region: MarkdownRegion) {
        lock.withLock { ledger.set(style, for: region.presentationReference) }
    }

    func presentation(for region: MarkdownRegion) -> MarkdownRegionPresentation? {
        style(region).map { .init(collapsed: $0.collapsed, lineNumbers: $0.lineNumbers, wraps: $0.wraps) }
    }

    func appearance(for link: MarkdownLinkEvent, visible: Bool) -> MarkdownObjectAppearance? {
        let selected = style(link)?.mode ?? (link.image ? defaultSize : .card)
        if link.image {
            if selected == .title {
                let unavailable = link.isVaultAttachment && !originalAvailable(link, allowRequest: visible)
                return .badge(title: "▧ " + link.title, subtitle: unavailable ? placeholderStatus(for: link) : nil)
            }
            return .photo(fraction: CGFloat(selected.fraction ?? 0.65), width: selected == .custom ? style(link)?.width.map { CGFloat($0) } : nil)
        }
        guard link.isVaultAttachment else { return nil }
        if selected == .title {
            let unavailable = !originalAvailable(link, allowRequest: visible)
            return .badge(title: link.title, subtitle: unavailable ? placeholderStatus(for: link) : nil)
        }
        if visible { requestInfo(link) }
        let info = lock.withLock { assetInfo[link.href] }
        let error = lock.withLock { problem[link.href] }
        let sizes = info.map { ByteCountFormatter.string(fromByteCount: $0.bytes, countStyle: .file) }
        let suffix = link.href.split(separator: ".").last.map { String($0).uppercased() }.flatMap { $0.count < 12 ? $0 : nil } ?? "原件"
        let detail = error ?? (sizes.map { suffix + " · " + $0 } ?? suffix)
        if selected == .preview, let info, [.pdf, .office, .table, .video].contains(info.kind),
           !lock.withLock({ noThumbnail.contains(link.href) }) {
            if info.bytes <= 32 * 1024 * 1024 { return .thumbnail(title: link.title, fallback: detail) }
            return .badge(title: link.title, subtitle: detail + " · 超出缩略图预算")
        }
        return .badge(title: link.title, subtitle: detail)
    }

    private func fileThumbnail(_ link: MarkdownLinkEvent) -> NSImage? {
        let key = "QL:" + link.href
        if let cached = cache.object(forKey: key as NSString)?.image { return cached }
        let info = lock.withLock {
            guard !closed, thumbnails.count < 5, !thumbnails.contains(link.href),
                  let info = assetInfo[link.href], info.bytes <= 32 * 1024 * 1024 else { return nil as AttachmentInfo? }
            thumbnails.insert(link.href)
            return info
        }
        guard let info else { return nil }
        Self.workers.addOperation { [weak self] in
            guard let self, !lock.withLock({ closed }) else { return }
            let lease = try? AttachmentPreviewLease(info: info, reference: link.reference, vault: vault, demand: demand, limit: 32 * 1024 * 1024)
            guard let lease else { finishThumbnail(link, key: key, representation: nil); return }
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.lock.withLock({ self.closed }) else { return }
                let request = QLThumbnailGenerator.Request(fileAt: lease.url, size: NSSize(width: 172, height: 102),
                                                           scale: 2, representationTypes: .thumbnail)
                self.lock.withLock { self.thumbnailJobs[link.href] = request }
                QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self, lease] result, _ in
                    _ = lease
                    self?.finishThumbnail(link, key: key, representation: result?.cgImage)
                }
            }
        }
        return nil
    }

    private func finishThumbnail(_ link: MarkdownLinkEvent, key: String, representation: CGImage?) {
        lock.withLock {
            thumbnails.remove(link.href)
            thumbnailJobs.removeValue(forKey: link.href)
            if representation == nil {
                if noThumbnail.count > 128 { noThumbnail.removeAll(keepingCapacity: true) }
                noThumbnail.insert(link.href)
            }
        }
        if let representation, !lock.withLock({ closed }) {
            let image = NSImage(cgImage: representation, size: CGSize(width: representation.width / 2, height: representation.height / 2))
            cache.setObject(Pixels(image), forKey: key as NSString, cost: representation.bytesPerRow * representation.height)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, let editor = self.editor, let range = MarkdownEditorAccess.visibleSourceRange(in: editor),
                  NSIntersectionRange(range, link.range).length > 0 else { return }
            MarkdownEditorAccess.refreshObject(link, in: editor)
        }
    }

    /// An unresolved original can still be explicitly invoked; those commands
    /// always revalidate. A known unreadable one only offers recovery actions.
    func originalAvailable(_ link: MarkdownLinkEvent, allowRequest: Bool = true) -> Bool {
        if allowRequest { requestInfo(link) }
        return lock.withLock { failedAccess[link.href, default: 0] <= ProcessInfo.processInfo.systemUptime }
    }

    private func requestInfo(_ link: MarkdownLinkEvent) {
        let now = ProcessInfo.processInfo.systemUptime
        let queued = lock.withLock {
            guard !closed, checking.count < 16, assetInfo[link.href] == nil,
                  failedAccess[link.href, default: 0] <= now, !checking.contains(link.href) else { return false }
            checking.insert(link.href)
            return true
        }
        guard queued else { return }
        Self.workers.addOperation { [weak self] in
            guard let self, !lock.withLock({ closed }) else { return }
            let result = Result { try self.vault.attachmentInfo(link.reference, demand: self.demand) }
            self.lock.withLock {
                self.checking.remove(link.href)
                if self.assetInfo.count >= 128 { self.assetInfo.removeAll(keepingCapacity: true) }
                if self.problem.count >= 128 { self.problem.removeAll(keepingCapacity: true) }
                switch result {
                case .success(let info):
                    self.assetInfo[link.href] = info
                    if self.failedAccess.removeValue(forKey: link.href) != nil { self.problem[link.href] = nil }
                case .failure(let error):
                    if self.failedAccess.count >= 128 { self.failedAccess.removeAll(keepingCapacity: true) }
                    self.failedAccess[link.href] = ProcessInfo.processInfo.systemUptime + 15
                    self.problem[link.href] = error.localizedDescription
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, let editor = self.editor else { return }
                // Metadata is for the toolbar. A warm photo already owns its
                // raster and geometry; only badges or placeholders need paint.
                if link.image, MarkdownEditorAccess.visibleImage(in: editor, at: link.range.location) != nil { return }
                guard let visible = MarkdownEditorAccess.visibleSourceRange(in: editor),
                      NSIntersectionRange(link.range, visible).length > 0 else { return }
                MarkdownEditorAccess.refreshObject(link, in: editor)
            }
        }
    }

    func image(for reference: EmbeddedImageRequest) -> NSImage? {
        guard let link = reference.standardLink, link.isVaultAttachment else { return nil }
        if !link.image { return fileThumbnail(link) }
        let href = link.href
        if let image = cache.object(forKey: href as NSString)?.image { return image }
        if let image = lock.withLock({ closed ? nil : paintedPixels[href]?.image }) { return image }
        let now = ProcessInfo.processInfo.systemUptime
        let ticket = lock.withLock { () -> Int? in
            guard !closed else { return nil }
            if let retry = unavailable[href], retry > now { return nil }
            guard !pending.contains(href) else { return nil }
            if pending.count >= 20 { retryViewport = true; return nil }
            pending.insert(href)
            return generation
        }
        guard let ticket else { return nil }
        Self.workers.addOperation { [weak self] in
            guard let self, !lock.withLock({ closed || generation != ticket }) else { return }
            let work = autoreleasepool { Result { try self.vault.markdownAsset(link.reference, demand: self.demand,
                isCancelled: { self.lock.withLock { self.closed || self.generation != ticket } }) } }
            guard !lock.withLock({ closed || generation != ticket }) else { return }
            let asset = try? work.get()
            let result = asset?.thumbnail
            var geometryChanged = false
            if let result {
                let image = NSImage(cgImage: result, size: asset?.sourceSize ?? NSSize(width: result.width, height: result.height))
                geometryChanged = self.lock.withLock {
                    if self.geometry.count >= 1024 { self.geometry.removeAll(keepingCapacity: true) }
                    if self.paintedPixels.count >= 256 {
                        self.paintedPixels = self.paintedPixels.filter { $0.value.image != nil }
                        if self.paintedPixels.count >= 256, let slot = self.paintedPixels.keys.first {
                            self.paintedPixels.removeValue(forKey: slot)
                        }
                    }
                    self.paintedPixels[href] = VisiblePixels(image)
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
                    if case .failure(let error) = work { self.problem[href] = error.localizedDescription }
                    else { self.problem[href] = "格式损坏、不受支持或超出解码预算" }
                } else {
                    self.unavailable[href] = nil
                    self.problem[href] = nil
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
        return lock.withLock { problem[link.href] ?? "正在载入" }
    }
}
