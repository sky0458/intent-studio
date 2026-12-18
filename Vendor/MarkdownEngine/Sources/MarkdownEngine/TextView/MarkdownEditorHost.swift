// Intent Studio integration seam for the vendored SwiftMarkdownEngine.
import AppKit
import Foundation

/// Commands from the owning document. The UUID fences a committed source edit
/// so a repeated SwiftUI update cannot insert it again or rewrite other input.
public struct MarkdownSourceEdit: Sendable {
    public let id: UUID
    public let expected: String
    public let mutation: MarkdownTextMutation
    public init(id: UUID = UUID(), expected: String, mutation: MarkdownTextMutation) {
        self.id = id
        self.expected = expected
        self.mutation = mutation
    }
}

public struct MarkdownSourceSelection: Sendable {
    public let serial: Int
    public let range: NSRange
    public init(serial: Int, range: NSRange) {
        self.serial = serial; self.range = range
    }
}

/// A host-defined reference transfer, not an external file import.
public struct MarkdownReferenceLanding: Equatable, Sendable {
    public let index: Int
    public let block: Bool
    public init(index: Int, block: Bool) { self.index = index; self.block = block }
}

@MainActor public struct MarkdownReferenceDrop {
    public let type: NSPasteboard.PasteboardType
    /// nil rejects the transfer. A true value proposes a separate Markdown block.
    public let prefersBlock: (NSDraggingInfo) -> Bool?
    public let perform: (NSDraggingInfo, MarkdownReferenceLanding) -> Bool

    public init(type: NSPasteboard.PasteboardType, prefersBlock: @escaping (NSDraggingInfo) -> Bool?,
                perform: @escaping (NSDraggingInfo, MarkdownReferenceLanding) -> Bool) {
        self.type = type; self.prefersBlock = prefersBlock; self.perform = perform
    }
}

/// UTF-16 offsets match the original Markdown backing the single NSTextView.
@MainActor public struct MarkdownEditorHost {
    public var accessibilityIdentifier: String?
    public var accessibilityLabel: String?
    public var focusSerial: Int = 0
    public var selection: MarkdownSourceSelection?
    public var sourceEdit: MarkdownSourceEdit?
    public var focused: ((Bool) -> Void)?
    public var selected: ((NSRange) -> Void)?
    public var compositionEnded: (() -> Void)?
    public var paste: ((NSPasteboard, NSRange) -> Bool)?
    public var drop: (([URL], NSRange) -> Bool)?
    public var dropImage: ((NSPasteboard, NSRange) -> Bool)?
    public var dropObject: ((NSDraggingInfo, NSRange) -> MarkdownObjectDrop)?
    public var dropReference: MarkdownReferenceDrop?
    public var objects: MarkdownObjectHost?
    public var mounted: ((NSTextView) -> Void)?
    public var unmounted: ((NSTextView) -> Void)?

    public init() {}
}

/// A rejected trusted drag is terminal; do not reinterpret its file URLs as a new import.
public enum MarkdownObjectDrop: Equatable { case unhandled, accepted, rejected }

public struct MarkdownLinkEvent: Sendable, Hashable {
    public let href: String
    public let label: String
    public let range: NSRange
    public let image: Bool
    public init(href: String, label: String, range: NSRange, image: Bool) {
        self.href = href; self.label = label; self.range = range; self.image = image
    }
}

@MainActor public enum MarkdownEditorAccess {
    @discardableResult
    public static func routeAttachmentPaste(_ board: NSPasteboard, to view: NSTextView) -> Bool {
        (view as? NativeTextView)?.routeStandardPaste(board) ?? false
    }

    public static func firstVisibleSourceOffset(in view: NSTextView) -> Int? {
        (view as? NativeTextView)?.sourceAnchor()?.offset
    }
}

extension NativeTextView {
    func routeStandardPaste(_ board: NSPasteboard) -> Bool {
        guard configuration.standardMarkdownOnly, isEditable, !hasMarkedText(), !compositionIsChanging else { return false }
        return standardHost?.paste?(board, selectedRange()) == true
    }

}

extension NativeTextViewCoordinator {
    func publishStandardSource(_ view: NSTextView) {
        let source = view.string
        guard !lastSyncedText.utf8.elementsEqual(source.utf8) else { return }
        if let native = view as? NativeTextView, native.configuration.interactiveObjects {
            native.setObjectSelection([])
            native.clearObjectToolbar()
        }
        lastSyncedText = source
        lastComputedStorage = source
        if !isApplyingHostSourceEdit { text = source }
    }

