// Intent Studio opt-in, generic native object interaction on standard Markdown.
import AppKit

public enum MarkdownObjectAppearance: Equatable, Sendable {
    case photo(fraction: CGFloat, width: CGFloat? = nil)
    case badge(title: String, subtitle: String?)
    case thumbnail(title: String, fallback: String?)
}

public enum MarkdownObjectCommand {
    case copy, cut, remove, preview
}

@MainActor public struct MarkdownObjectAction {
    public let title: String
    public let icon: String?
    public let active: Bool
    public let children: [MarkdownObjectAction]
    public let perform: (() -> Void)?
    public init(_ title: String, icon: String? = nil, active: Bool = false,
                children: [MarkdownObjectAction] = [], perform: (() -> Void)? = nil) {
        self.title = title; self.icon = icon; self.active = active; self.children = children; self.perform = perform
    }
}

@MainActor public struct MarkdownObjectHost {
    public var command: ((MarkdownObjectCommand, [MarkdownLinkEvent], NSTextView, NSPasteboard) -> Void)?
    public var menu: (([MarkdownLinkEvent], NSTextView) -> [MarkdownObjectAction])?
    public var toolbar: ((MarkdownLinkEvent, NSTextView) -> [MarkdownObjectAction])?
    public var blockToolbar: ((MarkdownRegion, NSTextView) -> [MarkdownObjectAction])?
    public var resize: ((MarkdownLinkEvent, CGFloat, Bool, NSTextView) -> Void)?
    public var drag: (([MarkdownLinkEvent], NSEvent, NSTextView) -> Bool)?
    public var canGroup: ((MarkdownLinkEvent, MarkdownLinkEvent) -> Bool)?
    public init() {}
}

extension NSAttributedString.Key {
    static let standardObject = NSAttributedString.Key("MarkdownEngine.StandardObject")
    static let standardPhoto = NSAttributedString.Key("MarkdownEngine.StandardPhoto")
}

@MainActor final class MarkdownObjectState {
    var selected: [MarkdownLinkEvent] = []
    var selectionAnchor: MarkdownLinkEvent?
    var hovered: MarkdownLinkEvent?
    var source: NSRange?
    var outline: ObjectOutline?
    var toolbar: NativeObjectToolbarSurface?
    var toolbarSurface: NativeObjectToolbarSurface?
    var toolbarLink: MarkdownLinkEvent?
    var toolbarRegion: MarkdownRegion?
    var hide: DispatchWorkItem?
    var press: (point: NSPoint, collapseTo: MarkdownLinkEvent?)?
}

@MainActor final class ObjectOutline: NSView {
    var boxes: [(NSRect, Bool)] = [] {
        didSet { needsDisplay = true }
    }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.setStroke()
        for (rect, photo) in boxes where rect.intersects(dirtyRect) {
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), xRadius: 5, yRadius: 5)
            path.lineWidth = 1.5
            path.stroke()
            if photo, bounds.contains(NSPoint(x: rect.maxX - 2, y: rect.maxY - 2)) {
                NSColor.controlAccentColor.setFill()
                NSBezierPath(ovalIn: NSRect(x: rect.maxX - 8, y: rect.maxY - 8, width: 8, height: 8)).fill()
            }
        }
    }
}

@MainActor final class ObjectActionTarget: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func invoke(_ sender: Any?) { run() }
}

@MainActor final class ObjectToolbarButton: NSButton {
    var handler: ObjectActionTarget?
    var escape: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, let escape { escape(); return }
        super.keyDown(with: event)
    }
}

@MainActor final class ObjectMenuItem: NSMenuItem {
    var handler: ObjectActionTarget?
}

extension NativeTextView {
    var objectInteractionAvailable: Bool {
        configuration.interactiveObjects && !configuration.rawSourceMode && !hasMarkedText() && !compositionIsChanging
    }

    func clearObjectInteraction() {
        objects.hide?.cancel()
        objects.hide = nil
        objects.hovered = nil
        objects.press = nil
        objects.selected = []
        objects.selectionAnchor = nil
        objects.source = nil
        configuration.interactiveSourceOffset = nil
        (delegate as? NativeTextViewCoordinator)?.configuration.interactiveSourceOffset = nil
        objects.outline?.removeFromSuperview()
        objects.outline = nil
        clearObjectToolbar()
    }

