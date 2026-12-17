// Generic rich-block objects for the standard Markdown host. All source ranges are UTF-16.
import AppKit

public struct MarkdownRegion: Hashable, Sendable {
    public enum Kind: String, Sendable { case code, table, heading, quote }
    public let kind: Kind
    public let range: NSRange
    public let header: NSRange
    public let content: NSRange
    public let title: String
    public let level: Int?

    static func regions(in source: NSString, blocks: [Block]) -> [MarkdownRegion] {
        var headings: [(block: Int, level: Int)] = []
        var endings: [Int: Int] = [:]
        var depths: [Int: Int] = [:]
        for (i, item) in blocks.enumerated() where item.kind == .heading {
            let first = source.lineRange(for: NSRange(location: item.range.location, length: 0))
            let title = source.substring(with: first).trimmingCharacters(in: .whitespacesAndNewlines)
            let count = title.prefix(while: { $0 == "#" }).count
            let level = count > 0 ? count :
                (source.substring(with: item.range).trimmingCharacters(in: .whitespacesAndNewlines).last == "=" ? 1 : 2)
            depths[i] = level
            while let last = headings.last, last.level >= level {
                endings[headings.removeLast().block] = item.range.location
            }
            headings.append((i, level))
        }
        return blocks.enumerated().compactMap { index, block -> MarkdownRegion? in
            let r = block.range
            guard r.length > 0, NSMaxRange(r) <= source.length else { return nil }
            let header = source.lineRange(for: NSRange(location: r.location, length: 0))
            switch block.kind {
            case .fencedCode:
                guard let (open, content, close, language) = MarkdownSourceFence.parts(in: source, range: r),
                      close.length > 0 else { return nil } // incomplete source is never hidden
                return .init(kind: .code, range: r, header: open, content: content, title: language ?? "", level: nil)
            case .table:
                return .init(kind: .table, range: r, header: header, content: r, title: "表格", level: nil)
            case .blockquote:
                return .init(kind: .quote, range: r, header: header,
                    content: NSRange(location: NSMaxRange(header), length: max(0, NSMaxRange(r) - NSMaxRange(header))),
                    title: source.substring(with: header).trimmingCharacters(in: .whitespacesAndNewlines), level: nil)
            case .heading:
                let end = endings[index] ?? source.length
                let content = NSRange(location: NSMaxRange(r), length: max(0, end - NSMaxRange(r)))
                return .init(kind: .heading, range: r, header: r, content: content,
                    title: source.substring(with: header).trimmingCharacters(in: .whitespacesAndNewlines), level: depths[index])
            default: return nil
            }
        }
    }

    public func settingLanguage(_ language: String, in text: String) -> MarkdownTextMutation? {
        let ns = text as NSString
        guard kind == .code, NSMaxRange(header) <= ns.length,
              language.allSatisfy({ $0.isLetter || $0.isNumber || "+_-#".contains($0) }),
              let fence = MarkdownSourceFence(ns.substring(with: header)) else { return nil }
        let head = ns.substring(with: header)
        let prefix = String(head.prefix(fence.indent + fence.size))
        let info = fence.info.split(maxSplits: 1, whereSeparator: \.isWhitespace).dropFirst().first
        let tail = head.hasSuffix("\r\n") ? "\r\n" : head.hasSuffix("\n") ? "\n" : ""
        return MarkdownTextMutation(range: header,
            replacement: prefix + language + (info.map { " " + String($0) } ?? "") + tail)
    }
}

public struct MarkdownRegionPresentation: Equatable, Sendable {
    public var collapsed = false
    public var lineNumbers = false
    public var wraps = true
    public init(collapsed: Bool = false, lineNumbers: Bool = false, wraps: Bool = true) {
        self.collapsed = collapsed; self.lineNumbers = lineNumbers; self.wraps = wraps
    }
}

extension NSAttributedString.Key {
    static let standardRegion = NSAttributedString.Key("MarkdownEngine.StandardRegion")
    static let standardFold = NSAttributedString.Key("MarkdownEngine.StandardFold")
}

