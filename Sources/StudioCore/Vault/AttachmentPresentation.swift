import CryptoKit
import Foundation

public enum AttachmentDisplayMode: String, Codable, CaseIterable, Sendable {
    case large, medium, small, title, custom, card, preview

    public var fraction: Double? {
        switch self {
        case .large: 1
        case .medium: 0.65
        case .small: 0.30
        default: nil
        }
    }
}

/// A user's choice, not part of an attachment URL or a Prompt history snapshot.
public struct AttachmentPresentation: Codable, Equatable, Sendable {
    public let mode: AttachmentDisplayMode
    public let width: Double?
    public let collapsed: Bool
    public let lineNumbers: Bool
    public let wraps: Bool

    public init(_ mode: AttachmentDisplayMode = .medium, width: Double? = nil,
                collapsed: Bool = false, lineNumbers: Bool = false, wraps: Bool = true) {
        self.mode = mode
        self.width = width.flatMap { $0.isFinite ? min(4096, max(40, $0)) : nil }
        self.collapsed = collapsed
        self.lineNumbers = lineNumbers
        self.wraps = wraps
    }
}

public struct PresentationReference: Equatable, Sendable {
    public let range: NSRange
    public let target: String
    public let label: String
    public let kind: String
    public init(range: NSRange, target: String, label: String, kind: String) {
        self.range = range; self.target = target; self.label = label; self.kind = kind
    }
}

public struct PresentationCatalog: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let id: UUID
        public let range: NSRange
        public let target: String
        public let label: String
        public let kind: String
        public let left: String
        public let right: String
        public let presentation: AttachmentPresentation
    }

    public let sourceSHA256: String
    public let entries: [Entry]
    public init(sourceSHA256: String = "", entries: [Entry] = []) {
        self.sourceSHA256 = sourceSHA256; self.entries = entries
    }
}

/// Sparse mapping: a reference is identified by its UUID and independent context,
/// only positioned at an offset while associated with a known document revision.
/// Ambiguous matches (including repeated identical clauses) deliberately drop the style.
public struct PresentationReferenceLedger: Sendable {
    private var source: String?
    private var sourceHash = ""
    private var records: [Int: PresentationCatalog.Entry] = [:]
    public init() {}

    public mutating func reconcile(_ text: String, references: [PresentationReference],
                                   saved: PresentationCatalog? = nil) {
        let ns = text as NSString
        let anchors = references.filter {
            $0.range.location >= 0 && $0.range.location <= ns.length && $0.range.length > 0
            && $0.range.length <= ns.length - $0.range.location
        }
        if saved == nil, source?.utf8.elementsEqual(text.utf8) == true { return }
        let previous = saved?.entries ?? Array(records.values)
        sourceHash = Self.hash(text)
        if previous.isEmpty {
            source = text
            records.removeAll(keepingCapacity: true)
            return
        }
        let exact = saved.map { $0.sourceSHA256 == sourceHash } ?? false
        let change = saved == nil ? source.map { Self.window(from: $0, to: text) } : nil
        let located = anchors.map { (ref: $0, context: Self.context(ns, around: $0.range)) }
        var proposals: [Int: [PresentationCatalog.Entry]] = [:]
        for item in previous {
            let matching = located.filter { $0.ref.kind == item.kind }
            func translated(_ row: (ref: PresentationReference, context: (String, String))) -> Bool {
                if exact { return row.ref.range == item.range && row.ref.target == item.target && row.ref.label == item.label }
                guard let change else { return false }
                let r = row.ref.range, old = item.range
                if NSMaxRange(old) <= change.start { return r == old && row.ref.target == item.target && row.ref.label == item.label }
                if old.location >= change.oldEnd {
                    return r.location == old.location + change.newEnd - change.oldEnd &&
                        r.length == old.length && row.ref.target == item.target && row.ref.label == item.label
                }
                // A one-reference title/target edit, never the insertion of new disjoint references.
                return change.start > old.location && change.oldEnd < NSMaxRange(old) &&
                    r.location == old.location && NSMaxRange(r) == NSMaxRange(old) + change.newEnd - change.oldEnd
            }
            var matches = matching.filter(translated)
            if matches.isEmpty {
                matches = matching.filter {
                    $0.ref.target == item.target && $0.ref.label == item.label &&
                        $0.context.0 == item.left && $0.context.1 == item.right
                }
            }
            if matches.isEmpty {
                let same = matching.filter { $0.ref.target == item.target && $0.ref.label == item.label }
                let originalCount = previous.filter { $0.kind == item.kind && $0.target == item.target && $0.label == item.label }.count
                if same.count == 1, originalCount == 1, let row = same.first,
                   row.context.0 == item.left || row.context.1 == item.right { matches = same }
            }
            guard matches.count == 1, let match = matches.first else { continue }
            proposals[match.ref.range.location, default: []].append(Self.entry(item.id, match.ref, match.context, item.presentation))
        }
        records = proposals.compactMapValues { $0.count == 1 ? $0.first : nil }
        source = text
    }

    public func presentation(for ref: PresentationReference) -> AttachmentPresentation? {
        guard let old = records[ref.range.location], old.target == ref.target, old.kind == ref.kind else { return nil }
        return old.presentation
    }

