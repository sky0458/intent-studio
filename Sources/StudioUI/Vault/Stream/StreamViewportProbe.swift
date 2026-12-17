import AppKit
import SwiftUI

/// Uses the actual NSClipView. The list's invisible tail is not a paging
/// signal; speculation by LazyVStack cannot request pages on its own.
@MainActor final class StreamViewport {
    enum Target { case latest, bookmark(StreamBookmark), row(String) }
    enum Edge { case older, newer }

    private weak var supported: NSClipView?
    private var register: NSObjectProtocol?
    private var markers: [String: WeakMarker] = [:]
    private var previousTop: CGFloat?
    private var liveScrollRegistration: NSObjectProtocol?
    private var queued = false
    private var restoration: Task<Void, Never>?
    private var restoring = false
    private var changedEvents = 0
    private var oldRequests = 0
    private var newRequests = 0
    private(set) var firstSample = false
    private(set) var atLatest = true
    var ready: Bool { firstSample && !restoring }
    private(set) var bookmark: StreamBookmark?
    var paging: ((Edge) -> Void)?
    var sampled: ((StreamBookmark?, Bool) -> Void)?
    var visible: (([String]) -> Void)?
    var scrollView: NSScrollView? { supported?.superview as? NSScrollView }
    var diagnostics: String {
        guard let clip = supported, let doc = clip.documentView else { return "无原生裁剪区" }
        return "clip=\(clip.bounds) document=\(doc.bounds) visible=\(clip.documentVisibleRect) flipped=\(doc.isFlipped) first=\(firstSample) latest=\(atLatest) pending=\(restoring) event=\(changedEvents) previousTop=\(String(describing: previousTop)) callbacks=\(paging != nil) older=\(oldRequests) newer=\(newRequests) posted=\(clip.postsBoundsChangedNotifications)"
    }

