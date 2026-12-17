import AppKit
import Darwin
import MarkdownEngine
import StudioCore
import SwiftUI

/// Measures native layout, not physical key-to-photon latency. Uses a brand-new
/// synthetic vault only, and an AppKit window that never becomes user-facing.
@MainActor enum NativeEditorDiagnostics {
    private struct Sample: Encodable {
        let file: String
        let pass: Int
        let milliseconds: Double
        let pixels: [Int]
        let paintedRGBA: [UInt8]
        let clipBefore: CGFloat
        let clipAfter: CGFloat
        let actualSourceWasVisible: Bool
        let viewportEntryMS: Double?
        let lastImageFrameInClip: Bool
        let lastVerifiedRasterInStorage: Bool
    }

    private struct Report: Encodable {
        let method = "Native NSTextView / TextKit 2, non-visible NSHostingView, direct insertText and layout; not physical key-to-photon"
        let sha = ProcessInfo.processInfo.environment["INTENT_STUDIO_BUILD_SHA"] ?? "unknown"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let ram = ProcessInfo.processInfo.physicalMemory
        let cores = ProcessInfo.processInfo.processorCount
        let seconds: Double
        let workspaceWasLaidOutBeforeFirstDemand: Bool
        var mounted100kMS: Double?
        var cold100kPhases: [String: Double] = [:]
        var inputToBinding100kMS: Double?
        var open100kMS: Double?
        var inputMS: [Double] = []
        var caretMS: [Double] = []
        var splitMS: [Double] = []
        var splitMismatches = 0
        var splitStartSourceOffsets: [Int] = []
        var inputMismatches = 0
        var imageMS: [Sample] = []
        var rss: [UInt64] = []
    }

    static func run(in root: URL, seconds: Double) async throws {
        guard (3...14_400).contains(seconds), !FileManager.default.fileExists(atPath: root.path) else {
            throw VaultError.invalid("诊断要求新目录和 3–14400 秒采样时间")
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let library = root.appending(path: "合成资源库")
        let files = root.appending(path: "图片源")
        for url in [library, files] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) }
        let model = VaultSession(root: library, preferences: false)
        guard let store = model.store else { throw VaultError.missingLibrary }
        let project = try store.createProject("原生基准", attachments: "原料 源/附件")
        let cold = try store.createDemand("十万字符", in: project.name)
        let work = try store.createDemand("两栏各两万字符", in: project.name)
        let gallery = try store.createDemand("二十张图文混排", in: project.name)
        let baseline = mixed(20_000)
        _ = try store.save(mixed(100_000), to: .requirement, of: cold, expecting: store.read(.requirement, of: cold))
        for part in VaultDocument.allCases {
            _ = try store.save(baseline, to: part, of: work, expecting: store.read(part, of: work))
        }
        let fixtures = try makeImages()
        var input: [VaultImport] = []
        for index in 0..<20 {
            let ext = index % 2 == 0 ? "png" : "jpg"
            let file = files.appending(path: "图像 \(index + 1) (诊断) %20." + ext)
            try fixtures[index % 2].write(to: file)
            input.append(.file(file))
        }
        let initial = try store.read(.requirement, of: gallery)
        let pasted = try store.paste(input, at: NSRange(location: 0, length: 0), into: gallery, expecting: initial)
        let mixedGallery = pasted.assets.map { "## 本地原件\n\n\($0.markdown)\n\n~~~sql\nSELECT 1;\n~~~\n\n| A | B |\n|---|---|\n| 1 | 2 |" }.joined(separator: "\n\n")
        _ = try store.save(mixedGallery, to: .requirement, of: gallery, expecting: pasted.body)
        try model.refresh()

        let rect = NSRect(x: 0, y: 0, width: 1130, height: 760)
        _ = NSApplication.shared
        let window = NSWindow(contentRect: rect, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: VaultWindow(session: model))
        window.contentView = host
        host.frame = rect
        func show(_ item: VaultDemand) throws {
            try model.select(item)
            host.rootView = VaultWindow(session: model)
            host.layoutSubtreeIfNeeded()
        }

