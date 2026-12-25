import Compression
import Foundation

/// Reads files out of a zip archive without unpacking it. The Mac app uses the zip tools that come with macOS;
/// iPhone and iPad have none, so books are read with this there.
struct ZipArchive {
    struct Unreadable: LocalizedError {
        var errorDescription: String? { "This file is damaged or is not a zip archive." }
    }

    private struct Entry {
        var method: Int
        var compressedSize: Int
        var size: Int
        var headerOffset: Int
    }

    /// Paths of the files inside, in the order the archive lists them.
    let names: [String]
    private let data: Data
    private let entries: [String: Entry]

    /// The most one file may unpack to, so a hostile archive can't use up the memory.
    private static let largestEntry = 512 * 1024 * 1024

    init(url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .mappedIfSafe))
    }

    init(data: Data) throws {
        // Offsets below count from zero, which a slice's own indices need not.
        let data = data.startIndex == 0 ? data : Data(data)
        guard let end = Self.endOfDirectory(in: data),
              var count = data.littleEndian(at: end + 10, bytes: 2),
              var offset = data.littleEndian(at: end + 16, bytes: 4) else { throw Unreadable() }

        // Archives with very many files or over 4 GB keep the real numbers in a second, zip64 record.
        if count == 0xFFFF || offset == 0xFFFF_FFFF,
           data.littleEndian(at: end - 20, bytes: 4) == 0x0706_4B50,
           let record = data.littleEndian(at: end - 12, bytes: 8),
           data.littleEndian(at: record, bytes: 4) == 0x0606_4B50,
           let realCount = data.littleEndian(at: record + 32, bytes: 8),
           let realOffset = data.littleEndian(at: record + 48, bytes: 8) {
            count = realCount
            offset = realOffset
        }

        var names: [String] = []
        var entries: [String: Entry] = [:]
        for _ in 0..<count {
            guard data.littleEndian(at: offset, bytes: 4) == 0x0201_4B50,
                  let method = data.littleEndian(at: offset + 10, bytes: 2),
                  let compressedSize = data.littleEndian(at: offset + 20, bytes: 4),
                  let size = data.littleEndian(at: offset + 24, bytes: 4),
                  let nameLength = data.littleEndian(at: offset + 28, bytes: 2),
                  let extraLength = data.littleEndian(at: offset + 30, bytes: 2),
                  let commentLength = data.littleEndian(at: offset + 32, bytes: 2),
                  let headerOffset = data.littleEndian(at: offset + 42, bytes: 4),
                  offset + 46 + nameLength <= data.count else { throw Unreadable() }
            let bytes = data.subdata(in: (offset + 46)..<(offset + 46 + nameLength))
            let name = String(data: bytes, encoding: .utf8) ?? String(decoding: bytes, as: UTF8.self)
            if !name.hasSuffix("/") {
                if entries[name] == nil { names.append(name) }
                entries[name] = Entry(method: method, compressedSize: compressedSize, size: size,
                                      headerOffset: headerOffset)
            }
            offset += 46 + nameLength + extraLength + commentLength
        }
        self.data = data
        self.names = names
        self.entries = entries
    }

    /// The contents of one file, or nil when the archive has no file at that path.
    func contents(of path: String) throws -> Data? {
        guard let entry = entries[path] else { return nil }
        guard entry.size <= Self.largestEntry,
              data.littleEndian(at: entry.headerOffset, bytes: 4) == 0x0403_4B50,
              let nameLength = data.littleEndian(at: entry.headerOffset + 26, bytes: 2),
              let extraLength = data.littleEndian(at: entry.headerOffset + 28, bytes: 2) else { throw Unreadable() }
        let start = entry.headerOffset + 30 + nameLength + extraLength
        guard start + entry.compressedSize <= data.count else { throw Unreadable() }
        let packed = data.subdata(in: start..<(start + entry.compressedSize))
        switch entry.method {
        case 0: return packed
        case 8: return try Self.inflate(packed, size: entry.size)
        default: throw Unreadable()
        }
    }

    private static func inflate(_ packed: Data, size: Int) throws -> Data {
        guard size > 0 else { return Data() }
        var output = Data(count: size)
        let written = output.withUnsafeMutableBytes { target in
            packed.withUnsafeBytes { source -> Int in
                guard let to = target.bindMemory(to: UInt8.self).baseAddress,
                      let from = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                // Apple's name for plain DEFLATE data, which is what zip files hold.
                return compression_decode_buffer(to, size, from, packed.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw Unreadable() }
        return output
    }

    /// Where the closing record starts. It is the last thing in the file, except for a comment of up to 64 KB.
    private static func endOfDirectory(in data: Data) -> Int? {
        var offset = data.count - 22
        let earliest = max(0, offset - 0xFFFF)
        while offset >= earliest {
            if data.littleEndian(at: offset, bytes: 4) == 0x0605_4B50 { return offset }
            offset -= 1
        }
        return nil
    }
}

private extension Data {
    /// An unsigned number stored lowest byte first, or nil when it would run past the end.
    func littleEndian(at offset: Int, bytes: Int) -> Int? {
        guard offset >= 0, offset <= count - bytes else { return nil }
        var value: UInt64 = 0
        for index in (0..<bytes).reversed() { value = value << 8 | UInt64(self[offset + index]) }
        return Int(exactly: value)
    }
}
