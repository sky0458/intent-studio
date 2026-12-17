// Intent Studio: restore a native TextKit 2 source position on layout-only changes.
import AppKit

struct SourceViewportAnchor {
    let offset: Int
    let delta: CGFloat
    var isAbsoluteTop = false
}

extension NativeTextView {
    func sourceAnchor() -> SourceViewportAnchor? {
        let started = ViewportTiming.begin()
        defer { ViewportTiming.end("anchor.capture", started) }
        guard let scroll = enclosingScrollView, let host = scroll.documentView,
              !scroll.contentView.bounds.isEmpty, (textStorage?.length ?? 0) > 0 else { return nil }
        // The top text inset has no fragment: AppKit's hit testing can
        // report EOF here. Preserve the actual top, not a text hit test.
        if configuration.standardMarkdownOnly, scroll.contentView.bounds.minY <= -scroll.contentInsets.top + 0.5 {
            return .init(offset: 0, delta: 0, isAbsoluteTop: true)
        }
        let top = convert(NSPoint(x: frame.minX + textContainerInset.width + 1,
                                  y: scroll.contentView.bounds.minY + 0.5), from: host)
        let index = max(0, min(characterIndexForInsertion(at: top), (textStorage?.length ?? 1) - 1))
        guard let rect = textKit2SourceLine(at: index) else { return nil }
        if ViewportTiming.enabled {
            print("V4ANCHOR read idx=\(index) top=\(top.y) line=\(rect.minY)/\(rect.height) w=\(frame.width) h=\(frame.height)")
        }
        return SourceViewportAnchor(offset: index, delta: top.y - rect.minY)
    }

    func restoreSourceAnchor(_ anchor: SourceViewportAnchor?) {
        let started = ViewportTiming.begin()
        defer { ViewportTiming.end("anchor.restore", started) }
        guard let anchor, let scroll = enclosingScrollView, let host = scroll.documentView else { return }
        let clip = scroll.contentView
        if anchor.isAbsoluteTop {
            let top = -scroll.contentInsets.top
            if abs(clip.bounds.minY - top) > 0.25 {
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: top))
                scroll.reflectScrolledClipView(clip)
            }
            return
        }
        guard anchor.offset < (textStorage?.length ?? 0), let line = textKit2SourceLine(at: anchor.offset) else { return }
        var bounds = clip.bounds
        let delta = max(0, min(anchor.delta, line.height - 1))
        bounds.origin.y = convert(NSPoint(x: 0, y: line.minY + delta), to: host).y
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
        if ViewportTiming.enabled {
            print("V4ANCHOR set idx=\(anchor.offset) want=\(bounds.origin.y) actual=\(clip.bounds.minY) line=\(line.minY)/\(line.height) w=\(frame.width) h=\(frame.height)")
        }
    }

    private func textKit2SourceLine(at index: Int) -> CGRect? {
        guard let layout = textLayoutManager, let content = layout.textContentManager,
              let position = content.location(content.documentRange.location, offsetBy: index) else { return nil }
        let range = NSTextRange(location: position)
        layout.ensureLayout(for: range)
        var line: CGRect?
        layout.enumerateTextSegments(in: range, type: .selection, options: [.rangeNotRequired]) { _, rect, _, _ in
            line = rect.offsetBy(dx: self.textContainerOrigin.x, dy: self.textContainerOrigin.y)
            return false
        }
        return line
    }
}

enum SourceViewportGeometry {
    static func containerBounds(of clip: CGRect, origin: CGPoint) -> CGRect? {
        let shifted = clip.offsetBy(dx: -origin.x, dy: -origin.y)
        let leading = max(0, shifted.minX), top = max(0, shifted.minY)
        // The insets consume viewport area only where it intersects their
        // empty bands. Subtracting the inset from its size on every scroll
        // discarded the bottom/right strip on already-scrolled pages.
        guard shifted.maxX > leading, shifted.maxY > top else { return nil }
        return CGRect(x: leading, y: top, width: shifted.maxX - leading, height: shifted.maxY - top)
    }
}

extension NativeTextView {
    func visibleTextContainerBounds() -> NSRect? {
        guard let clip = enclosingScrollView?.contentView, clip.bounds.width > 1, clip.bounds.height > 1 else { return nil }
        return SourceViewportGeometry.containerBounds(of: convert(clip.bounds, from: clip), origin: textContainerOrigin)
    }