    func objectSource(_ link: MarkdownLinkEvent?) {
        guard let coordinator = delegate as? NativeTextViewCoordinator, !hasMarkedText() else { return }
        let old = objects.source
        objects.source = link?.range
        configuration.interactiveSourceOffset = link?.range.location
        coordinator.configuration.interactiveSourceOffset = link?.range.location
        coordinator.activeTokenMemo = nil
        let ns = string as NSString
        let affected = [old, link?.range].compactMap { $0 }.filter { $0.location < ns.length }
            .map { ns.paragraphRange(for: NSRange(location: $0.location, length: 0)) }
        let viewportAnchor = sourceAnchor()
        if let link {
            setObjectSelection([])
            clearObjectToolbar()
            setSelectedRange(NSRange(location: min(link.range.location + (link.image ? 2 : 1), ns.length), length: 0))
        }
        lastMeasuredStandardExtent = nil
        coordinator.restyleParagraphs(affected, in: self)
        if let scroll = enclosingScrollView { recalcOverscroll(for: scroll, debugTag: "objectSource") }
        restoreSourceAnchor(viewportAnchor)
    }

    func referenceBox(_ link: MarkdownLinkEvent, preferPhoto: Bool = true) -> NSRect? {
        guard let manager = textLayoutManager, let store = textStorage, link.range.location < store.length,
              let content = manager.textContentManager,
              let start = content.location(content.documentRange.location, offsetBy: link.range.location),
              let end = content.location(start, offsetBy: link.range.length),
              let range = NSTextRange(location: start, end: end) else { return nil }
        if manager.textLayoutFragment(for: start)?.state != .layoutAvailable,
           let visible = standardVisibleSourceRange(), NSIntersectionRange(visible, link.range).length > 0 {
            manager.ensureLayout(for: range)
        }
        if preferPhoto, let fragment = manager.textLayoutFragment(for: start) as? MarkdownTextLayoutFragment,
           let box = fragment.localImageBox(for: link.range, at: fragment.layoutFragmentFrame.origin) {
            return box.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        }
        var box: NSRect?
        manager.enumerateTextSegments(in: range, type: .standard, options: [.rangeNotRequired]) { _, rect, _, _ in
            if rect.width > 0, rect.height > 0 { box = box.map { $0.union(rect) } ?? rect }
            return true
        }
        return box?.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    func standardObject(at point: NSPoint) -> MarkdownLinkEvent? {
        guard objectInteractionAvailable, let manager = textLayoutManager, let store = textStorage,
              let content = manager.textContentManager else { return nil }
        let container = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        guard let fragment = manager.textLayoutFragment(for: container),
              fragment.state == .layoutAvailable else { return nil }
        let start = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        let end = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.endLocation)
        guard start >= 0, start < end, end <= store.length else { return nil }
        var result: MarkdownLinkEvent?
        store.enumerateAttribute(.standardObject, in: NSRange(location: start, length: end - start)) { value, _, stop in
            guard let link = value as? MarkdownLinkEvent, let rect = referenceBox(link),
                  rect.insetBy(dx: -2, dy: -1).contains(point) else { return }
            result = link
            stop.pointee = true
        }
        return result
    }

    func setObjectSelection(_ links: [MarkdownLinkEvent]) {
        guard objects.selected != links else { return }
        objects.selected = links
        updateObjectOverlay()
        setAccessibilityHelp(links.isEmpty ? nil : links.map(\.label).joined(separator: "、"))
    }

    private func keyboardObjectSelection(_ links: [MarkdownLinkEvent]) {
        setObjectSelection(links)
        if let link = links.first, let rect = referenceBox(link) {
            scrollToVisible(rect)
            showObjectToolbar(link)
        }
    }

    func updateObjectOverlay() {
        guard !objects.selected.isEmpty || objects.outline != nil || objects.toolbar != nil,
              objectInteractionAvailable else { return }
        let viewport = visibleRect
        if objects.selected.isEmpty {
            objects.outline?.removeFromSuperview()
            objects.outline = nil
        } else {
            let outline = objects.outline ?? ObjectOutline(frame: viewport)
            if outline.superview !== self { addSubview(outline, positioned: .below, relativeTo: objects.toolbar) }
            objects.outline = outline
            if outline.frame != viewport { outline.frame = viewport }
            let next = objects.selected.compactMap { link -> (NSRect, Bool)? in
                guard let r = referenceBox(link), r.intersects(viewport) else { return nil }
                let resize = isEditable && textStorage?.attribute(.standardPhoto, at: link.range.location, effectiveRange: nil) != nil
                return (r.offsetBy(dx: -viewport.minX, dy: -viewport.minY), resize)
            }
            if !next.elementsEqual(outline.boxes, by: { $0 == $1 }) { outline.boxes = next }
        }
        if let toolbar = objects.toolbar {
            let hit = objects.toolbarLink.flatMap { referenceBox($0) } ?? objects.toolbarRegion.flatMap { blockBox($0) }
            guard let hit, hit.intersects(viewport) else { clearObjectToolbar(); return }
            placeObjectToolbar(toolbar, near: hit)
        }
    }

