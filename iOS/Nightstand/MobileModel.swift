import SwiftUI
import UniformTypeIdentifiers

/// The app's main pages: tabs on iPhone, the top of the sidebar on iPad.
enum AppPage: String, Hashable {
    case home, library, discover, settings
}

/// Which books the library is showing.
enum LibraryFilter: Hashable {
    case all, favourites
    case status(ReadingStatus)
    case shelf(UUID)
    case series(String)
    case author(String)
    case tag(String)
}

/// What the file picker was opened for.
enum ImportKind: Identifiable {
    case books, folder, goodreads

    var id: Self { self }

    var types: [UTType] {
        switch self {
        case .books: Ingest.supportedExtensions.sorted().compactMap { UTType(filenameExtension: $0) } + [.epub, .font]
        case .folder: [.folder]
        case .goodreads: [.commaSeparatedText]
        }
    }
}

/// A book being read, and the highlight to open it at.
struct OpenBook: Identifiable, Equatable {
    let id: UUID
    var highlight: Highlight?
}

/// Window state, and the actions the pages share.
@MainActor @Observable
final class MobileModel {
    let activity: ActivityCenter
    let store: LibraryStore

    /// Kept between launches, so the app opens where you left it.
    var page = AppPage(rawValue: UserDefaults.standard.string(forKey: "page") ?? "") ?? .home {
        didSet { UserDefaults.standard.set(page.rawValue, forKey: "page") }
    }
    var filter: LibraryFilter = .all
    /// The books opened on top of the current page.
    var path: [UUID] = []
    var search = ""
    var sort = BookSort(rawValue: UserDefaults.standard.string(forKey: "sort") ?? "") ?? .recent {
        didSet { UserDefaults.standard.set(sort.rawValue, forKey: "sort") }
    }
    /// The book open in the reader, which covers everything else.
    var reading: OpenBook?
    /// Set to open the file picker.
    var importing: ImportKind?
    /// A Goodreads export waiting for a choice about the books that aren't in the library.
    var goodreadsPlan: Goodreads.Plan?
    /// Books being looked up online.
    private(set) var lookingUp: Set<UUID> = []

    init() {
        let activity = ActivityCenter()
        self.activity = activity
        store = LibraryStore(activity: activity)
        #if DEBUG
        // `-openBook <id>` opens straight to a book, for screenshots.
        if let id = UserDefaults.standard.string(forKey: "openBook").flatMap(UUID.init(uuidString:)) {
            path = [id]
            if UserDefaults.standard.bool(forKey: "openReader") { reading = OpenBook(id: id) }
        }
        #endif
    }

    // MARK: Library

    var visibleBooks: [Book] {
        var books = store.books
        switch filter {
        case .all: break
        case .favourites: books = books.filter(\.isFavourite)
        case .status(let status): books = books.filter { $0.status == status }
        case .shelf(let id):
            if let shelf = store.companion.shelves.first(where: { $0.id == id }) { books = books.filter(shelf.matches) }
        case .series(let name):
            let key = SeriesList.key(name)
            books = books.filter { SeriesList.key($0.series) == key }
        case .author(let name): books = books.filter { $0.authors.contains(name) }
        case .tag(let name): books = books.filter { $0.tags.contains(name) }
        }
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        if !query.isEmpty { books = books.filter { $0.searchText.contains(query) } }
        if case .series = filter { return BookSort.series.apply(books) }
        return sort.apply(books)
    }

    var filterTitle: String {
        switch filter {
        case .all: "All Books"
        case .favourites: "Favourites"
        case .status(let status): status.label
        case .shelf(let id): store.companion.shelves.first { $0.id == id }?.name ?? "Shelf"
        case .series(let name), .author(let name), .tag(let name): name
        }
    }

    /// Goes to the library showing only those books.
    func show(_ filter: LibraryFilter) {
        search = ""
        path = []
        self.filter = filter
        page = .library
    }

    /// Opens a book's details in the library.
    func showInLibrary(_ book: Book) {
        show(.all)
        path = [book.id]
    }

    // MARK: Reading

    /// Whether the reader can show the book. The Mac converts other formats with Calibre, which iOS doesn't have.
    static func canRead(_ book: Book) -> Bool {
        book.hasFile && [.epub, .kepub, .pdf, .txt, .fb2, .cbz].contains(book.format)
    }

    func read(_ book: Book, at highlight: Highlight? = nil) {
        reading = OpenBook(id: book.id, highlight: highlight)
    }

    // MARK: Adding books

