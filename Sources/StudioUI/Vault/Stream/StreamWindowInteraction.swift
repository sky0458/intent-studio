import AppKit
import StudioCore
import SwiftUI

enum StreamLaneSource: Equatable {
    case project(String)
    case pane(UUID)
}

enum StreamLaneDestination: Equatable {
    case pane(UUID)
    case beforeProject(String)
}

enum StreamDropSide: CaseIterable {
    case left, right
    var after: Bool { self == .right }
    var title: String { self == .left ? "左侧分屏" : "右侧分屏" }
}

struct StreamEditorFocusStamp: Equatable {
    let pane: UUID
    let demand: String
    let selection: UUID
}

struct StreamQuickFocusStamp: Equatable {
    let pane: UUID
    let id: UUID
}

/// One event monitor scoped to the main content window. It never observes
/// other apps and never turns an attachment or editor gesture into a lane drag.
@MainActor
final class StreamWindowInteraction: NSObject, NSDraggingSource {
    static let laneType = NSPasteboard.PasteboardType("com.sky0458.intent-studio.native-workspace-lane.v2")

    private(set) weak var workspace: StreamWorkspace?
    private weak var content: NSView?
    private weak var window: NSWindow?
    private var monitor: Any?
    private var sources: [ObjectIdentifier: WeakView<StreamLaneDragSourceView>] = [:]
    private var targets: [ObjectIdentifier: WeakView<StreamLaneDropView>] = [:]
    private var press: Press?
    private var active: Ticket?
    private var liveSequence: Int?
    var isDragging: Bool { active != nil }
    var ownerWindow: NSWindow? { window }
    var pointerProbe: String {
        "content=\(String(describing: content?.visibleWindowRect)); press=\(String(describing: press?.source?.source)); active=\(String(describing: active?.source)); "
        + sources.values.compactMap(\.item).map { "\(String(describing: $0.source)) rect \($0.visibleWindowRect) ownWindow=\($0.window === window)" }.joined(separator: "; ")
    }

    private struct Press {
        let point: NSPoint
        weak var source: StreamLaneDragSourceView?
        let editor: StreamEditorFocusStamp?
        let quick: StreamQuickFocusStamp?
    }

    private struct Ticket {
        let nonce: UUID
        let source: StreamLaneSource
        let vault: VaultStore
    }

    private final class WeakView<View: NSView> {
        weak var item: View?
        init(_ item: View) { self.item = item }
    }

    init(workspace: StreamWorkspace) { self.workspace = workspace }