    func standardMouseDown(_ event: NSEvent) -> Bool {
        guard objectInteractionAvailable else { return false }
        let point = convert(event.locationInWindow, from: nil)
        if let link = objects.selected.first, objects.selected.count == 1, isEditable,
           let rect = referenceBox(link), let store = textStorage,
           link.range.location < store.length,
           store.attribute(.standardPhoto, at: link.range.location, effectiveRange: nil) != nil,
           hypot(point.x - rect.maxX, point.y - rect.maxY) <= 10,
           standardHost?.objects?.resize != nil {
            window?.makeFirstResponder(self)
            trackObjectResize(link, original: rect.width, event: event)
            return true
        }
        guard let link = standardObject(at: point) else {
            if selectNarrowTableCell(at: point) { return true }
            if let local = objects.source {
                let region = MarkdownLinkEvent(href: "", label: "", range: local, image: false)
                if referenceBox(region, preferPhoto: false)?.insetBy(dx: -2, dy: -2).contains(point) != true {
                    objectSource(nil)
                }
            }
            setObjectSelection([])
            clearObjectToolbar()
            return false
        }
        window?.makeFirstResponder(self)
        if objects.source != nil { objectSource(nil) }
        if event.clickCount == 2, isEditable {
            objectSource(link)
            return true
        }
        let flags = event.modifierFlags.intersection([.command, .shift])
        let grouping = standardHost?.objects?.canGroup
        let collapseOnMouseUp = flags.isEmpty && objects.selected.count > 1 && objects.selected.contains(link)
        if flags.contains(.shift), let anchor = objects.selectionAnchor, grouping?(anchor, link) != false {
            let start = min(anchor.range.location, link.range.location)
            let end = max(NSMaxRange(anchor.range), NSMaxRange(link.range))
            setObjectSelection(objectReferences(in: NSRange(location: start, length: end - start))
                .filter { grouping?(anchor, $0) != false })
        } else if flags.contains(.command) {
            let family = objects.selected.filter { grouping?($0, link) != false }
            let already = family.contains(link)
            setObjectSelection(already ? family.filter { $0 != link } :
                (family + [link]).sorted { $0.range.location < $1.range.location })
            objects.selectionAnchor = link
        } else {
            if !objects.selected.contains(link) { setObjectSelection([link]) }
            objects.selectionAnchor = link
        }
        setSelectedRange(NSRange(location: link.range.location, length: 0))
        if !flags.contains(.command), standardHost?.objects?.drag != nil {
            objects.press = (event.locationInWindow, collapseOnMouseUp ? link : nil)
        }
        return true
    }

    func objectReferences(in range: NSRange? = nil) -> [MarkdownLinkEvent] {
        guard let coordinator = delegate as? NativeTextViewCoordinator else { return [] }
        let source = string, ns = source as NSString
        return coordinator.parsedDocument(for: source).tokens.compactMap { token in
            guard range.map({ NSIntersectionRange($0, token.range).length > 0 }) ?? true else { return nil }
            return StandardMarkdownInspection.link(token, source: ns)
        }
    }

