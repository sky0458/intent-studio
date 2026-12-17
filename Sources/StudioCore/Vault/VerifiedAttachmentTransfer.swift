import Foundation

/// An internal capability captured when the app copied an original. Receivers
/// never construct this value from pasteboard URLs, markdown or display labels.
public struct VerifiedAttachmentTransfer: Sendable {
    public let vault: VaultStore
    public let demand: VaultDemand
    public let references: [MarkdownReference]
    public let identities: [AttachmentContentID]

    public init(vault: VaultStore, demand: VaultDemand, references: [MarkdownReference], identities: [AttachmentContentID]) {
        self.vault = vault; self.demand = demand; self.references = references; self.identities = identities
    }

    /// Copies descriptor-verified bytes into private temporary files, not the
    /// source paths advertised by the pasteboard. The destination write then
    /// uses one existing CAS/rollback transaction with normal content dedupe.
    public func copy(to target: VaultStore, demand destination: VaultDemand,
                     document: VaultDocument, at index: Int, expecting source: VaultText) throws -> VaultPaste {
        guard (1...128).contains(references.count), references.count == identities.count,
              target.root != vault.root || destination.project != demand.project else {
            throw VaultError.invalid("同一个项目直接复用原件，不需要导入。")
        }
        let budget: Int64 = 256 * 1024 * 1024
        let stage = FileManager.default.temporaryDirectory.appending(path: "IntentStudio-Transfer-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: stage) }
        var total: Int64 = 0
        var staged: [VaultImport] = []
        for (offset, reference) in references.enumerated() {
            try Task.checkCancellation()
            let original = try vault.attachmentInfo(reference, demand: demand)
            guard original.contentID == identities[offset] else {
                throw VaultError.invalid("原件在复制后发生变化。请从材料区重新复制。")
            }
            guard original.bytes <= budget - total else {
                throw VaultError.invalid("此批附件超过 256 MiB 安全导入限额，请拆成几批。")
            }
            let directory = stage.appending(path: String(offset), directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            let copy = directory.appending(path: original.attachment.filename)
            _ = try vault.exportAttachment(reference, demand: demand, to: copy,
                                           limit: budget - total, expecting: original.contentID)
            total += original.bytes
            staged.append(.file(copy))
        }
        try Task.checkCancellation()
        return try target.paste(staged, at: NSRange(location: index, length: 0), into: destination,
                                document: document, expecting: source)
    }
}
