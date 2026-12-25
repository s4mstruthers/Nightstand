import PDFKit
import SwiftUI
import WebKit
import XCTest
@testable import Nightstand

/// The built-in reader: opening each kind of book, and turning, finding, highlighting and remembering in a real
/// web view. Set NIGHTSTAND_READER_SHOTS to a folder to also save pictures of the reader window.
@MainActor
final class ReaderTests: XCTestCase {
    private var work: URL!
    private var windows: [NSWindow] = []

    override func setUp() async throws {
        work = FileManager.default.temporaryDirectory.appending(path: "nightstand-reader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        windows.forEach { $0.close() }
        windows = []
        try? FileManager.default.removeItem(at: work)
    }

    // MARK: Making books

    private func zip(_ files: [String: Data], named name: String) throws -> URL {
        let root = work.appending(path: "src-\(UUID().uuidString)")
        for (path, data) in files {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        let archive = work.appending(path: name)
        try Shell.run("/usr/bin/zip", ["-Xr9Dq", archive.path, "."], cwd: root)
        return archive
    }

    private func picture(_ color: NSColor, width: Int = 300, height: Int = 450) throws -> Data {
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            color.setFill()
            rect.fill()
            return true
        }
        return try XCTUnwrap(ImageTools.encode(try XCTUnwrap(image.tiffRepresentation), as: .png))
    }

    private static let sentence = "It was a bright cold day in the harbour, and the clocks on the <em>customs house</em> were striking. "

    private func chapter(_ number: Int, paragraphs: Int = 40, extra: String = "") -> String {
        let text = (1...paragraphs).map { "<p id=\"p\($0)\">Paragraph \($0) of \(number). \(String(repeating: Self.sentence, count: 3 + $0 % 3))</p>" }
        return """
            <?xml version="1.0" encoding="utf-8"?>
            <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">
            <html xmlns="http://www.w3.org/1999/xhtml"><head><title/><link rel="stylesheet" href="../style.css" type="text/css"/>
            <script>document.addEventListener('DOMContentLoaded', () => { document.body.textContent = 'SCRIPT RAN'; });</script></head>
            <body><h1>Chapter&nbsp;\(number)</h1>\(extra)\(text.joined(separator: "\n"))</body></html>
            """
    }

    private func makeEPUB(encryption: String? = nil) throws -> URL {
        var files: [String: Data] = [
            "META-INF/container.xml": Data("""
                <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
                <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
                """.utf8),
            "OEBPS/content.opf": Data("""
                <?xml version="1.0" encoding="utf-8"?>
                <package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:title>The Harbour</dc:title><dc:creator>Ada Writer</dc:creator></metadata>
                <manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
                <item id="css" href="style.css" media-type="text/css"/>
                <item id="c1" href="text/one%20first.xhtml" media-type="application/xhtml+xml"/>
                <item id="c2" href="text/two.xhtml" media-type="application/xhtml+xml"/>
                <item id="c3" href="text/broken.html" media-type="application/xhtml+xml"/></manifest>
                <spine><itemref idref="c1"/><itemref idref="c2"/><itemref idref="c3"/></spine></package>
                """.utf8),
            "OEBPS/nav.xhtml": Data("""
                <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><body>
                <nav epub:type="landmarks"><ol><li><a href="text/two.xhtml">Wrong list</a></li></ol></nav>
                <nav epub:type="toc"><ol><li><a href="text/one%20first.xhtml">One &amp; Only</a>
                <ol><li><a href="text/one%20first.xhtml#p30">Later in One</a></li></ol></li>
                <li><a href="text/two.xhtml">Two</a></li><li><a href="text/broken.html">Three</a></li></ol></nav></body></html>
                """.utf8),
            "OEBPS/style.css": Data("body { margin: 5%; width: 80%; } h1 { text-align: center; }".utf8),
            "OEBPS/text/one first.xhtml": Data(chapter(1, extra: "<p><a href=\"two.xhtml#p20\">See two</a> <a href=\"https://example.com/\">out</a></p>").utf8),
            "OEBPS/text/two.xhtml": Data(chapter(2).utf8),
            "OEBPS/text/broken.html": Data("<html><head><title/></head><body><p>Not closed<p>Last words of the book.<br></body></html>".utf8),
        ]
        if let encryption { files["META-INF/encryption.xml"] = Data(encryption.utf8) }
        return try zip(files, named: "\(UUID().uuidString).epub")
    }

    /// A library with one book in it, its file being `source`.
    private func library(with source: URL, format: BookFormat) throws -> (LibraryStore, Book) {
        let root = work.appending(path: "library")
        let store = LibraryStore(root: root, activity: ActivityCenter())
        let book = try Ingest.ingest(file: source, booksFolder: root.appending(path: "Books"))
        XCTAssertEqual(book.format, format)
        store.addWithoutFiles([book])
        return (store, book)
    }

    private func window(_ view: NSView, width: CGFloat = 800, height: CGFloat = 700) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: width, height: height), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFrontRegardless()
        windows.append(window)
    }

    private func wait(_ what: String, seconds: Double = 15, until done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            guard Date() < end else { return XCTFail("Timed out: \(what)") }
            try await Task.sleep(for: .milliseconds(40))
        }
        // Lets a message that is on its way arrive.
        try await Task.sleep(for: .milliseconds(120))
    }

    // MARK: Opening

    func testArchiveReadsWhatZipWrites() throws {
        let long = Data(String(repeating: "Harbour ", count: 20_000).utf8)
        let archive = try ReaderArchive(zip(["a/Long.txt": long, "b/é.txt": Data("short".utf8), "empty": Data()], named: "t.zip"))
        XCTAssertEqual(try archive.contents(of: "a/Long.txt"), long)
        XCTAssertEqual(try archive.contents(of: "A/long.TXT"), long)
        XCTAssertEqual(try archive.contents(of: "empty"), Data())
        XCTAssertEqual(archive.paths.count, 3)
        XCTAssertThrowsError(try archive.contents(of: "missing"))
        XCTAssertThrowsError(try ReaderArchive(data: Data("not a zip file, but long enough to look".utf8)))
    }

    func testOpensEPUB() throws {
        let book = try ReaderPublication.open(makeEPUB(), format: .epub)
        XCTAssertEqual(book.chapters.map(\.path), ["OEBPS/text/one first.xhtml", "OEBPS/text/two.xhtml", "OEBPS/text/broken.html"])
        XCTAssertEqual(book.contents.map(\.title), ["One & Only", "Later in One", "Two", "Three"])
        XCTAssertEqual(book.contents.map(\.depth), [0, 1, 0, 0])
        XCTAssertEqual(book.contents[1].fragment, "p30")
        XCTAssertTrue(book.chapters[0].text.hasPrefix("Chapter\u{A0}1"))
        XCTAssertTrue(book.chapters[2].text.contains("Last words"))
        XCTAssertEqual(book.resource(at: "OEBPS/text/two.xhtml")?.mime, "application/xhtml+xml")
        XCTAssertEqual(book.resource(at: "OEBPS/text/broken.html")?.mime, "text/html")
        XCTAssertNil(book.resource(at: "../../etc/passwd"))

        // Places and percentages turn into each other.
        for progress in [0.0, 0.2, 0.5, 0.77, 0.99] {
            let place = book.place(at: progress)
            XCTAssertEqual(book.progress(chapter: place.chapter, offset: place.offset), progress, accuracy: 0.001)
        }
        XCTAssertEqual(book.place(at: 1).chapter, 2)

        // Search crosses the tags inside a sentence, and an offset names the same characters.
        let hits = book.search("customs   HOUSE were")
        XCTAssertGreaterThan(hits.count, 100)
        let hit = try XCTUnwrap(hits.first)
        XCTAssertEqual((book.chapters[hit.chapter].text as NSString).substring(with: NSRange(hit.start..<hit.end)), "customs house were")
        XCTAssertTrue(book.search("(").isEmpty)
    }

    func testProtectedBooksSaySo() throws {
        func encryption(_ path: String) -> String {
            "<encryption><EncryptedData><CipherData><CipherReference URI=\"\(path)\"/></CipherData></EncryptedData></encryption>"
        }
        XCTAssertThrowsError(try ReaderPublication.open(makeEPUB(encryption: encryption("OEBPS/text/two.xhtml")), format: .epub)) {
            guard case ReaderPublication.Failure.protected = $0 else { return XCTFail("\($0)") }
        }
        // Scrambled fonts are not protection.
        XCTAssertNoThrow(try ReaderPublication.open(makeEPUB(encryption: encryption("OEBPS/font.otf")), format: .epub))
    }

    func testOpensTextFB2AndComics() throws {
        let text = work.appending(path: "a.txt")
        try Data("A Title\r\n\r\nChapter 1\r\n\r\nOne line\r\nwrapped & <b>.\r\n\r\nChapter 2\r\n\r\nMore.".utf8).write(to: text)
        let plain = try ReaderPublication.open(text, format: .txt)
        XCTAssertEqual(plain.contents.map(\.title), ["Chapter 1", "Chapter 2"])
        XCTAssertTrue(plain.chapters[1].text.contains("One line wrapped & <b>."))

        let fb2 = work.appending(path: "a.fb2")
        try Data("""
            <?xml version="1.0" encoding="windows-1251"?>
            <FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0" xmlns:l="http://www.w3.org/1999/xlink">
            <body><section><title><p>First</p></title><p>Some <emphasis>words</emphasis><a l:href="#n1">1</a>.</p><image l:href="#pic.png"/>
            <section><title><p>Inner</p></title><p>Deep.</p></section></section><section><title><p>Second</p></title><p>End.</p></section></body>
            <body name="notes"><section id="n1"><p>A note.</p></section></body>
            <binary id="pic.png" content-type="image/png">\(try picture(.red, width: 8, height: 8).base64EncodedString())</binary></FictionBook>
            """.utf8).write(to: fb2)
        let fiction = try ReaderPublication.open(fb2, format: .fb2)
        XCTAssertEqual(fiction.chapters.count, 3)
        XCTAssertEqual(fiction.contents.map(\.title), ["First", "Inner", "Second"])
        XCTAssertEqual(fiction.resource(at: ".nightstand/fb2/pic.png")?.mime, "image/png")
        let page = String(decoding: try XCTUnwrap(fiction.resource(at: fiction.chapters[0].path)).data, as: UTF8.self)
        XCTAssertTrue(page.contains("href=\"/.nightstand/page-3.xhtml#n1\""), page)

        let pictures = ["p10.png": try picture(.red), "p2.png": try picture(.blue), "__MACOSX/p1.png": Data([0]),
                        "ComicInfo.xml": Data("<ComicInfo><Manga>YesAndRightToLeft</Manga></ComicInfo>".utf8)]
        let comic = try ReaderPublication.open(zip(pictures, named: "a.cbz"), format: .cbz)
        XCTAssertEqual(comic.chapters.count, 2)
        XCTAssertTrue(comic.rightToLeft)
        let first = String(decoding: try XCTUnwrap(comic.resource(at: comic.chapters[0].path)).data, as: UTF8.self)
        XCTAssertTrue(first.contains("p2.png"), "p2 comes before p10")

        // A comic that isn't a zip goes through the system's own unarchiver, as a RAR does.
        let folder = work.appending(path: "tar")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try picture(.green).write(to: folder.appending(path: "1.png"))
        let odd = work.appending(path: "b.cbr")
        try Shell.run("/usr/bin/tar", ["-cf", odd.path, "-C", folder.path, "1.png"])
        let book = Book(title: "Odd", format: .cbr)
        guard case .publication(let unpacked) = try ReaderFile.open(book, at: odd) else { return XCTFail() }
        XCTAssertEqual(unpacked.chapters.count, 1)
    }

    // MARK: Reading

    func testReadingAnEPUB() async throws {
        let (store, book) = try library(with: makeEPUB(), format: .epub)
        let publication = try ReaderPublication.open(store.fileURL(for: book), format: .epub)
        var settings = ReaderSettings()
        settings.animate = false
        settings.textSize = 110
        let model = WebReaderModel(book: book, publication: publication, store: store, settings: settings, systemDark: false)
        window(model.webView)
        try await wait("the first chapter opens") { !model.isLoading }
        XCTAssertNil(model.problem)
        XCTAssertEqual(model.shownRange.lowerBound, 0)
        XCTAssertEqual(model.chapterTitle, "One & Only")

        // The page's text is the text Swift counted: places agree, and the script in the book didn't run.
        let inPage = try await model.webView.evaluateJavaScript("document.body.textContent", in: nil, contentWorld: .defaultClient) as? String
        XCTAssertEqual(inPage?.utf16.count, publication.chapters[0].text.utf16.count)
        XCTAssertEqual(inPage, publication.chapters[0].text)

        let debug = try await model.webView.evaluateJavaScript("""
            JSON.stringify({ iw: innerWidth, ih: innerHeight, html: document.documentElement.getBoundingClientRect().toJSON(),
              body: document.body.getBoundingClientRect().toJSON(), sw: document.body.scrollWidth, sh: document.body.scrollHeight,
              cc: getComputedStyle(document.body).columnCount, cw: getComputedStyle(document.body).columnWidth, pad: getComputedStyle(document.body).padding,
              h: getComputedStyle(document.body).height, w: getComputedStyle(document.body).width,
              p: [1, 5, 10, 20, 30, 40].map(i => document.getElementById('p' + i).getBoundingClientRect().toJSON()) })
            """, in: nil, contentWorld: .defaultClient)
        print("DEBUG", debug ?? "", model.pageText, model.shownRange)

        // Opening a book is not yet reading it.
        model.save()
        XCTAssertEqual(store.book(book.id)?.status, .unread)

        // Every page starts where the last one ended, to the end of the chapter and over into the next.
        var pages = 1
        while model.shownChapter == 0, pages < 200 {
            let before = model.shownRange
            model.turn(1)
            try await wait("page \(pages + 1)") { model.shownRange != before && !model.isLoading }
            if model.shownChapter == 0 { XCTAssertEqual(model.shownRange.lowerBound, before.upperBound) }
            pages += 1
        }
        XCTAssertGreaterThan(pages, 5)
        XCTAssertEqual(model.shownChapter, 1)
        XCTAssertEqual(model.chapterTitle, "Two")
        model.turn(-1)
        try await wait("back a chapter") { model.shownChapter == 0 && !model.isLoading }
        XCTAssertGreaterThan(model.shownRange.upperBound, publication.chapters[0].text.utf16.count - 5)
        XCTAssertEqual(model.chapterTitle, "Later in One")

        // A link, and the way back from it.
        let place = model.shownRange
        model.follow(try XCTUnwrap(publication.url(forPath: "OEBPS/text/two.xhtml", fragment: "p20")))
        try await wait("the link") { model.shownChapter == 1 && !model.isLoading }
        let target = (publication.chapters[1].text as NSString).range(of: "Paragraph 20 of").location
        XCTAssertTrue(model.shownRange.contains(target), "\(model.shownRange) should hold \(target)")
        model.goBack()
        try await wait("the way back") { model.shownChapter == 0 && !model.isLoading }
        XCTAssertEqual(model.shownRange, place)

        // Search finds it, going there shows it.
        model.search("Paragraph 33 of 2")
        try await wait("search") { !model.isSearching && !model.hits.isEmpty }
        let hit = try XCTUnwrap(model.hits.first)
        model.jump(to: hit)
        try await wait("the result") { model.shownChapter == 1 && !model.isLoading }
        XCTAssertTrue(model.shownRange.contains(hit.start))

        // Highlight it, with a note, and bookmark the page.
        model.selection = ReaderSelection(passages: [.init(chapter: 1, start: hit.start, end: hit.end, text: hit.text)], rect: .zero)
        let made = try XCTUnwrap(model.highlightSelection(.green).first)
        model.setNote("  Remember  ", of: made.id)
        try await wait("the highlight is drawn") { true }
        let drawn = try await model.webView.evaluateJavaScript(
            "Array.from(document.querySelectorAll('.ns-hl')).map(e => e.textContent).join('')", in: nil, contentWorld: .defaultClient) as? String
        XCTAssertEqual(drawn, "Paragraph 33 of 2")
        model.toggleBookmark()
        XCTAssertNotNil(model.bookmarkHere)

        // Larger text and a smaller window keep the place.
        settings.textSize = 170
        settings.theme = .sepia
        model.apply(settings, systemDark: false)
        try await wait("larger text") { model.shownRange.count > 0 }
        XCTAssertTrue(model.shownRange.contains(hit.start), "\(model.shownRange) should hold \(hit.start)")

        // The library knows, and the book opens there again.
        model.close()
        let saved = try XCTUnwrap(store.book(book.id))
        XCTAssertEqual(saved.status, .reading)
        XCTAssertEqual(saved.reader?.place?.chapter, 1)
        XCTAssertEqual(saved.highlights?.first?.note, "Remember")
        XCTAssertGreaterThan(saved.progress ?? 0, 0.5)
        store.saveNow()
        XCTAssertEqual(try LibraryIndex.load(from: store.root).first?.reader?.bookmarks.count, 1)

        let again = WebReaderModel(book: saved, publication: publication, store: store, settings: settings, systemDark: false)
        window(again.webView)
        try await wait("opening again") { !again.isLoading }
        XCTAssertEqual(again.shownChapter, 1)
        XCTAssertTrue(again.shownRange.contains(try XCTUnwrap(saved.reader?.place).offset))

        // The end offers to finish it.
        again.jump(to: ReaderPlace(chapter: 2))
        try await wait("the last chapter") { again.shownChapter == 2 && !again.isLoading }
        XCTAssertTrue(again.reachedEnd)
        XCTAssertEqual(again.progress, 1)
        again.finish()
        XCTAssertEqual(store.book(book.id)?.status, .finished)
        again.close()
    }

    func testBooksCannotReachTheInternet() async throws {
        let (store, book) = try library(with: makeEPUB(), format: .epub)
        let publication = try ReaderPublication.open(store.fileURL(for: book), format: .epub)
        let model = WebReaderModel(book: book, publication: publication, store: store, settings: ReaderSettings(), systemDark: false)
        window(model.webView)
        try await wait("opening") { !model.isLoading }
        let result = try await model.webView.callAsyncJavaScript("""
            return await new Promise(done => {
              document.addEventListener('securitypolicyviolation', event => done(event.violatedDirective));
              const image = document.createElementNS('http://www.w3.org/1999/xhtml', 'img');
              image.onload = () => done('loaded');
              image.src = 'https://github.com/favicon.ico';
              document.body.appendChild(image);
              setTimeout(() => done('nothing'), 5000);
            });
            """, contentWorld: .defaultClient) as? String
        XCTAssertEqual(result, "img-src")
        model.close()
    }

    func testReadingAPDF() async throws {
        let file = work.appending(path: "paper.pdf")
        var box = CGRect(x: 0, y: 0, width: 400, height: 600)
        let context = try XCTUnwrap(CGContext(file as CFURL, mediaBox: &box, nil))
        for page in 1...6 {
            context.beginPDFPage(nil)
            let line = NSAttributedString(string: "Page number \(page) about lighthouses", attributes: [.font: NSFont.systemFont(ofSize: 18)])
            context.textPosition = CGPoint(x: 40, y: 500)
            CTLineDraw(CTLineCreateWithAttributedString(line), context)
            context.endPDFPage()
        }
        context.closePDF()

        let (store, book) = try library(with: file, format: .pdf)
        let model = try PDFReaderModel(book: book, url: store.fileURL(for: book), store: store)
        window(model.view)
        model.apply(ReaderSettings(), systemDark: false)
        try await wait("the first page") { model.pageText == "Page 1 of 6" }
        try await Task.sleep(for: .milliseconds(300))
        model.turn(1)
        try await wait("the second page") { model.pageText == "Page 2 of 6" }
        model.search("number 5 about")
        try await wait("search") { !model.isSearching && !model.hits.isEmpty }
        let hit = try XCTUnwrap(model.hits.first)
        XCTAssertEqual(hit.chapter, 4)
        model.jump(to: hit)
        try await wait("the result") { model.pageText == "Page 5 of 6" }
        model.selection = ReaderSelection(passages: [.init(chapter: 4, start: hit.start, end: hit.end, text: hit.text)], rect: .zero)
        model.highlightSelection(.blue)
        XCTAssertEqual(model.document.page(at: 4)?.annotations.count, 1)
        model.close()
        XCTAssertEqual(store.book(book.id)?.reader?.place?.chapter, 4)
        XCTAssertEqual(store.book(book.id)?.status, .reading)
    }

    func testSyncingAKoboKeepsWhatWasReadHere() throws {
        var book = Book(title: "The Harbour", authors: ["Ada Writer"], format: .epub)
        let made = Highlight.made(text: "bright", chapter: 0, start: 3, end: 9, color: .pink)
        book.highlights = [made]
        book.readingSeconds = 600
        book.reader = ReaderRecord(place: .init(chapter: 1, offset: 40, progress: 0.4, date: Date()), seconds: 1200)
        book.progress = 0.4
        book.lastRead = Date(timeIntervalSinceNow: -7200)
        XCTAssertEqual(book.totalReadingSeconds, 1800)
        let record = KoboReading.Record(contentID: "x", title: "The Harbour", author: "Ada Writer", readStatus: 1, percentRead: 70,
                                        lastRead: Date(), secondsReading: 900, bookmark: nil, chapterProgress: nil, lastReadRaw: nil)
        let merged = try XCTUnwrap(KoboReading.merge([record], into: [book], manifest: [:]).changed.first)
        XCTAssertEqual(merged.progress, 0.7)
        XCTAssertEqual(merged.totalReadingSeconds, 2100)
        XCTAssertEqual(merged.reader, book.reader)
        XCTAssertEqual(merged.highlights, [made])

        // Libraries saved before the reader existed still open.
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(book)) as? [String: Any])
        old["reader"] = nil
        old["highlights"] = [["id": "kobo-1", "text": "words"]]
        let decoded = try JSONDecoder().decode(Book.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(decoded.reader)
        XCTAssertEqual(decoded.highlights?.first?.isFromReader, false)
    }

    // MARK: Pictures

    func testReaderPictures() async throws {
        guard let output = ProcessInfo.processInfo.environment["NIGHTSTAND_READER_SHOTS"] else {
            throw XCTSkip("Set NIGHTSTAND_READER_SHOTS to an output folder to save pictures of the reader.")
        }
        let folder = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let app = AppModel()
        await app.store.importFiles([try makeEPUB()])
        let book = try XCTUnwrap(app.store.books.first { $0.title == "The Harbour" })
        let before = ReaderPreferences.shared.settings
        defer { ReaderPreferences.shared.settings = before }

        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        let host = NSHostingController(rootView: ReaderWindow(bookID: book.id).environment(app))
        host.sceneBridgingOptions = .all
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1000, height: 720))
        window.setFrameOrigin(NSPoint(x: 10, y: 20))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        windows.append(window)

        func shoot(_ name: String) async throws {
            try await Task.sleep(for: .seconds(1.2))
            try Shell.run("/usr/sbin/screencapture", ["-x", "-o", "-l\(window.windowNumber)", folder.appending(path: name).path])
        }
        func use(_ change: (inout ReaderSettings) -> Void) { change(&ReaderPreferences.shared.settings) }
        ReaderPreferences.shared.settings = ReaderSettings()
        try await wait("the window opens") { app.openReaders[book.id] != nil }
        let model = try XCTUnwrap(app.openReaders[book.id] as? WebReaderModel)
        try await wait("the page shows") { !model.isLoading }
        use { $0.theme = .white }
        try await shoot("1-white.png")
        UserDefaults.standard.set(true, forKey: "readerSidebar")
        use { $0.theme = .sepia; $0.font = "Georgia"; $0.spacing = .normal; $0.alignment = .justified }
        model.turn(1)
        try await shoot("2-sepia-contents.png")
        UserDefaults.standard.set(false, forKey: "readerSidebar")
        let text = publicationText(model)
        let start = text.range(of: "Paragraph 8 of").location
        model.jump(to: ReaderPlace(chapter: 0, target: .offset(start)))
        try await Task.sleep(for: .milliseconds(300))
        model.selection = ReaderSelection(passages: [.init(chapter: 0, start: start, end: start + 60, text: text.substring(with: NSRange(location: start, length: 60)))],
                                          rect: CGRect(x: 300, y: 300, width: 200, height: 20))
        model.highlightSelection(.yellow, addingNote: true)
        use { $0.theme = .night }
        try await shoot("3-night-note.png")
        model.tapped = nil
        window.setContentSize(NSSize(width: 1240, height: 720))
        use { $0.theme = .white; $0.font = nil }
        try await shoot("4-two-pages.png")
        use { $0.paged = false }
        try await shoot("5-scroll.png")
        use { $0.paged = true }
        model.jump(to: ReaderPlace(chapter: 2))
        try await shoot("6-end.png")
        UserDefaults.standard.removeObject(forKey: "readerSidebar")

        // The panel by itself, as a popover closes when another window is in front.
        let panel = NSHostingController(rootView: AppearancePopover(model: model, preferences: .shared))
        let panelWindow = NSWindow(contentViewController: panel)
        panelWindow.isReleasedWhenClosed = false
        panelWindow.makeKeyAndOrderFront(nil)
        windows.append(panelWindow)
        try await Task.sleep(for: .seconds(1))
        try Shell.run("/usr/sbin/screencapture", ["-x", "-o", "-l\(panelWindow.windowNumber)", folder.appending(path: "7-appearance.png").path])
        XCTAssertNil(model.problem)
    }

    private func publicationText(_ model: WebReaderModel) -> NSString { model.publication.chapters[0].text as NSString }
}
