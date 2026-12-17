import AppKit
import MarkdownEngine
import StudioCore
import SwiftUI

/// Drives real TextKit 2 geometry and native responder routes in an offscreen window.
/// It does not post system input, use the general clipboard, or measure physical feedback.
@MainActor enum NativeAttachmentDiagnostics {
    struct Report: Codable {
        var method = "Offscreen AppKit, native view and private pasteboard; not hardware acceptance"
        var selectionCount = 0
        var fullPixels: [Int] = []
        var originalBytes = false
        var oneOriginal = false
        var readingMIMEClipboard = false
        var persistedSize = false
        var historyUnchanged = false
        var pairedUndo = false
        var rangesSkipWebLinks = false
        var multiClipboard = false
        var localSourceOnly = false
        var staleDropRefused = false
        var selectionCallMS: [Double] = []
    }

    @discardableResult
    static func run(in root: URL) async throws -> Report {
        guard !FileManager.default.fileExists(atPath: root.path) else { throw VaultError.collision(root.lastPathComponent) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let library = root.appending(path: "合成 V41 资源库")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: false)
        let session = VaultSession(root: library, preferences: false)
        guard let store = session.store else { throw VaultError.missingLibrary }
        let project = try store.createProject("对象化", attachments: "原件 路径/级别")
        let demand = try store.createDemand("真实入口诊断", in: project.name)
        let source = root.appending(path: "样本 (α) %20.png")
        let width = 1200, height = 680
        guard let raster = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0),
              let pixels = raster.bitmapData else { throw VaultError.damaged("合成 RGBA") }
        for y in 0..<height {
            for x in 0..<width {
                let i = y * raster.bytesPerRow + x * 4
                pixels[i] = 21; pixels[i + 1] = 80; pixels[i + 2] = 138; pixels[i + 3] = 180
            }
        }
        guard let png = raster.representation(using: .png, properties: [:]) else { throw VaultError.damaged("合成 PNG") }
        try png.write(to: source)
        let imported = try store.paste([.file(source)], at: NSRange(location: 0, length: 0), into: demand,
                                       expecting: store.read(.requirement, of: demand))
        guard let original = imported.assets.first else { throw VaultError.missing }
        let body = "\(original.markdown)\n\n中间文本 👩🏽‍💻。 [外部链接](https://example.invalid/)\n\n\(original.markdown)\n\n末尾\n"
        let prompt = "## Prompt V1\n\n\(original.markdown)\n\n保留这行。\n"
        _ = try store.save(body, to: .requirement, of: demand, expecting: imported.body)
        let saved = try store.save(prompt, to: .prompt, of: demand, expecting: store.read(.prompt, of: demand))
        let v1 = try store.savePromptVersion(of: demand, expecting: saved)
        let notes = StandardMarkdownInspection(body).links.filter(\.image)
        var placements = PresentationReferenceLedger()
        placements.reconcile(body, references: notes.map(\.presentationReference))
        placements.set(.init(.title), for: notes[0].presentationReference)
        placements.set(.init(.small), for: notes[1].presentationReference)
        try store.savePresentation(placements.catalog, in: demand, document: .requirement)
        try session.select(demand)

        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 1180, height: 740)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: VaultWindow(session: session))
        window.contentView = host
        host.frame = frame
        host.layoutSubtreeIfNeeded()
        func editor(_ label: String, in view: NSView) -> NSTextView? {
            if let editor = view as? NSTextView, editor.accessibilityIdentifier() == "vault-editor-" + label { return editor }
            for child in view.subviews { if let found = editor(label, in: child) { return found } }
            return nil
        }
        guard let requirement = editor("需求正文", in: host), let other = editor("Prompt", in: host) else { throw VaultError.damaged("真实工作台入口") }
        var report = Report()
        func checkpoint(_ condition: @autoclosure () -> Bool, _ label: String) throws {
            if !condition() { throw VaultError.damaged(label) }
        }
        func wait(_ predicate: () -> Bool) async throws {
            for _ in 0..<120 {
                host.layoutSubtreeIfNeeded()
                if predicate() { return }
                try await Task.sleep(for: .milliseconds(15))
            }
        }
        func click(_ ref: MarkdownLinkEvent, count: Int, flags: NSEvent.ModifierFlags = [], in view: NSTextView) throws {
            guard let box = MarkdownEditorAccess.interactiveBounds(of: ref, in: view) else {
                let keys = view.textStorage?.attributes(at: ref.range.location, effectiveRange: nil).keys.map(\.rawValue).joined(separator: ",") ?? "-"
                throw VaultError.damaged("对象没有可命中的真实 TextKit 2 矩形：\(ref.range) \(view.visibleRect) \(keys)")
            }
            let windowPoint = view.convert(NSPoint(x: box.midX, y: box.midY), to: nil)
            guard let event = NSEvent.mouseEvent(with: .leftMouseDown, location: windowPoint, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: count, pressure: 1) else { throw VaultError.damaged("合成原生鼠标事件") }
            let tick = DispatchTime.now().uptimeNanoseconds
            view.mouseDown(with: event)
            if let up = NSEvent.mouseEvent(with: .leftMouseUp, location: windowPoint, modifierFlags: flags,
                  timestamp: event.timestamp, windowNumber: window.windowNumber, context: nil,
                  eventNumber: 0, clickCount: count, pressure: 0) { view.mouseUp(with: up) }
            report.selectionCallMS.append(Double(DispatchTime.now().uptimeNanoseconds - tick) / 1_000_000)
        }
        try await wait {
            MarkdownEditorAccess.visibleImage(in: requirement, at: notes[1].range.location) != nil &&
                MarkdownEditorAccess.visibleImage(in: requirement, at: notes[0].range.location) == nil &&
                MarkdownEditorAccess.interactiveBounds(of: notes[0], in: requirement) != nil &&
                MarkdownEditorAccess.interactiveBounds(of: notes[1], in: requirement) != nil
        }
        try checkpoint(MarkdownEditorAccess.visibleImage(in: requirement, at: notes[0].range.location) == nil, "仅标题不应装入像素")
        try click(notes[0], count: 1, in: requirement)
        try checkpoint(MarkdownEditorAccess.interactiveSelection(in: requirement) == [notes[0]] &&
            requirement.selectedRange().length == 0 && MarkdownEditorAccess.interactiveSourceRange(in: requirement) == nil,
            "单击没有独立选中对象，或错误进入源码")
        try checkpoint(MarkdownEditorAccess.interactiveSelection(in: other).isEmpty, "两栏对象串选")
        try click(notes[1], count: 1, flags: .command, in: requirement)
        report.selectionCount = MarkdownEditorAccess.interactiveSelection(in: requirement).count
        try checkpoint(report.selectionCount == 2, "Cmd 多选")
        try click(notes[1], count: 1, in: requirement)
        try checkpoint(MarkdownEditorAccess.interactiveSelection(in: requirement) == [notes[1]], "普通点击保留了多选")
        try click(notes[0], count: 1, flags: .shift, in: requirement)
        report.rangesSkipWebLinks = MarkdownEditorAccess.interactiveSelection(in: requirement) == notes
        try checkpoint(report.rangesSkipWebLinks, "范围多选把普通超链接纳入附件组")
        let board = NSPasteboard(name: .init("IntentStudio.V41.Diagnostics.\(UUID())"))
        defer { board.clearContents() }
        try checkpoint(MarkdownEditorAccess.routeInteractiveCommand(.copy, in: requirement, to: board), "多对象复制没有路由")
        try await wait { board.pasteboardItems?.count == 2 }
        report.multiClipboard = board.pasteboardItems?.count == 2 &&
            board.pasteboardItems?.allSatisfy { $0.data(forType: .png) == png && $0.string(forType: .fileURL) != nil } == true
        try checkpoint(report.multiClipboard, "多对象剪贴板没有保留两个原图条目")
        board.clearContents()
        try click(notes[0], count: 2, in: requirement)
        try checkpoint(MarkdownEditorAccess.interactiveSelection(in: requirement).isEmpty, "双击必须离开对象模式")
        try checkpoint(MarkdownEditorAccess.interactiveSourceRange(in: requirement) == notes[0].range,
                       "双击没有精确打开当前对象的原文范围")
        // The viewport-qualified bitmap marker is intentionally removed outside
        // the visible source range, regardless of the editor's source mode.
        // Observe the sibling only *after* bringing its range back into the
        // true clip and allowing the existing viewport worker to settle.
        let sibling = notes[1]
        try await wait {
            requirement.scrollRangeToVisible(sibling.range)
            guard let range = MarkdownEditorAccess.visibleSourceRange(in: requirement),
                  NSIntersectionRange(range, sibling.range).length > 0,
                  let box = MarkdownEditorAccess.interactiveBounds(of: sibling, in: requirement),
                  box.intersects(requirement.visibleRect) else { return false }
            return MarkdownEditorAccess.visibleImage(in: requirement, at: sibling.range.location) != nil
        }
        let siblingBox = MarkdownEditorAccess.interactiveBounds(of: sibling, in: requirement)
        let siblingVisible = siblingBox?.intersects(requirement.visibleRect) ?? false
        report.localSourceOnly = MarkdownEditorAccess.interactiveSourceRange(in: requirement) == notes[0].range &&
            siblingVisible && MarkdownEditorAccess.visibleImage(in: requirement, at: sibling.range.location) != nil
        try checkpoint(report.localSourceOnly,
                       "局部源码隔离或兄弟图片像素失败：visible=\(siblingVisible)，clip=\(requirement.visibleRect)，source=\(String(describing: MarkdownEditorAccess.interactiveSourceRange(in: requirement)))")
        // Escape through the actual NSTextView delegate, then select the title-only object.
        try checkpoint(requirement.delegate?.textView?(requirement, doCommandBy: #selector(NSResponder.cancelOperation(_:))) == true &&
            MarkdownEditorAccess.interactiveSourceRange(in: requirement) == nil, "Esc 未退出附件局部源码")
        requirement.scrollRangeToVisible(notes[0].range)
        try click(notes[0], count: 1, in: requirement)
        try checkpoint(MarkdownEditorAccess.routeInteractiveCommand(.copy, in: requirement, to: board), "对象复制没有路由")
        try await wait { board.data(forType: .png) != nil }
        report.originalBytes = board.data(forType: .png) == png
        try checkpoint(report.originalBytes, "标题模式复制不是原始编码")
        let recovered = board.data(forType: .png).flatMap(NSBitmapImageRep.init(data:))
        report.fullPixels = [recovered?.pixelsWide ?? 0, recovered?.pixelsHigh ?? 0]
        try checkpoint(report.fullPixels == [width, height] && recovered?.hasAlpha == true, "剪贴板图片分辨率或 alpha 丢失")
        window.makeFirstResponder(other)
        other.setSelectedRange(NSRange(location: prompt.utf16.count, length: 0))
        try checkpoint(MarkdownEditorAccess.routeAttachmentPaste(board, to: other), "内部真实粘贴没有路由")
        try await wait { StandardMarkdownInspection(other.string).links.count == 2 }
        try checkpoint(StandardMarkdownInspection(other.string).links.count == 2, "同项目粘贴没有新增引用实例")
        try session.flush()
        let count = try store.attachments(in: project.name).count
        report.oneOriginal = count == 1
        try checkpoint(report.oneOriginal, "同项目重复新增物理文件")
        let retained = try store.readPromptVersion(v1, of: demand)
        report.historyUnchanged = retained.value.utf8.elementsEqual(prompt.utf8)
        try checkpoint(report.historyUnchanged, "工作稿粘贴写穿 Prompt 历史")
        let bodyBytes = try store.read(.requirement, of: demand)
        try checkpoint(bodyBytes.value.utf8.elementsEqual(body.utf8), "纯对象选择或复制修改正文原字节")
        // Leave a previous native edit in this event to prove object undo
        // does not consume the preceding ordinary typing group.
        other.insertText("上一步", replacementRange: NSRange(location: other.string.utf16.count, length: 0))
        let leftBefore = other.string, rightBefore = requirement.string
        var rejectedPair = false
        let l = MarkdownTextMutation(range: NSRange(location: leftBefore.utf16.count, length: 0), replacement: "合成新位置")
        let r = MarkdownTextMutation(range: notes[0].range, replacement: "")
        let paired = MarkdownEditorAccess.replaceObjectPair(left: other, right: requirement,
            leftMutation: l, rightMutation: r, blocked: { rejectedPair = true })
        guard paired, let manager = other.undoManager else { throw VaultError.damaged("跨栏事务未进入队列") }
        try await wait { (other.string != leftBefore && requirement.string != rightBefore) || rejectedPair }
        try checkpoint(!rejectedPair && other.string != leftBefore && requirement.string != rightBefore, "跨栏事务未执行")
        let afterLeft = other.string, afterRight = requirement.string
        manager.undo()
        try checkpoint(other.string == leftBefore && requirement.string == rightBefore, "跨栏撤销未同时恢复两侧（事务拒绝=\(rejectedPair)，左右 UTF-16 \(other.string.utf16.count)/\(requirement.string.utf16.count)，预期 \(leftBefore.utf16.count)/\(rightBefore.utf16.count)）")
        manager.redo()
        try checkpoint(other.string == afterLeft && requirement.string == afterRight, "跨栏重做未同时恢复两侧")
        manager.undo()
        report.pairedUndo = true
        let replay = try store.presentation(in: demand, document: .requirement)
        report.persistedSize = replay.entries.map(\.presentation.mode) == [.title, .small]
        try checkpoint(report.persistedSize, "独立展示属性丢失")
        session.setEditorMode(.reading, for: .requirement)
        try await wait { !requirement.isEditable }
        try click(notes[0], count: 1, in: requirement)
        board.clearContents()
        let accepted = MarkdownEditorAccess.routeInteractiveCommand(.copy, in: requirement, to: board)
        try await wait { board.data(forType: .png) != nil }
        report.readingMIMEClipboard = accepted && board.data(forType: .png) == png && !requirement.isEditable
        try checkpoint(report.readingMIMEClipboard, "只读模式应可复制原图而不能编辑")
        // Build the same drag items the real AppKit session exports. Feed their
        // native pasteboard to the actual receiver. No pointer event is posted.
        let sourceController = AttachmentInteraction(vault: store, demand: demand, part: .requirement,
            version: nil, selection: session.selectionID, session: session, defaultSize: .medium)
        sourceController.mount(requirement)
        let out = try sourceController.stageDrag(notes, view: requirement)
        board.clearContents()
        try checkpoint(board.writeObjects(out.map(\.1)), "拖出原件没有注册文件 URL")
        let point = other.convert(NSPoint(x: 22, y: 22), to: nil)
        let stale = AttachmentDragProbe(board, location: point, source: sourceController, window: window)
        let stable = other.string
        sourceController.stop() // stale even though the AppKit board still resolves its real file URLs
        report.staleDropRefused = !other.performDragOperation(stale) && other.string == stable && session.progress == nil
        try checkpoint(report.staleDropRefused, "失效的本地拖拽被重新解释成文件导入")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: root.appending(path: "v41-native.json"), options: .atomic)
        return report
    }
}

/// NSDraggingInfo boundary for offscreen tests only; production uses NSDraggingSession.
final class AttachmentDragProbe: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingLocation: NSPoint
    let draggingDestinationWindow: NSWindow?
    let draggingSource: Any?
    @MainActor init(_ board: NSPasteboard, location: NSPoint, source: AnyObject, window: NSWindow?) {
        draggingPasteboard = board; draggingLocation = location; draggingSource = source; draggingDestinationWindow = window
    }
    var draggingSourceOperationMask: NSDragOperation { .every }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}
