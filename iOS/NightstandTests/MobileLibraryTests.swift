import PDFKit
import XCTest
@testable import Nightstand

/// Checks that the library code shared with the Mac works on iPhone and iPad, where the Mac's zip tools and
/// XML parser don't exist.
final class MobileLibraryTests: XCTestCase {
    private var work: URL!

    /// A small EPUB: a title with an ampersand, a series, and a cover whose path has a space in it.
    private static let epub = """
    UEsDBBQAAAAAAAAAIVxvYassFAAAABQAAAAIAAAAbWltZXR5cGVhcHBsaWNhdGlvbi9lcHViK3ppcFBLAwQUAAAACAAAACFcHgvXyZkAAADdAA
    AAFgAAAE1FVEEtSU5GL2NvbnRhaW5lci54bWxVjsEOwiAQRH+l4Wpa9EoAExPPmvgFK90qEXYJUKN/L3qoeptk5s2M3j5i6O6Yi2cyYjOsxdZq
    x1TBE+Z/p2tZKkbMmRRD8UURRCyqOsUJaWQ3R6SqPjG1lAirM3OdfMDyld00h9AnqFcjDvvd8STfQMMHTpPoIo4e+vpMaASkFLyD2o5IxnMqDX
    M3uOCqLQlptfzpl8uufQFQSwMEFAAAAAgAAAAhXLaE3165AQAAWgMAABEAAABPRUJQUy9jb250ZW50Lm9wZoWTT4/bIBDFvwpCai5VTJLLbpPY
    q91DpV56SaUeqwmM7elizMK4Sb99gfzdHlqfGN6bH/DA26fjYMUvDJFGV8tltZACnR4Nua6WE7fzR/nUbD3oV+hQJLOLteyZ/Vqpw+FQkfFtNY
    ZOrRaLBzX6Vt5oq0ybHL1NOCeDjqklDLUkI5vtgAwGGE7MtdFXrJ+CLUijFVocUmNUy2qp5NmbVvnPHpqt0WsmttjswLKYweA3YscQ4lZdpWzS
    AYHHIFLXOowWawkTy+bZgPgeiDEU/9lVOiy4bkphNOiKdq2zGKf9T9TcfCbNKYNiuMxl3WDUgXzWmpnljZ91vHkWebjPw5Yc5kKVSuzH8bUqdT
    EW3D0iI2/JCjIl3HKYqPsUXS2/7F6+yubTw+Pi8i0L5tZ2ugvhINs1WNoHXEcMhFEKPTpOxlp+61HsoAOp/uH/Qc7g8a5r9bd9TK/jTtdZV5e3
    kKzgqMWYwkrZD+VAWoo+YLpxGlLKURXEh9UCAlfedVIMaAjm/Nvj2aPytLpH9MsLJA2rY8+Dfd8H3lvSkENVRf6Yntppb9cdRZ8u50RNqAS+AI
    vvrKrzr9L8AVBLAwQUAAAACAAAACFcHzSo614AAAB3AAAADwAAAE9FQlBTL2NoMS54aHRtbCWMSwqAMAwFryIeoEFcVWLW7jyDYrBC+kED1dvb
    0tUbmOGhUy/d6yU8c+9U0wSQczZ5NPE+YbDWwlubntDxdhDqpcK0BkZoiNDEHo+vRENzZTHRwiLRIKRSNQ/1jH5QSwMEFAAAAAAAAAAhXF7QCu
    JXAAAAVwAAABoAAABPRUJQUy9pbWFnZXMvY292ZXIgYXJ0LnBuZ4lQTkcNChoKAAAADUlIRFIAAAAUAAAAHggCAAAAo3CpPAAAAB5JREFUeNpj
    0LBZQDZiGNU8qnlU86jmUc2jmoezZgB3lWF/Fdnz+AAAAABJRU5ErkJgglBLAQIUAxQAAAAAAAAAIVxvYassFAAAABQAAAAIAAAAAAAAAAAAAA
    CAAQAAAABtaW1ldHlwZVBLAQIUAxQAAAAIAAAAIVweC9fJmQAAAN0AAAAWAAAAAAAAAAAAAACAAToAAABNRVRBLUlORi9jb250YWluZXIueG1s
    UEsBAhQDFAAAAAgAAAAhXLaE3165AQAAWgMAABEAAAAAAAAAAAAAAIABBwEAAE9FQlBTL2NvbnRlbnQub3BmUEsBAhQDFAAAAAgAAAAhXB80qO
    teAAAAdwAAAA8AAAAAAAAAAAAAAIAB7wIAAE9FQlBTL2NoMS54aHRtbFBLAQIUAxQAAAAAAAAAIVxe0AriVwAAAFcAAAAaAAAAAAAAAAAAAACA
    AXoDAABPRUJQUy9pbWFnZXMvY292ZXIgYXJ0LnBuZ1BLBQYAAAAABQAFAD4BAAAJBAAAAAA=
    """

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appending(path: "tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: work)
    }