    func finishProtectedComposition(in view: NativeTextView) {
        guard !view.hasMarkedText(), !view.compositionIsChanging else { return }
        parseGeneration &+= 1
        pendingEditCount = 0
        pendingEditedRange = nil
        backtickCensusNeedsRescan = true
        if !lastSyncedText.utf8.elementsEqual(view.string.utf8) {
            textDidChange(Notification(name: NSText.didChangeNotification, object: view))
        }
        if let presentation = view.pendingHostedPresentation {
            view.pendingHostedPresentation = nil
            configuration.rawSourceMode = presentation.source
            view.configuration.rawSourceMode = presentation.source
            view.isEditable = presentation.editable
            view.deferredAppearanceRefresh = true
        }
        if view.deferredAppearanceRefresh {
            view.deferredAppearanceRefresh = false
            refreshStandardPresentation(in: view, sourceMode: configuration.rawSourceMode)
        }
        if view.deferredDynamicColorRedraw { view.redrawDynamicColors() }
        view.standardHost?.compositionEnded?()
    }

    /// Native text replacement with a single explicit undo group; no source
    /// sanitization, rich-text conversion, smart punctuation or private transforms.
    @discardableResult
    func replaceSource(_ view: NSTextView, range: NSRange, with replacement: String, actionName: String,
                       registerNativeUndo: Bool = true) -> Bool {
        guard !view.hasMarkedText(), let store = view.textStorage,
              range.location <= store.length, range.length <= store.length - range.location,
              !((view as? NativeTextView)?.compositionIsChanging ?? false) else { return false }
        if registerNativeUndo { view.breakUndoCoalescing() }
        isProgrammaticEdit = true
        defer { isProgrammaticEdit = false }
        let allowed = registerNativeUndo ? view.shouldChangeText(in: range, replacementString: replacement)
            : textView(view, shouldChangeTextIn: range, replacementString: replacement)
        guard allowed else { return false }
        store.replaceCharacters(in: range, with: replacement)
        view.setSelectedRange(NSRange(location: range.location + replacement.utf16.count, length: 0))
        view.didChangeText()
        if registerNativeUndo {
            view.undoManager?.setActionName(actionName)
            view.breakUndoCoalescing()
        }
        return true
    }

    /// Presentation-only update: no replacement of the backing string, no
    /// AppKit edit notification and no undo registration.
    func refreshStandardPresentation(in view: NativeTextView, sourceMode: Bool) {
        guard !view.hasMarkedText(), !view.compositionIsChanging else {
            view.deferredAppearanceRefresh = true
            return
        }
        guard let storage = view.textStorage else { return }
        let range = NSRange(location: 0, length: storage.length)
        let anchor = view.sourceAnchor()
        if sourceMode {
            view.lastMeasuredStandardExtent = nil
            activeTokenIndices.removeAll()
            view.removeAllWideTableOverlays()
            let (font, base) = TextStylingService.makeBaseFontAndStyle(
                fontName: fontName, fontSize: fontSize, layoutBridge: layoutBridge, configuration: configuration)
            storage.setAttributes([.font: font, .foregroundColor: configuration.theme.bodyText, .paragraphStyle: base], range: range)
            view.typingAttributes = TextStylingService.makeBaseTypingAttributes(font: font, paragraphStyle: base,
                                                                               theme: configuration.theme)
        } else if range.length >= Self.viewportStylingThreshold {
            needsInitialViewportStyling = true
            scheduleStandardImageViewport(in: view)
        } else if range.length > 0 {
            restyleParagraphs([range], in: view)
        }
        view.restoreSourceAnchor(anchor)
    }

    func nativeSelection(_ requested: NSRange, in text: NSString) -> NSRange {
        let index = min(requested.location, text.length)
        let length = min(requested.length, text.length - index)
        if length > 0 {
            return text.rangeOfComposedCharacterSequences(for: NSRange(location: index, length: length))
        }
        let start = index < text.length ? text.rangeOfComposedCharacterSequence(at: index).location : index
        return NSRange(location: start, length: 0)
    }
}

extension NativeTextView {
    func reportStandardFocus(_ focus: Bool) {
        guard configuration.standardMarkdownOnly else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, reportedFocus == focus, let coordinator = delegate as? NativeTextViewCoordinator else { return }
            standardHost?.focused?(focus)
            guard !hasMarkedText(), !configuration.rawSourceMode else { return }
            if !focus, configuration.interactiveObjects,
               (window?.firstResponder as? NSView)?.isDescendant(of: self) != true {
                if objects.source != nil { objectSource(nil) }
                setObjectSelection([])
                clearObjectToolbar()
            }
            let source = string as NSString
            let selected = coordinator.nativeSelection(selectedRange(), in: source)
            if focus { standardHost?.selected?(selected) }
            if source.length > 0 {
                coordinator.restyleParagraphs([source.paragraphRange(for: selected)], in: self)
            }
        }
    }
}

