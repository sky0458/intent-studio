import Foundation
import UniformTypeIdentifiers

public enum VaultAttachmentGroup: String, CaseIterable, Identifiable, Sendable {
    case images, docs, spreadsheets, slides, audio, video, archives, others
    public var id: Self { self }
    public var label: String {
        switch self {
        case .images: "图片"
        case .docs: "文档"
        case .spreadsheets: "表格"
        case .slides: "幻灯片"
        case .audio: "音频"
        case .video: "视频"
        case .archives: "压缩归档"
        case .others: "其他"
        }
    }

    /// File headers take priority where distinctive. Size-bounded inspection never expands archives.
    static func classify(name: String, header: Data) -> Self {
        let ext = (name as NSString).pathExtension.lowercased()
        let hint = extensionGroup(ext)
        func prefix(_ text: String) -> Bool { header.starts(with: text.utf8) }
        func segment(_ start: Int, _ text: String) -> Bool {
            header.count >= start + text.utf8.count && header.dropFirst(start).starts(with: text.utf8)
        }

        if header.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) ||
            header.starts(with: [0xff, 0xd8, 0xff]) || prefix("GIF87a") || prefix("GIF89a") ||
            header.starts(with: [0x49, 0x49, 0x2a, 0x00]) || header.starts(with: [0x4d, 0x4d, 0x00, 0x2a]) {
            return .images
        }
        if prefix("%PDF-") { return .docs }
        if prefix("RIFF") {
            if segment(8, "WEBP") { return .images }
            if segment(8, "WAVE") { return .audio }
            if segment(8, "AVI ") { return .video }
        }
        if segment(4, "ftyp") {
            if ["heic", "heix", "mif1", "msf1", "avif", "avis"].contains(where: { segment(8, $0) }) { return .images }
            if segment(8, "M4A ") || hint == .audio { return .audio }
            return .video
        }
        if prefix("fLaC") || prefix("ID3") || prefix("MThd") || prefix("#!AMR") { return .audio }
        if prefix("OggS") { return hint == .video || header.range(of: Data("theora".utf8)) != nil ? .video : .audio }
        if header.starts(with: [0x1a, 0x45, 0xdf, 0xa3]) { return hint == .audio ? .audio : .video }

        if header.starts(with: [0x50, 0x4b, 0x03, 0x04]) || header.starts(with: [0x50, 0x4b, 0x05, 0x06]) {
            // OOXML and ODF are ZIP containers; check their early entry names and MIME markers without decoding.
            for (marker, group): (String, Self) in [
                ("xl/", .spreadsheets), ("word/", .docs), ("ppt/", .slides),
                ("mimetypeapplication/vnd.oasis.opendocument.spreadsheet", .spreadsheets),
                ("mimetypeapplication/vnd.oasis.opendocument.presentation", .slides),
                ("mimetypeapplication/vnd.oasis.opendocument.text", .docs)
            ] where header.range(of: Data(marker.utf8)) != nil { return group }
            if let hint, [.docs, .spreadsheets, .slides].contains(hint) { return hint }
            return .archives
        }
        if header.starts(with: [0x1f, 0x8b]) ||
            header.starts(with: [0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c]) ||
            header.starts(with: [0x52, 0x61, 0x72, 0x21, 0x1a, 0x07]) ||
            prefix("BZh") || prefix("xar!") || prefix("(This file must be converted with BinHex") || segment(257, "ustar") {
            return .archives
        }
        if let hint { return hint }
        // The OS maps a generic .bin extension to BinHex; don't mistake arbitrary binary data for an archive.
        if ["", "bin", "dat", "data", "unknown"].contains(ext) { return .others }
        guard let type = UTType(filenameExtension: ext) else { return .others }
        let rules: [(UTType, Self)] = [(.image, .images), (.spreadsheet, .spreadsheets), (.presentation, .slides),
                                     (.audio, .audio), (.movie, .video), (.video, .video), (.archive, .archives),
                                     (.pdf, .docs), (.text, .docs)]
        return rules.first { type.conforms(to: $0.0) }?.1 ?? .others
    }

    private static func extensionGroup(_ ext: String) -> Self? {
        switch ext {
        case "png", "jpeg", "jpg", "tiff", "tif", "gif", "webp", "avif", "heic", "heif", "bmp", "svg", "ico", "psd": .images
        case "pdf", "txt", "md", "markdown", "rtf", "doc", "docx", "odt", "pages", "epub", "log", "json", "xml", "yaml", "yml": .docs
        case "csv", "tsv", "xls", "xlsx", "xlsm", "ods", "numbers": .spreadsheets
        case "ppt", "pptx", "pptm", "odp", "key": .slides
        case "m4a", "mp3", "aac", "wav", "wave", "flac", "ogg", "opus", "aiff", "wma", "midi": .audio
        case "mp4", "m4v", "mov", "webm", "mkv", "avi", "wmv", "mpeg", "mpg", "ogv": .video
        case "zip", "7z", "rar", "tar", "tgz", "gz", "bz", "bz2", "xz", "zst", "dmg", "pkg": .archives
        default: nil
        }
    }
}
