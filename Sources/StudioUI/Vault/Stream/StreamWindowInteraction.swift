import AppKit
import StudioCore
import SwiftUI

enum StreamLaneSource: Equatable {
    case project(String)
    case pane(UUID)
}

enum StreamLaneDestination: Equatable {
    case insertion(StreamLaneGap)
    case beforeProject(String)
}

enum StreamDropSurface: Equatable {
    case rail(StreamInsertionRail)
    case navigator(String)
}

struct StreamEditorFocusStamp: Equatable {
    let pane: UUID
    let demand: String
    let selection: UUID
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
    private var blanks: [ObjectIdentifier: WeakView<StreamTimelineBlankView>] = [:]
    private var press: Press?
    private var active: Ticket?
    private var liveSequence: Int?
    var isDragging: Bool { active != nil }
    var ownerWindow: NSWindow? { window }
    var pointerProbe: String {
        "content=\(String(describing: content?.streamVisibleWindowRect)); press=\(String(describing: press?.source?.source)); active=\(String(describing: active?.source)); "
        + sources.values.compactMap(\.item).map { "\(String(describing: $0.source)) rect \($0.streamVisibleWindowRect) ownWindow=\($0.window === window)" }.joined(separator: "; ")
    }

    private struct Press {
        let point: NSPoint
        weak var source: StreamLaneDragSourceView?
        let editor: StreamEditorFocusStamp?
        weak var blank: StreamTimelineBlankView?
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

    func register(_ view: StreamTimelineBlankView) { blanks[ObjectIdentifier(view)] = WeakView(view) }
    func unregister(_ view: StreamTimelineBlankView) { blanks[ObjectIdentifier(view)] = nil }