    func standardObjectCommand(_ selector: Selector) -> Bool {
        guard objectInteractionAvailable else { return false }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            if objects.source != nil { objectSource(nil); return true }
            if !objects.selected.isEmpty || objects.toolbar != nil {
                setObjectSelection([]); clearObjectToolbar(); return true
            }
        }
        guard !objects.selected.isEmpty else {
            if let region = blockAtSelection(), region.kind == .table,
               selector == #selector(NSResponder.insertTab(_:)) || selector == #selector(NSResponder.insertBacktab(_:)) {
                return moveInTable(region, backward: selector == #selector(NSResponder.insertBacktab(_:)))
            }
            let adjacent = selector == #selector(NSResponder.moveRight(_:)) ||
                selector == #selector(NSResponder.moveLeft(_:))
            guard adjacent, selectedRange().length == 0, objects.source == nil, let store = textStorage else { return false }
            let offset = selectedRange().location
            let forward = selector == #selector(NSResponder.moveRight(_:))
            let probe = forward ? offset : offset - 1
            guard probe >= 0, probe < store.length,
                  let link = store.attribute(.standardObject, at: probe, effectiveRange: nil) as? MarkdownLinkEvent else { return false }
            keyboardObjectSelection([link])
            return true
        }
        if selector == #selector(NSResponder.insertTab(_:)), let chosen = objects.selected.first {
            if objects.toolbar == nil { showObjectToolbar(chosen) }
            if let control = objects.toolbar?.firstAction, window?.makeFirstResponder(control) == true { return true }
        }
        if selector == #selector(NSResponder.deleteBackward(_:)) || selector == #selector(NSResponder.deleteForward(_:)) {
            return routeObjectCommand(.remove, to: .general)
        }
        if selector == #selector(NSResponder.moveRight(_:)) || selector == #selector(NSResponder.moveLeft(_:)) {
            let forward = selector == #selector(NSResponder.moveRight(_:))
            let edge = forward ? objects.selected.last.map { NSMaxRange($0.range) } : objects.selected.first?.range.location
            setObjectSelection([]); clearObjectToolbar()
            if let edge { setSelectedRange(NSRange(location: edge, length: 0)) }
            return true
        }
        if selector == #selector(NSResponder.moveUp(_:)) || selector == #selector(NSResponder.moveDown(_:)) {
            setObjectSelection([]); clearObjectToolbar(); return false
        }
        return false
    }

    func routeObjectCommand(_ command: MarkdownObjectCommand, to board: NSPasteboard) -> Bool {
        guard objectInteractionAvailable, !objects.selected.isEmpty, let handler = standardHost?.objects?.command else { return false }
        switch command {
        case .remove where !isEditable, .cut where !isEditable: return true
        default: break
        }
        handler(command, objects.selected, self, board)
        return true
    }

    func trackObjectResize(_ link: MarkdownLinkEvent, original: CGFloat, event: NSEvent) {
        guard let window else { return }
        let x = event.locationInWindow.x
        var width = original
        var changed = false
        let limit = max(40, (textContainer?.size.width ?? visibleRect.width) - 10)
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp { break }
            let desired = min(limit, max(40, original + next.locationInWindow.x - x))
            guard abs(desired - width) > 1 else { continue }
            changed = true; width = desired
            standardHost?.objects?.resize?(link, width, false, self)
            displayIfNeeded()
        }
        if changed { standardHost?.objects?.resize?(link, width, true, self) }
    }

    func hoverObject(_ event: NSEvent) -> Bool {
        guard objectInteractionAvailable else { return false }
        let point = convert(event.locationInWindow, from: nil)
        if objects.toolbar?.frame.contains(point) == true { objects.hide?.cancel(); objects.hide = nil; return true }
        if let link = standardObject(at: point) {
            objects.hide?.cancel(); objects.hide = nil
            if objects.hovered != link || objects.toolbar == nil {
                objects.hovered = link
                showObjectToolbar(link)
            }
            return true
        }
        if let region = blockAtPoint(point) {
            if objects.toolbarRegion == region, objects.toolbar != nil {
                objects.hide?.cancel(); objects.hide = nil
                return false
            }
            if let box = blockBox(region), box.intersects(visibleRect),
               let actions = standardHost?.objects?.blockToolbar?(region, self), !actions.isEmpty {
                objects.hovered = nil
                showStandardToolbar(actions, near: box)
                objects.toolbarRegion = region
                return false
            }
        }
        scheduleObjectHide()
        return false
    }

    func scheduleObjectHide() {
        guard objects.toolbar != nil, objects.hide == nil else { return }
        let timer = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.objects.hide = nil
            // The shelf's tracking area owns hover. No repeating cursor scan.
            guard self.objects.toolbar?.pointerInside != true else { return }
            self.objects.hovered = nil
            self.clearObjectToolbar()
        }
        objects.hide = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(220), execute: timer)
    }

    func clearObjectToolbar() {
        objects.hide?.cancel(); objects.hide = nil
        objects.toolbar?.resetHover()
        objects.toolbar?.replaceButtons([])
        objects.toolbar?.removeFromSuperview()
        objects.toolbar = nil
        objects.toolbarLink = nil
        objects.toolbarRegion = nil
    }

    func showObjectToolbar(_ link: MarkdownLinkEvent) {
        guard let rect = referenceBox(link), let actions = standardHost?.objects?.toolbar?(link, self),
              !actions.isEmpty else { clearObjectToolbar(); return }
        showStandardToolbar(actions, near: rect)
        objects.toolbarLink = link
    }

    private func showStandardToolbar(_ actions: [MarkdownObjectAction], near rect: NSRect) {
        clearObjectToolbar()
        let effect = objects.toolbarSurface ?? NativeObjectToolbarSurface(frame: .zero)
        objects.toolbarSurface = effect
        effect.onHover = { [weak self] inside in
            guard let self else { return }
            if inside { objects.hide?.cancel(); objects.hide = nil }
            else { scheduleObjectHide() }
        }
        var buttons: [NSButton] = []
        let slim = visibleRect.width < 430 && actions.count > 4
        let controls = slim ? Array(actions.prefix(2)) + [MarkdownObjectAction("更多", icon: "ellipsis", children: Array(actions.dropFirst(2)))] : actions
        for action in controls {
            let button = ObjectToolbarButton()
            button.bezelStyle = .inline
            button.isEnabled = action.perform != nil || !action.children.isEmpty
            button.setAccessibilityLabel(action.title)
            button.toolTip = action.title
            if let icon = action.icon, let image = NSImage(systemSymbolName: icon, accessibilityDescription: action.title) {
                button.image = image
            } else { button.title = action.title }
            if action.active {
                button.contentTintColor = .controlAccentColor
                button.setAccessibilityValue("已选择")
                if action.icon == nil { button.title = "✓ " + action.title }
            }
            button.escape = { [weak self] in
                guard let self else { return }
                window?.makeFirstResponder(self)
                clearObjectToolbar()
            }
            button.handler = ObjectActionTarget { [weak button] in
                if !action.children.isEmpty, let button {
                    Self.objectMenu(action.children).popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height), in: button)
                } else { action.perform?() }
            }
            button.target = button.handler
            button.action = #selector(ObjectActionTarget.invoke(_:))
            buttons.append(button)
        }
        effect.replaceButtons(buttons)
        addSubview(effect, positioned: .above, relativeTo: nil)
        objects.toolbar = effect
        placeObjectToolbar(effect, near: rect)
    }

    func blockAtPoint(_ viewPoint: NSPoint) -> MarkdownRegion? {
        guard objectInteractionAvailable, visibleRect.contains(viewPoint) else { return nil }
        if let overlay = wideTableOverlays.values.first(where: { $0.bounds.contains($0.convert(viewPoint, from: self)) }) {
            return currentRichBlock(at: overlay.anchorTextLocation)
        }
        return currentRichBlock(at: characterIndexForInsertion(at: viewPoint))
    }

    @discardableResult
    func selectRenderedTableCell(_ cell: (row: Int, column: Int), at offset: Int) -> Bool {
        guard objectInteractionAvailable, isEditable, let region = currentRichBlock(at: offset),
              region.kind == .table else { return false }
        let row = MarkdownEditorAccess.tableCells(in: string, table: region).filter { $0.row == cell.row }
        guard let next = row.first(where: { $0.column == cell.column }) ?? row.last else { return false }
        if objects.source != nil { objectSource(nil) }
        setObjectSelection([]); clearObjectToolbar()
        window?.makeFirstResponder(self)
        setSelectedRange(NSRange(location: next.range.location, length: 0))
        return true
    }

    private func selectNarrowTableCell(at point: NSPoint) -> Bool {
        guard let region = blockAtPoint(point), region.kind == .table, let store = textStorage,
              NSMaxRange(region.header) <= store.length,
              let box = referenceBox(MarkdownLinkEvent(href: "", label: "", range: region.header, image: false)),
              box.contains(point) else { return false }
        var geometry: MarkdownTableGeometry?
        store.enumerateAttribute(.markdownTableGeometry, in: region.header) { value, _, stop in
            if let shape = value as? MarkdownTableGeometry { geometry = shape; stop.pointee = true }
        }
        guard let cell = geometry?.cell(at: NSPoint(x: point.x - box.minX, y: point.y - box.minY)) else { return false }
        return selectRenderedTableCell(cell, at: region.range.location)
    }

    private func blockAtSelection() -> MarkdownRegion? {
        currentRichBlock(at: selectedRange().location)
    }

    private func currentRichBlock(at offset: Int) -> MarkdownRegion? {
        guard let store = textStorage, offset >= 0, offset < store.length,
              store.attribute(.standardFold, at: offset, effectiveRange: nil) as? Int != 2,
              let coordinator = delegate as? NativeTextViewCoordinator else { return nil }
        let source = store.string
        let blocks = coordinator.parsedDocument(for: source).blocks
        var lo = 0, hi = blocks.count
        while lo < hi {
            let middle = lo + (hi - lo) / 2
            if NSMaxRange(blocks[middle].range) <= offset { lo = middle + 1 } else { hi = middle }
        }
        guard blocks.indices.contains(lo), NSLocationInRange(offset, blocks[lo].range),
              [.heading, .fencedCode, .table, .blockquote].contains(blocks[lo].kind) else { return nil }
        // Paint and hover only need the current region. A structural action
        // resolves the complete section extent against current source on demand.
        return MarkdownRegion.regions(in: source as NSString, blocks: [blocks[lo]]).first
    }

    private func blockBox(_ region: MarkdownRegion) -> NSRect? {
        let location = region.header.location
        if let overlay = wideTableOverlays.values.first(where: { NSLocationInRange($0.anchorTextLocation, region.range) }) {
            return convert(overlay.bounds, from: overlay).intersection(visibleRect)
        }
        if let box = referenceBox(MarkdownLinkEvent(href: "", label: "", range: region.header, image: false)),
           box.intersects(visibleRect) { return box }
        // For a tall scrollable block, pin the single toolbar to the visible
        // portion, rather than keeping an off-screen control alive.
        guard let visible = standardVisibleSourceRange(), NSIntersectionRange(visible, region.range).length > 0,
              let store = textStorage, location < store.length else { return nil }
        return NSRect(x: visibleRect.minX + 8, y: visibleRect.minY + 27,
                      width: min(370, max(0, visibleRect.width - 16)), height: 15)
    }

    private func moveInTable(_ region: MarkdownRegion, backward: Bool) -> Bool {
        guard isEditable, let store = textStorage, NSMaxRange(region.range) <= store.length else { return false }
        let caret = selectedRange().location
        let cells = MarkdownEditorAccess.tableCellPositions(in: store.string, table: region)
        let next = backward ? cells.last(where: { $0.offset < caret }) : cells.first(where: { $0.offset > caret })
        guard !cells.isEmpty else { return false }
        let destination = next?.offset ?? (backward ? region.range.location : NSMaxRange(region.range))
        setSelectedRange(NSRange(location: destination, length: 0))
        scrollRangeToVisible(selectedRange())
        return true
    }

    private func placeObjectToolbar(_ view: NSView, near box: NSRect) {
        let clip = visibleRect
        let x = min(max(clip.minX + 4, box.midX - view.frame.width / 2), max(clip.minX + 4, clip.maxX - view.frame.width - 4))
        let ideal = box.minY - view.frame.height - 4
        let y = min(max(ideal, clip.minY + 3), max(clip.minY + 3, clip.maxY - view.frame.height - 3))
        let origin = NSPoint(x: x, y: y)
        if view.frame.origin != origin { view.setFrameOrigin(origin) }
    }

    static func objectMenu(_ actions: [MarkdownObjectAction]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for action in actions {
            if action.title.isEmpty { menu.addItem(.separator()); continue }
            let row = ObjectMenuItem(title: action.title, action: nil, keyEquivalent: "")
            if action.active { row.state = .on }
            if !action.children.isEmpty {
                row.submenu = objectMenu(action.children)
            } else if let perform = action.perform {
                row.handler = ObjectActionTarget(perform)
                row.target = row.handler
                row.action = #selector(ObjectActionTarget.invoke(_:))
            } else {
                row.isEnabled = false
            }
            menu.addItem(row)
        }
        return menu
    }
}

