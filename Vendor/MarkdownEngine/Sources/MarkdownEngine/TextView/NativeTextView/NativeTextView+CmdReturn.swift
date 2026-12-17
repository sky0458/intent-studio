//
//  NativeTextView+CmdReturn.swift
//  MarkdownEngine
//
//  ⌘↵ ("link & open") for the inline [[…]] preview. AppKit does NOT route ⌘+Return
//  through doCommandBy(insertNewline:), so we intercept it as a key equivalent — which
//  fires first for ⌘-combos — and forward `.confirmAndOpen` to the embedder.
//

// Modified for Intent Studio: standard Markdown keyboard shortcuts.
import AppKit

extension NativeTextView {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if configuration.standardMarkdownOnly, isEditable, !hasMarkedText(),
            event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
            let coordinator = delegate as? NativeTextViewCoordinator {
            let code = event.charactersIgnoringModifiers?.lowercased()
            switch code {
            case "b": coordinator.didMarkdownBold(nil); return true
            case "i": coordinator.didMarkdownItalic(nil); return true
            default: break
            }
        }

        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.keyCode == 36 || event.keyCode == 76,            // Return / keypad Enter
           let coord = delegate as? NativeTextViewCoordinator,
           coord.isWikiLinkActive || coord.isImageEmbedActive,
           let handler = coord.onInlinePreviewKey,
           handler(.confirmAndOpen) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
