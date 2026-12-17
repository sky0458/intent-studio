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
                if self.didFocus { self.selectText(nil) }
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
