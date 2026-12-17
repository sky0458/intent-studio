import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum AttachmentPreviewKind: String, Sendable {
    case image, pdf, office, table, text, audio, video, archive, file

    public init(filename: String, group: VaultAttachmentGroup) {
        let ext = (filename as NSString).pathExtension.lowercased()
        switch ext {
        case "pdf": self = .pdf
        case "csv", "tsv", "xls", "xlsx", "numbers", "ods": self = .table
        case "doc", "docx", "rtf", "odt", "pages", "ppt", "pptx", "key", "odp": self = .office
        case "java", "rs", "swift", "py", "js", "ts", "sql", "json", "xml", "yaml", "yml", "md", "txt", "sh", "log", "toml",
             "go", "kt", "c", "h", "cpp", "cs", "css", "ini", "html", "rb", "properties": self = .text
        default:
            switch group {
            case .images: self = .image
            case .audio: self = .audio
            case .video: self = .video
            case .archives: self = .archive
            default: self = .file
            }
        }
    }
}

public struct AttachmentInfo: Sendable {
    public let attachment: VaultAttachment
    public let kind: AttachmentPreviewKind
    public let bytes: Int64
    public let url: URL
}

public struct OriginalImage: Sendable {
    public let bytes: Data
    public let type: String
    public let width: Int
    public let height: Int
}

extension VaultStore {
    private func withOriginal<T>(_ reference: MarkdownReference, demand: VaultDemand,
                                 _ receive: (FileHandle, AttachmentInfo) throws -> T) throws -> T {
        let path = try VaultMarkdownPath.components(reference.href)
        let opened = try openMarkdownAttachment(path, demand: demand)
        defer { try? opened.file.close() }
        var details = stat()
        guard fstat(opened.file.fileDescriptor, &details) == 0, details.st_size >= 0 else { throw VaultError.missing }
        let url = path.reduce(root.appending(path: demand.project, directoryHint: .isDirectory)) { $0.appending(path: $1) }
        let info = AttachmentInfo(attachment: opened.asset, kind: AttachmentPreviewKind(filename: opened.asset.filename,
                                    group: opened.asset.group), bytes: details.st_size, url: url)
        return try receive(opened.file, info)
    }

    public func attachmentInfo(_ reference: MarkdownReference, demand: VaultDemand) throws -> AttachmentInfo {
        try withOriginal(reference, demand: demand) { _, info in info }
    }

    public func readAttachment(_ reference: MarkdownReference, demand: VaultDemand,
                               limit: Int, prefix: Bool = false) throws -> Data {
        guard (1...64 * 1024 * 1024).contains(limit) else { throw VaultError.tooLarge }
        return try withOriginal(reference, demand: demand) { file, info in
            guard prefix || info.bytes <= Int64(limit) else { throw VaultError.tooLarge }
            var bytes = Data()
            while bytes.count < limit, let chunk = try file.read(upToCount: min(limit - bytes.count, 1_048_576)), !chunk.isEmpty {
                try Task.checkCancellation()
                bytes.append(chunk)
            }
            if !prefix, try file.read(upToCount: 1)?.isEmpty == false { throw VaultError.tooLarge }
            return bytes
        }
    }

    public func originalImage(_ reference: MarkdownReference, demand: VaultDemand) throws -> OriginalImage {
        let bytes = try readAttachment(reference, demand: demand, limit: 64 * 1024 * 1024)
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(bytes as CFData, options),
              let type = CGImageSourceGetType(source) as String?, Self.copyableImageTypes.contains(type),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int, let h = properties[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0, w <= 24_000, h <= 24_000, w * h <= 80_000_000 else {
            throw VaultError.invalid("此图片已损坏、格式不支持或超出安全解码预算；可复制原始文件。")
        }
        return OriginalImage(bytes: bytes, type: type, width: w, height: h)
    }

    /// Save As always streams from a freshly verified descriptor and never replaces a destination.
    public func exportAttachment(_ reference: MarkdownReference, demand: VaultDemand, to destination: URL) throws {
        guard destination.isFileURL else { throw VaultError.invalidRelativePath }
        try withOriginal(reference, demand: demand) { source, _ in
            let directory = try VaultDirectory(root: destination.deletingLastPathComponent().resolvingSymlinksInPath())
            let name = try VaultPaths.name(destination.lastPathComponent)
            let draft = try directory.stagedFile { out in
                while let chunk = try source.read(upToCount: 1_048_576), !chunk.isEmpty {
                    try Task.checkCancellation()
                    try out.write(contentsOf: chunk)
                }
            }
            defer { directory.unlink(draft) }
            try directory.publish(draft, as: name)
        }
    }

    static let copyableImageTypes: Set<String> = ["public.png", "public.jpeg", "com.compuserve.gif", "public.tiff",
        "com.microsoft.bmp", "public.heic", "public.heif", "public.avif", "org.webmproject.webp", "com.google.webp"]
}
