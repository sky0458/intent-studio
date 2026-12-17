import AppKit
import SwiftUI

/// Listens to the window's actual native clip rather than LazyVStack's
/// speculative row layout. No periodic work and no application event tap.
struct StreamViewportProbe: NSViewRepresentable {
    let onApproachEnd: @MainActor () -> Void

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ probe: Probe, context: Context) {
        probe.approach = onApproachEnd
        probe.bind()
    }
    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.unbind() }

    @MainActor final class Probe: NSView {
        var approach: (@MainActor () -> Void)?
        private weak var observed: NSClipView?
        private var registration: NSObjectProtocol?
        private var previous: CGFloat?
        private var queued = false

        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); bind() }
        override func viewDidMoveToSuperview() { super.viewDidMoveToSuperview(); bind() }
        override func layout() { super.layout(); bind() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func bind() {
            let next = enclosingScrollView?.contentView
            guard observed !== next else { return }
            unbind()
            guard let next else { return }
            observed = next
            previous = next.bounds.origin.y
            next.postsBoundsChangedNotifications = true
            registration = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                                                                   object: next, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.boundsChanged() }
            }
        }

        func unbind() {
            if let registration { NotificationCenter.default.removeObserver(registration) }
            registration = nil
            observed = nil
            previous = nil
            queued = false
        }

        private func boundsChanged() {
            guard let clip = observed, let document = clip.documentView else { return }
            let y = clip.bounds.origin.y
            defer { previous = y }
            guard let previous, abs(y - previous) > 0.5, !queued else { return }
            let lower = document.isFlipped ? y > previous : y < previous
            let visible = clip.documentVisibleRect
            let remaining = document.isFlipped ? document.bounds.maxY - visible.maxY : visible.minY - document.bounds.minY
            guard lower, remaining < 112 else { return }
            queued = true
            DispatchQueue.main.async { [weak self, weak clip] in
                guard let self, clip != nil, observed === clip else { return }
                queued = false
                approach?()
            }
        }
    }
}
