import Foundation

public enum StudioError: LocalizedError, Equatable {
    case invalid(String)
    case stale
    case missing
    case damaged(String)
    case database(String)

    public var errorDescription: String? {
        switch self {
        case .invalid(let message): message
        case .stale: "其他窗口已修改此草稿。未覆盖任何内容，请复制当前编辑后重新打开。"
        case .missing: "内容已不可用，请重新打开工作台。"
        case .damaged(let name): "缺少原件或校验失败：\(name)。请从备份恢复。"
        case .database(let reason): "无法读写本地数据库：\(reason)"
        }
    }
}

public struct Project: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var name: String
}

public struct Intent: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public let projectID: UUID
    public var title: String
    public var baselineID: UUID?
}

/// A reference pins one version, never the latest pointer of a material.
public struct MaterialVersion: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case text, image, pdf, file }
    public let id: UUID
    public let materialID: UUID
    public let number: Int
    public let title: String
    public let filename: String
    public let source: String
    public let kind: Kind
    public let sha256: String
    public let byteCount: Int64
    public let created: Date

    public var displayName: String { "\(title) · v\(number)" }
    public var relativePath: String { "attachments/\(id.uuidString)/\(filename)" }
}

public struct ContextNote: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var title = ""
    public var body = ""
    public var selected = true
    public internal(set) var receiptOrigin: ReceiptOrigin?
    public init() {}
}

public struct Decision: Codable, Identifiable, Equatable, Sendable {
    public enum Status: String, Codable, CaseIterable, Sendable {
        case pending, accepted, declined
        public var label: String {
            switch self {
            case .pending: "待定"
            case .accepted: "采纳"
            case .declined: "否决"
            }
        }
    }
    public var id = UUID()
    public var text = ""
    public var reason = ""
    public var status: Status = .pending
    public init() {}
}

public struct Composition: Codable, Equatable, Sendable {
    public var prompt = ""
    public var draft = ""
    public var materialVersionIDs: [UUID] = []
    public var notes: [ContextNote] = []
    public var decisions: [Decision] = []
    public init() {}

    public var searchable: String {
        ([prompt, draft] + notes.map { $0.title + "\n" + $0.body }
            + decisions.map { "\($0.text)\n\($0.reason)\n\($0.status.label)" })
            .joined(separator: "\n")
    }

    public var isEmpty: Bool {
        prompt.trimmed.isEmpty && draft.trimmed.isEmpty && notes.isEmpty &&
            decisions.isEmpty && materialVersionIDs.isEmpty
    }
}

/// Editable state is not a revision. A monotonically increasing token detects stale writers.
public struct WorkingDraft: Codable, Equatable, Sendable {
    public let intentID: UUID
    public internal(set) var generation: Int
    public internal(set) var parentID: UUID?
    public internal(set) var updated: Date
    public var content: Composition
    public var reason: String
}

public struct Revision: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let number: Int
    public let intentID: UUID
    public let title: String
    public let project: String
    public let parentID: UUID?
    public let author: String
    public let reason: String
    public let created: Date
    public let content: Composition
}

public struct Match: Identifiable, Sendable {
    public enum Kind: String, Sendable { case material, draft, revision, handoff, receipt }
    public let id: UUID
    public let intentID: UUID?
    public let kind: Kind
    public let title: String
    public let excerpt: String
}

public struct Reference: Identifiable, Sendable {
    public let id: UUID
    public let label: String
    public let intentID: UUID
    public let revisionID: UUID?
}

extension String {
    public var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    func required(_ name: String) throws -> String {
        guard !trimmed.isEmpty, !contains("\0") else { throw StudioError.invalid("请填写有效的\(name)。") }
        return trimmed
    }
}
