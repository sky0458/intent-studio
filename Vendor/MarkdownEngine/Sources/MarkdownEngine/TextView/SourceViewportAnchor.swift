// Intent Studio: restore a native TextKit 2 source position on layout-only changes.
import AppKit

struct SourceViewportAnchor {
    let offset: Int
    let delta: CGFloat
}

extension NativeTextView {
    func sourceAnchor() -> SourceViewportAnchor? {
        guard let scroll = enclosingScrollView, let host = scroll.documentView,
              !scroll.contentView.bounds.isEmpty, (textStorage?.length ?? 0) > 0 else { return nil }
        let top = convert(NSPoint(x: frame.minX + textContainerInset.width + 1,
                                  y: scroll.contentView.bounds.minY + 0.5), from: host)
        let index = max(0, min(characterIndexForInsertion(at: top), (textStorage?.length ?? 1) - 1))
        guard let y = textKit2SourceTop(at: index) else { return nil }
        return SourceViewportAnchor(offset: index, delta: top.y - y)
    }

    func restoreSourceAnchor(_ anchor: SourceViewportAnchor?) {
        guard let anchor, let scroll = enclosingScrollView, let host = scroll.documentView,
              anchor.offset < (textStorage?.length ?? 0),
              let y = textKit2SourceTop(at: anchor.offset) else { return }
        let clip = scroll.contentView
        var bounds = clip.bounds
        bounds.origin.y = convert(NSPoint(x: 0, y: y + anchor.delta), to: host).y
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private func textKit2SourceTop(at index: Int) -> CGFloat? {
        guard let layout = textLayoutManager, let content = layout.textContentManager,
              let position = content.location(content.documentRange.location, offsetBy: index) else { return nil }
        let range = NSTextRange(location: position)
        layout.ensureLayout(for: range)
        var top: CGFloat?
        layout.enumerateTextSegments(in: range, type: .selection, options: [.rangeNotRequired]) { _, rect, _, _ in
            top = rect.minY + self.textContainerOrigin.y
            return false
        }
        return top
    }
}