    /// NSEvents are delivered by AppKit in production. The headless
    /// diagnostics can inject a recorder at the one WindowServer boundary.
    func route(_ event: NSEvent, begin: (@MainActor (StreamLaneDragSourceView, NSDraggingItem, NSEvent) -> Void)? = nil) -> NSEvent? {
        guard let window, let workspace, event.window === window else { return event }
        let point = event.locationInWindow
        switch event.type {
        case .leftMouseDown:
            guard let content, content.streamVisibleWindowRect.contains(point), active == nil else { press = nil; return event }
            let found = sources.values.compactMap(\.item).first {
                $0.window === window && $0.streamVisibleWindowRect.contains(point) && $0.source != nil
            }
            // Record the outbound card now but actually fold it after the
            // click is delivered. Its height must not shift the click target.
            let selectionKeys: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
            let blank = event.clickCount == 2 && event.modifierFlags.intersection(selectionKeys).isEmpty
                ? blanks.values.compactMap(\.item).first { $0.window === window && $0.emptyWindowRect.contains(point) } : nil
            press = .init(point: point, source: found, editor: workspace.externalEditor(at: point, window: window), blank: blank)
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
            guard Self.distanceSquared(press.point, point) < 25 else { return event }
            if event.clickCount == 2, let blank = press.blank, blank.emptyWindowRect.contains(point), let lane = blank.pane {
                let vault = workspace.documents.store
                Task { @MainActor [weak self, weak window] in
                    guard let self, let window, ownerWindow === window, !isDragging, workspace.documents.store === vault,
                          let pane = workspace.panes.first(where: { $0.id == lane }) else { return }
                    await workspace.beginQuick(pane)
                }
            } else if let stamp = press.editor {
                DispatchQueue.main.async { [weak self, weak window] in
                    guard let self, let window, self.window === window, !isDragging else { return }
                    workspace.finishOutsideClick(editor: stamp)
                }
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

    func operation(for destination: StreamLaneDestination) -> NSDragOperation {
        guard let active, let workspace, workspace.documents.store === active.vault,
              let plan = workspace.laneDropPlan(active.source, destination) else { return [] }
        return plan.isMove ? .move : .copy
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
    func drop(_ drag: any NSDraggingInfo, on destination: StreamLaneDestination) -> Bool {
        guard recognizes(drag), let active, let workspace,
              let plan = workspace.laneDropPlan(active.source, destination) else { return false }
        // Authenticate once, then consume. AppKit may send conclude / end
        // after the layout has already reflowed around the new split.
        endDrag()
        return workspace.applyLaneDrop(plan)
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
    var streamVisibleWindowRect: NSRect {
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

struct StreamTimelineBlankRegion: NSViewRepresentable {
    let interaction: StreamWindowInteraction
    let pane: UUID

    func makeNSView(context: Context) -> StreamTimelineBlankView { StreamTimelineBlankView() }
    func updateNSView(_ view: StreamTimelineBlankView, context: Context) {
        if view.interaction !== interaction { view.interaction?.unregister(view) }
        view.interaction = interaction
        view.pane = pane
        interaction.register(view)
    }
    static func dismantleNSView(_ view: StreamTimelineBlankView, coordinator: ()) { view.interaction?.unregister(view) }
}

/// The tail marker is in the vertical scroll document. Its empty space
/// extends to the actual clip bottom when the feed is shorter than a window.
/// It is never a foreground responder and does not compete with controls.
@MainActor final class StreamTimelineBlankView: NSView {
    weak var interaction: StreamWindowInteraction?
    var pane: UUID?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    var emptyWindowRect: NSRect {
        guard let clip = enclosingScrollView?.contentView, window != nil else { return .null }
        let marker = streamVisibleWindowRect
        let viewport = clip.streamVisibleWindowRect
        guard !marker.isNull, !viewport.isNull, marker.intersects(viewport) else { return .null }
        return NSRect(x: viewport.minX, y: viewport.minY, width: viewport.width,
                      height: min(viewport.maxY, marker.maxY) - viewport.minY)
    }
}

struct StreamLaneDropTarget: NSViewRepresentable {
    let interaction: StreamWindowInteraction
    let surface: StreamDropSurface

    func makeNSView(context: Context) -> StreamLaneDropView { StreamLaneDropView() }
    func updateNSView(_ view: StreamLaneDropView, context: Context) {
        if view.interaction !== interaction { view.interaction?.unregister(view) }
        view.interaction = interaction
        view.surface = surface
        interaction.register(view)
    }
    static func dismantleNSView(_ view: StreamLaneDropView, coordinator: ()) { view.interaction?.unregister(view) }
}

/// A single AppKit destination covers the whole horizontally scrolling rail.
/// The other surface is for sidebar ordering only. Both are mouse-transparent
/// while idle and never register for attachment types.
@MainActor final class StreamLaneDropView: NSView {
    weak var interaction: StreamWindowInteraction?
    var surface: StreamDropSurface?
    private(set) var highlighted: StreamLaneDestination?
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([StreamWindowInteraction.laneType])
        setAccessibilityElement(false)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    var insertionSlots: [StreamInsertionRail.Slot] {
        guard case .rail(let rail) = surface else { return [] }
        return rail.slots(in: bounds, visible: visibleRect)
    }

    private var candidates: [(destination: StreamLaneDestination, box: NSRect, title: String?)] {
        guard let surface, let interaction, interaction.isDragging else { return [] }
        switch surface {
        case .navigator(let project):
            let destination = StreamLaneDestination.beforeProject(project)
            let box = visibleRect.intersection(bounds)
            return box.isEmpty || interaction.operation(for: destination).isEmpty ? [] : [(destination, box, nil)]
        case .rail:
            return insertionSlots.compactMap { slot in
                let destination = StreamLaneDestination.insertion(slot.gap)
                return interaction.operation(for: destination).isEmpty ? nil : (destination, slot.box, slot.gap.title)
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return candidates.contains(where: { $0.box.contains(local) }) ? super.hitTest(point) : nil
    }

    private func destination(at drag: any NSDraggingInfo) -> StreamLaneDestination? {
        guard interaction?.recognizes(drag) == true else { return nil }
        let point = convert(drag.draggingLocation, from: nil)
        return candidates.first { $0.box.contains(point) }?.destination
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let next = destination(at: sender)
        setHighlight(next)
        guard let next else { return [] }
        return interaction?.operation(for: next) ?? []
    }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { setHighlight(nil) }
    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { destination(at: sender) != nil }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let target = destination(at: sender) else { return false }
        return interaction?.drop(sender, on: target) ?? false
    }
    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) { setHighlight(nil) }
    override func wantsPeriodicDraggingUpdates() -> Bool { false }

    private func setHighlight(_ value: StreamLaneDestination?) {
        if highlighted != value { highlighted = value; needsDisplay = true }
    }

    func invalidateHint() {
        if interaction?.isDragging != true { highlighted = nil }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        for candidate in candidates {
            let selected = highlighted == candidate.destination
            guard let title = candidate.title else {
                guard selected else { continue }
                let rect = candidate.box
                NSColor.controlAccentColor.setFill()
                NSBezierPath(rect: .init(x: rect.minX + 2, y: rect.minY + 1, width: max(0, rect.width - 4), height: 2)).fill()
                continue
            }
            let inset = min(5, candidate.box.width / 4)
            let box = candidate.box.insetBy(dx: inset, dy: 6)
            guard !box.isEmpty, box.intersects(dirtyRect) else { continue }
            let base = NSBezierPath(roundedRect: box, xRadius: min(10, box.width / 2), yRadius: 10)
            NSColor.controlAccentColor.withAlphaComponent(selected ? 0.31 : 0.13).setFill()
            base.fill()
            NSColor.controlAccentColor.withAlphaComponent(selected ? 1 : 0.70).setStroke()
            base.lineWidth = selected ? 2.5 : 1.4
            base.stroke()
            let width = min(box.width - 6, 112)
            guard width >= 55 else { continue }
            let chip = NSRect(x: box.midX - width / 2, y: box.midY - 14, width: width, height: 28)
            NSColor.windowBackgroundColor.withAlphaComponent(0.96).setFill()
            NSBezierPath(roundedRect: chip, xRadius: 7, yRadius: 7).fill()
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byTruncatingTail
            (title as NSString).draw(in: chip.insetBy(dx: 2, dy: 5), withAttributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .paragraphStyle: paragraph,
                .foregroundColor: NSColor.labelColor
            ])
        }
    }
}
