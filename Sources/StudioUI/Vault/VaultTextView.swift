import AppKit
import ImageIO
import UniformTypeIdentifiers
import StudioCore
import SwiftUI

@MainActor
enum VaultPasteboard {
    static func attachments(from pasteboard: NSPasteboard) -> [VaultImport]? {
        if pasteboard.types?.contains(.fileURL) == true,
           let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty, urls.allSatisfy(\.isFileURL) {
            return urls.map(VaultImport.file)
        }
        // Some apps put a raster representation alongside rich/plain text. Keep ordinary paste ordinary.
        guard pasteboard.string(forType: .string) == nil else { return nil }
        if let png = pasteboard.data(forType: .png) { return [.png(png)] }
        if let jpeg = pasteboard.data(forType: .init("public.jpeg")) { return [.jpeg(jpeg)] }
        if let tiff = pasteboard.data(forType: .tiff), let png = safePNG(from: tiff) { return [.png(png)] }
        return nil
    }

    private static func safePNG(from tiff: Data) -> Data? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard tiff.count <= 64 * 1_024 * 1_024,
              let source = CGImageSourceCreateWithData(tiff as CFData, options),
              CGImageSourceGetType(source) as String? == UTType.tiff.identifier,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 8_192, height <= 8_192, width * height <= 40_000_000,
              let image = CGImageSourceCreateImageAtIndex(source, 0, options) else { return nil }
        let png = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(png as CFMutableData, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output), png.length <= 64 * 1_024 * 1_024 else { return nil }
        return png as Data
    }

}

@MainActor
final class VaultNativeTextView: NSTextView {
    var pasteFiles: (([VaultImport], NSRange) -> Void)?
    var onFocus: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus?() }
        return accepted
    }

    @discardableResult
    func pasteAttachments(from board: NSPasteboard) -> Bool {
        guard isEditable, let pasteFiles, let values = VaultPasteboard.attachments(from: board) else { return false }
        pasteFiles(values, selectedRange())
        return true
    }

    override func paste(_ sender: Any?) {
        if !pasteAttachments(from: .general) { super.paste(sender) }
    }
}

struct VaultTextEditor: NSViewRepresentable {
    let text: String
    let caret: NSRange
    let caretRequest: Int
    let editable: Bool
    let accessibility: String
    let edited: (String) -> Void
    let selected: (NSRange) -> Void
    var focused: (() -> Void)?
    var onPaste: (([VaultImport], NSRange) -> Void)?
    var focusRequest = 0

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = VaultEditorScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        let view = VaultNativeTextView()
        view.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 16, height: 14)
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        view.delegate = context.coordinator
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        guard let textView = view.documentView as? VaultNativeTextView else { return }
        let relay = context.coordinator
        relay.parent = self
        if relay.lastFocusRequest != focusRequest {
            relay.lastFocusRequest = focusRequest
            if focusRequest > 0, editable {
                DispatchQueue.main.async { [weak textView, weak relay] in
                    guard let textView, let relay, relay.lastFocusRequest == focusRequest, textView.isEditable else { return }
                    textView.window?.makeFirstResponder(textView)
                }
            }
        }
        textView.isEditable = editable
        textView.pasteFiles = onPaste
        textView.onFocus = { [weak textView] in
            focused?()
            if let textView { selected(textView.selectedRange()) }
        }
        textView.setAccessibilityLabel(accessibility)
        textView.setAccessibilityIdentifier("vault-editor-" + accessibility)
        relay.updating = true
        defer { relay.updating = false }
        if !textView.string.utf8.elementsEqual(text.utf8) {
            let prior = textView.selectedRange()
            textView.string = text
            if relay.lastCaret == caretRequest {
                textView.setSelectedRange(NSRange(location: min(prior.location, text.utf16.count), length: 0))
            }
        }
        if relay.lastCaret != caretRequest {
            relay.lastCaret = caretRequest
            let position = max(0, min(caret.location, text.utf16.count))
            let range = NSRange(location: position, length: max(0, min(caret.length, text.utf16.count - position)))
            textView.setSelectedRange(range)
            if textView.window?.firstResponder === textView {
                let scroll = view as? VaultEditorScrollView
                scroll?.discardAnchor()
                textView.scrollRangeToVisible(range)
            }
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: VaultTextEditor
        var lastCaret: Int?
        var lastFocusRequest = 0
        var updating = false

        init(_ parent: VaultTextEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard !updating, let view = notification.object as? NSTextView else { return }
            parent.edited(view.string)
            parent.selected(view.selectedRange())
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !updating, let view = notification.object as? NSTextView,
                  view.window?.firstResponder === view else { return }
            parent.selected(view.selectedRange())
        }
    }
}