    /// Use actual AppKit clip geometry. A TextKit viewportRange can still refer
    /// to an earlier paint even though NSClipView has already scrolled.
    func standardVisibleSourceRange() -> NSRange? {
        guard let manager = textLayoutManager, let content = manager.textContentManager,
              let visible = visibleTextContainerBounds(), let storage = textStorage, storage.length > 0 else { return nil }
        manager.ensureLayout(for: visible)
        let text = storage.mutableString
        func offset(at y: CGFloat, end: Bool) -> Int {
            if let fragment = manager.textLayoutFragment(for: NSPoint(x: 2, y: y)) {
                let location = end ? fragment.rangeInElement.endLocation : fragment.rangeInElement.location
                return min(max(0, content.offset(from: content.documentRange.location, to: location)), text.length)
            }
            // The lower clip edge often lies in bottom overscroll, outside any fragment.
            let point = NSPoint(x: textContainerOrigin.x + 1, y: y + textContainerOrigin.y)
            return min(max(0, characterIndexForInsertion(at: point)), text.length)
        }
        let first = offset(at: visible.minY + 0.5, end: false)
        let last = offset(at: max(visible.minY + 0.5, visible.maxY - 0.5), end: true)
        return text.paragraphRange(for: NSRange(location: min(first, last), length: abs(last - first)))
    }

    func needsVisibleSource(_ range: NSRange) -> Bool {
        guard let visible = standardVisibleSourceRange() else { return false }
        return NSIntersectionRange(visible, range).length > 0
    }
}

extension MarkdownEditorAccess {
    public static func isSourceVisible(_ range: NSRange, in view: NSTextView) -> Bool {
        (view as? NativeTextView)?.needsVisibleSource(range) ?? false
    }

    public static func hasPendingNativeLayout(_ view: NSTextView) -> Bool {
        guard let native = view as? NativeTextView else { return false }
        let coordinator = native.delegate as? NativeTextViewCoordinator
        return native.pendingTableWidthChangeUpdate
            || (native.enclosingScrollView as? ClampedScrollView)?.hasPendingSourceResizeAnchor == true
            || coordinator?.awaitingImageViewport == true || coordinator?.needsInitialViewportStyling == true
    }

    public static func visibleSourceRange(in view: NSTextView) -> NSRange? {
        (view as? NativeTextView)?.standardVisibleSourceRange()
    }

    private static func localImageSurface(in view: NSTextView, source: NSRange) -> (MarkdownTextLayoutFragment, CGPoint, CGRect)? {
        guard let native = view as? NativeTextView, let clip = native.visibleTextContainerBounds(),
              let size = native.textStorage?.length, source.location >= 0, source.location < size,
              source.length > 0, source.length <= size - source.location,
              let manager = native.textLayoutManager, let content = manager.textContentManager,
              let position = content.location(content.documentRange.location, offsetBy: source.location),
              let fragment = manager.textLayoutFragment(for: position) as? MarkdownTextLayoutFragment,
              fragment.state == .layoutAvailable else { return nil }
        let origin = fragment.layoutFragmentFrame.origin
        guard let box = fragment.localImageBox(for: source, at: origin) else { return nil }
        let visible = box.intersection(clip)
        guard visible.width >= 2, visible.height >= 2 else { return nil }
        return (fragment, origin, visible)
    }

    /// True paint bounds in the *actual* clip, not a source-range intersection.
    public static func localImageIntersectsViewport(in view: NSTextView, source: NSRange) -> Bool {
        localImageSurface(in: view, source: source) != nil
    }

    /// Diagnostic: use the exact TextKit drawing method at a visible point.
    /// This is offscreen raster evidence, not a screenshot of a foreground app.
    public static func visibleLocalImagePixel(in view: NSTextView, source: NSRange) -> [UInt8]? {
        guard visibleImage(in: view, at: source.location) != nil,
              let (fragment, origin, visible) = localImageSurface(in: view, source: source),
              let context = CGContext(data: nil, width: 3, height: 3, bitsPerComponent: 8, bytesPerRow: 12,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        else { return nil }
        context.translateBy(x: 1.5, y: 1.5)
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: -visible.midX, y: -visible.midY)
        fragment.draw(at: origin, in: context)
        guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self), bytes[19] > 0 else { return nil }
        return Array(UnsafeBufferPointer(start: bytes.advanced(by: 16), count: 4))
    }
}
