import AppKit
import StudioCore
import SwiftUI

/// Confines file/image paste to the actual accessory that the user focused, never the whole window.
@MainActor
final class MaterialPasteView: NSView {
    var acceptReference: (NSPasteboard) -> Bool = { _ in false }
    var accepted: ([VaultImport]) -> Void = { _ in }
    var isPasteEnabled = true
    var acceptsFileDrops = false {
        didSet {
            if acceptsFileDrops != oldValue {
                if acceptsFileDrops { registerForDraggedTypes([.fileURL, .png, .tiff]) }
                else { unregisterDraggedTypes() }
            }
        }
    }
    private var monitor: Any?
    private let host = NSHostingView(rootView: AnyView(EmptyView()))

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        host.translatesAutoresizingMaskIntoConstraints = false
        host.sizingOptions = []
        addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: leadingAnchor), host.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.topAnchor.constraint(equalTo: topAnchor), host.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        setAccessibilityLabel("原始材料粘贴区域")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    func update(_ content: AnyView) { host.rootView = content }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopMonitor()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            self?.claimFocus(for: event)
            return event
        }
    }

    func stopMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
    }

    func claimFocus(for event: NSEvent) {
        guard isPasteEnabled, let window, window === event.window, !isHiddenOrHasHiddenAncestor,
              bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        window.makeFirstResponder(self)
    }

    @discardableResult
    func accept(_ pasteboard: NSPasteboard) -> Bool {
        if acceptReference(pasteboard) { return true }
        guard isPasteEnabled, let imports = VaultPasteboard.attachments(from: pasteboard) else { return false }
        accepted(imports)
        return true
    }

    @objc func paste(_ sender: Any?) { _ = accept(.general) }

    func routePasteShortcut(characters: String?, modifiers: NSEvent.ModifierFlags, from board: NSPasteboard) -> Bool {
        let keys = modifiers.intersection([.command, .option, .control, .shift])
        let responder = window?.firstResponder as? NSView
        guard responder === self || responder?.isDescendant(of: self) == true,
              keys == .command, characters?.lowercased() == "v" else { return false }
        return accept(board)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard acceptsFileDrops, isPasteEnabled,
              sender.draggingPasteboard.availableType(from: [AttachmentClipboard.materialDragType, AttachmentClipboard.privateType]) == nil,
              sender.draggingPasteboard.availableType(from: [.fileURL, .png, .tiff]) != nil else { return [] }
        return .copy
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard draggingEntered(sender) == .copy, let imports = VaultPasteboard.attachments(from: sender.draggingPasteboard) else { return false }
        accepted(imports)
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        routePasteShortcut(characters: event.charactersIgnoringModifiers, modifiers: event.modifierFlags, from: .general)
            || super.performKeyEquivalent(with: event)
    }

}

struct MaterialPasteTarget<Content: View>: NSViewRepresentable {
    let enabled: Bool
    let accepted: ([VaultImport]) -> Void
    let acceptsFileDrops: Bool
    let acceptReference: (NSPasteboard) -> Bool
    let content: Content

    init(enabled: Bool, acceptsFileDrops: Bool = false, accepted: @escaping ([VaultImport]) -> Void,
         acceptReference: @escaping (NSPasteboard) -> Bool = { _ in false }, @ViewBuilder content: () -> Content) {
        self.enabled = enabled
        self.acceptsFileDrops = acceptsFileDrops
        self.accepted = accepted
        self.acceptReference = acceptReference
        self.content = content()
    }

    func makeNSView(context: Context) -> MaterialPasteView { MaterialPasteView() }
    func updateNSView(_ view: MaterialPasteView, context: Context) {
        view.isPasteEnabled = enabled
        view.acceptsFileDrops = acceptsFileDrops
        view.accepted = accepted
        view.acceptReference = acceptReference
        view.update(AnyView(content))
    }

    static func dismantleNSView(_ nsView: MaterialPasteView, coordinator: ()) { nsView.stopMonitor() }
}
