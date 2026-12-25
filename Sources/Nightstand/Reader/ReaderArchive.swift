import Compression
import Foundation

/// Reads files out of a zip archive (an EPUB or a comic) without unpacking it or running another program, so it
/// works wherever Foundation does. The archive is mapped, not loaded, so opening a large comic costs little.
struct ReaderArchive: Sendable {
    enum Failure: LocalizedError {
        case notAnArchive, damaged(String)
        var errorDescription: String? {
            switch self {
            case .notAnArchive: "The book's file is damaged or isn't the format its name says."
            case .damaged(let name): "A part of the book is damaged (\(name))."
            }
        }
    }

    private struct Entry: Sendable {
        var method: Int
        var compressedSize: Int
        var size: Int
        var header: Int
    }

    /// The names of the files inside, in the order the archive lists them.
    let paths: [String]
    private let data: Data
    private let entries: [String: Entry]
    /// Names in lower case, for books whose links don't match the case of their files.
    private let loose: [String: String]

    /// Nothing in a book is anywhere near this large; an entry that claims to be is not worth trusting.
    private static let largest = 400 * 1024 * 1024

    init(_ url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .mappedIfSafe))
    }

    init(data: Data) throws {
        guard data.count >= 22 else { throw Failure.notAnArchive }
        // The directory of files is at the end, found through a record that a comment may follow.
        var end = data.count - 22
        let earliest = max(0, end - 65_536)
        while end >= earliest, Self.u32(data, end) != 0x0605_4b50 { end -= 1 }
        guard end >= earliest else { throw Failure.notAnArchive }

        let count = Self.u16(data, end + 10)
        var position = Self.u32(data, end + 16)
        var paths: [String] = [], entries: [String: Entry] = [:], loose: [String: String] = [:]
        for _ in 0..<count {
            guard position + 46 <= data.count, Self.u32(data, position) == 0x0201_4b50 else { break }
            let nameLength = Self.u16(data, position + 28)
            let next = position + 46 + nameLength + Self.u16(data, position + 30) + Self.u16(data, position + 32)
            guard position + 46 + nameLength <= data.count else { break }
            let bytes = data.subdata(in: position + 46..<position + 46 + nameLength)
            let name = String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .isoLatin1) ?? ""
            if !name.isEmpty, !name.hasSuffix("/") {
                if entries[name] == nil { paths.append(name) }
                entries[name] = Entry(method: Self.u16(data, position + 10),
                                      compressedSize: Self.u32(data, position + 20),
                                      size: Self.u32(data, position + 24), header: Self.u32(data, position + 42))
                loose[name.lowercased()] = name
            }
            position = next
        }
        guard !entries.isEmpty else { throw Failure.notAnArchive }
        self.data = data
        self.paths = paths
        self.entries = entries
        self.loose = loose
    }

    /// The file's own name for a path, whatever case the path is written in; nil when there is no such file.
    func name(for path: String) -> String? {
        entries[path] != nil ? path : loose[path.lowercased()]
    }

    func contents(of path: String) throws -> Data {
        guard let name = name(for: path), let entry = entries[name] else { throw Failure.damaged(path) }
        guard entry.header + 30 <= data.count, Self.u32(data, entry.header) == 0x0403_4b50,
              entry.size <= Self.largest else { throw Failure.damaged(path) }
        let start = entry.header + 30 + Self.u16(data, entry.header + 26) + Self.u16(data, entry.header + 28)
        guard start + entry.compressedSize <= data.count else { throw Failure.damaged(path) }
        let packed = data.subdata(in: start..<start + entry.compressedSize)
        switch entry.method {
        case 0:
            return packed
        case 8:
            guard entry.size > 0 else { return Data() }
            var result = Data(count: entry.size)
            let written = result.withUnsafeMutableBytes { output -> Int in
                packed.withUnsafeBytes { input -> Int in
                    guard let to = output.bindMemory(to: UInt8.self).baseAddress,
                          let from = input.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(to, entry.size, from, packed.count, nil, COMPRESSION_ZLIB)
                }
            }
            guard written == entry.size else { throw Failure.damaged(path) }
            return result
        default:
            throw Failure.damaged(path)
        }
    }

    private static func u16(_ data: Data, _ offset: Int) -> Int {
        guard offset >= 0, offset + 2 <= data.count else { return 0 }
        let at = data.startIndex + offset
        return Int(data[at]) | Int(data[at + 1]) << 8
    }

    private static func u32(_ data: Data, _ offset: Int) -> Int {
        u16(data, offset) | u16(data, offset + 2) << 16
    }
}