extension NativeTextViewCoordinator {
    func revealsSource(in view: NSTextView) -> Bool {
        guard view.isEditable else { return false }
        return !configuration.standardMarkdownOnly || (view as? NativeTextView)?.reportedFocus == true
    }

    func reconcileStandardHostEdit(_ host: MarkdownEditorHost?, in view: NativeTextView, source: String) {
        guard let edit = host?.sourceEdit, edit.id != lastHostEdit else { return }
        lastHostEdit = edit.id
        guard view.string.utf8.elementsEqual(edit.expected.utf8) else { return }
        isApplyingHostSourceEdit = true
        defer { isApplyingHostSourceEdit = false }
        _ = replaceSource(view, range: edit.mutation.range, with: edit.mutation.replacement, actionName: "插入附件链接")
    }

    func reconcileStandardHostSelection(_ host: MarkdownEditorHost?, in view: NativeTextView) {
        if let request = host?.selection, lastHostSelection != request.serial {
            lastHostSelection = request.serial
            let selection = nativeSelection(request.range, in: view.string as NSString)
            if view.selectedRange() != selection {
                isRebuildingDocument = true
                view.setSelectedRange(selection)
                isRebuildingDocument = false
            }
            if view.window?.firstResponder === view { view.scrollRangeToVisible(selection) }
        }
        if let focus = host?.focusSerial, focus > 0, focus != lastHostFocus, view.isEditable {
            lastHostFocus = focus
            DispatchQueue.main.async { [weak view, weak self] in
                guard let view, let self, self.lastHostFocus == focus, view.isEditable,
                      !view.hasMarkedText() else { return }
                view.window?.makeFirstResponder(view)
            }
        }
    }
}

extension NSAttributedString.Key {
    static let verifiedLocalImage = NSAttributedString.Key("IntentStudio.VerifiedLocalImage")
}

extension MarkdownEditorAccess {
    public static func renderedTablePalette(in view: NSTextView, at index: Int) -> String? {
        guard let store = view.textStorage, index >= 0, index < store.length else { return nil }
        return store.attribute(.markdownTableAppearance, at: index, effectiveRange: nil) as? String
    }

    public static func visibleImage(in view: NSTextView, at index: Int) -> NSImage? {
        guard let store = view.textStorage, index >= 0, index < store.length else { return nil }
        return store.attribute(.verifiedLocalImage, at: index, effectiveRange: nil) as? NSImage
    }

    /// Async providers call this only on the editor currently hosting that
    /// document. The parser and viewport re-check the current source reference.
    public static func refreshLocalImage(_ href: String, in view: NSTextView, provider: AnyHashable,
                                         resized: Bool, resumeDeferredWork: Bool = false) {
        guard let editor = view as? NativeTextView, let coordinator = editor.delegate as? NativeTextViewCoordinator,
              coordinator.configuration.services.images.fingerprint() == provider,
              !editor.hasMarkedText(), !editor.configuration.rawSourceMode,
              let clipRange = editor.standardVisibleSourceRange() else { return }
        if coordinator.configuration.standardImageRange != clipRange {
            if resized { editor.lastMeasuredStandardExtent = nil }
            coordinator.lastImageViewportWidth = -1
            coordinator.scheduleStandardImageViewport(in: editor)
            return
        }
        if resumeDeferredWork {
            coordinator.lastImageViewportWidth = -1
            coordinator.scheduleStandardImageViewport(in: editor)
        }
        let source = editor.string
        let ns = source as NSString
        let ranges = coordinator.parsedDocument(for: source).tokens.compactMap { token -> NSRange? in
            guard token.kind == .imageLink, NSIntersectionRange(clipRange, token.range).length > 0,
                  StandardMarkdownInspection.link(token, source: ns)?.href == href else { return nil }
            return ns.paragraphRange(for: token.range)
        }
        guard !ranges.isEmpty else { return }
        // The pixel-ready pass is normally the same reservation. Do not try to
        // reposition a trackpad or scrollbar that has already advanced.
        let anchor = resized ? editor.sourceAnchor() : nil
        if resized { editor.lastMeasuredStandardExtent = nil }
        coordinator.restyleParagraphs(ranges, in: editor)
        if let scroll = editor.enclosingScrollView { editor.recalcOverscroll(for: scroll, debugTag: "localImageReady") }
        editor.restoreSourceAnchor(anchor)
    }
}

