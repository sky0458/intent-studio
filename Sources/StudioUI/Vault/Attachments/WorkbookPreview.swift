import CZlib
import Foundation
import StudioCore

/// Bounded, read-only SpreadsheetML preview. Only local workbook parts are
/// read: no archive extraction, style engine, links, project macros or formulas.
struct WorkbookPreview: Sendable {
    struct Sheet: Sendable, Identifiable {
        let name: String
        let id: String
    }
    let sheets: [Sheet]
    private let archive: WorkbookZip
    private let shared: [String]
    static let compressedLimit = 16 * 1024 * 1024

    init(_ bytes: Data) throws {
        let zip = try WorkbookZip(bytes)
        var names: [(String, String)] = []
        try WorkbookXML.parse(zip.part("xl/workbook.xml", limit: 256 * 1024)) { path, attrs in
            guard path == ["workbook", "sheets", "sheet"],
                  let name = attrs["name"], !name.isEmpty,
                  let relationship = attrs.first(where: { $0.key.hasSuffix(":id") })?.value else { return }
            guard names.count < 128, name.utf8.count <= 256 else { throw WorkbookPreviewError.unsupported }
            names.append((name, relationship))
        }
        var targets: [String: String] = [:]
        try WorkbookXML.parse(zip.part("xl/_rels/workbook.xml.rels", limit: 256 * 1024)) { path, attrs in
            guard path == ["Relationships", "Relationship"], attrs["Type"]?.hasSuffix("/worksheet") == true,
                  attrs["TargetMode"]?.lowercased() != "external",
                  let id = attrs["Id"], let raw = attrs["Target"] else { return }
            let target = raw.hasPrefix("/xl/") ? String(raw.dropFirst()) : "xl/" + raw
            guard target.hasPrefix("xl/worksheets/"), target.hasSuffix(".xml"),
                  !target.contains("\\"), !target.contains("%"), !target.contains(":"),
                  !target.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
                  zip.has(target), targets.updateValue(target, forKey: id) == nil else { throw WorkbookPreviewError.unsupported }
        }
        let available = names.compactMap { name, id in targets[id].map { Sheet(name: name, id: $0) } }
        guard !available.isEmpty, Set(available.map(\.id)).count == available.count else { throw WorkbookPreviewError.unsupported }
        var values: [String] = [], value = ""
        if zip.has("xl/sharedStrings.xml") {
            try WorkbookXML.parse(zip.part("xl/sharedStrings.xml", limit: 2 * 1024 * 1024),
                start: { path, _ in if path == ["sst", "si"] { value = "" } },
                text: { path, fragment in
                    if path == ["sst", "si", "t"] || path == ["sst", "si", "r", "t"] {
                        value.append(contentsOf: fragment.prefix(max(0, 4096 - value.count)))
                    }
                }, end: { path in
                    guard path == ["sst", "si"] else { return }
                    guard values.count < 32_768 else { throw WorkbookPreviewError.unsupported }
                    values.append(value)
                })
        }
        sheets = available
        archive = zip
        shared = values
    }

