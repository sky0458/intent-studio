import AppKit
import ImageIO
import MarkdownEngine
import StudioCore
import UniformTypeIdentifiers

@MainActor enum AttachmentClipboard {
    struct Ticket {
        let vault: VaultStore
        let demand: VaultDemand
        let references: [MarkdownReference]
        var spellings: [String]? = nil
        var identities: [AttachmentContentID]? = nil
    }

    struct Payload: Sendable {
        let file: AttachmentInfo
        let pixels: OriginalImage?
        let pngFallback: Data?
    }

    static let privateType = NSPasteboard.PasteboardType("com.sky0458.intent-studio.attachment-ticket.v1")
    static let materialCopyType = NSPasteboard.PasteboardType("com.sky0458.intent-studio.material-copy.v1")
    static let materialDragType = NSPasteboard.PasteboardType("com.sky0458.intent-studio.material-drag.v1")
    private static var tokens: [UUID: (Ticket, NSPasteboard.PasteboardType)] = [:]
    private static var order: [UUID] = []

    static func recognized(on board: NSPasteboard, type: NSPasteboard.PasteboardType = privateType) -> Ticket? {
        guard let token = board.pasteboardItems?.first?.string(forType: type).flatMap(UUID.init(uuidString:)),
              let entry = tokens[token], entry.1 == type else { return nil }
        // External input is only a lookup nonce, never a filename, URL, or recipe.
        return entry.0
    }

    static func issue(_ ticket: Ticket, type: NSPasteboard.PasteboardType = privateType) -> UUID {
        let id = UUID()
        tokens[id] = (ticket, type)
        order.append(id)
        if order.count > 24 { tokens.removeValue(forKey: order.removeFirst()) }
        return id
    }

    nonisolated static func prepare(_ references: [MarkdownReference], vault: VaultStore, demand: VaultDemand, images: Bool) throws -> [Payload] {
        var budget = 96 * 1024 * 1024
        return try references.map { reference in
            try Task.checkCancellation()
            let file = try vault.attachmentInfo(reference, demand: demand)
            guard images && reference.image else { return Payload(file: file, pixels: nil, pngFallback: nil) }
            guard file.bytes <= budget else { throw VaultError.invalid("所选原图超出一次复制的内存限制；可改用复制原始文件。") }
            let original = try vault.originalImage(reference, demand: demand)
            budget -= original.bytes.count
            let fallback = original.type == UTType.png.identifier ? nil : compatibilityPNG(original, budget: budget)
            budget -= fallback?.count ?? 0
            return Payload(file: file, pixels: original, pngFallback: fallback)
        }
    }

    static func publish(_ values: [Payload], ticket: Ticket, to board: NSPasteboard,
                        type: NSPasteboard.PasteboardType = privateType) -> Bool {
        guard !values.isEmpty else { return false }
        guard ticket.references.count == values.count else { return false }
        var verified = ticket
        verified.identities = values.map(\.file.contentID)
        let uid = issue(verified, type: type)
        let items = values.enumerated().map { index, item -> NSPasteboardItem in
            let paste = NSPasteboardItem()
            paste.setString(item.file.url.absoluteString, forType: .fileURL)
            if index == 0 { paste.setString(uid.uuidString, forType: type) }
            if let original = item.pixels {
                paste.setData(original.bytes, forType: .init(original.type))
                if let png = item.pngFallback { paste.setData(png, forType: .png) }
            }
            return paste
        }
        board.clearContents()
        return board.writeObjects(items)
    }

    @discardableResult
    static func copyText(_ content: String, to board: NSPasteboard) -> Bool {
        let value = NSPasteboardItem()
        guard value.setString(content, forType: .string) else { return false }
        board.clearContents()
        return board.writeObjects([value])
    }

    private nonisolated static func compatibilityPNG(_ image: OriginalImage, budget: Int) -> Data? {
        guard budget > 0, image.width * image.height <= 12_000_000, !Task.isCancelled,
              let input = CGImageSourceCreateWithData(image.bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let bitmap = CGImageSourceCreateImageAtIndex(input, 0, nil) else { return nil }
        let data = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(encoder, bitmap, nil)
        guard CGImageDestinationFinalize(encoder), data.length <= budget else { return nil }
        return data as Data
    }
}
