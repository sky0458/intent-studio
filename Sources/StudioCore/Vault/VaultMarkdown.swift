import Foundation

public struct MarkdownReference: Hashable, Sendable {
    public let href: String
    public let label: String
    public let image: Bool
    public var assetKey: String { image ? "image:" + href : "link:" + href }
    public init(href: String, label: String, image: Bool) {
        self.href = href; self.label = label; self.image = image
    }
}

public struct MarkdownSpan: Sendable {
    public let text: AttributedString
    public let reference: MarkdownReference?
    public let column: Int?
}

public struct MarkdownBlock: Identifiable, Sendable {
    public enum Kind: Equatable, Sendable {
        case paragraph, heading(Int), quote, code(String?), item(ordinal: Int?, depth: Int), table(header: Bool), divider
    }

    public let id: Int
    public let kind: Kind
    public var spans: [MarkdownSpan]
}

public struct VaultMarkdown: Sendable {
    public let blocks: [MarkdownBlock]
    public let references: [MarkdownReference]
    public let truncated: Bool

    public init(_ markdown: String) {
        // Reading preview is a convenience, not a second document format or an unbounded parser.
        let limit = 2 * 1024 * 1024
        truncated = markdown.utf8.count > limit
        let source = truncated ? String(decoding: markdown.utf8.prefix(limit), as: UTF8.self) : markdown
        let parsed = (try? AttributedString(markdown: source, options: .init(
            allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible
        ))) ?? AttributedString(source)
        var blocks: [MarkdownBlock] = []
        var references: [MarkdownReference] = []
        var keys = Set<String>()
        var previousIdentity: Int?
        for run in parsed.runs {
            let components = run.presentationIntent?.components ?? []
            var kind: MarkdownBlock.Kind = .paragraph
            var identity = components.first?.identity
            var column: Int?
            var ordinal: Int?
            var depth = 0
            var isOrdered = false
            for component in components {
                switch component.kind {
                case .header(let level): kind = .heading(level)
                case .thematicBreak: kind = .divider
                case .codeBlock(let language): kind = .code(language)
                case .blockQuote: if kind == .paragraph { kind = .quote }
                case .orderedList: isOrdered = true; depth += 1
                case .unorderedList: depth += 1
                case .listItem(let number): if ordinal == nil { ordinal = number }
                case .tableCell(let index): column = index
                case .tableHeaderRow: kind = .table(header: true); identity = component.identity
                case .tableRow: kind = .table(header: false); identity = component.identity
                default: break
                }
            }
            if let ordinal, kind == .paragraph || kind == .quote {
                kind = .item(ordinal: isOrdered ? ordinal : nil, depth: max(1, depth))
            }
            var text = AttributedString(parsed[run.range])
            // Never leave the parser-supplied URL or presentation attributes in a host Text view.
            // In particular, untrusted HTML stays literal and links have no default system opener.
            let image = run.imageURL
            let link = image ?? run.link
            let reference = link.map { MarkdownReference(href: $0.relativeString,
                                                          label: String(text.characters), image: image != nil) }
            text.link = nil
            text.imageURL = nil
            text.presentationIntent = nil
            if let reference, keys.insert(reference.assetKey).inserted { references.append(reference) }
            let span = MarkdownSpan(text: text, reference: reference, column: column)
            if blocks.last?.kind == kind, previousIdentity == identity {
                blocks[blocks.count - 1].spans.append(span)
            } else {
                blocks.append(MarkdownBlock(id: blocks.count, kind: kind, spans: [span]))
            }
            previousIdentity = identity
        }
        self.blocks = blocks
        self.references = references
    }
}
