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
        let range = selectedRange()
        guard isEditable, !hasMarkedText(), range.length > 0 else { return }
        copy(sender)
        (delegate as? NativeTextViewCoordinator)?.replaceSource(self, range: range, with: "", actionName: "剪切")
    }

    override func copy(_ sender: Any?) {
        let sel = selectedRange()
        guard sel.length > 0 else {
            super.copy(sender)
            return
        }
        let raw = (string as NSString).substring(with: sel)
        if configuration.standardMarkdownOnly {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(raw, forType: .string)
            return
        }
        MarkdownPasteboardWriter.write(markdown: raw, storageMarkdown: storageMarkdown(in: sel),
                                       to: .general, extensions: configuration.extensions,
                                       directives: configuration.directives,
                                       directiveSettings: configuration.directiveSettings)
    }
}