    func table(_ sheet: Sheet) throws -> PreviewTable {
        guard sheets.contains(where: { $0.id == sheet.id }) else { throw WorkbookPreviewError.unsupported }
        let maximumRows = 100, maximumColumns = 24
        var rows: [[String]] = [], row = -1, column: Int?, nextColumn = 0, type = "", value = "", truncated = false
        try WorkbookXML.parse(archive.part(sheet.id, limit: 3 * 1024 * 1024),
            start: { path, attrs in
                if path == ["worksheet", "sheetData", "row"] {
                    let parsed = attrs["r"].flatMap(Int.init)
                    row = parsed.map { $0 > 0 ? $0 - 1 : maximumRows } ?? (row < Int.max ? row + 1 : row)
                    nextColumn = 0
                    if row >= maximumRows { truncated = true }
                } else if path == ["worksheet", "sheetData", "row", "c"] {
                    column = attrs["r"].flatMap(Self.column) ?? nextColumn
                    if let column { nextColumn = column + 1; truncated = truncated || column >= maximumColumns }
                    type = attrs["t"] ?? ""; value = ""
                }
            }, text: { path, fragment in
                guard (0..<maximumRows).contains(row), let column, (0..<maximumColumns).contains(column) else { return }
                if path == ["worksheet", "sheetData", "row", "c", "v"] ||
                   path == ["worksheet", "sheetData", "row", "c", "is", "t"] ||
                   path == ["worksheet", "sheetData", "row", "c", "is", "r", "t"] {
                    let left = max(0, 4096 - value.count)
                    truncated = truncated || fragment.count > left
                    value.append(contentsOf: fragment.prefix(left))
                }
            }, end: { path in
                guard path == ["worksheet", "sheetData", "row", "c"],
                      (0..<maximumRows).contains(row), let column, (0..<maximumColumns).contains(column) else { return }
                if type == "s" {
                    guard let index = Int(value), shared.indices.contains(index) else { throw WorkbookPreviewError.unsupported }
                    value = shared[index]
                } else if type == "b" {
                    value = value == "1" ? "TRUE" : value == "0" ? "FALSE" : value
                }
                while rows.count <= row { rows.append([]) }
                while rows[row].count <= column { rows[row].append("") }
                rows[row][column] = value
            })
        return PreviewTable(rows: rows, truncated: truncated)
    }

    private static func column(_ address: String) -> Int? {
        var column = 0
        for code in address.utf8 {
            if (65...90).contains(code) { column = column * 26 + Int(code - 64) }
            else { break }
            if column > 16_384 { return 16_384 }
        }
        return column > 0 ? column - 1 : nil
    }
}

private enum WorkbookPreviewError: Error { case unsupported }

private final class WorkbookXML: NSObject, XMLParserDelegate {
    var path: [String] = []
    var failure: Error?
    let start: ([String], [String: String]) throws -> Void
    let text: ([String], String) throws -> Void
    let end: ([String]) throws -> Void

    static func parse(_ data: Data, start: @escaping ([String], [String: String]) throws -> Void,
                      text: @escaping ([String], String) throws -> Void = { _, _ in },
                      end: @escaping ([String]) throws -> Void = { _ in }) throws {
        try Task.checkCancellation()
        guard let source = String(data: data, encoding: .utf8), !source.utf8.contains(0),
              source.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil,
              source.range(of: "<!ENTITY", options: .caseInsensitive) == nil else { throw WorkbookPreviewError.unsupported }
        let receiver = WorkbookXML(start: start, text: text, end: end)
        let parser = XMLParser(data: data)
        parser.delegate = receiver
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        let completed = parser.parse()
        if let error = receiver.failure { throw error }
        guard completed else { throw WorkbookPreviewError.unsupported }
    }

    init(start: @escaping ([String], [String: String]) throws -> Void,
         text: @escaping ([String], String) throws -> Void, end: @escaping ([String]) throws -> Void) {
        self.start = start; self.text = text; self.end = end
    }
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String]) {
        path.append(name.split(separator: ":").last.map(String.init) ?? name)
        perform(parser) {
            try Task.checkCancellation()
            guard path.count <= 40 else { throw WorkbookPreviewError.unsupported }
            try start(path, attributes)
        }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { perform(parser) { try text(path, string) } }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        perform(parser) { try end(path) }
        if !path.isEmpty { path.removeLast() }
    }
    private func perform(_ parser: XMLParser, _ body: () throws -> Void) {
        guard failure == nil else { return }
        do { try body() }
        catch { failure = error; parser.abortParsing() }
    }
}

/// Read only exact named ZIP parts in memory; never unpack a workbook to disk.
private struct WorkbookZip: Sendable {
    struct Entry: Sendable {
        let offset: Int
        let size: Int
        let compressed: Int
        let crc: UInt32
        let method: Int
    }
    let data: Data
    let entries: [String: Entry]

