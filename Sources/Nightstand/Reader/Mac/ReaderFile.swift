import Foundation

/// Finds a form of a book's file that the reader can show, converting it first where that is needed.
/// Converted copies are kept in the caches folder, so a book is only converted once.
enum ReaderFile {
    enum Opened {
        case publication(ReaderPublication)
        case pdf(URL)
    }

    struct NeedsCalibre: LocalizedError {
        let format: BookFormat
        var errorDescription: String? {
            "\(format.label) books are converted with Calibre before they can be shown. Install Calibre (it's free, "
                + "from calibre-ebook.com), then open the book again."
        }
    }

    /// Whether Nightstand reads this format itself, with or without converting it first.
    static func canRead(_ format: BookFormat) -> Bool { format != .djvu }

    static var cache: URL {
        URL.cachesDirectory.appending(path: "io.github.s4mstruthers.Nightstand/Reader")
    }

    static func open(_ book: Book, at url: URL) throws -> Opened {
        switch book.format {
        case .pdf:
            return .pdf(url)
        case .epub, .kepub, .fb2, .txt:
            return .publication(try ReaderPublication.open(url, format: book.format))
        case .cbz, .cbr:
            // Comics are often named for the wrong kind of archive, so what is inside decides.
            if let comic = try? ReaderPublication.open(url, format: .cbz) { return .publication(comic) }
            let copy = try converted(book, url, to: "cbz", with: unpackComic)
            return .publication(try ReaderPublication.open(copy, format: .cbz))
        case .mobi, .azw, .azw3:
            let copy = try converted(book, url, to: "epub") { input, output in
                guard CalibreConverter.executable != nil else { throw NeedsCalibre(format: book.format) }
                try CalibreConverter.convert(input, to: output)
            }
            return .publication(try ReaderPublication.open(copy, format: .epub))
        case .djvu:
            throw ReaderPublication.Failure.unsupported(book.format.label)
        }
    }

    private static func converted(_ book: Book, _ url: URL, to type: String, with convert: (URL, URL) throws -> Void) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        // Named for the file's size too, so a replaced file is converted again.
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let result = cache.appending(path: "\(book.id.uuidString)-\(size).\(type)")
        if fm.fileExists(atPath: result.path) { return result }
        // Made beside its final name and moved there when complete, so a stopped conversion leaves nothing behind.
        let partial = cache.appending(path: "\(UUID().uuidString).\(type)")
        defer { try? fm.removeItem(at: partial) }
        try convert(url, partial)
        try? fm.removeItem(at: result)
        try fm.moveItem(at: partial, to: result)
        return result
    }

    /// The `tar` that comes with macOS also reads RAR archives, which is what a CBR is.
    private static func unpackComic(_ input: URL, _ output: URL) throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "nightstand-comic-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        try Shell.run("/usr/bin/tar", ["-xf", input.path, "-C", folder.path])
        try Shell.run("/usr/bin/zip", ["-Xr0Dq", output.path, "."], cwd: folder)
    }
}
