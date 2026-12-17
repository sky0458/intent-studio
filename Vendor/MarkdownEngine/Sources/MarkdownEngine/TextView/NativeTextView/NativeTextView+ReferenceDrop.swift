import AppKit

/// Intentionally independent from the selection and AppKit's file-import
/// caret: a private reference drag does not replace text or move focus.
final class ReferenceDropMarker: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 1.5, yRadius: 1.5).fill()
    }
}

extension NativeTextView {
    func referenceDropRoute(_ sender: NSDraggingInfo) -> MarkdownReferenceDrop? {
        guard let route = standardHost?.dropReference,
              sender.draggingPasteboard.availableType(from: [route.type]) != nil else { return nil }
        return route
    }

    func referenceDropProposal(_ sender: NSDraggingInfo, using route: MarkdownReferenceDrop) -> MarkdownReferenceLanding? {
        guard acceptMaterialReferences, sender.draggingSourceOperationMask.contains(.copy),
              let block = route.prefersBlock(sender) else { return nil }
        let point = convert(sender.draggingLocation, from: nil)
        return referenceLanding(at: fileDropTarget(at: point).index, block: block)
    }

    func updateReferenceDrop(_ sender: NSDraggingInfo, using route: MarkdownReferenceDrop) -> NSDragOperation {
        guard var landing = referenceDropProposal(sender, using: route) else { clearReferenceDropMarker(); return [] }
        if scrollForReferenceDrop(sender), let adjusted = referenceDropProposal(sender, using: route) { landing = adjusted }
        let clip = visibleRect
        let caret = caretRect(at: landing.index) ?? NSRect(origin: textContainerOrigin, size: NSSize(width: 0, height: baseFont.pointSize + 3))
        let frame: NSRect
        if landing.block {
            let y = max(clip.minY + 1, min(clip.maxY - 3, caret.minY))
            frame = NSRect(x: max(clip.minX + 4, textContainerOrigin.x), y: y,
                           width: max(8, clip.width - textContainerInset.width * 2), height: 2)
        } else {
            frame = NSRect(x: caret.minX, y: caret.minY, width: 2, height: max(12, caret.height))
        }
        let marker = referenceDropMarker ?? ReferenceDropMarker(frame: frame)
        if marker.superview !== self { addSubview(marker, positioned: .above, relativeTo: nil) }
        if marker.frame != frame { marker.frame = frame }
        referenceDropMarker = marker
        return .copy
    }

    func clearReferenceDropMarker() {
        referenceDropMarker?.removeFromSuperview()
        referenceDropMarker = nil
        referenceDragScrollTime = 0
    }

    var acceptMaterialReferences: Bool {
        configuration.standardMarkdownOnly && window != nil && standardHost != nil &&
        delegate is NativeTextViewCoordinator && isEditable && !hasMarkedText() && !compositionIsChanging
    }

    private func scrollForReferenceDrop(_ sender: NSDraggingInfo) -> Bool {
        guard let scroll = enclosingScrollView else { return false }
        let clip = scroll.contentView
        let point = clip.convert(sender.draggingLocation, from: nil)
        let bounds = clip.bounds
        let edge: CGFloat = 22
        let delta: CGFloat
        if point.y < bounds.minY + edge, point.y >= bounds.minY - 2 { delta = -min(14, bounds.minY + edge - point.y) }
        else if point.y > bounds.maxY - edge, point.y <= bounds.maxY + 2 { delta = min(14, point.y - bounds.maxY + edge) }
        else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - referenceDragScrollTime >= 1.0 / 60 else { return false }
        referenceDragScrollTime = now
        let rect = clip.constrainBoundsRect(bounds.offsetBy(dx: 0, dy: delta))
        guard rect.origin != bounds.origin else { return false }
        clip.scroll(to: rect.origin)
        scroll.reflectScrolledClipView(clip)
        return true
    }

    /// Computed from the current TextKit backing store. The block index is cached
    /// by the coordinator, so pointer movement never reimports or decodes a file.
    func referenceLanding(at preferred: Int, block wantsBlock: Bool) -> MarkdownReferenceLanding? {
        guard let store = textStorage, preferred >= 0, preferred <= store.length else { return nil }
        let ns = store.string as NSString
        if store.length == 0 { return .init(index: 0, block: wantsBlock) }
        var index = preferred < ns.length ? ns.rangeOfComposedCharacterSequence(at: preferred).location : preferred
        let block = wantsBlock
        if let coordinator = delegate as? NativeTextViewCoordinator {
            let blocks = coordinator.parsedDocument(for: store.string).blocks
            let probe = min(index, ns.length - 1)
            var low = 0, high = blocks.count
            while low < high {
                let middle = (low + high) / 2
                if NSMaxRange(blocks[middle].range) <= probe { low = middle + 1 } else { high = middle }
            }
            if blocks.indices.contains(low), NSLocationInRange(probe, blocks[low].range) {
                let region = blocks[low]
                switch region.kind {
                case .fencedCode:
                    // An unclosed fence goes to EOF. Inserting after it
                    // would produce code, not the promised rendered link.
                    let closed = (MarkdownSourceFence.parts(in: ns, range: region.range)?.2.length ?? 0) > 0
                    return .init(index: index == region.range.location || !closed ? region.range.location : NSMaxRange(region.range),
                                 block: true)
                case .table, .blockquote, .list, .heading:
                    return .init(index: index == region.range.location ? index : NSMaxRange(region.range), block: true)
                default: break
                }
            }
        }
        if index == ns.length { return .init(index: index, block: wantsBlock) }
        let line = ns.lineRange(for: NSRange(location: index, length: 0))
        if !block, let object = store.attribute(.standardObject, at: index, effectiveRange: nil) as? MarkdownLinkEvent,
           index > object.range.location, index < NSMaxRange(object.range) {
            index = NSMaxRange(object.range)
        } else if configuration.rawSourceMode, !block, line.length > 0, line.length <= 16_384 {
            let source = ns.substring(with: line)
            if source.contains("](") {
                let offset = index - line.location
                if let object = StandardMarkdownInspection(source).links.first(where: {
                    offset > $0.range.location && offset < NSMaxRange($0.range)
                }) { index = line.location + NSMaxRange(object.range) }
            }
        }
        if block {
            let paragraph = ns.paragraphRange(for: NSRange(location: index, length: 0))
            if index != paragraph.location { index = NSMaxRange(paragraph) }
        }
        return .init(index: index, block: block)
    }
}

extension MarkdownEditorAccess {
    public static func acceptsReferences(in view: NSTextView) -> Bool {
        (view as? NativeTextView)?.acceptMaterialReferences == true
    }

    public static func referenceLanding(in view: NSTextView, at index: Int, block: Bool) -> MarkdownReferenceLanding? {
        (view as? NativeTextView)?.referenceLanding(at: index, block: block)
    }

    public static func referenceDropMarkerFrame(in view: NSTextView) -> NSRect? {
        (view as? NativeTextView)?.referenceDropMarker?.frame
    }
}
