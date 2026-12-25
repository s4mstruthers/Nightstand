import XCTest
@testable import Nightstand

/// The parts written for iPhone and iPad that can be checked on a Mac, against the Mac's own tools.
final class PortableTests: XCTestCase {
    private var work: URL!

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appending(path: "nightstand-portable-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: work)
    }

    func testZipArchiveReadsWhatZipWrites() throws {
        let folder = work.appending(path: "in")
        try FileManager.default.createDirectory(at: folder.appending(path: "Café"), withIntermediateDirectories: true)
        let long = Data(String(repeating: "The quick brown fox. ", count: 20_000).utf8)
        try long.write(to: folder.appending(path: "Café/long [1].txt"))
        try Data().write(to: folder.appending(path: "empty.txt"))
        try Data("stored".utf8).write(to: folder.appending(path: "stored.txt"))
        let archive = work.appending(path: "out.zip")
        try Shell.run("/usr/bin/zip", ["-X0", archive.path, "stored.txt"], cwd: folder)
        try Shell.run("/usr/bin/zip", ["-Xr9", archive.path, ".", "-x", "stored.txt"], cwd: folder)

        let zip = try ZipArchive(url: archive)
        XCTAssertEqual(zip.names.count, 3)
        XCTAssertEqual(try zip.contents(of: "stored.txt"), Data("stored".utf8))
        XCTAssertEqual(try zip.contents(of: "empty.txt"), Data())
        XCTAssertEqual(try zip.contents(of: "Café/long [1].txt"), long)
        XCTAssertNil(try zip.contents(of: "missing.txt"))
    }

    func testZipArchiveRefusesDamagedFiles() throws {
        XCTAssertThrowsError(try ZipArchive(data: Data("not a zip".utf8)))
        XCTAssertThrowsError(try ZipArchive(data: Data()))
        let file = work.appending(path: "a.txt"), archive = work.appending(path: "a.zip")
        try Data(String(repeating: "abc", count: 1000).utf8).write(to: file)
        try Shell.run("/usr/bin/zip", ["-X9", archive.path, "a.txt"], cwd: work)
        let whole = try Data(contentsOf: archive)
        XCTAssertThrowsError(try ZipArchive(data: whole.prefix(whole.count / 2)))
        // Every single damaged byte gives an error, wrong text or nothing, but never a crash.
        for index in whole.indices {
            var damaged = whole
            damaged[index] ^= 0xFF
            _ = try? ZipArchive(data: damaged).contents(of: "a.txt")
        }
    }

    func testPortableXML() throws {
        let xml = """
        <?xml version="1.0"?><package xmlns:dc="http://purl.org/dc/elements/1.1/">
        <dc:title id="t">Salt &amp; <b>Stars</b></dc:title><x><![CDATA[1 < 2]]></x></package>
        """
        let root = try XCTUnwrap(PortableXMLDocument(data: Data(xml.utf8)).rootElement())
        let elements = (root.children ?? []).compactMap { $0 as? PortableXMLElement }
        XCTAssertEqual(root.localName, "package")
        XCTAssertEqual(elements.map(\.localName), ["title", "x"])
        XCTAssertEqual(elements.map(\.prefix), ["dc", nil])
        XCTAssertEqual(elements.map(\.stringValue), ["Salt & Stars", "1 < 2"])
        XCTAssertEqual(elements.first?.attribute(forName: "id")?.stringValue, "t")
        XCTAssertThrowsError(try PortableXMLDocument(data: Data("<a><b></a>".utf8)))
    }

    @MainActor
    func testBringsOverAnotherLibrary() async throws {
        let mac = work.appending(path: "Mac"), phone = work.appending(path: "Phone")
        let source = work.appending(path: "Dune.txt")
        try Data("Arrakis.".utf8).write(to: source)
        let first = LibraryStore(root: mac, activity: ActivityCenter())
        await first.importFiles([source])
        let dune = try XCTUnwrap(first.books.first)
        first.modify([dune.id]) { $0.rating = 5; $0.notes = "Spice" }
        first.companion.shelves = [Shelf(name: "Sand")]
        first.companion.yearlyGoal = 12
        // Listed, but its file is gone: it must not arrive as a book that can't be opened.
        first.addWithoutFiles([Book(title: "Lost", format: .epub)])
        first.saveNow()

        XCTAssertTrue(LibraryStore.isLibrary(mac))
        let second = LibraryStore(root: phone, activity: ActivityCenter())
        await second.importLibrary(from: mac)
        XCTAssertEqual(second.books.map(\.title), ["Dune"])
        XCTAssertEqual(second.books.first?.notes, "Spice")
        XCTAssertEqual(try Data(contentsOf: second.fileURL(for: dune)), Data("Arrakis.".utf8))
        XCTAssertEqual(second.companion.shelves.map(\.name), ["Sand"])

        // Again: nothing doubles, and what was changed here since is kept.
        second.modify([dune.id]) { $0.rating = 3 }
        second.companion.yearlyGoal = 20
        await second.importLibrary(from: mac)
        XCTAssertEqual(second.books.map(\.rating), [3])
        XCTAssertEqual(second.companion.shelves.count, 1)
        XCTAssertEqual(second.companion.yearlyGoal, 20)
    }
}
