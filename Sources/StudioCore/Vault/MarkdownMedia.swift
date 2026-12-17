import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct MarkdownReference: Hashable, Sendable {
    public let href: String
    public let label: String
    public let image: Bool
    public var assetKey: String { image ? "image:" + href : "link:" + href }
    public init(href: String, label: String, image: Bool) {
        self.href = href; self.label = label; self.image = image
    }
}

public struct MarkdownAsset: Sendable {
    public let attachment: VaultAttachment
    public let thumbnail: CGImage?
    public let sourceSize: CGSize?
}

/// The preview accepts exactly the relative links written by the app, plus equivalent plain UTF-8 names.
public enum VaultMarkdownPath {
    /// Canonical project-relative identity for reference comparison; no IO.
    public static func referenceID(_ href: String) -> String? {
        (try? components(href))?.joined(separator: "/")
    }

    static func components(_ href: String) throws -> [String] {
        let raw = href.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard raw.count >= 5, raw.count <= 16, raw[0] == "..", raw[1] == "..", !href.contains("?"), !href.contains("#") else {
            throw VaultError.unsupported("只预览项目内附件链接")
        }
        let parts = try raw.dropFirst(2).enumerated().map { offset, piece in
            if offset == 0, piece == ".." { return ".." }
            if offset == 1, raw[2] == "..", piece == SharedMaterialPath.folder { return piece }
            guard let decoded = piece.removingPercentEncoding, try VaultPaths.name(decoded) == decoded else {
                throw VaultError.unsupported("不安全的附件相对路径")
            }
            return decoded
        }
        guard parts.first != ".." || SharedMaterialPath(id: parts.joined(separator: "/")) != nil else {
            throw VaultError.unsupported("链接不在资料库批准的共享附件目录")
        }
        return parts
    }
}

extension VaultStore {
    public func markdownAsset(_ reference: MarkdownReference, demand: VaultDemand, thumbnailMaximum: Int = 1024,
                              isCancelled: () -> Bool = { false }) throws -> MarkdownAsset {
        // Reject external schemes or oversized/ambiguous path components before touching disk.
        let path = try VaultMarkdownPath.components(reference.href)
        let source = try openMarkdownAttachment(path, demand: demand)
        defer { try? source.file.close() }
        let thumbnail = reference.image && source.asset.group == .images
            ? try ThumbnailCache.shared.decode(source.file, maximumSide: min(1024, max(24, thumbnailMaximum)), isCancelled: isCancelled)
            : nil
        return MarkdownAsset(attachment: source.asset, thumbnail: thumbnail?.image, sourceSize: thumbnail?.originalSize)
    }

    /// Full-image viewing has a separate, non-caching budget from editor thumbnails.
    public func displayImage(_ reference: MarkdownReference, demand: VaultDemand) throws -> MarkdownAsset {
        let source = try openMarkdownAttachment(VaultMarkdownPath.components(reference.href), demand: demand)
        defer { try? source.file.close() }
        let pixels = source.asset.group == .images ? try ThumbnailCache.shared.decode(source.file, maximumSide: 3072, cached: false) : nil
        return MarkdownAsset(attachment: source.asset, thumbnail: pixels?.image, sourceSize: pixels?.originalSize)
    }

    public func revealMarkdownAsset(_ reference: MarkdownReference, demand: VaultDemand) throws -> URL {
        let path = try VaultMarkdownPath.components(reference.href)
        let source = try openMarkdownAttachment(path, demand: demand)
        defer { try? source.file.close() }
        return markdownAssetURL(path, project: demand.project)
    }

    func markdownAssetURL(_ path: [String], project: String) -> URL {
        if let shared = SharedMaterialPath(id: path.joined(separator: "/")) {
            return (shared.parent + [shared.asset.filename]).reduce(root) { $0.appending(path: $1) }
        }
        return path.reduce(root.appending(path: project, directoryHint: .isDirectory)) { $0.appending(path: $1) }
    }

    func openMarkdownAttachment(_ path: [String], demand: VaultDemand) throws -> (asset: VaultAttachment, file: FileHandle) {
        guard path.count >= 3, let group = VaultAttachmentGroup(rawValue: path[path.count - 2]),
              let name = path.last else { throw VaultError.unsupported("附件分类不正确") }
        let relative = Array(path.dropLast(2))
        return try atRoot { root in
            let project = try Self.projectFolder(demand.project, in: root)
            if let shared = SharedMaterialPath(id: path.joined(separator: "/")) {
                return (shared.asset, try root.directory(shared.parent).reader(shared.asset.filename))
            }
            guard try Self.approvedAttachmentRoots(in: project).contains(relative) else {
                throw VaultError.unsupported("链接不在项目批准的附件目录")
            }
            let source = try project.directory(relative).directory(group.rawValue).reader(name)
            let attachment = VaultAttachment(group: group, filename: name, relativePath: path.joined(separator: "/"))
            return (attachment, source)
        }
    }
}

/// Cache is only a view optimization. Every hit still starts from a current, no-follow file descriptor.
private final class ThumbnailCache: @unchecked Sendable {
    final class Pixels {
        let image: CGImage
        let originalSize: CGSize
        init(_ image: CGImage, originalSize: CGSize) { self.image = image; self.originalSize = originalSize }
    }
    static let shared = ThumbnailCache()
    private let values = NSCache<NSString, Pixels>()

    init() { values.totalCostLimit = 24 * 1024 * 1024; values.countLimit = 80 }

    func decode(_ file: FileHandle, maximumSide: Int = 1024, cached: Bool = true, isCancelled: () -> Bool = { false }) throws -> Pixels? {
        if isCancelled() { throw CancellationError() }
        var info = stat()
        let limit = 64 * 1024 * 1024
        guard fstat(file.fileDescriptor, &info) == 0, info.st_size > 0, info.st_size <= limit else { return nil }
        let key = "\(info.st_dev):\(info.st_ino):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec):\(info.st_ctimespec.tv_sec):\(info.st_ctimespec.tv_nsec):\(info.st_size):\(maximumSide)" as NSString
        if cached, let pixels = values.object(forKey: key) { return pixels }
        var bytes = Data()
        while let next = try file.read(upToCount: 1_048_576), !next.isEmpty {
            try Task.checkCancellation()
            if isCancelled() { throw CancellationError() }
            guard bytes.count + next.count <= limit else { return nil }
            bytes.append(next)
        }
        // ImageIO only decodes raster formats here. Do not process SVG, PDFs, quick look, HTML or a URL.
        let metadata = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(bytes as CFData, metadata),
              let ident = CGImageSourceGetType(source) as String?,
              VaultStore.copyableImageTypes.contains(ident),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, metadata) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 24_000, height <= 24_000, width * height <= 80_000_000 else {
            return nil
        }
        try Task.checkCancellation()
        if isCancelled() { throw CancellationError() }
        let options = [kCGImageSourceThumbnailMaxPixelSize: maximumSide, kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let originalSize = (5...8).contains(orientation) ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        let result = Pixels(thumbnail, originalSize: originalSize)
        if cached { values.setObject(result, forKey: key, cost: thumbnail.bytesPerRow * thumbnail.height) }
        return result
    }
}
