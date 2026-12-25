import Foundation

/// Brings books over from another Nightstand library folder, such as the Mac's on an iPhone or iPad.
extension LibraryStore {
    /// Whether a folder is a Nightstand library.
    nonisolated static func isLibrary(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: LibraryIndex.url(in: folder).path)
    }

    /// Copies in every book this library doesn't have yet, with its file, cover, ratings, notes and reading
    /// history, and adds what's missing from the wishlist and shelves. Books already here are left as they are,
    /// and nothing in the other library changes, so this can be run again to pick up new books.
    func importLibrary(from source: URL) async {
        activity.set("Reading library…")
        let loaded = await Task.detached { () -> (books: [Book], companion: Companion)? in
            Coordinated.download(LibraryIndex.url(in: source))
            Coordinated.download(CompanionIndex.url(in: source))
            guard let books = try? LibraryIndex.load(from: source) else { return nil }
            return (books, CompanionIndex.load(from: source))
        }.value
        guard let loaded else {
            activity.flash("Couldn't read that library", detail: "Its library.json is missing or damaged.")
            return
        }

        let known = Set(books.map(\.id))
        let incoming = loaded.books.filter { !known.contains($0.id) }
        var added = 0, failed = 0
        for (index, book) in incoming.enumerated() {
            activity.set("Copying books…", detail: book.title, progress: Double(index) / Double(incoming.count))
            let from = source.appending(path: "Books/\(book.id.uuidString)"), to = folder(for: book)
            let copied: Book? = await Task.detached(priority: .userInitiated) {
                do {
                    return try Self.copyFiles(of: book, from: from, to: to)
                } catch {
                    try? FileManager.default.removeItem(at: to)
                    return nil
                }
            }.value
            if let copied {
                addWithoutFiles([copied])
                added += 1
            } else {
                failed += 1
            }
        }

        var merged = companion
        merged.merge(loaded.companion)
        companion = merged
        saveNow()

        var notes: [String] = []
        if loaded.books.count > incoming.count { notes.append("\(loaded.books.count - incoming.count) already here") }
        if failed > 0 { notes.append("\(failed) couldn't be copied") }
        activity.flash("Added \(added) book\(added == 1 ? "" : "s")",
                       detail: notes.isEmpty ? nil : notes.joined(separator: " · "))
    }

    /// Copies one book's file and cover. A cover that can't be copied is left out; a book file that can't is an
    /// error, so the book is tried again next time rather than listed without its file.
    nonisolated private static func copyFiles(of book: Book, from: URL, to: URL) throws -> Book {
        var book = book
        let fm = FileManager.default
        try fm.createDirectory(at: to, withIntermediateDirectories: true)
        func copy(_ name: String) throws {
            let source = from.appending(path: name), destination = to.appending(path: name)
            Coordinated.download(source)
            try? fm.removeItem(at: destination)
            try fm.copyContents(of: source, to: destination)
        }
        if book.hasFile { try copy(book.fileName) }
        if book.hasCover, (try? copy("cover.jpg")) == nil { book.hasCover = false }
        return book
    }
}

/// Files in iCloud Drive may not be on this device yet.
enum Coordinated {
    /// Waits until the file is here. Does nothing for a file that isn't in a cloud folder.
    static func download(_ url: URL) {
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { _ in }
    }
}

extension Companion {
    /// Adds what another library's companion has and this one lacks. Nothing already set here is replaced.
    mutating func merge(_ other: Companion) {
        if taste.isEmpty { taste = other.taste }
        yearlyGoal = yearlyGoal ?? other.yearlyGoal
        let wishes = Set(recommendations.map(\.id))
        recommendations += other.recommendations.filter { !wishes.contains($0.id) }
        let known = Set(shelves.map(\.id))
        shelves += other.shelves.filter { !known.contains($0.id) }
        skipped.merge(other.skipped) { $0.union($1) }
    }
}