extension MarkdownStyler {
    static func styleStandardRegions(source: NSString, blocks: [Block], context: StylingContext) -> [StyledRange] {
        guard context.configuration.interactiveObjects else { return [] }
        let regions = MarkdownRegion.regions(in: source, blocks: blocks)
        var result: [StyledRange] = []
        var concealed: [NSRange] = []
        let theme = context.configuration.theme
        let visible = context.scopeBounds
        for region in regions {
            let head = region.header
            let view = context.services.images.presentation(for: region)
            if view?.collapsed == true {
                var folded = region.content
                if region.kind == .code {
                    folded = NSRange(location: NSMaxRange(head), length: NSMaxRange(region.range) - NSMaxRange(head))
                }
                if folded.length > 0, context.scopedRangesContain(folded) { concealed.append(folded) }
            }
            guard context.scopedRangesContain(region.range), !concealed.contains(where: { NSLocationInRange(head.location, $0) }) else { continue }
            result.append((region.range, [.standardRegion: region]))
            if region.kind == .table, region.header.length > 0 {
                result.append((region.header, [.standardRegion: region]))
            }
            if view?.collapsed == true, head.length > 0 {
                result.append((head, [.foregroundColor: theme.mutedText, .standardFold: 1]))
            }
            if region.kind == .code, let view, (view.lineNumbers || !view.wraps), !view.collapsed,
               !context.activeTokenIndices.contains(where: { context.tokens.indices.contains($0) &&
                   context.tokens[$0].kind == .codeBlock && context.tokens[$0].range == region.range }) {
                renderConfiguredCode(region, style: view, in: context, attrs: &result)
            }
        }
        // A collapsed section is a presentation-only override. Replace every
        // previous attribute on the covered source, including embedded drawing attrs.
        if !concealed.isEmpty {
            let tiny = NSFont.systemFont(ofSize: 0.1)
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = 0.2; paragraph.maximumLineHeight = 0.2
            paragraph.lineSpacing = 0; paragraph.paragraphSpacing = 0; paragraph.paragraphSpacingBefore = 0
            for raw in concealed {
                let folded: NSRange
                if let visible {
                    let bounds = NSRange(location: visible.lo, length: visible.hi - visible.lo)
                    folded = NSIntersectionRange(raw, bounds)
                } else { folded = raw }
                guard folded.length > 0 else { continue }
                result.append((folded, [.standardFold: 2, .font: tiny, .foregroundColor: NSColor.clear,
                                         .paragraphStyle: paragraph, .kern: -0.1]))
            }
        }
        return result
    }

    private static func renderConfiguredCode(_ block: MarkdownRegion, style: MarkdownRegionPresentation,
                                             in ctx: StylingContext, attrs: inout [StyledRange]) {
        let source = ctx.nsText.substring(with: block.content)
        let lines = source.split(separator: "\n", maxSplits: 250, omittingEmptySubsequences: false)
        guard source.utf16.count <= 24_000, lines.count <= 250 else { return }
        let font = ctx.services.syntaxHighlighter.codeFont(size: 13)
        let color = ctx.configuration.theme
        let formatted = NSMutableAttributedString()
        let highlight = ctx.services.syntaxHighlighter.highlight(code: source, language: block.title)
        let ns = source as NSString
        var offset = 0, line = 1, maxLine: CGFloat = 0
        while offset < ns.length {
            let range = ns.lineRange(for: NSRange(location: offset, length: 0))
            let text = ns.substring(with: range)
            let digits = style.lineNumbers ? String(format: "%3d  ", line) : ""
            if style.lineNumbers {
                formatted.append(NSAttributedString(string: digits, attributes: [.font: font, .foregroundColor: color.mutedText]))
            }
            formatted.append(highlight?.attributedSubstring(from: range) ??
                NSAttributedString(string: text, attributes: [.foregroundColor: color.bodyText]))
            maxLine = max(maxLine, ((digits + text.trimmingCharacters(in: .newlines)) as NSString).size(withAttributes: [.font: font]).width)
            offset = NSMaxRange(range); line += 1
        }
        guard formatted.length > 0 else { return }
        formatted.addAttribute(.font, value: font, range: NSRange(location: 0, length: formatted.length))
        let viewport = max(90, (ctx.layoutBridge?.firstTextContainer?.containerSize.width ?? 430) - 10)
        let w = style.wraps ? viewport : max(viewport, min(4096, maxLine + 22))
        let measure = formatted.boundingRect(with: NSSize(width: w - 16, height: 6000), options: [.usesLineFragmentOrigin, .usesFontLeading])
        let height = ceil(measure.height) + 18
        guard height <= 4800, w * height <= 4_000_000 else { return }
        let image = NSImage(size: NSSize(width: w, height: height), flipped: false) { rect in
            ctx.codeBackgroundColor.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
            formatted.draw(with: rect.insetBy(dx: 8, dy: 6), options: [.usesLineFragmentOrigin, .usesFontLeading])
            return true
        }
        let token = ctx.codeTokens.first { $0.kind == .codeBlock && $0.range == block.range }
        guard let token else { return }
        let mode: RenderedStandaloneBlockMode = w > viewport + 1
            ? .collapsedSourceScrollable(markerTexts: [], displayWidth: viewport, sourceID: block.range.location ^ 0x643a77d)
            : .collapsedSource(markerTexts: [])
        _ = appendRenderedStandaloneBlock(for: token, rawContent: ctx.nsText.substring(with: block.range),
            image: image, imageBounds: CGRect(origin: .zero, size: image.size), paragraphSpacingBefore: 4,
            paragraphSpacing: 4, alignment: .left, mode: mode, restyleOnWidthChange: true, ctx: ctx, attrs: &attrs)
    }
}

