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
    }

    private struct Report: Encodable {
        let method = "Native NSTextView / TextKit 2, non-visible NSHostingView, direct insertText and layout; not physical key-to-photon"
        let sha = ProcessInfo.processInfo.environment["INTENT_STUDIO_BUILD_SHA"] ?? "unknown"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let ram = ProcessInfo.processInfo.physicalMemory
        let cores = ProcessInfo.processInfo.processorCount
        let seconds: Double
        var open100kMS: Double?
        var inputMS: [Double] = []
        var caretMS: [Double] = []
        var splitMS: [Double] = []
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

        var report = Report(seconds: seconds)
        let start = ticks()
        try show(cold)
        let first = try editor(.requirement, in: host)
        first.insertText("测", replacementRange: NSRange(location: 0, length: 0))
        host.layoutSubtreeIfNeeded()
        report.open100kMS = elapsed(start)
        guard model.buffer(.requirement).text.utf16.count == 100_001 else { throw VaultError.damaged("冷打开后输入未反映在工作稿") }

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
        for index in 0..<50 {
            let splitStart = ticks()
            model.direction(index % 2 == 0 ? .sideBySide : .stacked)
            host.rootView = VaultWindow(session: model)
            host.layoutSubtreeIfNeeded()
            report.splitMS.append(elapsed(splitStart))
            try await Task.sleep(for: .milliseconds(16))
        }

        try show(gallery)
        let scroll = try editor(.requirement, in: host)
        let positions = StandardMarkdownInspection(scroll.string).links.filter(\.image)
        window.makeFirstResponder(try editor(.prompt, in: host))
        for pass in 1...2 {
            for link in positions {
                let imageStart = ticks()
                scroll.scrollRangeToVisible(NSRange(location: link.range.location, length: 0))
                var dimensions: [Int] = []
                for _ in 0..<84 {
                    host.layoutSubtreeIfNeeded()
                    if let image = MarkdownEditorAccess.visibleImage(in: scroll, at: link.range.location) {
                        var frame = NSRect(origin: .zero, size: image.size)
                        if let pixels = image.cgImage(forProposedRect: &frame, context: nil, hints: nil) {
                            dimensions = [pixels.width, pixels.height]; break
                        }
                    }
                    try await Task.sleep(for: .milliseconds(17))
                }
                report.imageMS.append(Sample(file: link.label, pass: pass, milliseconds: elapsed(imageStart), pixels: dimensions))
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