    func attach(_ content: NSView) {
        guard let owner = content.window else { return }
        self.content = content
        guard window !== owner || monitor == nil else { return }
        stopMonitoring()
        window = owner
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }
            return self.route(event)
        }
    }

    func detach(_ view: NSView) {
        guard content === view else { return }
        content = nil
        stopMonitoring()
        window = nil
        press = nil
        endDrag()
    }

    private func stopMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    func register(_ view: StreamLaneDragSourceView) { sources[ObjectIdentifier(view)] = WeakView(view) }
    func unregister(_ view: StreamLaneDragSourceView) { sources[ObjectIdentifier(view)] = nil }
    func register(_ view: StreamLaneDropView) {
        targets[ObjectIdentifier(view)] = WeakView(view)
        view.invalidateHint()
    }
    func unregister(_ view: StreamLaneDropView) { targets[ObjectIdentifier(view)] = nil }

    /// NSEvents are delivered by AppKit in production. The headless
    /// diagnostics can inject a recorder at the one WindowServer boundary.
    func route(_ event: NSEvent, begin: (@MainActor (StreamLaneDragSourceView, NSDraggingItem, NSEvent) -> Void)? = nil) -> NSEvent? {
        guard let window, let workspace, event.window === window else { return event }
        let point = event.locationInWindow
        switch event.type {
        case .leftMouseDown:
            guard let content, content.visibleWindowRect.contains(point), active == nil else { press = nil; return event }
            let found = sources.values.compactMap(\.item).first {
                $0.window === window && $0.visibleWindowRect.contains(point) && $0.source != nil
            }
            // Record the outbound card now but actually fold it after the
            // click is delivered. Its height must not shift the click target.
            press = .init(point: point, source: found, editor: workspace.externalEditor(at: point, window: window),
                          quick: workspace.externalQuick(at: point, window: window))
        case .leftMouseDragged:
            guard let press, let view = press.source, view.window === window, active == nil,
                  Self.distanceSquared(press.point, point) >= 25,
                  let item = prepareDrag(view, at: point) else { return event }
            self.press = nil
            if let begin { begin(view, item, event) }
            else {
                let session = view.beginDraggingSession(with: [item], event: event, source: self)
                if active != nil { liveSequence = session.draggingSequenceNumber }
                session.animatesToStartingPositionsOnCancelOrFail = true
            }
            return nil
        case .leftMouseUp:
            guard let press else { return event }
            self.press = nil
            guard Self.distanceSquared(press.point, point) < 25, press.editor != nil || press.quick != nil else { return event }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window, !isDragging else { return }
                workspace.finishOutsideClick(editor: press.editor, quick: press.quick)
            }
        default: break
        }
        return event
    }

    private static func distanceSquared(_ a: NSPoint, _ b: NSPoint) -> CGFloat {
        let x = a.x - b.x, y = a.y - b.y
        return x * x + y * y
    }

    private func prepareDrag(_ view: StreamLaneDragSourceView, at point: NSPoint) -> NSDraggingItem? {
        guard let source = view.source, let workspace, let vault = workspace.documents.store,
              workspace.validLaneSource(source) else { return nil }
        let nonce = UUID()
        let paste = NSPasteboardItem()
        guard paste.setString(nonce.uuidString, forType: Self.laneType) else { return nil }
        active = .init(nonce: nonce, source: source, vault: vault)
        invalidateTargets()
        let item = NSDraggingItem(pasteboardWriter: paste)
        let image = view.dragImage()
        let location = view.convert(point, from: nil)
        item.setDraggingFrame(.init(x: location.x - 12, y: location.y - image.size.height / 2,
                                    width: image.size.width, height: image.size.height), contents: image)
        return item
    }

    func operation(for destination: StreamLaneDestination, side: StreamDropSide) -> NSDragOperation {
        guard let active, let workspace, workspace.documents.store === active.vault,
              workspace.canDropLane(active.source, on: destination, after: side.after) else { return [] }
        if case .pane = active.source { return .move }
        if case .beforeProject = destination { return .move }
        return .copy
    }

    func recognizes(_ drag: any NSDraggingInfo) -> Bool {
        guard let active, let workspace, active.vault === workspace.documents.store,
              let sender = drag.draggingSource as? StreamWindowInteraction, sender === self,
              drag.draggingDestinationWindow === window,
              liveSequence == nil || liveSequence == drag.draggingSequenceNumber,
              let raw = drag.draggingPasteboard.string(forType: Self.laneType) else { return false }
        return raw == active.nonce.uuidString
    }

    @discardableResult
    func drop(_ drag: any NSDraggingInfo, on destination: StreamLaneDestination, side: StreamDropSide) -> Bool {
        guard recognizes(drag), let active, !operation(for: destination, side: side).isEmpty,
              let workspace else { return false }
        // Authenticate once, then consume. AppKit may send conclude / end
        // after the layout has already reflowed around the new split.
        endDrag()
        return workspace.acceptLane(active.source, on: destination, after: side.after)
    }

    func endDrag() {
        active = nil
        liveSequence = nil
        invalidateTargets()
    }

    private func invalidateTargets() {
        targets = targets.filter { $0.value.item != nil }
        for target in targets.values { target.item?.invalidateHint() }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication && active != nil ? [.copy, .move] : []
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        guard liveSequence == nil || liveSequence == session.draggingSequenceNumber else { return }
        endDrag()
    }
}

extension NSView {
    /// Clipping matters when a pane header or a source row has been
    /// scrolled partly outside its native scroll view.
    fileprivate var visibleWindowRect: NSRect {
        let clipped = visibleRect.intersection(bounds)
        guard window != nil, !isHiddenOrHasHiddenAncestor, !clipped.isEmpty else { return .null }
        return convert(clipped, to: nil)
    }
}

struct StreamWindowPointerBridge: NSViewRepresentable {
    let interaction: StreamWindowInteraction
    func makeNSView(context: Context) -> Bridge { Bridge() }
    func updateNSView(_ view: Bridge, context: Context) {
        if view.interaction !== interaction { view.interaction?.detach(view) }
        view.interaction = interaction
        interaction.attach(view)
    }
    static func dismantleNSView(_ view: Bridge, coordinator: ()) { view.interaction?.detach(view) }

    @MainActor final class Bridge: NSView {
        weak var interaction: StreamWindowInteraction?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { interaction?.detach(self) } else { interaction?.attach(self) }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

struct StreamLaneDragSource: NSViewRepresentable {
    let interaction: StreamWindowInteraction
    let source: StreamLaneSource
    let label: String

    func makeNSView(context: Context) -> StreamLaneDragSourceView { StreamLaneDragSourceView() }
    func updateNSView(_ view: StreamLaneDragSourceView, context: Context) {
        if view.interaction !== interaction { view.interaction?.unregister(view) }
        view.interaction = interaction
        view.source = source
        view.label = label
        interaction.register(view)
    }
    static func dismantleNSView(_ view: StreamLaneDragSourceView, coordinator: ()) { view.interaction?.unregister(view) }
}

@MainActor final class StreamLaneDragSourceView: NSView {
    weak var interaction: StreamWindowInteraction?
    var source: StreamLaneSource?
    var label = ""
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func dragImage() -> NSImage {
        let title = String(label.prefix(60))
        let result = NSImage(size: .init(width: 168, height: 31), flipped: true) { rect in
            NSColor.windowBackgroundColor.withAlphaComponent(0.94).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7).fill()
            NSColor.controlAccentColor.withAlphaComponent(0.64).setStroke()
            NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7).stroke()
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            (title as NSString).draw(in: rect.insetBy(dx: 10, dy: 7), withAttributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium), .paragraphStyle: style, .foregroundColor: NSColor.labelColor
            ])
            return true
        }
        return result
    }
}

