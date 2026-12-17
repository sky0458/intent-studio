import AppKit
import StudioCore
import SwiftUI

/// Exercise AppKit's actual hosted Views, geometry, source item, destination
/// callbacks and mouse routing. Stop at beginDraggingSession in this
/// non-visible window: no WindowServer drag, input injection or system board.
@MainActor enum NativeWorkspacePointerDiagnostics {
    struct Report: Encodable {
        var nativeMouseThreshold = false
        var nativeDragItem = false
        var nativeDropRegistration = false
        var idleDropPassesMouse = false
        var edgeGeometry = false
        var feedbackActuallyPainted = false
        var rightHitTest = false
        var hoverClearsOnExit = false
        var badSourceRefused = false
        var rightDropCreatesNarrowSplit = false
        var selectedSplitVisible = false
        var leftDropReorders = false
        var cancelledDragStale = false
        var leftDropCreatesSplit = false
        var editorInnerSwitchStaysOpen = false
        var otherWindowKeepsEditor = false
        var outsideSavesBothWithoutVersion = false
        var imeRetainsNativeBuffer = false
        var conflictRetainsUnsavedBuffer = false
        var quickEmptyDiscard = false
        var quickRealDraftSavesAndFolds = false
        var actualRightTargetWidth: Double = 0
        var method = "Non-visible AppKit window, actual SwiftUI-installed source/target views and hit testing, private pasteboard, synthetic NSEvents and NSDraggingInfo; stops before WindowServer starts a physical drag"
    }

    static func run(in root: URL) async throws {
        guard !FileManager.default.fileExists(atPath: root.path) else { throw VaultError.collision(root.lastPathComponent) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let vault = try VaultStore(root: root)
        let alpha = try vault.createProjectWithDemand("甲项目", title: "正在编辑")
        let beta = try vault.createProjectWithDemand("乙项目", title: "用鼠标拖到右边的合成项目")
        _ = try vault.createProjectWithDemand("丙项目", title: "左侧落区的合成项目")
        _ = try vault.save("Prompt 原文", to: .prompt, of: alpha, expecting: vault.read(.prompt, of: alpha))
        let docs = VaultSession(root: root, preferences: false, intentStream: true)
        let stage = StreamWorkspace(session: docs)
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 690, height: 640)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: IntentStreamWindow(workspace: stage))
        window.contentView = host
        host.frame = frame
        defer { window.close() }
        var report = Report()
        let board = NSPasteboard(name: .init("IntentStudio.WorkspacePointer." + UUID().uuidString))
        defer { board.releaseGlobally() }