        let fromWorkspace = ProcessInfo.processInfo.environment["INTENT_V4_WORKSPACE_FIRST"] == "1"
        if fromWorkspace {
            // A click on the outline is only possible once the window has
            // painted its workspace. Target text and editors stay unmounted.
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(35))
            host.layoutSubtreeIfNeeded()
            guard model.demand == nil, (try? editor(.requirement, in: host)) == nil else {
                throw VaultError.damaged("项目树基准必须在未挂载任何需求编辑器时开始")
            }
        }
        var report = Report(seconds: seconds, workspaceWasLaidOutBeforeFirstDemand: fromWorkspace)
        let start = ticks()
        let cpuStart = cpuTicks()
        try model.select(cold)
        report.cold100kPhases["vaultSelect"] = elapsed(start)
        let mount = ticks()
        if !fromWorkspace { host.rootView = VaultWindow(session: model) }
        report.cold100kPhases["rootUpdate"] = elapsed(mount)
        let layout = ticks()
        host.layoutSubtreeIfNeeded()
        if fromWorkspace {
            // The outline click changes only the observable session in the
            // real app. Wait for that live reconciliation, not a root swap.
            for _ in 0..<100 where (try? editor(.requirement, in: host)) == nil {
                try await Task.sleep(for: .milliseconds(5))
                host.layoutSubtreeIfNeeded()
            }
        }
        report.cold100kPhases["hostLayout"] = elapsed(layout)
        let focus = ticks()
        let first = try editor(.requirement, in: host)
        window.makeFirstResponder(first)
        report.cold100kPhases["editorLookupAndFocus"] = elapsed(focus)
        report.cold100kPhases["processCPUToMount"] = Double(cpuTicks() - cpuStart) / 1_000_000
        report.mounted100kMS = elapsed(start)
        first.insertText("测", replacementRange: NSRange(location: 0, length: 0))
        report.inputToBinding100kMS = elapsed(start)
        guard model.buffer(.requirement).text.utf16.count == 100_001 else { throw VaultError.damaged("冷打开后输入未反映在工作稿") }
        host.layoutSubtreeIfNeeded()
        report.open100kMS = elapsed(start)
        if ProcessInfo.processInfo.environment["INTENT_V4_TRACE_PHASES"] == "1" {
            print("V4COLD mount=\(report.mounted100kMS ?? 0) input=\(report.inputToBinding100kMS ?? 0) phases=\(report.cold100kPhases)")
        }

        try show(work)
        let editors: [(VaultDocument, NSTextView)] = [
            (.requirement, try editor(.requirement, in: host)), (.prompt, try editor(.prompt, in: host))
        ]
        let begun = ticks()
        var rounds = 0
        while elapsed(begun) < seconds * 1000 {
            for (part, view) in editors {
                window.makeFirstResponder(view)
                let position = view.string.utf16.count
                let inserted = rounds % 2 == 0 ? "a" : "中🧪"
                let begin = ticks()
                view.insertText(inserted, replacementRange: NSRange(location: position, length: 0))
                host.layoutSubtreeIfNeeded()
                report.inputMS.append(elapsed(begin))
                if !model.buffer(part).text.hasSuffix(inserted) { report.inputMismatches += 1 }
                view.insertText("", replacementRange: NSRange(location: position, length: inserted.utf16.count))
                if model.buffer(part).text != baseline { report.inputMismatches += 1 }
                let caretStart = ticks()
                let ns = view.string as NSString
                let target = ns.rangeOfComposedCharacterSequence(at: (rounds * 311) % ns.length).location
                view.setSelectedRange(NSRange(location: target, length: 0))
                host.layoutSubtreeIfNeeded()
                report.caretMS.append(elapsed(caretStart))
            }
            rounds += 1
            if rounds % 60 == 0 { report.rss.append(resident()) }
            try await Task.sleep(for: .milliseconds(37))
        }
        let environment = ProcessInfo.processInfo.environment
        let trace = environment["INTENT_V4_TRACE_PHASES"] == "1"
        if environment["INTENT_V4_SPLIT_BOTTOM"] == "1" {
            // A separate stress condition: a real user who edits at the end
            // should not pay a whole-document reflow on every width change.
            for (_, view) in editors {
                let end = view.string.utf16.count
                view.scrollRangeToVisible(NSRange(location: end, length: 0))
            }
            for _ in 0..<18 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(12))
                if editors.allSatisfy({ (_, view) in
                    MarkdownEditorAccess.visibleSourceRange(in: view).map { NSMaxRange($0) >= view.string.utf16.count - 64 } ?? false
                }) { break }
            }
            guard editors.allSatisfy({ (_, view) in
                MarkdownEditorAccess.visibleSourceRange(in: view).map { NSMaxRange($0) >= view.string.utf16.count - 64 } ?? false
            }) else { throw VaultError.damaged("尾端压力验证未真正滚到两个文档末尾") }
        }
        report.splitStartSourceOffsets = editors.map { MarkdownEditorAccess.firstVisibleSourceOffset(in: $0.1) ?? -1 }
        for index in 0..<50 {
            if trace { print("V4SPLIT BEGIN \(index)") }
            let splitStart = ticks()
            let wanted: EditorDirection = index % 2 == 0 ? .sideBySide : .stacked
            model.direction(wanted)  // Exactly the binding used by the split picker.
            var settled = false
            for _ in 0..<70 {
                host.layoutSubtreeIfNeeded()
                if let left = editors[0].1.enclosingScrollView, let right = editors[1].1.enclosingScrollView {
                    let a = left.convert(left.bounds, to: host), b = right.convert(right.bounds, to: host)
                    let correct = wanted == .sideBySide ? abs(a.minX - b.minX) > 90 : abs(a.minY - b.minY) > 90
                    if correct, !editors.contains(where: { MarkdownEditorAccess.hasPendingNativeLayout($0.1) }) {
                        settled = true; break
                    }
                }
                try await Task.sleep(for: .milliseconds(12))
            }
            report.splitMS.append(elapsed(splitStart))
            if trace { print("V4SPLIT END \(index) \(elapsed(splitStart))") }
            if !settled { report.splitMismatches += 1 }
        }

        try show(gallery)
        let scroll = try editor(.requirement, in: host)
        let positions = StandardMarkdownInspection(scroll.string).links.filter(\.image)
        window.makeFirstResponder(try editor(.prompt, in: host))
        guard let scroller = scroll.enclosingScrollView, scroller.contentView.bounds.height > 0 else {
            throw VaultError.damaged("原生滚动区没有有效范围")
        }
        let clip = scroller.contentView
        for pass in 1...2 {
            let sweep = ticks()
            var seen: [String: (start: UInt64, y: CGFloat)] = [:]
            var firstInk: [String: UInt64] = [:]
            var records: [String: Sample] = [:]
            var status: [String: (inClip: Bool, hasRaster: Bool, y: CGFloat)] = [:]
            func currentViewport() -> NSRange? {
                let visible = MarkdownEditorAccess.visibleSourceRange(in: scroll)
                let now = ticks()
                let origin = clip.bounds.minY
                if let visible {
                    for link in positions where records[link.href] == nil && NSIntersectionRange(visible, link.range).length > 0 {
                        if seen[link.href] == nil { seen[link.href] = (now, origin) }
                        let inClip = MarkdownEditorAccess.localImageIntersectsViewport(in: scroll, source: link.range)
                        if firstInk[link.href] == nil, inClip { firstInk[link.href] = now }
                        let raster = MarkdownEditorAccess.visibleImage(in: scroll, at: link.range.location)
                        status[link.href] = (inClip, raster != nil, origin)
                        guard let ink = firstInk[link.href], let input = seen[link.href], inClip, let image = raster,
                              let drawn = MarkdownEditorAccess.visibleLocalImagePixel(in: scroll, source: link.range),
                              drawn[3] >= 220, abs(Int(drawn[0]) - Int(drawn[2])) >= 25 else { continue }
                        // Fixtures are saturated blue/orange. A placeholder
                        // surface paints gray, even when its frame intersects.
                        var frame = NSRect(origin: .zero, size: image.size)
                        if let pixels = image.cgImage(forProposedRect: &frame, context: nil, hints: nil) {
                            records[link.href] = Sample(file: link.label, pass: pass, milliseconds: elapsed(ink),
                                pixels: [pixels.width, pixels.height], paintedRGBA: drawn, clipBefore: input.y,
                                clipAfter: origin, actualSourceWasVisible: true, viewportEntryMS: Double(ink - sweep) / 1_000_000,
                                lastImageFrameInClip: true, lastVerifiedRasterInStorage: true)
                        }
                    }
                }
                return visible
            }
            clip.scroll(to: NSPoint(x: 0, y: 0))
            scroller.reflectScrolledClipView(clip)
            _ = currentViewport()
            var endHits = 0
            for _ in 0..<360 {
                try await Task.sleep(for: .milliseconds(25))
                host.layoutSubtreeIfNeeded()
                let presentY = clip.bounds.minY
                guard let visible = currentViewport() else { continue }
                if records.count == positions.count { break }
                if positions.contains(where: {
                    guard records[$0.href] == nil, let input = seen[$0.href] else { return false }
                    return elapsed(input.start) < 350 && NSIntersectionRange(visible, $0.range).length > 0
                }) {
                    continue // Give a newly visible image time on the bounded decode queue.
                }
                var target = clip.bounds
                target.origin.y += max(12, target.height * 0.46)
                clip.scroll(to: clip.constrainBoundsRect(target).origin)
                scroller.reflectScrolledClipView(clip)
                _ = currentViewport()
                if abs(clip.bounds.minY - presentY) < 0.5 {
                    endHits += 1
                    if endHits >= 4 { break }
                } else { endHits = 0 }
            }
            // A sweep can straddle a real block resize. AppKit's zero-length
            // scrollRangeToVisible aligns the source caret, not the image's
            // paragraph; at a clip edge the async reflow can move its ink out.
            // Center the native TextKit fragment while it settles. This is a
            // paint-coverage check; native scrolling timestamps remain in the
            // first sweep and no raster is counted without true clip + pixel.
            func centerFragment(for range: NSRange) {
                guard let layout = scroll.textLayoutManager, let content = layout.textContentManager,
                      let point = content.location(content.documentRange.location, offsetBy: range.location),
                      let document = scroller.documentView else { return }
                let target = NSTextRange(location: point)
                layout.ensureLayout(for: target)
                guard let fragment = layout.textLayoutFragment(for: point), fragment.state == .layoutAvailable else { return }
                let contentY = fragment.layoutFragmentFrame.midY + scroll.textContainerOrigin.y
                var bounds = clip.bounds
                bounds.origin.y = scroll.convert(NSPoint(x: 0, y: contentY), to: document).y - bounds.height * 0.5
                clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
                scroller.reflectScrolledClipView(clip)
            }
            for link in positions where records[link.href] == nil {
                for attempt in 0..<35 {
                    if attempt.isMultiple(of: 5),
                       !MarkdownEditorAccess.localImageIntersectsViewport(in: scroll, source: link.range) {
                        centerFragment(for: link.range)
                    }
                    host.layoutSubtreeIfNeeded()
                    _ = currentViewport()
                    if records[link.href] != nil { break }
                    try await Task.sleep(for: .milliseconds(25))
                }
            }
            for link in positions {
                if let observed = records[link.href] { report.imageMS.append(observed) }
                else {
                    let entry = seen[link.href]
                    report.imageMS.append(Sample(file: link.label, pass: pass,
                        milliseconds: firstInk[link.href].map(elapsed) ?? elapsed(sweep), pixels: [], paintedRGBA: [],
                        clipBefore: entry?.y ?? 0, clipAfter: status[link.href]?.y ?? clip.bounds.minY,
                        actualSourceWasVisible: entry != nil,
                        viewportEntryMS: firstInk[link.href].map { Double($0 - sweep) / 1_000_000 },
                        lastImageFrameInClip: status[link.href]?.inClip ?? false,
                        lastVerifiedRasterInStorage: status[link.href]?.hasRaster ?? false))
                }
            }
            report.rss.append(resident())
        }
        let json = JSONEncoder()
        json.outputFormatting = [.prettyPrinted, .sortedKeys]
        let reportURL = root.appending(path: "native-v4-measurements.json")
        try json.encode(report).write(to: reportURL, options: .atomic)
        print(reportURL.path)
    }

    private static func mixed(_ size: Int) -> String {
        let paragraph = "## 需求与验收\n\n**本地工作稿**、~~已删~~、e\u{301} 👨‍👩‍👦\n\n1. 正文\n2. 附件\n\n> 先验证\n\n~~~sql\nSELECT id FROM sources;\n~~~\n\n"
        let count = paragraph.utf16.count
        return String(repeating: paragraph, count: size / count) + String(repeating: "a", count: size % count)
    }

    private static func makeImages() throws -> [Data] {
        guard let raster = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw VaultError.damaged("测试图像")
        }
        raster.setFillColor(NSColor.systemBlue.cgColor)
        raster.fill(CGRect(x: 0, y: 0, width: 1920, height: 1080))
        raster.setFillColor(NSColor.systemOrange.cgColor)
        raster.fill(CGRect(x: 310, y: 260, width: 1090, height: 390))
        guard let image = raster.makeImage() else { throw VaultError.damaged("测试像素") }
        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let png = bitmap.representation(using: .png, properties: [:]),
              let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else {
            throw VaultError.damaged("测试图编码")
        }
        return [png, jpeg]
    }

    private static func editor(_ part: VaultDocument, in root: NSView) throws -> NSTextView {
        func find(_ node: NSView) -> NSTextView? {
            if let view = node as? NSTextView, view.accessibilityIdentifier() == "vault-editor-" + part.title,
               view.textLayoutManager != nil { return view }
            return node.subviews.lazy.compactMap(find).first
        }
        guard let view = find(root), view.isEditable else { throw VaultError.damaged("未挂载真实 TextKit 2 编辑器") }
        return view
    }

    private static func cpuTicks() -> UInt64 {
        var time = timespec()
        clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &time)
        return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
    }

    private static func ticks() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    private static func elapsed(_ since: UInt64) -> Double { Double(ticks() - since) / 1_000_000 }

    private static func resident() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.stride / MemoryLayout<integer_t>.stride)
        let code = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return code == KERN_SUCCESS ? UInt64(info.resident_size) : 0
    }
}