extension MarkdownEditorAccess {
    public static func registerObjectUndo(in manager: UndoManager, name: String, _ register: () -> Void) {
        // Never close an AppKit-owned event group. Foundation has already
        // installed a run-loop observer to close it and would crash if it
        // fired after somebody closed the group manually.
        if manager.isUndoing || manager.isRedoing || manager.groupingLevel > 0 {
            register()
            manager.setActionName(name)
            return
        }
        let automatic = manager.groupsByEvent
        if automatic { manager.groupsByEvent = false }
        manager.beginUndoGrouping()
        register()
        manager.setActionName(name)
        manager.endUndoGrouping()
        if automatic { manager.groupsByEvent = true }
    }

    public static func interactiveBounds(of reference: MarkdownLinkEvent, in view: NSTextView) -> NSRect? {
        guard let editor = view as? NativeTextView else { return nil }
        editor.ensureVisibleLayout()
        return editor.referenceBox(reference)
    }

    public static func interactiveToolbarCount(in view: NSTextView) -> Int {
        (view as? NativeTextView)?.objects.toolbar == nil ? 0 : 1
    }

    public static func nativeToolbarTreatment(in view: NSTextView) -> String? {
        (view as? NativeTextView)?.objects.toolbar?.treatmentName
    }

    @discardableResult
    public static func routeInteractiveCommand(_ command: MarkdownObjectCommand, in view: NSTextView, to board: NSPasteboard) -> Bool {
        (view as? NativeTextView)?.routeObjectCommand(command, to: board) ?? false
    }