        func need(_ condition: @autoclosure () -> Bool, _ label: String) throws {
            guard condition() else { throw VaultError.damaged("窗口交互：\(label)") }
        }
        func view<Value: NSView>(_ type: Value.Type, in node: NSView = host) -> [Value] {
            ((node as? Value).map { [$0] } ?? []) + node.subviews.flatMap { view(type, in: $0) }
        }
        func wait(_ label: String, _ body: () -> Bool) async throws {
            for _ in 0..<150 {
                host.layoutSubtreeIfNeeded()
                if body() { return }
                try await Task.sleep(for: .milliseconds(16))
            }
            throw VaultError.damaged("等待窗口交互：\(label)")
        }
        func middle(_ rect: NSRect) -> NSPoint { .init(x: rect.midX, y: rect.midY) }
        func event(_ type: NSEvent.EventType, _ p: NSPoint, in target: NSWindow = window) throws -> NSEvent {
            let made = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: target.windowNumber, context: nil, eventNumber: 100,
                                         clickCount: 1, pressure: 1)
            guard let made, made.window === target else { throw VaultError.damaged("测试事件未归指定的非前台窗口") }
            return made
        }
        func click(_ point: NSPoint, in target: NSWindow = window) throws {
            _ = stage.pointer.route(try event(.leftMouseDown, point, in: target))
            _ = stage.pointer.route(try event(.leftMouseUp, point, in: target))
        }
        @MainActor func drag(_ source: StreamLaneSource) throws -> PrivateWorkspaceDrag {
            guard let marker = view(StreamLaneDragSourceView.self).first(where: { $0.source == source && !$0.visibleRect.isEmpty }) else {
                throw VaultError.damaged("缺少实际已挂载的拖动源")
            }
            let p = marker.convert(middle(marker.visibleRect.intersection(marker.bounds)), to: nil)
            let recorder = WorkspaceDragRecorder()
            let begin: @MainActor (StreamLaneDragSourceView, NSDraggingItem, NSEvent) -> Void = { actual, transfer, mouse in
                if actual === marker && mouse.type == .leftMouseDragged {
                    recorder.nonce = (transfer.item as? NSPasteboardItem)?.string(forType: StreamWindowInteraction.laneType)
                }
            }
            _ = stage.pointer.route(try event(.leftMouseDown, p))
            let down = stage.pointer.pointerProbe
            _ = stage.pointer.route(try event(.leftMouseDragged, .init(x: p.x + 3, y: p.y)), begin: begin)
            let below = recorder.nonce == nil && !stage.pointer.isDragging
            let result = stage.pointer.route(try event(.leftMouseDragged, .init(x: p.x + 9, y: p.y)), begin: begin)
            report.nativeMouseThreshold = below && result == nil && stage.pointer.isDragging
            guard let nonce = recorder.nonce, UUID(uuidString: nonce) != nil else {
                throw VaultError.damaged("未产生原生 NSDraggingItem，源点 \(p)，按下时 \(down)，移动后 \(stage.pointer.pointerProbe)")
            }
            let probeItem = NSPasteboardItem()
            probeItem.setString(nonce, forType: StreamWindowInteraction.laneType)
            board.clearContents()
            let written = board.writeObjects([probeItem])
            let receivedToken = board.string(forType: StreamWindowInteraction.laneType)
            report.nativeDragItem = written && receivedToken == nonce
            try need(report.nativeMouseThreshold && report.nativeDragItem, "原生鼠标阈值与剪贴板载荷")
            return PrivateWorkspaceDrag(board: board, source: stage.pointer, window: window)
        }
        func target(_ lane: IntentStreamModel) throws -> StreamLaneDropView {
            guard let view = view(StreamLaneDropView.self).first(where: { $0.destination == .pane(lane.id) }) else {
                throw VaultError.damaged("缺少实际已挂载的 NSView 分屏接收区")
            }
            return view
        }
        func sampledTint(_ target: StreamLaneDropView, side: StreamDropSide) -> CGFloat? {
            let region = target.paintBox(side)
            let bounds = target.bounds
            let width = max(1, Int(ceil(bounds.width))), height = max(1, Int(ceil(bounds.height)))
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                bytesPerRow: 0, bitsPerPixel: 0),
                  let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            context.cgContext.clear(bounds)
            target.draw(bounds)
            NSGraphicsContext.restoreGraphicsState()
            let point = NSPoint(x: region.minX + 14, y: region.minY + region.height * 0.23)
            return bitmap.colorAt(x: min(width - 1, Int(point.x)), y: min(height - 1, Int(point.y)))?.alphaComponent
        }
        func land(_ drag: PrivateWorkspaceDrag, on target: StreamLaneDropView, _ side: StreamDropSide) -> Bool {
            drag.draggingLocation = target.convert(middle(target.paintBox(side)), to: nil)
            guard !target.draggingEntered(drag).isEmpty, target.prepareForDragOperation(drag) else { return false }
            return target.performDragOperation(drag)
        }
        func text(_ name: String) -> NSTextView? {
            view(NSTextView.self).first { $0.accessibilityIdentifier() == "vault-editor-" + name }
        }

        try await wait("主窗口指针监视与项目加载") { stage.pointer.ownerWindow === window && stage.index.projects.count == 3 && stage.focused != nil }
        await stage.openProject(alpha.project)
        guard let a = stage.focused else { throw VaultError.missing }
        try await wait("甲项目接收区") { view(StreamLaneDropView.self).contains { $0.destination == .pane(a.id) } }
        let initialTarget = try target(a)
        let rightLocal = middle(initialTarget.paintBox(.right))
        let rightWindow = initialTarget.convert(rightLocal, to: nil)
        report.nativeDropRegistration = initialTarget.registeredDraggedTypes.contains(StreamWindowInteraction.laneType)
        report.idleDropPassesMouse = initialTarget.hitTest(initialTarget.convert(rightLocal, to: initialTarget.superview)) == nil
        let started = try drag(.project(beta.project))
        report.actualRightTargetWidth = initialTarget.paintBox(.right).width
        report.edgeGeometry = initialTarget.paintBox(.left).width >= 75 && report.actualRightTargetWidth >= 75 &&
            !initialTarget.paintBox(.left).intersects(initialTarget.paintBox(.right))
        let hit = host.hitTest(host.superview?.convert(rightWindow, from: nil) ?? rightWindow)
        report.rightHitTest = hit === initialTarget || (hit?.isDescendant(of: initialTarget) == true)
        try need(report.nativeDropRegistration && report.idleDropPassesMouse && report.edgeGeometry, "空闲透传、真实注册及宽落区")
        try need(report.rightHitTest, "主 NSHostingView 未路由到右侧原生接收区；实际命中 \(String(describing: hit))")
        let available = sampledTint(initialTarget, side: .right) ?? 0
        started.draggingLocation = rightWindow
        try need(initialTarget.draggingEntered(started) == .copy && initialTarget.highlighted == .right, "右侧初次进入")
        let hovered = sampledTint(initialTarget, side: .right) ?? 0
        report.feedbackActuallyPainted = available > 0.07 && hovered - available > 0.10
        try need(report.feedbackActuallyPainted, "右侧提示没有绘制真实像素（候选 \(available)，命中 \(hovered)）")
        initialTarget.draggingExited(started)
        report.hoverClearsOnExit = initialTarget.highlighted == nil
        started.draggingSource = nil
        report.badSourceRefused = initialTarget.draggingUpdated(started).isEmpty && !initialTarget.performDragOperation(started)
        started.draggingSource = stage.pointer
        report.rightDropCreatesNarrowSplit = land(started, on: initialTarget, .right) && stage.panes.map(\.project) == [alpha.project, beta.project]
            && stage.allowedSplits == 2 && !stage.pointer.isDragging
        try need(report.rightDropCreatesNarrowSplit, "窄窗口竟未接受显式第二屏")
        try await wait("窄窗自动露出刚放下的分屏") {
            guard let b = stage.panes.last, let view = try? target(b) else { return false }
            let local = middle(view.visibleRect.intersection(view.bounds))
            return view.visibleRect.intersection(view.bounds).width >= 100 && view.convert(local, to: nil).x <= window.contentLayoutRect.maxX
        }
        report.selectedSplitVisible = true

        window.setContentSize(.init(width: 1200, height: 650))
        host.frame.size = .init(width: 1200, height: 650)
        try await wait("展开窗口并显示两屏") { stage.width > 1050 && stage.allowedSplits >= 3 }
        guard let b = stage.panes.last else { throw VaultError.missing }
        let divider = try target(a)
        let paneDrag = try drag(.pane(b.id))
        report.leftDropReorders = land(paneDrag, on: divider, .left) && stage.panes.first === b
        try need(report.leftDropReorders, "原生标题拖动不能向左排序")
        let cancelled = try drag(.project("丙项目"))
        stage.pointer.endDrag()
        report.cancelledDragStale = !land(cancelled, on: divider, .left) && !stage.pointer.isDragging && stage.panes.count == 2
        let left = try drag(.project("丙项目"))
        report.leftDropCreatesSplit = land(left, on: try target(b), .left)
            && stage.panes.compactMap(\.project) == ["丙项目", beta.project, alpha.project]

        guard let entry = stage.index.entries.first(where: { $0.demand == alpha }) else { throw VaultError.missing }
        a.go(to: entry.id)
        _ = await a.activate(entry, part: .requirement)
        try await wait("正式界面实际的两块文本区") { text("需求正文") != nil && text("Prompt") != nil }
        guard let body = text("需求正文"), let prompt = text("Prompt") else { throw VaultError.missing }
        body.insertText("正文中的未提交编辑", replacementRange: .init(location: 0, length: 0))
        prompt.insertText("，来自现场", replacementRange: .init(location: prompt.string.utf16.count, length: 0))
        let bodyAfter = body.string, promptAfter = prompt.string
        let inner = prompt.convert(middle(prompt.visibleRect.intersection(prompt.bounds)), to: nil)
        try need(a.viewport.contains(inner, in: window, marker: "demand:" + entry.id), "Prompt 没真实落在所编辑节点的可见区内")
        try click(inner)
        window.makeFirstResponder(prompt)
        await Task.yield()
        report.editorInnerSwitchStaysOpen = a.mountedID == entry.id && text("需求正文") === body
        let panel = NSPanel(contentRect: .init(x: 0, y: 0, width: 260, height: 260), styleMask: [.titled, .utilityWindow], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        try click(.init(x: 60, y: 60), in: panel)
        await Task.yield()
        report.otherWindowKeepsEditor = a.mountedID == entry.id
        let outside = NSPoint(x: 28, y: 300)
        try click(outside)
        try await wait("主空白/导航区点击折叠节点") { a.mountedID == nil && text("Prompt") == nil }
        report.outsideSavesBothWithoutVersion = try vault.read(.requirement, of: alpha).value == bodyAfter &&
            vault.read(.prompt, of: alpha).value == promptAfter && vault.streamVersionPage(of: alpha).total == 0

        _ = await a.activate(entry, part: .prompt)
        try await wait("回到同一草稿") { text("Prompt")?.string == promptAfter }
        guard let revived = text("Prompt") else { throw VaultError.missing }
        revived.setMarkedText("zhong", selectedRange: .init(location: 5, length: 0), replacementRange: .init(location: 0, length: 0))
        try click(outside)
        try await wait("IME 拒绝失焦折叠") { docs.error != nil && revived.hasMarkedText() }
        report.imeRetainsNativeBuffer = a.mountedID == entry.id && revived.hasMarkedText()
        revived.insertText("中", replacementRange: revived.markedRange())
        revived.unmarkText()
        try docs.flush()
        docs.error = nil
        let old = try vault.read(.prompt, of: alpha)
        _ = try vault.save("Finder 从磁盘改写", to: .prompt, of: alpha, expecting: old)
        revived.insertText("未保存仍留在本地视图", replacementRange: .init(location: 0, length: 0))
        let unsaved = revived.string
        try click(outside)
        try await wait("外部写盘冲突不折叠编辑器") { docs.error != nil && docs.failureBuffer == .prompt }
        report.conflictRetainsUnsavedBuffer = try a.mountedID == entry.id && revived.string == unsaved &&
            vault.read(.prompt, of: alpha).value == "Finder 从磁盘改写" && vault.streamVersionPage(of: alpha).total == 0
        try docs.installExternalReplacement(.prompt)
        docs.error = nil
        await a.closeEditor()
        let number = stage.index.entries.count
        stage.beginQuick(a)
        try await wait("空着的快速记录显示") { a.quick != nil && view(NSTextView.self).contains { $0.accessibilityLabel()?.contains("快速记录") == true } }
        try click(outside)
        try await wait("空的快速记录在外部点击后收起") { a.quick == nil }
        report.quickEmptyDiscard = try vault.streamIndex().entries.count == number
        stage.beginQuick(a)
        try await wait("另一条快速记录实际出现") { a.quick != nil && view(NSTextView.self).contains { $0.accessibilityLabel() == "需求正文快速记录" } }
        let quick = view(NSTextView.self).first { $0.accessibilityLabel() == "需求正文快速记录" }
        guard let quick else { throw VaultError.missing }
        quick.insertText("实际快速输入，失焦保存但别重新展开", replacementRange: .init(location: 0, length: 0))
        try click(outside)
        try await wait("有效快速记录由指针收起而不是重开编辑区") { a.quick == nil && stage.index.entries.count == number + 1 }
        let quickEntry = try vault.streamIndex().entries.first { $0.title == nil && $0.demand.project == alpha.project }
        report.quickRealDraftSavesAndFolds = try quickEntry.map { try vault.read(.requirement, of: $0.demand).value.hasPrefix("实际快速输入") } == true && a.mountedID == nil

        let result = root.appending(path: "workspace-pointer-native.json")
        let json = JSONEncoder()
        json.outputFormatting = [.prettyPrinted, .sortedKeys]
        try json.encode(report).write(to: result, options: .atomic)
        print(result.path)
        try need(report.hoverClearsOnExit && report.badSourceRefused && report.cancelledDragStale &&
                 report.leftDropCreatesSplit && report.editorInnerSwitchStaysOpen && report.otherWindowKeepsEditor &&
                 report.outsideSavesBothWithoutVersion && report.imeRetainsNativeBuffer && report.conflictRetainsUnsavedBuffer &&
                 report.quickEmptyDiscard && report.quickRealDraftSavesAndFolds, "见 workspace-pointer-native.json")
    }
}

@MainActor private final class WorkspaceDragRecorder {
    var nonce: String?
}

private final class PrivateWorkspaceDrag: NSObject, NSDraggingInfo {
    var draggingLocation: NSPoint = .zero
    weak var draggingDestinationWindow: NSWindow?
    let draggingPasteboard: NSPasteboard
    var draggingSource: Any?
    var draggingSourceOperationMask: NSDragOperation { [.copy, .move] }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSequenceNumber: Int { 120 }
    var draggingFormation = NSDraggingFormation.none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?,
                                classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    @MainActor init(board: NSPasteboard, source: Any, window: NSWindow) {
        draggingPasteboard = board; draggingSource = source; draggingDestinationWindow = window
    }
}