/// Editable table payload from the same GFM row parser used by the renderer.
public struct MarkdownTableEdit: Sendable {
    public enum Alignment: String, Sendable { case left, center, right }
    public var rows: [[String]]
    public var alignments: [Alignment]
    public let trailingNewline: String

    public init?(_ raw: String) {
        guard let p = MarkdownStyler.parseTableSource(raw), p.header.count <= 128, p.rows.count <= 2000 else { return nil }
        guard raw.split(whereSeparator: \.isNewline).dropFirst(2).allSatisfy({
            MarkdownStyler.parseTableRow(String($0)).count <= p.header.count
        }) else { return nil } // do not silently truncate malformed source rows
        rows = [p.header] + p.rows
        alignments = p.alignments.map { $0 == .left ? .left : $0 == .right ? .right : .center }
        trailingNewline = raw.hasSuffix("\r\n") ? "\r\n" : raw.hasSuffix("\n") ? "\n" : ""
    }
    public var markdown: String {
        func line(_ cells: [String]) -> String { "| " + cells.joined(separator: " | ") + " |" }
        let contents = rows.map { line($0.map { $0.replacingOccurrences(of: "|", with: "\\|") }) }
        let rule = line(alignments.map { $0 == .left ? "---" : $0 == .center ? ":---:" : "---:" })
        return ([contents.first ?? "| |", rule] + contents.dropFirst()).joined(separator: trailingNewline == "\r\n" ? "\r\n" : "\n") + trailingNewline
    }
}

extension MarkdownEditorAccess {
    nonisolated public static func tableCellPositions(in source: String, table: MarkdownRegion) -> [(offset: Int, row: Int, column: Int)] {
        guard table.kind == .table else { return [] }
        let ns = source as NSString
        guard NSMaxRange(table.range) <= ns.length else { return [] }
        var cells: [(Int, Int, Int)] = []
        var offset = table.range.location, row = 0
        while offset < NSMaxRange(table.range) {
            let line = ns.lineRange(for: NSRange(location: offset, length: 0))
            defer { row += 1; offset = NSMaxRange(line) }
            if row == 1 { continue } // alignment literal is not a data row
            var column = 0, point = line.location
            var escaped = false
            func flush(until end: Int) {
                guard point < end else { return }
                var lo = point
                while lo < end && (ns.character(at: lo) == 32 || ns.character(at: lo) == 9) { lo += 1 }
                cells.append((lo, row == 0 ? 0 : row - 1, column)); column += 1
            }
            while point < NSMaxRange(line) && ns.character(at: point) == 32 { point += 1 }
            if point < NSMaxRange(line), ns.character(at: point) == 124 { point += 1 }
            for i in point..<NSMaxRange(line) {
                let ch = ns.character(at: i)
                if escaped { escaped = false; continue }
                if ch == 92 { escaped = true; continue }
                if ch == 124 { flush(until: i); point = i + 1 }
                if ch == 13 || ch == 10 { flush(until: i); point = NSMaxRange(line); break }
            }
            if point < NSMaxRange(line), ns.character(at: NSMaxRange(line)-1) != 124 { flush(until: NSMaxRange(line)) }
        }
        return cells
    }
}
