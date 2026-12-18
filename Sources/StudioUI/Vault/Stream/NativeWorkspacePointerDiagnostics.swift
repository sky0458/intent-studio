import AppKit
import MarkdownEngine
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
        var oneRailAcrossThreePanes = false
        var oneInnerTargetFromBothSides = false
        var adjacentNoOpRejected = false
        var scrolledRailUsesPhysicalGaps = false
        var singleFooterAndScrollDoNotCreate = false
        var blankDoubleClickCreatesInThisPane = false
        var nativeFirstWriteIsSameEditorPair = false
        var creationSurvivesComposition = false
        var firstWriteKeepsUndoAndCaret = false
        var sharedModeChangesBoth = false
        var tabsKeepNativePair = false
        var firstAttachmentUsesSamePair = false
        var failedCreationRetainsBoth = false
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
            let observed = view(StreamLaneDropView.self).filter { if case .rail = $0.surface { return true }; return false }
            let clips = observed.map { ($0.bounds, $0.visibleRect, $0.insertionSlots.map(\.gap.index)) }
            let empty = view(StreamTimelineBlankView.self).map { (String(describing: $0.pane), $0.emptyWindowRect) }
            throw VaultError.damaged("等待窗口交互：\(label)，轨道 \(clips)，分屏 \(stage.panes.map { $0.project ?? "全部" })，留白 \(empty)，提示：\(docs.error ?? "")")
        }
        func middle(_ rect: NSRect) -> NSPoint { .init(x: rect.midX, y: rect.midY) }
        func event(_ type: NSEvent.EventType, _ p: NSPoint, in target: NSWindow = window, clicks: Int = 1) throws -> NSEvent {
            let made = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: target.windowNumber, context: nil, eventNumber: 100,
                                         clickCount: clicks, pressure: 1)
            guard let made, made.window === target else { throw VaultError.damaged("测试事件未归指定的非前台窗口") }
            return made
        }
        func click(_ point: NSPoint, in target: NSWindow = window, count: Int = 1) throws {
            _ = stage.pointer.route(try event(.leftMouseDown, point, in: target, clicks: count))
            _ = stage.pointer.route(try event(.leftMouseUp, point, in: target, clicks: count))
        }
        func raf(_ width: CGFloat) {
            window.setContentSize(.init(width: width, height: 650))
            host.frame.size = .init(width: width, height: 650)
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
        func rails() -> [StreamLaneDropView] {
            view(StreamLaneDropView.self).filter { if case .rail = $0.surface { return true }; return false }
        }
        func target() throws -> StreamLaneDropView {
            let list = rails()
            guard list.count == 1, let rail = list.first else { throw VaultError.damaged("实际主视图应只有一个原生轨道接收区") }
            return rail
        }
        func slot(_ index: Int, in target: StreamLaneDropView) throws -> StreamInsertionRail.Slot {
            guard let found = target.insertionSlots.first(where: { $0.gap.index == index }) else {
                throw VaultError.damaged("当前原生裁剪区找不到插槽 \(index)：\(target.insertionSlots)")
            }
            return found
        }
        func sampledTint(_ target: StreamLaneDropView, index: Int) throws -> CGFloat? {
            let region = try slot(index, in: target).box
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
        func land(_ drag: PrivateWorkspaceDrag, on target: StreamLaneDropView, _ index: Int) throws -> Bool {
            drag.draggingLocation = target.convert(middle(try slot(index, in: target).box), to: nil)
            guard !target.draggingEntered(drag).isEmpty, target.prepareForDragOperation(drag) else { return false }
            return target.performDragOperation(drag)
        }
        func blank(_ pane: IntentStreamModel) -> NSRect {
            view(StreamTimelineBlankView.self).first(where: { $0.pane == pane.id })?.emptyWindowRect ?? .null
        }
        func text(_ name: String) -> NSTextView? {
            view(NSTextView.self).first { $0.accessibilityIdentifier() == "vault-editor-" + name }
        }

        try await wait("主窗口指针监视与项目加载") { stage.pointer.ownerWindow === window && stage.index.projects.count == 3 && stage.focused != nil }
        await stage.openProject(alpha.project)
        guard let a = stage.focused else { throw VaultError.missing }
        try await wait("主区唯一原生落点轨道") { rails().first?.insertionSlots.count == 2 }
        let initialTarget = try target()
        let initialRight = try slot(1, in: initialTarget)
        let rightLocal = middle(initialRight.box)
        let rightWindow = initialTarget.convert(rightLocal, to: nil)
        report.nativeDropRegistration = initialTarget.registeredDraggedTypes.contains(StreamWindowInteraction.laneType)
        report.idleDropPassesMouse = initialTarget.hitTest(initialTarget.convert(rightLocal, to: initialTarget.superview)) == nil
        let started = try drag(.project(beta.project))
        report.actualRightTargetWidth = initialRight.box.width
        let initialLeft = try slot(0, in: initialTarget).box
        report.edgeGeometry = initialLeft.width >= 75 && report.actualRightTargetWidth >= 75 && !initialLeft.intersects(initialRight.box)
        let hit = host.hitTest(host.superview?.convert(rightWindow, from: nil) ?? rightWindow)
        report.rightHitTest = hit === initialTarget || (hit?.isDescendant(of: initialTarget) == true)
        try need(report.nativeDropRegistration && report.idleDropPassesMouse && report.edgeGeometry, "空闲透传、真实注册及宽落区")
        try need(report.rightHitTest, "主 NSHostingView 未路由到右侧原生接收区；实际命中 \(String(describing: hit))")
        let available = try sampledTint(initialTarget, index: 1) ?? 0
        started.draggingLocation = rightWindow
        try need(initialTarget.draggingEntered(started) == .copy && initialTarget.highlighted == .insertion(initialRight.gap), "右侧初次进入")
        let hovered = try sampledTint(initialTarget, index: 1) ?? 0
        report.feedbackActuallyPainted = available > 0.07 && hovered - available > 0.10
        try need(report.feedbackActuallyPainted, "右侧提示没有绘制真实像素（候选 \(available)，命中 \(hovered)）")
        initialTarget.draggingExited(started)
        report.hoverClearsOnExit = initialTarget.highlighted == nil
        started.draggingSource = nil
        report.badSourceRefused = initialTarget.draggingUpdated(started).isEmpty && !initialTarget.performDragOperation(started)
        started.draggingSource = stage.pointer
        report.rightDropCreatesNarrowSplit = try land(started, on: initialTarget, 1) && stage.panes.map(\.project) == [alpha.project, beta.project]
            && stage.allowedSplits == 2 && !stage.pointer.isDragging
        try need(report.rightDropCreatesNarrowSplit, "窄窗口竟未接受显式第二屏")
        try await wait("窄窗自动露出刚放下的分屏") {
            guard let b = stage.panes.last, let clip = b.viewport.scrollView?.contentView else { return false }
            let shown = clip.streamVisibleWindowRect
            return shown.width >= 100 && shown.maxX <= host.bounds.maxX + 1
        }
        report.selectedSplitVisible = true

        raf(1200)
        try await wait("展开窗口并显示两屏") { stage.width > 1050 && stage.allowedSplits >= 3 && rails().first?.insertionSlots.count == 3 }
        guard let b = stage.panes.last else { throw VaultError.missing }
        let paneDrag = try drag(.pane(b.id))
        report.leftDropReorders = try land(paneDrag, on: target(), 0) && stage.panes.first === b
        try need(report.leftDropReorders, "原生标题拖动不能向左排序")
        try await wait("换序后目标身份已刷新") { rails().first?.insertionSlots.first?.gap.trailing == b.id }
        let cancelled = try drag(.project("丙项目"))
        stage.pointer.endDrag()
        report.cancelledDragStale = try !land(cancelled, on: target(), 0) && !stage.pointer.isDragging && stage.panes.count == 2
        let left = try drag(.project("丙项目"))
        report.leftDropCreatesSplit = try land(left, on: target(), 0)
            && stage.panes.compactMap(\.project) == ["丙项目", beta.project, alpha.project]
        try need(report.leftDropCreatesSplit, "左侧插入从更新后的轨道命中")
        try await wait("三列只形成四个可见插槽") { rails().first?.insertionSlots.count == 4 }
        let all = try target()
        let slots = all.insertionSlots
        report.oneRailAcrossThreePanes = rails().count == 1 && slots.map(\.gap.index) == [0, 1, 2, 3]
            && zip(slots, slots.dropFirst()).allSatisfy { !$0.box.intersects($1.box) }
        let sharedGap = try slot(1, in: all)
        let across = try drag(.pane(a.id))
        for delta in [-10.0, 10.0] {
            let point = all.convert(.init(x: sharedGap.box.midX + delta, y: sharedGap.box.midY), to: nil)
            across.draggingLocation = point
            let candidate = host.hitTest(host.superview?.convert(point, from: nil) ?? point)
            try need(candidate === all && all.draggingUpdated(across) == .move && all.highlighted == .insertion(sharedGap.gap),
                     "共享边界的左右不能指向不同的接收区或结果")
        }
        report.oneInnerTargetFromBothSides = try land(across, on: all, 1) && stage.panes[1] === a && stage.panes.count == 3
        try await wait("轨道顺序刷新") { rails().first?.insertionSlots.map(\.gap.trailing).dropLast().compactMap { $0 } == stage.panes.map(\.id) }
        let noOp = try drag(.project(alpha.project))
        report.adjacentNoOpRejected = try !land(noOp, on: target(), 1) && !land(noOp, on: target(), 2)
            && stage.panes[1] === a && stage.panes.count == 3
        stage.pointer.endDrag()
        raf(690)
        try await wait("三列缩窄后在真实横向裁剪区滚动") {
            guard let rail = rails().first, let clip = rail.enclosingScrollView?.contentView else { return false }
            return stage.width < 740 && rail.bounds.width - clip.bounds.width > 200
        }
        let clipped = try target()
        guard let scroller = clipped.enclosingScrollView else { throw VaultError.missing }
        func railTo(_ offset: CGFloat) {
            let clip = scroller.contentView
            clip.scroll(to: clip.constrainBoundsRect(.init(x: offset, y: clip.bounds.minY, width: clip.bounds.width, height: clip.bounds.height)).origin)
            scroller.reflectScrolledClipView(clip)
            host.layoutSubtreeIfNeeded()
        }
        railTo(0)
        let firstGaps = clipped.insertionSlots
        railTo(clipped.bounds.maxX - scroller.contentView.bounds.width)
        let finalGaps = clipped.insertionSlots
        report.scrolledRailUsesPhysicalGaps = firstGaps.map(\.gap.index).contains(0) && !firstGaps.map(\.gap.index).contains(3)
            && !finalGaps.map(\.gap.index).contains(0) && finalGaps.map(\.gap.index).contains(3)
            && finalGaps.allSatisfy { $0.gap.belongs(to: stage.panes.map(\.id)) }
        raf(1200)
        try await wait("回到三列完整可视") { rails().first?.insertionSlots.count == 4 }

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
        let wordClickDown = try event(.leftMouseDown, inner, clicks: 2)
        let wordClickUp = try event(.leftMouseUp, inner, clicks: 2)
        try need(stage.pointer.route(wordClickDown) === wordClickDown && stage.pointer.route(wordClickUp) === wordClickUp,
                 "内容区双击应原样交给 NSTextView，不进入快速记录")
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
        try await wait("找到当前列的真实留白和相邻列") { !blank(a).isNull && !blank(b).isNull }
        let number = stage.index.entries.count
        let emptyPoint = middle(blank(a))
        try click(emptyPoint)
        try click(.init(x: emptyPoint.x, y: blank(a).minY - 8), count: 2)
        _ = stage.pointer.route(try event(.leftMouseDown, emptyPoint, clicks: 2))
        _ = stage.pointer.route(try event(.leftMouseDragged, .init(x: emptyPoint.x + 30, y: emptyPoint.y), clicks: 2))
        _ = stage.pointer.route(try event(.leftMouseUp, .init(x: emptyPoint.x + 30, y: emptyPoint.y), clicks: 2))
        await Task.yield()
        report.singleFooterAndScrollDoNotCreate = a.quick == nil && b.quick == nil && stage.index.entries.count == number
        a.chooseEditorLayout(.columns)
        a.editorFraction = 0.63
        a.chooseDisplayMode(.source)
        stage.focus(b)
        try click(emptyPoint, count: 2)
        try await wait("双击真实留白应在原分屏生成同一款原生编辑器") { a.quick != nil && text("需求正文") != nil && text("Prompt") != nil }
        guard let draft = a.quick, let neverSavedBody = text("需求正文") else { throw VaultError.missing }
        report.blankDoubleClickCreatesInThisPane = stage.activePane == a.id && draft.entry.demand.project == alpha.project
            && b.quick == nil && stage.index.entries.count == number
        try click(outside)
        try await wait("空白快速记录收起且没写盘") { a.quick == nil && a.mountedID == nil }
        report.quickEmptyDiscard = try vault.streamIndex().entries.count == number
        try need(neverSavedBody.window == nil || text("需求正文") == nil, "空稿退出没有拆下原生编辑器")

        try await wait("关闭空稿后仍可在同一真实留白快速打开") { !blank(a).isNull }
        try click(middle(blank(a)), count: 2)
        try await wait("真实快速记录再次挂载") { a.quick != nil && text("需求正文") != nil && text("Prompt") != nil }
        guard let fresh = a.quick, let newBody = text("需求正文"), let newPrompt = text("Prompt") else { throw VaultError.missing }
        let originalBodyFrame = newBody.enclosingScrollView?.streamVisibleWindowRect ?? .null
        let originalPromptFrame = newPrompt.enclosingScrollView?.streamVisibleWindowRect ?? .null
        let compositionAt = NSRange(location: 0, length: 0)
        window.makeFirstResponder(newBody)
        newBody.setMarkedText("zhong", selectedRange: .init(location: 5, length: 0), replacementRange: compositionAt)
        try click(outside)
        try await Task.sleep(for: .milliseconds(410))
        report.creationSurvivesComposition = try newBody.hasMarkedText() && docs.workspaceDraft == fresh && vault.streamIndex().entries.count == number
        newBody.insertText("中", replacementRange: newBody.markedRange())
        newBody.unmarkText()
        docs.error = nil
        window.makeFirstResponder(newPrompt)
        newPrompt.insertText("第一份 Prompt", replacementRange: .init(location: 0, length: 0))
        newPrompt.breakUndoCoalescing()
        let caret = newPrompt.selectedRange()
        try await wait("首字自动保存不替换原生编辑器") { a.quick == nil && docs.demand == fresh.entry.demand && stage.index.entry(fresh.entry.id) != nil }
        let savedBodyFrame = newBody.enclosingScrollView?.streamVisibleWindowRect ?? .null
        let savedPromptFrame = newPrompt.enclosingScrollView?.streamVisibleWindowRect ?? .null
        report.nativeFirstWriteIsSameEditorPair = try text("需求正文") === newBody && text("Prompt") === newPrompt
            && a.mountedID == fresh.entry.id && a.editorLayout == .columns && a.editorFraction == 0.63
            && originalBodyFrame.maxX < originalPromptFrame.minX && savedBodyFrame.maxX < savedPromptFrame.minX
            && abs(originalBodyFrame.width - savedBodyFrame.width) < 1 && abs(originalPromptFrame.width - savedPromptFrame.width) < 1
            && docs.editorMode(.requirement) == .source && docs.editorMode(.prompt) == .source
            && vault.read(.requirement, of: fresh.entry.demand).value == "中"
        let sameUndo = newPrompt.undoManager?.canUndo == true && newPrompt.selectedRange() == caret && window.firstResponder === newPrompt
        newPrompt.undoManager?.undo()
        report.firstWriteKeepsUndoAndCaret = sameUndo && newPrompt.string.isEmpty && newBody.string == "中"
        newPrompt.undoManager?.redo()
        a.chooseDisplayMode(.reading)
        try await wait("一处展示调整两区同时只读") { !newBody.isEditable && !newPrompt.isEditable }
        a.chooseDisplayMode(.live)
        try await wait("一处展示调整两区同时可写") { newBody.isEditable && newPrompt.isEditable }
        report.sharedModeChangesBoth = try text("需求正文") === newBody && text("Prompt") === newPrompt
            && docs.editorMode(.requirement) == .live && docs.editorMode(.prompt) == .live
            && vault.streamVersionPage(of: fresh.entry.demand).total == 0
        a.chooseEditorLayout(.tabs)
        a.showPart(.requirement)
        try await wait("标签下只露出正文") { !(newBody.enclosingScrollView?.streamVisibleWindowRect.isNull ?? true) &&
            (newPrompt.enclosingScrollView?.streamVisibleWindowRect.isNull ?? true) }
        a.showPart(.prompt)
        try await wait("切标签仍是同一原生 Prompt") { !(newPrompt.enclosingScrollView?.streamVisibleWindowRect.isNull ?? true) &&
            (newBody.enclosingScrollView?.streamVisibleWindowRect.isNull ?? true) }
        report.tabsKeepNativePair = text("需求正文") === newBody && text("Prompt") === newPrompt && a.part == .prompt
        try click(outside)
        try await wait("落盘后折叠浏览") { a.mountedID == nil }
        let fromDisk = try vault.streamEntry(for: fresh.entry.demand)
        _ = await a.activate(fromDisk, part: .prompt)
        try await wait("浏览记录再进入依旧标签和展示模式") { text("Prompt")?.string == "第一份 Prompt" }
        report.tabsKeepNativePair = report.tabsKeepNativePair && a.editorLayout == .tabs
            && a.editorFraction == 0.63 && a.displayMode == .live
        try click(outside)
        try await wait("重新折叠后看得到留白") { a.mountedID == nil && !blank(a).isNull }

        a.chooseEditorLayout(.stacked)
        try click(middle(blank(a)), count: 2)
        try await wait("可以从真正的空白开始再记录一份") { a.quick != nil && text("需求正文") != nil }
        guard let obstruction = a.quick, let blockedBody = text("需求正文"), let blockedPrompt = text("Prompt") else { throw VaultError.missing }
        let directory = root.appending(path: obstruction.entry.demand.project).appending(path: VaultStore.intentsFolder)
            .appending(path: obstruction.entry.demand.name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        blockedBody.insertText("待保存的正文", replacementRange: compositionAt)
        blockedPrompt.insertText("待保存的 Prompt", replacementRange: compositionAt)
        try click(outside)
        try await wait("同 ID 冲突时不能折叠未写入的记录") { docs.error != nil && a.quick == obstruction }
        report.failedCreationRetainsBoth = a.mountedID == obstruction.entry.id && blockedBody.string == "待保存的正文"
            && blockedPrompt.string == "待保存的 Prompt" && stage.index.entry(obstruction.entry.id) == nil
        try FileManager.default.removeItem(at: directory) // this fixture created this exact empty obstruction above
        docs.error = nil
        try click(outside)
        try await wait("冲突解除后失焦可安全保存记录且不重开") { a.mountedID == nil && stage.index.entry(obstruction.entry.id) != nil }
        report.quickRealDraftSavesAndFolds = try vault.read(.requirement, of: obstruction.entry.demand).value == "待保存的正文"
            && vault.read(.prompt, of: obstruction.entry.demand).value == "待保存的 Prompt"
            && vault.streamVersionPage(of: obstruction.entry.demand).total == 0
        try await wait("附件优先记录有自己的尾部留白") { !blank(b).isNull }
        try click(middle(blank(b)), count: 2)
        try await wait("同一对 TextKit 2 支持首个附件") { b.quick != nil && text("Prompt") != nil }
        guard let attached = b.quick, let attachPrompt = text("Prompt") else { throw VaultError.missing }
        let fixture = root.appending(path: "合成材料 (空格).txt")
        try Data("首个附件，没有文本预填".utf8).write(to: fixture, options: .atomic)
        board.clearContents()
        try need(board.writeObjects([fixture as NSURL]), "无法为试验写私有文件剪贴板")
        try need(MarkdownEditorAccess.routeAttachmentPaste(board, to: attachPrompt), "原生 Prompt 不接收首个附件")
        try await wait("文件粘贴原位发布而非销毁 TextKit") { docs.demand == attached.entry.demand &&
            attachPrompt.string.contains("../../../.intent-studio-originals/") && docs.progress == nil }
        report.firstAttachmentUsesSamePair = try text("Prompt") === attachPrompt && b.mountedID == attached.entry.id
            && vault.read(.requirement, of: attached.entry.demand).value.isEmpty && vault.read(.prompt, of: attached.entry.demand).value == attachPrompt.string

        let result = root.appending(path: "workspace-pointer-native.json")
        let json = JSONEncoder()
        json.outputFormatting = [.prettyPrinted, .sortedKeys]
        try json.encode(report).write(to: result, options: .atomic)
        print(result.path)
        try need(report.hoverClearsOnExit && report.badSourceRefused && report.cancelledDragStale &&
                 report.leftDropCreatesSplit && report.editorInnerSwitchStaysOpen && report.otherWindowKeepsEditor &&
                 report.outsideSavesBothWithoutVersion && report.imeRetainsNativeBuffer && report.conflictRetainsUnsavedBuffer &&
                 report.quickEmptyDiscard && report.quickRealDraftSavesAndFolds && report.oneRailAcrossThreePanes &&
                 report.oneInnerTargetFromBothSides && report.adjacentNoOpRejected && report.scrolledRailUsesPhysicalGaps &&
                 report.singleFooterAndScrollDoNotCreate && report.blankDoubleClickCreatesInThisPane &&
                 report.nativeFirstWriteIsSameEditorPair && report.creationSurvivesComposition && report.firstWriteKeepsUndoAndCaret &&
                 report.sharedModeChangesBoth && report.tabsKeepNativePair && report.firstAttachmentUsesSamePair &&
                 report.failedCreationRetainsBoth, "见 workspace-pointer-native.json")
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
