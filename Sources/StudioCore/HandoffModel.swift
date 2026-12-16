import Foundation
import CryptoKit

public enum HandoffPurpose: String, Codable, CaseIterable, Identifiable, Sendable {
    case clarify, review, implementation
    public var id: Self { self }
    public var label: String {
        switch self {
        case .clarify: "需求澄清"
        case .review: "反向审查"
        case .implementation: "实施交接"
        }
    }

    var task: String {
        switch self {
        case .clarify:
            """
            先把已确认事实、假设与不确定项分开。按优先级列出仍需提问的问题，指出每个问题会改变哪项决策，再给出可由人确认的需求草案。缺证据的地方不要补写成事实。
            """
        case .review:
            """
            不照单全收。列出冲突、遗漏与失败场景，区分可以在材料中定位的证据和推断。给出优先级、受影响范围、可验证的验收用例及仍需人工取舍的事项。
            """
        case .implementation:
            """
            根据已确认的需求给出面向实现者的交接说明：范围和非目标、必要变更、约束、测试与验收证据、待确认事项。不要把待定决策当成授权；输出计划，不要自行执行。
            """
        }
    }
}

public struct HandoffMaterialChoice: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var included: Bool
    public var includeText: Bool
    public var includeOriginal: Bool

    public init(id: UUID, included: Bool = true, includeText: Bool = false, includeOriginal: Bool = false) {
        self.id = id
        self.included = included
        self.includeText = includeText
        self.includeOriginal = includeOriginal
    }
}

public struct HandoffPlan: Codable, Equatable, Sendable {
    public var purpose: HandoffPurpose = .clarify
    public var focus = ""
    public var includeDraft = true
    public var includePrompt = true
    public var includeDecisions = true
    public var noteIDs: Set<UUID>
    public var materials: [HandoffMaterialChoice]

    public init(revision: Revision) {
        noteIDs = Set(revision.content.notes.filter(\.selected).map(\.id))
        materials = revision.content.materialVersionIDs.map { HandoffMaterialChoice(id: $0) }
    }
}

public struct HandoffPin: Codable, Identifiable, Equatable, Sendable {
    public let material: MaterialVersion
    public let quotedText: Bool
    public let attachmentPath: String?
    public var id: UUID { material.id }
}

public struct HandoffManifest: Codable, Identifiable, Equatable, Sendable {
    public let format: String
    public let id: UUID
    public let intentID: UUID
    public let revisionID: UUID
    public let revisionNumber: Int
    public let title: String
    public let purpose: HandoffPurpose
    public let focus: String
    public let includeDraft: Bool
    public let includePrompt: Bool
    public let includeDecisions: Bool
    public let noteIDs: [UUID]
    public let materials: [HandoffPin]
    public let requestSHA256: String
    public let created: Date

    public var attachmentCount: Int { materials.count { $0.attachmentPath != nil } }
}

public struct HandoffRun: Codable, Identifiable, Equatable, Sendable {
    public let manifest: HandoffManifest
    public let request: String
    public var id: UUID { manifest.id }

    func verify() throws {
        guard manifest.format == "intent-studio-handoff/1", textDigest(request) == manifest.requestSHA256 else {
            throw StudioError.damaged("交接请求")
        }
    }
}

/// Only the local compiler can create a preview suitable for saving.
public struct HandoffPreview: Sendable {
    public let run: HandoffRun
}

public enum SentInput: String, Codable, CaseIterable, Identifiable, Sendable {
    case unknown, matchesPrepared, changedText
    public var id: Self { self }
    public var label: String {
        switch self {
        case .unknown: "未登记实际输入"
        case .matchesPrepared: "人工确认文本与附件均和准备内容一致"
        case .changedText: "另录实际发送文本（不确认附件）"
        }
    }
}

public struct ReceiptInput: Equatable, Sendable {
    public var source = ""
    public var reference = ""
    public var sentInput: SentInput = .unknown
    public var sentText = ""
    public var observedTools = ""
    public var result = ""
    public init() {}
}

public struct HandoffReceipt: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let runID: UUID
    public let source: String
    public let reference: String
    public let sentInput: SentInput
    public let sentText: String?
    public let sentTextSHA256: String?
    public let observedTools: String
    public let result: String
    public let created: Date
}

public struct ReceiptOrigin: Codable, Equatable, Sendable {
    public let runID: UUID
    public let receiptID: UUID
    public let revisionNumber: Int
    public let source: String
}

public struct HandoffAdoption: Sendable {
    public let draft: WorkingDraft
    public let inserted: Bool
}

func textDigest(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
}
