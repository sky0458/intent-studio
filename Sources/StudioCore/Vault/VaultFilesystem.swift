import Darwin
import Foundation
import CryptoKit

public enum VaultError: LocalizedError, Equatable {
    case invalid(String)
    case missing
    case damaged(String)
    case invalidName
    case invalidRelativePath
    case unsupported(String)
    case missingLibrary
    case collision(String)
    case conflict(String)
    case tooLarge
    case system(String, Int32)

    public var errorDescription: String? {
        switch self {
        case .invalid(let detail): detail
        case .missing: "找不到需求、项目或当前文档。"
        case .damaged(let item): "校验失败：\(item)"
        case .invalidName: "名称不能为空，不能以点开头，也不能包含路径符号。"
        case .invalidRelativePath: "请输入项目下的相对目录，例如「资源/附件」；不能进入上级目录、隐藏目录或需求目录。"
        case .unsupported(let path): "不支持此路径或文件类型（包括符号链接）：\(path)"
        case .missingLibrary: "原资源库不可用或已移动。请重新选择原目录，未在其他位置写入。"
        case .collision(let file): "已存在「\(file)」，没有覆盖。"
        case .conflict(let file): "「\(file)」已被其他窗口或 Finder 修改。未覆盖；请先复制本次编辑，再重新载入。"
        case .tooLarge: "文本太大，无法作为编辑文档打开（上限 16 MiB）。可将它作为附件保存。"
        case .system(let operation, let code): "\(operation)：\(String(cString: strerror(code)))"
        }
    }
}

struct VaultIdentity: Equatable, Sendable {
    let device: Int32
    let inode: UInt64
    init(_ info: stat) { device = info.st_dev; inode = info.st_ino }
}

enum VaultNode { case file, directory, unsupported }

/// All descendants are opened relative to already-verified directory descriptors, never by
/// concatenating untrusted paths for I/O. A symbolic link is not a directory or file here.
final class VaultDirectory {
    let fd: Int32
    let label: String
    private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

    init(root: URL) throws {
        let descriptor = open(root.path, Self.directoryFlags)
        guard descriptor >= 0 else { throw VaultError.system("无法打开资源库「\(root.lastPathComponent)」", errno) }
        fd = descriptor
        label = root.lastPathComponent
    }

    private init(fd: Int32, label: String) {
        self.fd = fd
        self.label = label
    }

    deinit { close(fd) }