    /// Adds whatever was picked, opened or dropped: books, folders of books, a Nightstand or Calibre library
    /// folder, or a Goodreads export.
    func add(_ urls: [URL]) {
        Task {
            // Files outside the app's own folder can only be read between these two calls.
            let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
            defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }

            var files: [URL] = []
            for url in urls {
                if LibraryStore.isLibrary(url) {
                    await store.importLibrary(from: url)
                } else if FileManager.default.fileExists(atPath: url.appending(path: "metadata.db").path) {
                    await store.importCalibre(from: url)
                } else if url.pathExtension.lowercased() == "csv" {
                    await planGoodreads(url)
                } else {
                    files.append(url)
                }
            }
            if !files.isEmpty { await store.importFiles(files) }
            // Other apps leave copies in the Inbox; the library has its own now.
            for url in urls where url.deletingLastPathComponent().lastPathComponent == "Inbox" {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private func planGoodreads(_ url: URL) async {
        guard let plan = await store.planGoodreadsImport(from: url) else { return }
        if plan.missingRead.isEmpty, plan.missingToRead.isEmpty {
            store.importGoodreads(plan, addMissing: false)
        } else {
            goodreadsPlan = plan
        }
    }

    // MARK: Details from the web

    /// Fills in what the book is missing from the online catalogues, and its Goodreads rating and series.
    /// Nothing already there is replaced.
    func fillInDetails(for id: UUID) {
        guard let book = store.book(id), lookingUp.insert(id).inserted else { return }
        activity.set("Getting details online…", detail: book.title)
        Task {
            defer { lookingUp.remove(id) }
            async let details = MetadataLookup.details(title: book.title, authors: book.authors)
            async let goodreads = try? GoodreadsLookup.find(title: book.title, authors: book.authors)
            let (found, match) = await (details, goodreads)
            let before = store.book(id)
            store.modify([id]) { book in
                if let match { book.apply(match) }
                guard let found else { return }
                book.detailsChecked = Date()
                func fill(_ field: WritableKeyPath<Book, String?>, _ value: String?) {
                    if (book[keyPath: field] ?? "").isEmpty, let value, !value.isEmpty { book[keyPath: field] = value }
                }
                fill(\.summary, found.summary)
                fill(\.publisher, found.publisher)
                fill(\.published, found.published)
                fill(\.isbn, found.isbn)
                if book.tags.isEmpty { book.tags = found.tags }
            }
            if store.book(id)?.hasCover == false, let url = found?.coverURL, let data = await MetadataLookup.download(url) {
                store.setCover(data, for: id)
            }
            if found == nil, match == nil {
                activity.flash("Couldn't reach the book catalogues", detail: "Check your internet connection.")
            } else {
                var after = store.book(id)
                // When it was looked up isn't news.
                after?.detailsChecked = before?.detailsChecked
                after?.goodreadsChecked = before?.goodreadsChecked
                activity.flash(after == before ? "No new details found" : "Filled in details for “\(book.title)”")
            }
        }
    }

    // MARK: Wishlist

    var wishlist: [Recommendation] { store.companion.recommendations.filter { $0.state == .saved } }
    var suggestions: [Recommendation] { store.companion.recommendations.filter { $0.state == .new } }

    func ownedBook(title: String, authors: [String]) -> Book? {
        Insights.ownedBook(title: title, authors: authors, in: store.books)
    }

    func isWished(title: String) -> Bool {
        wishlist.contains { Insights.normalize($0.title) == Insights.normalize(title) }
    }

    func wish(for candidate: MetadataLookup.Candidate) {
        withAnimation(.snappy) {
            let title = Insights.normalize(candidate.title)
            store.companion.recommendations.removeAll { Insights.normalize($0.title) == title }
            store.companion.recommendations.insert(Recommendation(candidate), at: 0)
        }
    }

    func set(_ state: Recommendation.State, for id: UUID) {
        withAnimation(.snappy) {
            guard let index = store.companion.recommendations.firstIndex(where: { $0.id == id }) else { return }
            store.companion.recommendations[index].state = state
        }
    }

    // MARK: Files

    /// A copy of the book's file under its own title, for other apps: in the library every file is called "book".
    nonisolated static func shareableCopy(of book: Book, at file: URL) -> URL? {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Share/\(book.id.uuidString)")
        // A KEPUB is a valid EPUB, and other apps only know it as one.
        let ending = book.format == .kepub ? "epub" : book.format.fileExtension
        let copy = folder.appending(path: "\(BookBuilder.outputName(for: book)).\(ending)")
        do {
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: file, to: copy)
            return copy
        } catch {
            return nil
        }
    }
}