    public static func clearInteractiveObjects(in view: NSTextView) {
        (view as? NativeTextView)?.clearObjectInteraction()
    }

    public static func interactiveSelection(in view: NSTextView) -> [MarkdownLinkEvent] {
        (view as? NativeTextView)?.objects.selected ?? []
    }

    public static func interactiveSourceRange(in view: NSTextView) -> NSRange? {
        guard let editor = view as? NativeTextView, let range = editor.objects.source,
              editor.configuration.interactiveSourceOffset == range.location,
              let coordinator = editor.delegate as? NativeTextViewCoordinator,
              coordinator.configuration.interactiveSourceOffset == range.location else { return nil }
        return range
    }

    public static func editObjectSource(_ link: MarkdownLinkEvent, in view: NSTextView) {
        guard let editor = view as? NativeTextView, editor.objectInteractionAvailable, editor.isEditable else { return }
        editor.window?.makeFirstResponder(editor)
        editor.objectSource(link)
    }

    public static func refreshObjectViewport(in view: NSTextView, changed: NSRange? = nil) {
        guard let editor = view as? NativeTextView, editor.objectInteractionAvailable,
              let coordinator = editor.delegate as? NativeTextViewCoordinator,
              let target = changed ?? editor.standardVisibleSourceRange(), target.length > 0 else { return }
        let anchor = editor.sourceAnchor()
        editor.lastMeasuredStandardExtent = nil
        coordinator.restyleParagraphs([target], in: editor)
        if let scroll = editor.enclosingScrollView { editor.recalcOverscroll(for: scroll, debugTag: "ObjectViewport") }
        editor.restoreSourceAnchor(anchor)
        editor.updateObjectOverlay()
    }

