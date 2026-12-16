import Foundation

/// Deterministic local comparison. No inference or model calls.
public struct Comparison: Equatable, Sendable {
    public struct Change: Equatable, Sendable {
        public let before: String
        public let after: String
    }
    public let materials: [Change]
    public let sections: [(title: String, lines: [String])]

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.materials == rhs.materials && lhs.sections.elementsEqual(rhs.sections, by: ==)
    }

    public init(_ before: Revision, _ after: Revision, catalog: [UUID: MaterialVersion]) {
        let old = before.content.materialVersionIDs.compactMap { catalog[$0] }
        let new = after.content.materialVersionIDs.compactMap { catalog[$0] }
        let sequence = old.map(\.materialID) + new.map(\.materialID).filter { id in !old.contains { $0.materialID == id } }
        materials = sequence.compactMap { id in
            let a = old.first { $0.materialID == id }
            let b = new.first { $0.materialID == id }
            return a?.id == b?.id ? nil : Change(before: a?.displayName ?? "未引用", after: b?.displayName ?? "未引用")
        }
        func notes(_ revision: Revision) -> String {
            revision.content.notes.map { "[\($0.selected ? "引用" : "保留")] \($0.title)\n\($0.body)" }.joined(separator: "\n")
        }
        func decisions(_ revision: Revision) -> String {
            revision.content.decisions.map { "[\($0.status.label)] \($0.text)\n\($0.reason)" }.joined(separator: "\n")
        }
        sections = [
            ("标题", before.title, after.title),
            ("需求草稿", before.content.draft, after.content.draft),
            ("Prompt", before.content.prompt, after.content.prompt),
            ("讨论摘录", notes(before), notes(after)),
            ("决策", decisions(before), decisions(after))
        ].compactMap { title, a, b in
            guard a != b else { return nil }
            return (title, Self.lines(a, b))
        }
    }

    private static func lines(_ before: String, _ after: String) -> [String] {
        let old = before.components(separatedBy: "\n")
        let new = after.components(separatedBy: "\n")
        // Bound the worst case of the edit script on long, unrelated drafts.
        if old.count + new.count > 2_000 || before.utf8.count + after.utf8.count > 500_000 {
            return ["− " + before, "+ " + after]
        }
        var removes = Set<Int>(), inserts = Set<Int>()
        for change in new.difference(from: old) {
            switch change {
            case .remove(let offset, _, _): removes.insert(offset)
            case .insert(let offset, _, _): inserts.insert(offset)
            }
        }
        var a = 0, b = 0, result = [String]()
        while a < old.count || b < new.count {
            if removes.contains(a) { result.append("− " + old[a]); a += 1 }
            else if inserts.contains(b) { result.append("+ " + new[b]); b += 1 }
            else if a < old.count && b < new.count { result.append("  " + old[a]); a += 1; b += 1 }
            else { break }
        }
        return result
    }
}
