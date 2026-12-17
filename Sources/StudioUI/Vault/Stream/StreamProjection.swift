import Foundation
import MarkdownEngine
import StudioCore

enum StreamReferences {
    static func from(_ sources: [String]) -> [String] {
        var found = Set<String>()
        for source in sources where source.contains("](") {
            for link in StandardMarkdownInspection.links(in: source) {
                if Task.isCancelled { return [] }
                if let id = VaultMarkdownPath.referenceID(link.href) { found.insert(id) }
                if found.count >= 4096 { return found.sorted() }
            }
        }
        return found.sorted()
    }
}

struct StreamSearchResult: Sendable {
    let ids: Set<String>
    let limited: Bool
}

enum StreamSearch {
    static func headerMatches(_ entry: VaultStreamEntry, query: String) -> Bool {
        (entry.title?.localizedStandardContains(query) ?? false) || entry.demand.project.localizedStandardContains(query)
    }

    /// Search is an explicit, cancellable pass, never part of boot, sorting
    /// or typing a Prompt. Originals and historical bodies are not read.
    static func find(_ query: String, index: VaultStreamIndex, project: String?, vault: VaultStore,
                     full: Bool = false) throws -> StreamSearchResult {
        var ids = Set<String>()
        var tried = 0
        var limited = false
        for entry in index.inProject(project) {
            try Task.checkCancellation()
            if headerMatches(entry, query: query) { ids.insert(entry.id); continue }
            guard full || tried < 200 else { limited = true; continue }
            tried += 1
            let paths = (try? vault.streamMaterialPaths(of: entry.demand)) ?? []
            if paths.contains(where: { ($0 as NSString).lastPathComponent.localizedStandardContains(query) }) {
                ids.insert(entry.id); continue
            }
            for part in [VaultDocument.prompt, .requirement] {
                try Task.checkCancellation()
                let excerpt = full ? (try? vault.read(part, of: entry.demand).value) : (try? vault.streamExcerpt(part, of: entry.demand, maximum: 24_577))
                guard let excerpt else { continue }
                let bounded = full ? excerpt : String(decoding: excerpt.utf8.prefix(24_576), as: UTF8.self)
                if !full, excerpt.utf8.count > 24_576 { limited = true }
                if bounded.localizedStandardContains(query) ||
                    StreamReferences.from([bounded]).contains(where: { ($0 as NSString).lastPathComponent.localizedStandardContains(query) }) {
                    ids.insert(entry.id)
                    break
                }
            }
            if !ids.contains(entry.id) {
                var cursor: Int?
                repeat {
                    let page = try? vault.streamVersionPage(of: entry.demand, before: cursor, limit: full ? 20 : 5)
                    for version in page?.rows ?? [] {
                        try Task.checkCancellation()
                        let text = full ? (try? vault.readPromptVersion(version, of: entry.demand).value)
                            : (try? vault.streamVersionExcerpt(version, of: entry.demand, maximum: 24_577))
                        if !full, (text?.utf8.count ?? 0) > 24_576 { limited = true }
                        if version.materials?.contains(where: { $0.filename.localizedStandardContains(query) }) == true ||
                            text?.localizedStandardContains(query) == true {
                            ids.insert(entry.id)
                            break
                        }
                    }
                    cursor = page?.next
                    if !full, cursor != nil { limited = true }
                } while full && cursor != nil && !ids.contains(entry.id)
            }
        }
        return .init(ids: ids, limited: limited)
    }
}

enum StreamRow: Identifiable {
    case day(Date)
    case demand(VaultStreamEntry)

    var id: String {
        switch self {
        case .day(let day): "date:" + String(day.timeIntervalSince1970)
        case .demand(let entry): "demand:" + entry.id
        }
    }

    static func timeline(_ entries: [VaultStreamEntry], calendar: Calendar = .autoupdatingCurrent) -> [Self] {
        var rows: [Self] = [], previous: Date?
        for entry in entries {
            let day = calendar.startOfDay(for: entry.modified)
            if day != previous { rows.append(.day(day)); previous = day }
            rows.append(.demand(entry))
        }
        return rows
    }
}

struct StreamExcerpt: Sendable, Equatable {
    var requirement = ""
    var prompt = ""
    subscript(part: VaultDocument) -> String { part == .requirement ? requirement : prompt }
}

actor StreamExcerptReader {
    func read(in vault: VaultStore, demand: VaultDemand) -> StreamExcerpt? {
        guard !Task.isCancelled else { return nil }
        let body = (try? vault.streamExcerpt(.requirement, of: demand, maximum: 1800)) ?? ""
        let prompt = (try? vault.streamExcerpt(.prompt, of: demand, maximum: 1800)) ?? ""
        return .init(requirement: body, prompt: prompt)
    }
}

struct StreamDiff: Sendable {
    enum Change: Sendable { case original, removed, added }
    let lines: [(change: Change, text: String)]
    let complete: Bool

    /// Exact line diff for ordinary prompts. Bounds work and UI row count;
    /// the full original of either side is still separately copyable.
    static func make(from old: String, to current: String) -> Self {
        let left = old.prefix(48_000).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let right = current.prefix(48_000).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard old.utf16.count <= 48_000, current.utf16.count <= 48_000, left.count <= 750, right.count <= 750 else {
            return .init(lines: left.prefix(70).map { (.removed, $0) } + right.prefix(70).map { (.added, $0) }, complete: false)
        }
        let delta = right.difference(from: left)
        var removed = Set<Int>(), added = Set<Int>()
        for change in delta {
            switch change {
            case .remove(let at, _, _): removed.insert(at)
            case .insert(let at, _, _): added.insert(at)
            }
        }
        var a = 0, b = 0, output: [(Change, String)] = []
        while a < left.count || b < right.count {
            if a < left.count, removed.contains(a) || b == right.count {
                output.append((.removed, left[a])); a += 1
            } else if b < right.count, added.contains(b) || a == left.count {
                output.append((.added, right[b])); b += 1
            } else {
                output.append((.original, left[a])); a += 1; b += 1
            }
        }
        return .init(lines: output, complete: true)
    }
}
