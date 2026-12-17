import AppKit
import MarkdownEngine
import StudioCore

struct PendingMaterialTransfer: Identifiable {
    let id = UUID()
    let source: VerifiedAttachmentTransfer
    let destination: VaultDemand
    let part: VaultDocument
    let selection: UUID
    let revision: UInt64
    let landing: Int

    var explanation: String {
        "把「\(source.demand.project)」的 \(source.references.count) 项已验证原件复制到「\(destination.project)」，"
        + "并在\(part.materialTargetName)插入相对链接。原项目、选区和历史版本不变；重复文件会复用。"
    }
}