    init(_ data: Data) throws {
        guard (22...WorkbookPreview.compressedLimit).contains(data.count) else { throw WorkbookPreviewError.unsupported }
        let end = data.count - 22
        guard let eocd = stride(from: end, through: max(0, end - 65_535), by: -1).first(where: {
            data.zip32($0) == 0x0605_4b50 && $0 + 22 + data.zip16($0 + 20) == data.count
        }), data.zip16(eocd + 4) == 0, data.zip16(eocd + 6) == 0 else { throw WorkbookPreviewError.unsupported }
        let count = data.zip16(eocd + 10), start = Int(data.zip32(eocd + 16)), length = Int(data.zip32(eocd + 12))
        guard (1...1024).contains(count), count == data.zip16(eocd + 8),
              start <= eocd, length == eocd - start else { throw WorkbookPreviewError.unsupported }
        var entries: [String: Entry] = [:], index = start
        for _ in 0..<count {
            guard index <= eocd - 46, data.zip32(index) == 0x0201_4b50, data.zip16(index + 34) == 0 else { throw WorkbookPreviewError.unsupported }
            let nameSize = data.zip16(index + 28)
            let nameEnd = index + 46 + nameSize
            let next = nameEnd + data.zip16(index + 30) + data.zip16(index + 32)
            guard nameSize > 0, nameSize <= 512, next <= eocd, data.zip16(index + 8) & 1 == 0,
                  let name = String(data: data[(index + 46)..<nameEnd], encoding: .utf8) else { throw WorkbookPreviewError.unsupported }
            let entry = Entry(offset: Int(data.zip32(index + 42)), size: Int(data.zip32(index + 24)),
                compressed: Int(data.zip32(index + 20)), crc: data.zip32(index + 16), method: data.zip16(index + 10))
            guard entry.offset < start, entries.updateValue(entry, forKey: name) == nil else { throw WorkbookPreviewError.unsupported }
            index = next
        }
        self.data = data
        self.entries = entries
    }

    func has(_ name: String) -> Bool { entries[name] != nil }

    func part(_ name: String, limit: Int) throws -> Data {
        try Task.checkCancellation()
        guard let entry = entries[name], (1...limit).contains(entry.size), entry.compressed > 0,
              entry.compressed <= WorkbookPreview.compressedLimit,
              entry.offset <= data.count - 30, data.zip32(entry.offset) == 0x0403_4b50,
              data.zip16(entry.offset + 6) & 1 == 0, data.zip16(entry.offset + 8) == entry.method else {
            throw WorkbookPreviewError.unsupported
        }
        let nameStart = entry.offset + 30, nameEnd = nameStart + data.zip16(entry.offset + 26)
        let start = nameEnd + data.zip16(entry.offset + 28)
        guard start <= data.count - entry.compressed,
              data[nameStart..<nameEnd].elementsEqual(name.utf8) else { throw WorkbookPreviewError.unsupported }
        let output: Data
        let payload = data[start..<(start + entry.compressed)]
        if entry.method == 0 {
            guard payload.count == entry.size else { throw WorkbookPreviewError.unsupported }
            output = Data(payload)
        } else if entry.method == 8 {
            var expanded = Data(count: entry.size)
            let result = expanded.withUnsafeMutableBytes { out in
                payload.withUnsafeBytes { input in
                    var stream = z_stream()
                    guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return false }
                    defer { inflateEnd(&stream) }
                    stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
                    stream.avail_in = UInt32(input.count)
                    stream.next_out = out.bindMemory(to: UInt8.self).baseAddress
                    stream.avail_out = UInt32(out.count)
                    return inflate(&stream, Z_FINISH) == Z_STREAM_END && stream.total_out == out.count && stream.avail_in == 0
                }
            }
            guard result else { throw WorkbookPreviewError.unsupported }
            output = expanded
        } else { throw WorkbookPreviewError.unsupported }
        let crc = output.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32($0.count)) }
        guard crc == entry.crc else { throw WorkbookPreviewError.unsupported }
        return output
    }
}

private extension Data {
    func zip16(_ offset: Int) -> Int {
        withUnsafeBytes { Int(UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self))) }
    }
    func zip32(_ offset: Int) -> UInt32 {
        withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }
}