    private func makeEPUB() throws -> URL {
        let data = try XCTUnwrap(Data(base64Encoded: Self.epub, options: .ignoreUnknownCharacters))
        let url = work.appending(path: "sample.epub")
        try data.write(to: url)
        return url
    }

    func testReadsAnEPUB() throws {
        let (metadata, cover) = try EPUBReader.read(try makeEPUB())
        XCTAssertEqual(metadata.title, "Salt & Stars")
        XCTAssertEqual(metadata.authors, ["Ada Writer"])
        XCTAssertEqual(metadata.series, "The Saga")
        XCTAssertEqual(metadata.seriesIndex, 2)
        XCTAssertEqual(metadata.isbn, "9780000000001")
        XCTAssertEqual(metadata.summary, "A fine book.")
        XCTAssertNotNil(cover.flatMap(UIImage.init(data:)))
    }

    @MainActor
    func testImportsEditsAndReopens() async throws {
        let root = work.appending(path: "Library")
        let store = LibraryStore(root: root, activity: ActivityCenter())
        await store.importFiles([try makeEPUB()])
        let book = try XCTUnwrap(store.books.first)
        XCTAssertEqual(book.title, "Salt & Stars")
        XCTAssertTrue(book.hasCover)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.fileURL(for: book).path))

        store.modify([book.id]) { $0.rating = 4 }
        store.saveNow()
        let reopened = LibraryStore(root: root, activity: ActivityCenter())
        XCTAssertEqual(reopened.books.map(\.rating), [4])

        let copy = try XCTUnwrap(MobileModel.shareableCopy(of: book, at: store.fileURL(for: book)))
        XCTAssertEqual(copy.lastPathComponent, "Salt & Stars - Ada Writer.epub")

        store.delete([book.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.folder(for: book).path))
    }

    @MainActor
    func testImportsAPDFWithACover() async throws {
        let url = work.appending(path: "Paper.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 400)).pdfData { context in
            context.beginPage()
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        }.write(to: url)
        let store = LibraryStore(root: work.appending(path: "Library"), activity: ActivityCenter())
        await store.importFiles([url])
        XCTAssertEqual(store.books.map(\.title), ["Paper"])
        XCTAssertEqual(store.books.map(\.hasCover), [true])
    }

    /// Opens a book in the reader on a real page: laid out for the phone's own width, turned, bookmarked, saved.
    @MainActor
    func testReadsAndKeepsThePlace() async throws {
        let text = (1...400).map { "Line \($0) of a book long enough to fill several pages." }.joined(separator: "\n\n")
        let url = work.appending(path: "Long.txt")
        try Data(text.utf8).write(to: url)
        let root = work.appending(path: "Library")
        let store = LibraryStore(root: root, activity: ActivityCenter())
        await store.importFiles([url])
        let book = try XCTUnwrap(store.books.first)
        let publication = try ReaderPublication.open(store.fileURL(for: book), format: book.format)
        let reader = WebReaderModel(book: book, publication: publication, store: store, settings: ReaderSettings(), systemDark: false)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        window.rootViewController = UIViewController()
        reader.webView.frame = window.bounds
        window.rootViewController?.view.addSubview(reader.webView)
        window.isHidden = false

        try await wait { !reader.isLoading && reader.pageText.hasPrefix("Page 1 of") }
        let width = try await reader.webView.evaluateJavaScript("window.innerWidth") as? Double
        XCTAssertEqual(try XCTUnwrap(width) * reader.webView.pageZoom, 390, accuracy: 3)
        reader.turn(1)
        try await wait { reader.pageText.hasPrefix("Page 2 of") }
        XCTAssertGreaterThan(reader.progress, 0)
        reader.toggleBookmark()
        reader.close()
        store.saveNow()

        let saved = try XCTUnwrap(LibraryStore(root: root, activity: ActivityCenter()).books.first)
        XCTAssertGreaterThan(try XCTUnwrap(saved.reader?.place).offset, 0)
        XCTAssertEqual(saved.reader?.bookmarks.count, 1)
        XCTAssertEqual(saved.status, .reading)
    }

    private struct TimedOut: Error {}

    @MainActor
    private func wait(_ condition: () -> Bool) async throws {
        // A build machine's simulator can take most of a minute to start its first web page.
        for _ in 0..<1200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw TimedOut()
    }
}
