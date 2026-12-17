import AppKit
import MarkdownEngine
import StudioCore

extension VaultAttachment {
    var materialReference: MarkdownReference {
        .init(href: markdownHref, label: filename, image: group == .images)
    }

    var materialPreviewLink: MarkdownLinkEvent {
        .init(href: markdownHref, label: filename, range: .init(location: 0, length: 0), image: group == .images)
    }
}

struct MaterialReveal: Equatable {
    let id = UUID()
    let assetID: String
}

struct MaterialPreviewState: Identifiable {
    let id = UUID()
    let request: AttachmentPreviewRequest
    let selection: UUID
}

@MainActor
final class MaterialEditorTarget {
    weak var view: NSTextView?
    let selection: UUID
    init(_ view: NSTextView, selection: UUID) { self.view = view; self.selection = selection }
}

enum MaterialCopy { case contents, files, markdown }

/// Prepares one source mutation after approval of a local asset identity.
/// Markdown proximity and physical deduplication are separate decisions.
enum MaterialLinkEdit {
    static let limit = 128

    struct Insertion: Sendable {
        let mutation: MarkdownTextMutation
        let count: Int
    }

    static func prefersBlock(_ assets: [VaultAttachment]) -> Bool {
        assets.count > 1 || assets.contains(where: { $0.group == .images })
    }

    static func plan(_ assets: [VaultAttachment], into source: String, at landing: MarkdownReferenceLanding) throws -> Insertion? {
        let range = NSRange(location: landing.index, length: 0)
        guard !assets.isEmpty, assets.count <= limit, let insertion = Range(range, in: source) else {
            throw VaultError.invalid("插入位置已失效或一次所选材料过多。")
        }
        let nearby = attachmentIDs(near: landing.index, in: source)
        var seen = nearby
        let lines = assets.compactMap { seen.insert($0.id).inserted ? $0.markdown : nil }
        guard !lines.isEmpty else { return nil }

        let last = source[..<insertion.lowerBound].last
        let first = source[insertion.upperBound...].first
        let replacement: String
        if landing.block || prefersBlock(assets) {
            // A block reference shares neither a source line nor a paragraph
            // with the manufactured delimiter. Keep neighbor bytes unchanged.
            let left = source[..<insertion.lowerBound].suffix(2).filter(\.isNewline).count
            let right = source[insertion.upperBound...].prefix(2).filter(\.isNewline).count
            let nearbyLineBreak = [last, first].compactMap { $0 }.first(where: \.isNewline) ?? source.first(where: \.isNewline)
            let eol = nearbyLineBreak == "\r\n" ? "\r\n" : (nearbyLineBreak == "\r" ? "\r" : "\n")
            let before = last == nil ? "" : String(repeating: eol, count: last?.isNewline == true ? 2 - left : 2)
            let after = first == nil ? eol : String(repeating: eol, count: first?.isNewline == true ? 2 - right : 2)
            replacement = before + lines.joined(separator: eol) + after
        } else {
            let before = last?.isWhitespace == false ? " " : ""
            let after = first?.isWhitespace == false ? " " : ""
            replacement = before + lines.joined(separator: " ") + after
        }
        return Insertion(mutation: .init(range: range, replacement: replacement), count: lines.count)
    }

    /// Only references immediately adjoining this landing participate. Renaming
    /// an alt/label or using different percent-encoding doesn't change identity.
    private static func attachmentIDs(near index: Int, in source: String) -> Set<String> {
        let ns = source as NSString
        let links = StandardMarkdownInspection(source).links.sorted { $0.range.location < $1.range.location }
        func adjoining(_ start: Int, _ end: Int) -> Bool {
            guard start >= 0, end >= start, end <= ns.length, end - start <= 128 else { return false }
            let gap = ns.substring(with: .init(location: start, length: end - start))
            return gap.allSatisfy(\.isWhitespace) && gap.filter(\.isNewline).count <= 2
        }
        var result = Set<String>()
        var left = index
        for link in links.reversed() where NSMaxRange(link.range) <= index {
            guard adjoining(NSMaxRange(link.range), left),
                  let key = VaultMarkdownPath.referenceID(link.href) else { break }
            result.insert(key); left = link.range.location
        }
        var right = index
        for link in links where link.range.location >= index {
            guard adjoining(right, link.range.location),
                  let key = VaultMarkdownPath.referenceID(link.href) else { break }
            result.insert(key); right = NSMaxRange(link.range)
        }
        return result
    }
}
