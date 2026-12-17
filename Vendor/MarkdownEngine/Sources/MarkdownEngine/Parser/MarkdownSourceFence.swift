// Intent Studio: CommonMark backtick/tilde fence recognition in standard mode.
import Foundation

struct MarkdownSourceFence {
    let symbol: Character
    let size: Int
    let indent: Int
    let info: String

    init?(_ line: String) {
        let indent = line.prefix(4).prefix(while: { $0 == " " }).count
        let source = line.dropFirst(indent)
        guard indent <= 3, let symbol = source.first, symbol == "`" || symbol == "~" else { return nil }
        let run = source.prefix(while: { $0 == symbol })
        guard run.count >= 3 else { return nil }
        let tail = source.dropFirst(run.count)
        guard symbol != "`" || !tail.contains("`") else { return nil }
        self.symbol = symbol
        self.size = run.count
        self.indent = indent
        self.info = tail.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func closes(with line: String) -> Bool {
        guard let closing = MarkdownSourceFence(line) else { return false }
        return closing.symbol == symbol && closing.size >= size && closing.info.isEmpty
    }

    static func parts(in text: NSString, range: NSRange) -> (NSRange, NSRange, NSRange, String?)? {
        let start = range.location
        let end = NSMaxRange(range)
        guard start < end, end <= text.length else { return nil }
        let opening = text.lineRange(for: NSRange(location: start, length: 0))
        guard let fence = MarkdownSourceFence(text.substring(with: opening)) else { return nil }
        let printableEnd = NSMaxRange(opening)
        let last = text.lineRange(for: NSRange(location: end - 1, length: 0))
        let closed = last.location > start && fence.closes(with: text.substring(with: last))
        let stop = closed ? last.location : end
        let tail = closed ? last : NSRange(location: end, length: 0)
        return (opening, NSRange(location: min(printableEnd, stop), length: max(0, stop - printableEnd)), tail,
                fence.info.split(whereSeparator: \.isWhitespace).first.map(String.init))
    }
}
