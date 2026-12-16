import Foundation
import CryptoKit
import PDFKit
import UniformTypeIdentifiers

public struct Original: Sendable {
    let digest: String
    let size: Int64
    let name: String
    let kind: MaterialVersion.Kind
    let extracted: String
}

/// Attachments stay out of JSON, SQLite and the collaborative editing path.
public struct BlobStore: Sendable {
    let root: URL
    private static let indexLimit = 2 * 1_024 * 1_024
    private static let chunk = 1_024 * 1_024

    init(root: URL) throws {
        self.root = root
        try Self.makeDirectory(root)
    }

    static func makeDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
    }

    public func prepareText(_ text: String) throws -> Original {
        _ = try text.required("材料正文")
        let data = Data(text.utf8)
        let hash = Self.hex(SHA256.hash(data: data))
        let temp = root.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        try data.write(to: temp, options: .withoutOverwriting)
        _ = try publish(temp, as: hash)
        return Original(digest: hash, size: Int64(data.count), name: "original.txt", kind: .text, extracted: text)
    }

    public func prepareFile(_ input: URL) throws -> Original {
        guard input.isFileURL else { throw StudioError.invalid("只支持本地文件。") }
        let info = try input.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else {
            throw StudioError.invalid("请选择普通文件，不接受目录或符号链接。")
        }
        let temp = root.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let (digest, size) = try Self.digest(input, copyingTo: temp)
        guard let expected = info.fileSize, expected == size else {
            throw StudioError.invalid("文件在读取时发生变化，请重新添加。")
        }
        let stored = try publish(temp, as: digest)
        let type = UTType(filenameExtension: input.pathExtension)
        let kind: MaterialVersion.Kind
        var extracted = ""
        if type?.conforms(to: .image) == true {
            kind = .image
        } else if type?.conforms(to: .pdf) == true {
            kind = .pdf
            if size <= 32 * 1_024 * 1_024, let pdf = PDFDocument(url: stored), !pdf.isLocked {
                var count = 0
                for page in 0..<min(pdf.pageCount, 150) where count < Self.indexLimit {
                    let text = pdf.page(at: page)?.string ?? ""
                    count += text.utf8.count + 1
                    extracted += String(text.prefix(Self.indexLimit)) + "\n"
                }
            }
        } else {
            let handle = try FileHandle(forReadingFrom: stored)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: Self.indexLimit) ?? Data()
            if !data.contains(0), let text = String(data: data, encoding: .utf8) {
                extracted = text
                kind = .text
            } else if type?.conforms(to: .text) == true, !data.contains(0) {
                extracted = String(decoding: data, as: UTF8.self)
                kind = .text
            } else {
                kind = .file
            }
        }
        extracted = extracted.replacingOccurrences(of: "\0", with: " ")
        return Original(digest: digest, size: size, name: input.lastPathComponent, kind: kind, extracted: extracted)
    }

    /// Never give external viewers a writable original. The copy is checked against the pinned digest.
    public func copy(_ version: MaterialVersion, to output: URL) throws {
        guard output.isFileURL else { throw StudioError.invalid("请选择本地目录。") }
        let path = try blob(version)
        guard !FileManager.default.fileExists(atPath: output.path) else { throw StudioError.invalid("目标文件已存在。") }
        let temp = output.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).part")
        defer { try? FileManager.default.removeItem(at: temp) }
        let (hash, size) = try Self.digest(path, copyingTo: temp)
        guard hash == version.sha256, size == version.byteCount else { throw StudioError.damaged(version.displayName) }
        try FileManager.default.moveItem(at: temp, to: output)
    }

    public func read(_ version: MaterialVersion) throws -> Data {
        let data = try Data(contentsOf: blob(version))
        guard Self.hex(SHA256.hash(data: data)) == version.sha256, data.count == version.byteCount else {
            throw StudioError.damaged(version.displayName)
        }
        return data
    }

    private func blob(_ version: MaterialVersion) throws -> URL {
        guard version.sha256.utf8.count == 64, version.sha256.allSatisfy(\.isHexDigit) else {
            throw StudioError.damaged(version.displayName)
        }
        let url = root.appending(path: version.sha256)
        let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard info?.isRegularFile == true, info?.isSymbolicLink == false else {
            throw StudioError.damaged(version.displayName)
        }
        return url
    }

    private func publish(_ temp: URL, as digest: String) throws -> URL {
        let destination = root.appending(path: digest)
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: temp.path)
        do {
            try fm.moveItem(at: temp, to: destination)
        } catch {
            guard fm.fileExists(atPath: destination.path) else { throw error }
            let info = try destination.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true,
                  try Self.digest(destination).0 == digest else { throw StudioError.damaged(digest) }
        }
        return destination
    }

    private static func digest(_ url: URL, copyingTo out: URL? = nil) throws -> (String, Int64) {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var output: FileHandle?
        if let out {
            try Data().write(to: out, options: .withoutOverwriting)
            output = try FileHandle(forWritingTo: out)
        }
        defer { try? output?.close() }
        var hash = SHA256()
        var count: Int64 = 0
        while let data = try input.read(upToCount: chunk), !data.isEmpty {
            try Task.checkCancellation()
            try output?.write(contentsOf: data)
            hash.update(data: data)
            count += Int64(data.count)
        }
        try output?.synchronize()
        return (hex(hash.finalize()), count)
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