    public static func refreshObject(_ link: MarkdownLinkEvent, in view: NSTextView, preserveViewport: Bool = true) {
        guard let editor = view as? NativeTextView, editor.objectInteractionAvailable,
              let coordinator = editor.delegate as? NativeTextViewCoordinator, let store = editor.textStorage,
              link.range.location < store.length, link.range.length <= store.length - link.range.location else { return }
        let anchor = preserveViewport ? editor.sourceAnchor() : nil
        editor.lastMeasuredStandardExtent = nil
        coordinator.restyleParagraphs([(store.string as NSString).paragraphRange(for: link.range)], in: editor)
        if let scroll = editor.enclosingScrollView { editor.recalcOverscroll(for: scroll, debugTag: "ObjectPresentation") }
        editor.ensureVisibleLayout()
        editor.restoreSourceAnchor(anchor)
        editor.updateObjectOverlay()
    }

    public static func replaceObjectPair(left: NSTextView, right: NSTextView,
                                         leftMutation: MarkdownTextMutation, rightMutation: MarkdownTextMutation,
                                         canApply: @escaping () -> Bool = { true },
                                         applied: @escaping (Bool) -> Void = { _ in },
                                         blocked: @escaping () -> Void) -> Bool {
        guard left !== right, leftMutation.range.location <= left.string.utf16.count,
            NSMaxRange(leftMutation.range) <= left.string.utf16.count,
            rightMutation.range.location <= right.string.utf16.count,
            NSMaxRange(rightMutation.range) <= right.string.utf16.count else { return false }
        let edit = PairedObjectEdit(left, right, leftMutation: leftMutation, rightMutation: rightMutation,
                                   canApply: canApply, applied: applied, blocked: blocked)
        return edit.schedule()
    }

    public static func replaceObjectSource(in view: NSTextView, range: NSRange, expected: String, replacement: String,
                                           action: String, registerNativeUndo: Bool = true) -> Bool {
        guard let editor = view as? NativeTextView, editor.isEditable, !editor.hasMarkedText(),
              let coordinator = editor.delegate as? NativeTextViewCoordinator, let storage = editor.textStorage,
              range.location <= storage.length, range.length <= storage.length - range.location,
              (storage.string as NSString).substring(with: range).utf8.elementsEqual(expected.utf8) else { return false }
        editor.setObjectSelection([])
        editor.clearObjectToolbar()
        return coordinator.replaceSource(editor, range: range, with: replacement, actionName: action,
                                         registerNativeUndo: registerNativeUndo)
    }
}


