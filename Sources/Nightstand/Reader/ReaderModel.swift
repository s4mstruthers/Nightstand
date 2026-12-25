import Foundation
import Observation

/// A place to go to in a book: a chapter (or PDF page), and where in it.
struct ReaderPlace: Hashable, Sendable {
    enum Target: Hashable, Sendable {
        case start, end
        case offset(Int)
        case fragment(String)
        /// A passage, found by its words near where it is expected. `flash` marks it, as a search result is.
        case passage(text: String, start: Int, end: Int, flash: Bool)
    }

    var chapter: Int
    var target: Target = .start
}

/// Words selected on the page, ready to highlight.
struct ReaderSelection: Equatable, Sendable {
    /// One for each PDF page the selection covers; always one in other books.
    struct Passage: Equatable, Sendable {
        var chapter: Int
        var start: Int
        var end: Int
        var text: String
    }

    var passages: [Passage]
    /// Where it is on the page, in the view's points from its top left.
    var rect: CGRect

    var text: String { passages.map(\.text).joined(separator: " ") }
}

/// What every open book shares, whichever way its pages are shown: where the reader is, the way back, bookmarks,
/// highlights and notes, and keeping all of it with the book in the library. `WebReaderModel` and
/// `PDFReaderModel` show the pages.
@MainActor @Observable
class ReaderModel {
    struct ContentsItem: Identifiable, Hashable, Sendable {
        var id: Int
        var title: String
        var depth: Int
        var place: ReaderPlace
    }

    struct TappedHighlight: Equatable {
        var id: String
        var rect: CGRect
        /// Open with the cursor in the note.
        var editing = false
    }

    let bookID: UUID
    @ObservationIgnored let store: LibraryStore
    /// Called when the middle of the page is tapped and there is nothing open for the tap to close. On iPhone and
    /// iPad this shows and hides the controls.
    @ObservationIgnored var pageTapped: () -> Void = {}

    var contents: [ContentsItem] = []
    /// The table of contents entry the reader is in.
    var currentContents: Int?
    /// How far through the book, 0 to 1.
    var progress = 0.0
    /// "Page 3 of 12 in this chapter"
    var pageText = ""
    var chapterTitle: String?
    var selection: ReaderSelection?
    var tapped: TappedHighlight?
    var hits: [ReaderPublication.Hit] = []
    var isSearching = false
    /// Set when the last page is reached, to offer marking the book as finished.
    var reachedEnd = false
    /// How far the e-reader got, when it has been read further there since.
    var elsewhere: Double?
    /// Something went wrong showing the book.
    var problem: String?

    private(set) var history: [ReaderPlace] = []
    /// The chapter showing, and which of its characters are on the page.
    private(set) var shownChapter = 0
    private(set) var shownRange = 0..<1

    @ObservationIgnored private var unsaved = false
    @ObservationIgnored private var unsavedSeconds = 0.0
    @ObservationIgnored private var lastMove = Date()
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var searching: Task<Void, Never>?

    init(book: Book, store: LibraryStore) {
        bookID = book.id
        self.store = store
        if let date = book.lastRead, let place = book.reader?.place, let there = book.progress, book.status != .finished,
           date.timeIntervalSince(place.date) > 60, abs(there - place.progress) > 0.01 {
            elsewhere = there
        }
    }

    var book: Book? { store.book(bookID) }

    // MARK: For the subclasses

    /// Shows a place. Subclasses do the showing.
    func show(_ place: ReaderPlace) {}
    /// Turns to the next page (1) or the one before (-1).
    func turn(_ direction: Int) {}
    func place(at progress: Double) -> ReaderPlace { ReaderPlace(chapter: 0) }
    func find(_ query: String) async -> [ReaderPublication.Hit] { [] }
    /// Draws the highlights again after one was added, changed or removed.
    func highlightsChanged() {}
    func clearSelection() {}
    /// Gives the page the keyboard, so the arrow keys turn it.
    func focus() {}
    /// The first words on the page, for a bookmark's label.
    func excerpt() -> String { "" }
    func title(ofChapter chapter: Int) -> String? { nil }