struct StreamLaneDropTarget: NSViewRepresentable {
    let interaction: StreamWindowInteraction
    let destination: StreamLaneDestination

    func makeNSView(context: Context) -> StreamLaneDropView { StreamLaneDropView() }
    func updateNSView(_ view: StreamLaneDropView, context: Context) {
        if view.interaction !== interaction { view.interaction?.unregister(view) }
        view.interaction = interaction
        view.destination = destination
        interaction.register(view)
    }
    static func dismantleNSView(_ view: StreamLaneDropView, coordinator: ()) { view.interaction?.unregister(view) }
}

/// The AppKit target covers the lane and receives actual native drag callbacks.
/// Idle it is transparent to *all* normal hit testing and attachment drags.
@MainActor final class StreamLaneDropView: NSView {
    weak var interaction: StreamWindowInteraction?
    var destination: StreamLaneDestination?
    private(set) var highlighted: StreamDropSide?
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([StreamWindowInteraction.laneType])
        setAccessibilityElement(false)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard interaction?.isDragging == true, let destination else { return nil }
        if case .beforeProject = destination, interaction?.operation(for: destination, side: .left).isEmpty != false { return nil }
        return super.hitTest(point)
    }

    func paintBox(_ side: StreamDropSide) -> NSRect {
        let shown = bounds.intersection(visibleRect)
        guard !shown.isNull, let destination else { return .null }
        if case .beforeProject = destination { return shown }
        let width = min(shown.width / 2, min(150, max(76, shown.width * 0.34)))
        return NSRect(x: side == .left ? shown.minX : shown.maxX - width,
                      y: shown.minY, width: width, height: shown.height)
    }

    private func side(at drag: any NSDraggingInfo) -> StreamDropSide? {
        guard let interaction, let destination, interaction.recognizes(drag) else { return nil }
        let point = convert(drag.draggingLocation, from: nil)
        if case .beforeProject = destination {
            return paintBox(.left).contains(point) ? .left : nil
        }
        return StreamDropSide.allCases.first {
            paintBox($0).contains(point) && !interaction.operation(for: destination, side: $0).isEmpty
        }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let next = side(at: sender)
        setHighlight(next)
        guard let next, let destination else { return [] }
        return interaction?.operation(for: destination, side: next) ?? []
    }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { setHighlight(nil) }
    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { side(at: sender) != nil }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let next = side(at: sender), let destination else { return false }
        return interaction?.drop(sender, on: destination, side: next) ?? false
    }
    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) { setHighlight(nil) }
    override func wantsPeriodicDraggingUpdates() -> Bool { false }

    private func setHighlight(_ value: StreamDropSide?) {
        if highlighted != value { highlighted = value; needsDisplay = true }
    }

    func invalidateHint() {
        if interaction?.isDragging != true { highlighted = nil }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let interaction, interaction.isDragging, let destination else { return }
        if case .beforeProject = destination {
            guard highlighted != nil else { return }
            let rect = paintBox(.left)
            NSColor.controlAccentColor.setFill()
            NSBezierPath(rect: .init(x: rect.minX + 2, y: rect.minY + 1, width: max(0, rect.width - 4), height: 2)).fill()
            return
        }
        for side in StreamDropSide.allCases where !interaction.operation(for: destination, side: side).isEmpty {
            let box = paintBox(side).insetBy(dx: 5, dy: 6)
            guard !box.isEmpty, box.intersects(dirtyRect) else { continue }
            let selected = highlighted == side
            let base = NSBezierPath(roundedRect: box, xRadius: 10, yRadius: 10)
            NSColor.controlAccentColor.withAlphaComponent(selected ? 0.31 : 0.13).setFill()
            base.fill()
            NSColor.controlAccentColor.withAlphaComponent(selected ? 1 : 0.70).setStroke()
            base.lineWidth = selected ? 2.5 : 1.4
            base.stroke()
            let width = min(box.width - 6, 102)
            guard width > 0 else { continue }
            let chip = NSRect(x: box.midX - width / 2, y: box.midY - 14, width: width, height: 28)
            NSColor.windowBackgroundColor.withAlphaComponent(0.96).setFill()
            NSBezierPath(roundedRect: chip, xRadius: 7, yRadius: 7).fill()
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            (side.title as NSString).draw(in: chip.insetBy(dx: 2, dy: 5), withAttributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .paragraphStyle: paragraph,
                .foregroundColor: NSColor.labelColor
            ])
        }
    }
}