/// Cross-pane moves are one undoable transaction owned by the destination, not
/// two independent undo entries that can resurrect or lose a reference.
@MainActor final class PairedObjectEdit: NSObject {
    weak var left: NSTextView?
    weak var right: NSTextView?
    let leftBefore: String
    let rightBefore: String
    let leftAfter: String
    let rightAfter: String
    let canApply: () -> Bool
    let applied: (Bool) -> Void
    let blocked: () -> Void

    init(_ left: NSTextView, _ right: NSTextView, leftMutation: MarkdownTextMutation,
         rightMutation: MarkdownTextMutation, canApply: @escaping () -> Bool,
         applied: @escaping (Bool) -> Void, blocked: @escaping () -> Void) {
        self.left = left; self.right = right
        leftBefore = left.string; rightBefore = right.string
        leftAfter = (leftBefore as NSString).replacingCharacters(in: leftMutation.range, with: leftMutation.replacement)
        rightAfter = (rightBefore as NSString).replacingCharacters(in: rightMutation.range, with: rightMutation.replacement)
        self.canApply = canApply; self.applied = applied; self.blocked = blocked
    }

    func schedule() -> Bool {
        guard let undo = left?.undoManager, canApply() else { return false }
        if undo.groupingLevel == 0 { return apply(forward: true) }
        // Wait for the prior native event to actually finish, then verify
        // both unchanged buffers before moving anything. This is not a
        // delayed stale edit: the demand and exact source are fenced below.
        Task { @MainActor in
            for _ in 0..<30 {
                try? await Task.sleep(for: .milliseconds(4))
                guard canApply(), let manager = left?.undoManager else { blocked(); return }
                if manager.groupingLevel == 0 { _ = apply(forward: true); return }
            }
            blocked()
        }
        return true
    }

    func apply(forward: Bool) -> Bool {
        guard canApply(), let left, let right, let manager = left.undoManager,
              left.isEditable, right.isEditable, !left.hasMarkedText(), !right.hasMarkedText() else { blocked(); return false }
        let fromL = forward ? leftBefore : leftAfter, toL = forward ? leftAfter : leftBefore
        let fromR = forward ? rightBefore : rightAfter, toR = forward ? rightAfter : rightBefore
        guard left.string.utf8.elementsEqual(fromL.utf8), right.string.utf8.elementsEqual(fromR.utf8) else {
            blocked(); return false
        }
        // AppKit can internally close undo groups during shouldChangeText.
        // Call the styling delegate directly rather than toggling arbitrary
        // Foundation undo levels around AppKit operations.
        left.breakUndoCoalescing()
        right.breakUndoCoalescing()
        func replace(_ view: NSTextView, _ before: String, _ after: String) -> Bool {
            // Compress the undo edit to the changed section; restoring the full
            // backing buffer would discard existing viewport and attribute work.
            var a = Array(before.utf16), b = Array(after.utf16)
            let countA = a.count
            var front = 0
            while front < min(a.count, b.count), a[front] == b[front] { front += 1 }
            while a.count > front, b.count > front, a.last == b.last { a.removeLast(); b.removeLast() }
            // Enforce UTF-16 scalar boundaries when the common prefix or suffix
            // happens to run into a surrogate pair.
            if front > 0, front < a.count, (0xDC00...0xDFFF).contains(a[front]) { front -= 1 }
            if a.count < countA, let last = a.last, (0xD800...0xDBFF).contains(last) {
                return MarkdownEditorAccess.replaceObjectSource(in: view, range: NSRange(location: 0, length: countA),
                    expected: before, replacement: after, action: "跨编辑器移动附件", registerNativeUndo: false)
            }
            let range = NSRange(location: front, length: a.count - front)
            let replacement = String(decoding: b.dropFirst(front), as: UTF16.self)
            return MarkdownEditorAccess.replaceObjectSource(in: view, range: range,
                expected: (before as NSString).substring(with: range), replacement: replacement, action: "跨编辑器移动附件", registerNativeUndo: false)
        }
        let appliedLeft = replace(left, fromL, toL)
        let appliedRight = appliedLeft && replace(right, fromR, toR)
        if appliedLeft && !appliedRight { _ = replace(left, toL, fromL) }
        guard appliedRight else { blocked(); return false }
        applied(forward)
        MarkdownEditorAccess.registerObjectUndo(in: manager, name: "跨编辑器移动附件") {
            manager.registerUndo(withTarget: left) { [pair = self] _ in
                MainActor.assumeIsolated { _ = pair.apply(forward: !forward) }
            }
        }
        return true
    }
}