    public mutating func set(_ value: AttachmentPresentation?, for ref: PresentationReference) {
        guard let source else { return }
        let ns = source as NSString
        guard ref.range.location >= 0, ref.range.location <= ns.length, ref.range.length > 0,
              ref.range.length <= ns.length - ref.range.location else { return }
        if let value {
            records[ref.range.location] = Self.entry(records[ref.range.location]?.id ?? UUID(),
                                                    ref, Self.context(ns, around: ref.range), value)
        } else {
            records.removeValue(forKey: ref.range.location)
        }
    }

    /// Internal drag is a known identity transfer, not a heuristic path match.
    public mutating func transfer(_ entry: PresentationCatalog.Entry, to target: PresentationReference) {
        guard entry.kind == target.kind, entry.target == target.target, let source else { return }
        records = records.filter { $0.value.id != entry.id }
        records[target.range.location] = Self.entry(entry.id, target, Self.context(source as NSString, around: target.range),
                                                     entry.presentation)
    }

    public mutating func discard(_ ids: Set<UUID>) {
        records = records.filter { !ids.contains($0.value.id) }
    }

    public var hasOverrides: Bool { !records.isEmpty }
    public var hasBlockPresentation: Bool { records.values.contains { $0.kind.hasPrefix("block:") } }
    public func isCurrent(_ text: String) -> Bool { source?.utf8.elementsEqual(text.utf8) == true }
    public static func revision(_ text: String) -> String { hash(text) }

    public var catalog: PresentationCatalog {
        PresentationCatalog(sourceSHA256: sourceHash, entries: records.values.sorted { $0.range.location < $1.range.location })
    }

    private static func hash(_ source: String) -> String {
        SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func entry(_ id: UUID, _ ref: PresentationReference, _ context: (String, String),
                              _ style: AttachmentPresentation) -> PresentationCatalog.Entry {
        .init(id: id, range: ref.range, target: ref.target, label: ref.label, kind: ref.kind,
              left: context.0, right: context.1, presentation: style)
    }

    private static func context(_ source: NSString, around range: NSRange) -> (String, String) {
        let lo = max(0, range.location - 32), end = NSMaxRange(range)
        func slice(_ range: NSRange) -> String {
            guard range.length > 0 else { return "" }
            return source.substring(with: source.rangeOfComposedCharacterSequences(for: range))
        }
        return (slice(NSRange(location: lo, length: range.location - lo)),
                slice(NSRange(location: end, length: min(32, source.length - end))))
    }

    private static func window(from earlier: String, to later: String) -> (start: Int, oldEnd: Int, newEnd: Int) {
        let a = Array(earlier.utf16), b = Array(later.utf16)
        var start = 0, ae = a.count, be = b.count
        while start < min(ae, be), a[start] == b[start] { start += 1 }
        while ae > start, be > start, a[ae - 1] == b[be - 1] { ae -= 1; be -= 1 }
        return (start, ae, be)
    }
}

extension VaultStore {
    private struct PresentationSidecar: Codable {
        var schemaVersion = 1
        var documents: [String: PresentationCatalog] = [:]
    }

    private static let presentationFile = ".intent-presentation.json"
    private static let presentationLimit = 512 * 1024
    private static func presentationKey(_ part: VaultDocument, _ history: PromptVersion?) -> String {
        history.map { "prompt/\($0.number)/\($0.sha256)" } ?? part.rawValue
    }

    private static func readPresentation(in demand: VaultDirectory) throws -> PresentationSidecar {
        guard let kind = try demand.node(presentationFile) else { return .init() }
        guard kind == .file else { throw VaultError.unsupported(presentationFile) }
        let file = try demand.reader(presentationFile)
        defer { try? file.close() }
        let bytes = try file.read(upToCount: presentationLimit + 1) ?? Data()
        guard bytes.count <= presentationLimit, let sidecar = try? JSONDecoder().decode(PresentationSidecar.self, from: bytes),
              sidecar.schemaVersion == 1 else { return .init() }
        return sidecar
    }

    public func presentation(in demand: VaultDemand, document: VaultDocument, history: PromptVersion? = nil) throws -> PresentationCatalog {
        try atRoot { root in
            try Self.readPresentation(in: Self.demandFolder(demand, in: root)).documents[Self.presentationKey(document, history)] ?? .init()
        }
    }

    public func savePresentation(_ value: PresentationCatalog, in demand: VaultDemand,
                                 document: VaultDocument, history: PromptVersion? = nil) throws {
        guard value.entries.count <= 1024 else { throw VaultError.tooLarge }
        try atRoot(writing: true) { root in
            try Task.checkCancellation()
            let folder = try Self.demandFolder(demand, in: root)
            var sidecar = try Self.readPresentation(in: folder)
            sidecar.documents[Self.presentationKey(document, history)] = value.entries.isEmpty ? nil : value
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let bytes = try encoder.encode(sidecar)
            guard bytes.count <= Self.presentationLimit else { throw VaultError.tooLarge }
            try Task.checkCancellation()
            // The metadata itself is optional. Replacing it cannot affect any working file.
            try folder.write(bytes, to: Self.presentationFile, replace: true)
        }
    }
}
