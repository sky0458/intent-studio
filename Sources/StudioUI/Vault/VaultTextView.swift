import AppKit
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
        if let tiff = pasteboard.data(forType: .tiff), tiff.count <= 64 * 1_024 * 1_024,
           let original = NSBitmapImageRep(data: tiff), original.pixelsWide <= 8_192, original.pixelsHigh <= 8_192,
           let png = original.representation(using: .png, properties: [:]) {
            return [.png(png)]
        }
        return nil
    }
}

@MainActor
final class VaultNativeTextView: NSTextView {
    var pasteFiles: (([VaultImport], NSRange) -> Void)?

    override func paste(_ sender: Any?) {
        if isEditable, let pasteFiles, let values = VaultPasteboard.attachments(from: .general) {
            pasteFiles(values, selectedRange())
        } else { super.paste(sender) }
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
    var onPaste: (([VaultImport], NSRange) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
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
        textView.isEditable = editable
        textView.pasteFiles = onPaste
        textView.setAccessibilityLabel(accessibility)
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
            textView.setSelectedRange(NSRange(location: min(caret.location, text.utf16.count), length: 0))
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: VaultTextEditor
        var lastCaret: Int?
        var updating = false

        init(_ parent: VaultTextEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard !updating, let view = notification.object as? NSTextView else { return }
            parent.edited(view.string)
            parent.selected(view.selectedRange())
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !updating, let view = notification.object as? NSTextView else { return }
            parent.selected(view.selectedRange())
        }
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