/// When the stable editor pane is resized, follow the first visible text rather than a stale pixel row.
@MainActor
final class VaultEditorScrollView: NSScrollView {
    private struct Viewport {
        let character: Int?
        let delta: CGFloat
        let originalY: CGFloat
    }
    private var pending: Viewport?

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size, pending == nil, contentView.bounds.minY > 0,
           let editor = documentView as? NSTextView {
            pending = anchor(for: editor)
            DispatchQueue.main.async { [weak self] in self?.restoreAnchor() }
        }
        super.setFrameSize(newSize)
    }

    func discardAnchor() { pending = nil }

    private func anchor(for editor: NSTextView) -> Viewport {
        let y = contentView.bounds.minY
        guard let layout = editor.layoutManager, let container = editor.textContainer,
              let storage = editor.textStorage, storage.length > 0 else {
            return Viewport(character: nil, delta: 0, originalY: y)
        }
        let origin = editor.textContainerOrigin
        let hit = layout.glyphIndex(for: NSPoint(x: 0, y: max(0, y - origin.y)), in: container, fractionOfDistanceThroughGlyph: nil)
        guard hit < layout.numberOfGlyphs else { return Viewport(character: nil, delta: 0, originalY: y) }
        let row = layout.lineFragmentRect(forGlyphAt: hit, effectiveRange: nil)
        return Viewport(character: layout.characterIndexForGlyph(at: hit), delta: y - row.minY - origin.y, originalY: y)
    }

    private func restoreAnchor() {
        guard let anchor = pending else { return }
        pending = nil
        guard let editor = documentView as? NSTextView else { return }
        var y = anchor.originalY
        if let position = anchor.character, let manager = editor.layoutManager, let storage = editor.textStorage,
           position < storage.length {
            manager.ensureLayout(forCharacterRange: NSRange(location: position, length: 1))
            let glyph = manager.glyphIndexForCharacter(at: position)
            if glyph < manager.numberOfGlyphs {
                let row = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                y = row.minY + editor.textContainerOrigin.y + anchor.delta
            }
        }
        let clip = contentView
        let point = NSPoint(x: clip.bounds.minX, y: max(0, y))
        var proposed = clip.bounds
        proposed.origin = point
        clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        reflectScrolledClipView(clip)
    }
}

/// NSControl receives Return/Escape from the field editor before it can propagate to a menu or window.
struct VaultInlineName: NSViewRepresentable {
    let value: String
    let placeholder: String
    let edited: (String) -> Void
    let submit: () -> Void
    let cancel: () -> Void

    func makeCoordinator() -> Delegate { Delegate(self) }

    func makeNSView(context: Context) -> InlineField {
        let input = InlineField()
        input.isEditable = true
        input.isSelectable = true
        input.isBordered = false
        input.drawsBackground = false
        input.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        input.focusRingType = .none
        input.usesSingleLineMode = true
        input.cell?.wraps = false
        input.setAccessibilityIdentifier("vault-inline-name")
        input.delegate = context.coordinator
        return input
    }

    func updateNSView(_ input: InlineField, context: Context) {
        context.coordinator.parent = self
        if !input.stringValue.utf8.elementsEqual(value.utf8), input.currentEditor() == nil { input.stringValue = value }
        input.placeholderString = placeholder
        input.setAccessibilityLabel(placeholder)
    }

    @MainActor final class InlineField: NSTextField {
        private var didFocus = false
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard !didFocus, window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let window, self.superview != nil else { return }
                self.didFocus = window.makeFirstResponder(self)
            }
        }
    }

    @MainActor final class Delegate: NSObject, NSTextFieldDelegate {
        var parent: VaultInlineName
        init(_ parent: VaultInlineName) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            if let control = notification.object as? NSTextField { parent.edited(control.stringValue) }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)):
                parent.edited(textView.string)
                parent.submit()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.cancel()
                return true
            default: return false
            }
        }
    }
}
