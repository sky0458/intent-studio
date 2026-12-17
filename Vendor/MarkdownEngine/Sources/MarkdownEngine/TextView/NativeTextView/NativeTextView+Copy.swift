//
//  NativeTextView+Copy.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 09.07.26.
//
//  Copy override. The storage holds RAW markdown styled in place, so the
//  default copy serializes junk (leaked syntax markers, raw caret line,
//  missing thematic breaks). Instead we hand the selected raw markdown to
//  `MarkdownPasteboardWriter`, which renders a clean HTML/RTF/web-archive set
//  and keeps the raw markdown as the plain-text flavor.
//

// Modified for Intent Studio: standard source, display, and native editing boundaries.

import AppKit

extension NativeTextView {
    override func cut(_ sender: Any?) {
        guard configuration.standardMarkdownOnly else { super.cut(sender); return }
        if routeObjectCommand(.cut, to: .general) { return }
        let range = selectedRange()
        guard isEditable, !hasMarkedText(), range.length > 0 else { return }
        guard publishStandardSelection(to: .general) else { NSSound.beep(); return }
        (delegate as? NativeTextViewCoordinator)?.replaceSource(self, range: range, with: "", actionName: "剪切")
    }

    override func copy(_ sender: Any?) {
        if routeObjectCommand(.copy, to: .general) { return }
        let sel = selectedRange()
        guard sel.length > 0 else {
            super.copy(sender)
            return
        }
        let raw = (string as NSString).substring(with: sel)
        if configuration.standardMarkdownOnly {
            if !publishStandardSelection(to: .general) { NSSound.beep() }
            return
        }
        MarkdownPasteboardWriter.write(markdown: raw, storageMarkdown: storageMarkdown(in: sel),
                                       to: .general, extensions: configuration.extensions,
                                       directives: configuration.directives,
                                       directiveSettings: configuration.directiveSettings)
    }

    func publishStandardSelection(to board: NSPasteboard) -> Bool {
        let sel = selectedRange()
        let source = string as NSString
        guard sel.length > 0, sel.location <= source.length, sel.length <= source.length - sel.location else { return false }
        let raw = source.substring(with: sel)
        let item = NSPasteboardItem()
        guard item.setString(raw, forType: .string) else { return false }
        if configuration.interactiveObjects, !configuration.rawSourceMode, objects.source == nil,
           raw.utf16.count <= 64_000, !objectReferences(in: sel).isEmpty,
           let rich = try? AttributedString(markdown: raw,
               options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            // Native attributed text only, never an HTML importer or remote URL fetch.
            let ns = NSAttributedString(rich)
            if let rtf = try? ns.data(from: NSRange(location: 0, length: ns.length),
                                      documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
                item.setData(rtf, forType: .rtf)
            }
        }
        board.clearContents()
        return board.writeObjects([item])
    }
}

extension MarkdownEditorAccess {
    public static func copyStandardSelection(in view: NSTextView, to board: NSPasteboard) -> Bool {
        (view as? NativeTextView)?.publishStandardSelection(to: board) ?? false
    }
}