    func attach(_ clip: NSClipView?) {
        guard supported !== clip else {
            if clip?.postsBoundsChangedNotifications == false { clip?.postsBoundsChangedNotifications = true }
            return
        }
        if let register { NotificationCenter.default.removeObserver(register) }
        if let liveScrollRegistration { NotificationCenter.default.removeObserver(liveScrollRegistration) }
        register = nil
        liveScrollRegistration = nil
        supported = clip
        previousTop = nil
        queued = false
        // Attaching the first actual clip must not cancel a scroll that
        // SwiftUI requested before this representable joined the hierarchy.
        guard let clip else { return }
        clip.postsBoundsChangedNotifications = true
        register = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.boundsChanged() }
        }
        if let scrollView {
            liveScrollRegistration = NotificationCenter.default.addObserver(forName: NSScrollView.willStartLiveScrollNotification,
                object: scrollView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.restoration?.cancel()
                    self?.restoring = false
                    self?.sample()
                }
            }
        }
    }

    func detach() {
        if let register { NotificationCenter.default.removeObserver(register) }
        if let liveScrollRegistration { NotificationCenter.default.removeObserver(liveScrollRegistration) }
        register = nil; liveScrollRegistration = nil; supported = nil; previousTop = nil
        queued = false
        restoration?.cancel(); restoration = nil; restoring = false
    }

    func marker(_ view: NSView, id: String) {
        markers[id] = WeakMarker(view)
        if markers.count > 60 { markers = markers.filter { $0.value.view?.window != nil } }
    }

    func remove(_ view: NSView, id: String) {
        if markers[id]?.view === view { markers[id] = nil }
    }

    @discardableResult
    private func state() -> (CGFloat, CGFloat)? {
        guard let clip = supported, let document = clip.documentView, document.bounds.height > 0 else { return nil }
        let visible = clip.documentVisibleRect
        guard visible.height > 0 else { return nil }
        let fromTop = document.isFlipped ? visible.minY - document.bounds.minY : document.bounds.maxY - visible.maxY
        let fromBottom = document.isFlipped ? document.bounds.maxY - visible.maxY : visible.minY - document.bounds.minY
        let inView = markers.compactMap { (key, weak) -> StreamBookmark? in
            guard key.hasPrefix("demand:"), let view = weak.view, view.isDescendant(of: document), view.bounds.height > 0 else { return nil }
            let rect = view.convert(view.bounds, to: document)
            guard rect.intersects(visible) else { return nil }
            let inset = document.isFlipped ? rect.minY - visible.minY : visible.maxY - rect.maxY
            return .init(id: String(key.dropFirst(7)), inset: inset)
        }.sorted { $0.inset < $1.inset }
        self.visible?(inView.map(\.id))
        bookmark = inView.first
        atLatest = fromBottom <= 32
        firstSample = true
        return (fromTop, fromBottom)
    }

    func contains(_ point: NSPoint, in window: NSWindow, marker id: String) -> Bool {
        guard let view = markers[id]?.view, view.window === window, !view.isHiddenOrHasHiddenAncestor else { return false }
        let clipped = view.visibleRect.intersection(view.bounds)
        return !clipped.isEmpty && view.convert(clipped, to: nil).contains(point)
    }

    func measuredInset(_ id: String) -> Double? {
        guard let clip = supported, let doc = clip.documentView,
              let mark = markers["demand:" + id]?.view, mark.isDescendant(of: doc) else { return nil }
        let rect = mark.convert(mark.bounds, to: doc)
        let visible = clip.documentVisibleRect
        return doc.isFlipped ? rect.minY - visible.minY : visible.maxY - rect.maxY
    }

    func sample() {
        guard let (top, _) = state() else { return }
        previousTop = top
        sampled?(bookmark, atLatest)
    }

    private func boundsChanged() {
        changedEvents &+= 1
        guard let clip = supported, !restoring, !queued else { return }
        queued = true
        DispatchQueue.main.async { [weak self, weak clip] in
            guard let self, let clip, supported === clip else { return }
            queued = false
            guard !restoring, let (above, below) = state() else { return }
            let previous = previousTop
            previousTop = above
            sampled?(bookmark, atLatest)
            guard let previous, abs(previous - above) > 0.5 else { return }
            if above > previous, below < 98 { newRequests &+= 1; paging?(.newer) }
            if above < previous, above < 98 { oldRequests &+= 1; paging?(.older) }
        }
    }

    /// Relocate a *measured* card after inserting history. Use native points
    /// for the final restoration even on macOS 14. The SwiftUI fallback
    /// only asks LazyVStack to materialize an offscreen identity.
    func request(_ target: Target, fallback: @escaping @MainActor () -> Void) {
        restoration?.cancel()
        restoring = true
        restoration = Task { [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled else { return }
            var usedFallback = false
            var matches = 0
            for i in 0..<24 {
                guard !Task.isCancelled else { return }
                if let actual = desired(target), let scroll = scrollView {
                    scroll.layoutSubtreeIfNeeded()
                    let clip = scroll.contentView
                    let pos = clip.constrainBoundsRect(NSRect(x: clip.bounds.minX, y: actual, width: clip.bounds.width, height: clip.bounds.height)).origin
                    let change = abs(pos.y - clip.bounds.minY)
                    if change >= 0.5 {
                        clip.scroll(to: pos)
                        scroll.reflectScrolledClipView(clip)
                        matches = 0
                    } else {
                        matches += 1
                        if matches >= 3, i > 2 { break }
                    }
                } else if !usedFallback, i >= 2 {
                    usedFallback = true
                    fallback()
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
            guard !Task.isCancelled else { return }
            restoring = false
            sample()
        }
    }

    private func desired(_ target: Target) -> CGFloat? {
        guard let clip = supported, let doc = clip.documentView, doc.bounds.height > 0 else { return nil }
        let visible = clip.documentVisibleRect
        switch target {
        case .latest:
            return doc.isFlipped ? doc.bounds.maxY - visible.height : doc.bounds.minY
        case .row(let id):
            return desired(.bookmark(.init(id: String(id.dropFirst("demand:".count)), inset: 12)))
        case .bookmark(let match):
            guard let view = markers["demand:" + match.id]?.view, view.isDescendant(of: doc), view.bounds.height > 0 else { return nil }
            let rect = view.convert(view.bounds, to: doc)
            return doc.isFlipped ? rect.minY - match.inset : rect.maxY - visible.height + match.inset
        }
    }

    private final class WeakMarker {
        weak var view: NSView?
        init(_ view: NSView) { self.view = view }
    }
}

struct StreamViewportProbe: NSViewRepresentable {
    let viewport: StreamViewport

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ probe: Probe, context: Context) { probe.viewport = viewport; probe.bind() }
    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.viewport?.detach() }

    @MainActor final class Probe: NSView {
        weak var viewport: StreamViewport?
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); bind() }
        override func viewDidMoveToSuperview() { super.viewDidMoveToSuperview(); bind() }
        override func layout() { super.layout(); bind() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        func bind() { viewport?.attach(enclosingScrollView?.contentView) }
    }
}

struct StreamViewportMarker: NSViewRepresentable {
    let viewport: StreamViewport
    let id: String
    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) {
        if let old = view.id, id != old { view.viewport?.remove(view, id: old) }
        view.id = id; view.viewport = viewport
        viewport.marker(view, id: id)
    }
    static func dismantleNSView(_ view: Marker, coordinator: ()) {
        if let id = view.id { view.viewport?.remove(view, id: id) }
    }

    @MainActor final class Marker: NSView {
        weak var viewport: StreamViewport?
        var id: String?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