    func identity() throws -> VaultIdentity {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw VaultError.system("检查目录", errno) }
        return VaultIdentity(info)
    }

    func lock(writing: Bool) throws {
        while flock(fd, writing ? LOCK_EX : LOCK_SH) != 0 {
            if errno != EINTR { throw VaultError.system("锁定资源库", errno) }
        }
    }

    func node(_ name: String) throws -> VaultNode? {
        precondition(Self.isComponent(name))
        var info = stat()
        if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return nil }
            throw VaultError.system("检查「\(name)」", errno)
        }
        switch info.st_mode & S_IFMT {
        case S_IFREG: return .file
        case S_IFDIR: return .directory
        default: return .unsupported
        }
    }

    func entryStat(_ name: String) throws -> stat? {
        precondition(Self.isComponent(name))
        var info = stat()
        if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return nil }
            throw VaultError.system("读取文件信息「\(name)」", errno)
        }
        return info
    }

    func regularFileSize(_ name: String) throws -> Int64? {
        guard let info = try entryStat(name), info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else { return nil }
        return info.st_size
    }

    func prefix(_ name: String, upTo limit: Int) throws -> Data {
        let file = try reader(name)
        defer { try? file.close() }
        return try file.read(upToCount: limit) ?? Data()
    }

    func names() throws -> [String] {
        let reader = openat(fd, ".", Self.directoryFlags)
        guard reader >= 0 else { throw VaultError.system("列出「\(label)」", errno) }
        guard let cursor = fdopendir(reader) else {
            let code = errno
            close(reader)
            throw VaultError.system("列出「\(label)」", code)
        }
        defer { closedir(cursor) }
        var results: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(cursor) else {
                if errno != 0 { throw VaultError.system("列出「\(label)」", errno) }
                return results
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: 1) { String(validatingCString: $0) }
            }
            if let name, name != ".", name != ".." { results.append(name) }
        }
    }

    func directory(_ name: String, create: Bool = false, exclusive: Bool = false) throws -> VaultDirectory {
        precondition(Self.isComponent(name))
        if create, mkdirat(fd, name, 0o700) != 0, errno != EEXIST || exclusive {
            let code = errno
            if code == EEXIST { throw VaultError.collision(name) }
            throw VaultError.system("创建目录「\(name)」", code)
        }
        let descriptor = openat(fd, name, Self.directoryFlags)
        guard descriptor >= 0 else {
            if errno == ELOOP || errno == ENOTDIR { throw VaultError.unsupported(name) }
            throw VaultError.system("打开目录「\(name)」", errno)
        }
        return VaultDirectory(fd: descriptor, label: name)
    }

    func directory(_ components: [String], create: Bool = false) throws -> VaultDirectory {
        try components.reduce(self) { try $0.directory($1, create: create) }
    }

    func reader(_ name: String) throws -> FileHandle {
        precondition(Self.isComponent(name))
        let file = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard file >= 0 else {
            if errno == ELOOP { throw VaultError.unsupported(name) }
            throw VaultError.system("读取「\(name)」", errno)
        }
        return try Self.regularReader(file, label: name)
    }

    static func externalReader(_ url: URL) throws -> FileHandle {
        guard url.isFileURL else { throw VaultError.unsupported(url.lastPathComponent) }
        let file = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard file >= 0 else { throw VaultError.system("读取附件「\(url.lastPathComponent)」", errno) }
        return try regularReader(file, label: url.lastPathComponent)
    }

    private static func regularReader(_ fd: Int32, label: String) throws -> FileHandle {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(fd)
            throw VaultError.unsupported(label)
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func data(_ name: String) throws -> Data {
        let file = try reader(name)
        defer { try? file.close() }
        let limit = 16 * 1_024 * 1_024
        var data = Data()
        while let chunk = try file.read(upToCount: 1_048_576), !chunk.isEmpty {
            try Task.checkCancellation()
            guard data.count + chunk.count <= limit else { throw VaultError.tooLarge }
            data.append(chunk)
        }
        return data
    }

    func stagedFile(_ write: (FileHandle) throws -> Void) throws -> String {
        let temporary = ".intent-\(UUID().uuidString).part"
        let fd = openat(self.fd, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { throw VaultError.system("准备原子保存", errno) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try write(handle)
            try handle.synchronize()
            try handle.close()
            return temporary
        } catch {
            try? handle.close()
            unlink(temporary)
            throw error
        }
    }

    func publish(_ from: String, as to: String, replace: Bool = false) throws {
        precondition(Self.isComponent(from) && Self.isComponent(to))
        let result = replace ? renameat(fd, from, fd, to) : renameatx_np(fd, from, fd, to, UInt32(RENAME_EXCL))
        guard result == 0 else {
            let code = errno
            if code == EEXIST { throw VaultError.collision(to) }
            throw VaultError.system("保存「\(to)」", code)
        }
        _ = fsync(fd)
    }

    func write(_ bytes: Data, to name: String, replace: Bool = false) throws {
        let temporary = try stagedFile { try $0.write(contentsOf: bytes) }
        defer { unlink(temporary) }
        try publish(temporary, as: name, replace: replace)
    }

    func unlink(_ name: String) { _ = unlinkat(fd, name, 0) }

    func stageDirectory<T>(as name: String, _ fill: (VaultDirectory, String) throws -> T) throws -> T {
        let temporary = ".intent-\(UUID().uuidString).stage"
        let folder = try directory(temporary, create: true, exclusive: true)
        defer { removeStage(temporary) }
        let value = try fill(folder, temporary)
        try publish(temporary, as: name)
        return value
    }

    private func removeStage(_ name: String) {
        guard name.hasPrefix(".intent-"), name.hasSuffix(".stage") else { return }
        try? eraseDirectory(name)
    }

    private func eraseDirectory(_ name: String) throws {
        let folder = try directory(name)
        for child in try folder.names() {
            if try folder.node(child) == .directory { try folder.eraseDirectory(child) }
            else { folder.unlink(child) }
        }
        _ = unlinkat(fd, name, AT_REMOVEDIR)
    }

    static func isComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.utf8.contains(0)
    }
}

enum VaultPaths {
    static func name(_ raw: String) throws -> String {
        let value = raw.trimmed.precomposedStringWithCanonicalMapping
        guard VaultDirectory.isComponent(value), !value.hasPrefix("."), value.utf8.count <= 200,
              !value.contains("\\"), !value.contains(":"), !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { throw VaultError.invalidName }
        return value
    }

    static func attachments(_ value: String) throws -> [String] {
        let components = value.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard (1...12).contains(components.count), components.first != VaultStore.intentsFolder,
              (try? components.map { try name($0) }) == components else {
            throw VaultError.invalidRelativePath
        }
        return components
    }

    static func text(_ data: Data, file: String) throws -> String {
        guard let text = String(data: data, encoding: .utf8), !text.utf8.contains(0) else {
            throw VaultError.unsupported("非 UTF-8 文本 \(file)")
        }
        return text
    }

    static func digest(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    static func digest(_ from: FileHandle, copyingTo to: FileHandle? = nil) throws -> Data {
        var hasher = SHA256()
        while let bytes = try from.read(upToCount: 1_048_576), !bytes.isEmpty {
            try Task.checkCancellation()
            try to?.write(contentsOf: bytes)
            hasher.update(data: bytes)
        }
        return Data(hasher.finalize())
    }
}

extension String {
    public var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
