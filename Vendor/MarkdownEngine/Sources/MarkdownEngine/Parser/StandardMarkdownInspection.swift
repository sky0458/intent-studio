// Intent Studio: read-only inspection through the same parser as the native view.
import Foundation

public struct StandardMarkdownInspection: Sendable {
    public enum BlockKind: Equatable, Sendable {
        case paragraph, heading(Int), quote, list, code(String?), table, divider
    }
    public let blocks: [BlockKind]
    public let links: [MarkdownLinkEvent]
    public let regions: [MarkdownRegion]

    public init(_ source: String) {
        let text = source as NSString
        let document = BlockParser.parse(source, registry: .standard)
        regions = MarkdownRegion.regions(in: text, blocks: document)
        blocks = document.compactMap { block in
            switch block.kind {
            case .blank: nil
            case .heading:
                .heading(text.substring(with: block.range).drop(while: \.isWhitespace).prefix(while: { $0 == "#" }).count)
            case .blockquote: .quote
            case .list: .list
            case .table: .table
            case .thematicBreak: .divider
            case .fencedCode:
                .code(Self.fenceLanguage(in: text.substring(with: block.range)))
            case .paragraph, .blockLatex, .ext: .paragraph
            }
        }
        links = Self.links(in: source)
    }

    public static func links(in source: String) -> [MarkdownLinkEvent] {
        let text = source as NSString
        return MarkdownTokenizer.parseTokensViaAST(in: source, registry: .standard).compactMap { link($0, source: text) }
    }

    private static func fenceLanguage(in block: String) -> String? {
        guard let first = block.split(whereSeparator: \.isNewline).first else { return nil }
        return first.drop(while: \.isWhitespace).drop(while: { $0 == "~" || $0 == "`" })
            .split(whereSeparator: \.isWhitespace).first.map(String.init)
    }

    static func link(_ token: MarkdownToken, source: NSString) -> MarkdownLinkEvent? {
        guard token.kind == .link || token.kind == .imageLink, token.markerRanges.count >= 4,
              NSMaxRange(token.range) <= source.length else { return nil }
        let start = NSMaxRange(token.markerRanges[2])
        let end = token.markerRanges[3].location
        guard end > start else { return nil }
        return MarkdownLinkEvent(href: source.substring(with: NSRange(location: start, length: end-start)),
                                 label: source.substring(with: token.contentRange),
                                 range: token.range, image: token.kind == .imageLink)
    }
}