extension NativeTextViewCoordinator {
    func scheduleStandardImageViewport(in editor: NativeTextView) {
        guard configuration.standardMarkdownOnly, !awaitingImageViewport else { return }
        awaitingImageViewport = true
        DispatchQueue.main.async { [weak self, weak editor] in
            guard let self else { return }
            awaitingImageViewport = false
            guard let editor, !editor.hasMarkedText() else { return }
            editor.ensureVisibleLayout()
            defer {
                editor.revealWideTablesNearViewport()
                editor.updateObjectOverlay()
                (editor.enclosingScrollView as? ClampedScrollView)?.settleSourceResizeAnchor(for: editor)
            }
            guard !editor.configuration.rawSourceMode, let next = editor.standardVisibleSourceRange() else { return }
            let length = editor.textStorage?.length ?? 0
            let width = editor.textContainer?.size.width ?? 0
            let previous = self.configuration.standardImageRange
            let checkTablePalette = next != previous
            defer {
                if checkTablePalette { self.refreshVisibleTablePalette(in: editor, visible: next) }
            }
            let firstStyling = needsInitialViewportStyling
            let refreshVisible = firstStyling || abs(lastImageViewportWidth - width) > 0.5
            guard refreshVisible || next != previous else { return }
            needsInitialViewportStyling = false
            self.configuration.standardImageRange = next
            editor.configuration.standardImageRange = next
            lastImageViewportWidth = width
            let source = editor.string
            let ns = source as NSString
            if firstStyling && backtickCensusNeedsRescan {
                previousBacktickCount = MarkdownDetection.tripleBacktickCount(in: ns)
                backtickCensusNeedsRescan = false
            }
            var ranges = self.parsedDocument(for: source).tokens.compactMap { token -> NSRange? in
                guard token.kind == .imageLink, NSMaxRange(token.range) <= length else { return nil }
                let now = NSIntersectionRange(next, token.range).length > 0
                let was = previous.map { NSIntersectionRange($0, token.range).length > 0 } ?? false
                guard now != was || (now && refreshVisible) else { return nil }
                return ns.paragraphRange(for: token.range)
            }
            if refreshVisible, self.configuration.interactiveObjects, self.configuration.services.images.hasBlockPresentation,
               parsedDocument(for: source).tokens.contains(where: { $0.kind == .codeBlock && NSIntersectionRange($0.range, next).length > 0 }) {
                ranges.append(next)
            }
            let layoutChanges = length >= Self.viewportStylingThreshold && next.length > 0
            if layoutChanges {
                if refreshVisible {
                    ranges.append(next)
                } else if let previous {
                    // Paragraphs already styled at the same width do not change
                    // when the clip edge crosses a different source line.
                    let leading = NSRange(location: next.location, length: max(0, min(NSMaxRange(next), previous.location) - next.location))
                    let lowerStart = max(next.location, NSMaxRange(previous))
                    let trailing = NSRange(location: lowerStart, length: max(0, NSMaxRange(next) - lowerStart))
                    if leading.length > 0 { ranges.append(leading) }
                    if trailing.length > 0 { ranges.append(trailing) }
                } else {
                    ranges.append(next)
                }
            }
            guard !ranges.isEmpty else { return }
            let anchor = layoutChanges ? editor.sourceAnchor() : nil
            self.restyleParagraphs(ranges, in: editor)
            if let scroll = editor.enclosingScrollView { editor.recalcOverscroll(for: scroll, debugTag: "imageViewport") }
            editor.restoreSourceAnchor(anchor)
        }
    }
}

extension NativeTextViewCoordinator {
    func observeStandardUndo(_ manager: UndoManager, key: String) {
        guard standardUndoObservers[key] == nil else { return }
        let center = NotificationCenter.default
        standardUndoObservers[key] = [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange].map { name in
            center.addObserver(forName: name, object: manager, queue: .main) { [weak self, weak manager] _ in
                MainActor.assumeIsolated {
                    guard let self, let manager, (self.documentId ?? "__default__") == key,
                          self.undoManagers[key] === manager, let view = self.textView, !view.hasMarkedText() else { return }
                    let before = self.lastSyncedText
                    self.publishStandardSource(view)
                    if !before.utf8.elementsEqual(self.lastSyncedText.utf8) {
                        // TextKit can undo directly in storage without notifying
                        // NSTextViewDelegate. Synchronize before save/quit can run.
                        self.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
                    }
                }
            }
        }
    }
}