    /// Subclasses report every page shown here.
    func arrived(chapter: Int, range: Range<Int>, progress: Double, atEnd: Bool, byReader: Bool) {
        shownChapter = chapter
        shownRange = range.isEmpty ? range.lowerBound..<range.lowerBound + 1 : range
        self.progress = progress
        guard byReader else { return }
        reachedEnd = atEnd
        elsewhere = nil

        // Time between two page turns is reading time, unless it is so long that the book was just left open.
        let now = Date(), spent = now.timeIntervalSince(lastMove)
        if spent < 300 { unsavedSeconds += spent }
        lastMove = now
        unsaved = true
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { self?.save() }
        }
    }

    // MARK: Keeping the place

    /// Writes the place and the time spent to the library.
    func save() {
        saving?.cancel()
        guard unsaved else { return }
        unsaved = false
        let now = Date(), seconds = Int(unsavedSeconds), progress = progress
        unsavedSeconds -= Double(seconds)
        store.modify([bookID]) { book in
            var record = book.reader ?? ReaderRecord()
            record.place = ReaderRecord.Place(chapter: shownChapter, offset: shownRange.lowerBound, progress: progress, date: now)
            record.seconds += seconds
            book.reader = record
            book.lastRead = now
            // Looking something up in a finished book doesn't make it less finished.
            if book.status != .finished { book.progress = progress }
            if book.status == .unread { book.setStatus(.reading, on: now) }
        }
    }

    func close() {
        searching?.cancel()
        save()
    }

    func finish() {
        save()
        store.modify([bookID]) {
            $0.setStatus(.finished)
            $0.progress = 1
        }
    }

    // MARK: Moving

    private var here: ReaderPlace { ReaderPlace(chapter: shownChapter, target: .offset(shownRange.lowerBound)) }
    var canGoBack: Bool { !history.isEmpty }

    /// Goes somewhere else in the book, remembering where from.
    func jump(to place: ReaderPlace) {
        if history.last != here { history.append(here) }
        if history.count > 50 { history.removeFirst() }
        tapped = nil
        show(place)
        focus()
    }

    func goBack() {
        guard let place = history.popLast() else { return }
        show(place)
        focus()
    }

    func jump(to highlight: Highlight) {
        guard let chapter = highlight.chapter else { return }
        jump(to: ReaderPlace(chapter: chapter, target: .passage(text: highlight.text ?? "", start: highlight.start ?? 0,
                                                               end: highlight.end ?? 0, flash: false)))
    }

    func jump(to hit: ReaderPublication.Hit) {
        jump(to: ReaderPlace(chapter: hit.chapter, target: .passage(text: hit.text, start: hit.start, end: hit.end, flash: true)))
    }

    // MARK: Searching

    func search(_ query: String) {
        searching?.cancel()
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else {
            hits = []
            isSearching = false
            return
        }
        isSearching = true
        searching = Task {
            // Waits for a pause in the typing.
            try? await Task.sleep(for: .seconds(0.25))
            if Task.isCancelled { return }
            let found = await find(query)
            if Task.isCancelled { return }
            hits = found
            isSearching = false
        }
    }

    // MARK: Bookmarks

    var bookmarks: [ReaderRecord.Bookmark] {
        (book?.reader?.bookmarks ?? []).sorted { ($0.chapter, $0.offset) < ($1.chapter, $1.offset) }
    }

    /// The bookmark on the page that is showing.
    var bookmarkHere: ReaderRecord.Bookmark? {
        bookmarks.first { $0.chapter == shownChapter && shownRange.contains($0.offset) }
    }

    func toggleBookmark() {
        if let bookmark = bookmarkHere { remove(bookmark); return }
        let bookmark = ReaderRecord.Bookmark(chapter: shownChapter, offset: shownRange.lowerBound, progress: progress,
                                             title: chapterTitle ?? "", excerpt: excerpt(), date: Date())
        changeRecord { $0.bookmarks.append(bookmark) }
    }

    func remove(_ bookmark: ReaderRecord.Bookmark) {
        changeRecord { $0.bookmarks.removeAll { $0.id == bookmark.id } }
    }

    func jump(to bookmark: ReaderRecord.Bookmark) {
        jump(to: ReaderPlace(chapter: bookmark.chapter, target: .offset(bookmark.offset)))
    }

    private func changeRecord(_ change: (inout ReaderRecord) -> Void) {
        store.modify([bookID]) { book in
            var record = book.reader ?? ReaderRecord()
            change(&record)
            book.reader = record
        }
    }

    // MARK: Highlights

    /// The highlights made here, in the order of the book. Those synced from an e-reader have no place in this
    /// file, so they stay in the book's details.
    var highlights: [Highlight] {
        (book?.highlights ?? []).filter(\.isFromReader)
            .sorted { ($0.chapter ?? 0, $0.start ?? 0) < ($1.chapter ?? 0, $1.start ?? 0) }
    }

    @discardableResult
    func highlightSelection(_ color: HighlightColor, addingNote: Bool = false) -> [Highlight] {
        guard let selection else { return [] }
        let made = selection.passages.map {
            Highlight.made(text: $0.text, chapter: $0.chapter, start: $0.start, end: $0.end, color: color)
        }
        store.modify([bookID]) { $0.highlights = ($0.highlights ?? []) + made }
        self.selection = nil
        clearSelection()
        highlightsChanged()
        if addingNote, let first = made.first { tapped = TappedHighlight(id: first.id, rect: selection.rect, editing: true) }
        return made
    }

    func highlight(_ id: String) -> Highlight? { book?.highlights?.first { $0.id == id } }

    func setColor(_ color: HighlightColor, of id: String) { change(id) { $0.color = color.rawValue } }

    func setNote(_ note: String, of id: String) {
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard highlight(id)?.note ?? "" != note else { return }
        change(id) { $0.note = note.isEmpty ? nil : note }
    }

    func removeHighlight(_ id: String) {
        if tapped?.id == id { tapped = nil }
        store.modify([bookID]) { book in
            book.highlights?.removeAll { $0.id == id }
            if book.highlights?.isEmpty == true { book.highlights = nil }
        }
        highlightsChanged()
    }

    private func change(_ id: String, _ change: (inout Highlight) -> Void) {
        store.modify([bookID]) { book in
            guard let index = book.highlights?.firstIndex(where: { $0.id == id }) else { return }
            change(&book.highlights![index])
        }
        highlightsChanged()
    }
}
