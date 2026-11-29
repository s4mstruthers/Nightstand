import XCTest
@testable import Nightstand

/// Stands in for Anthropic's API: every request URLSession makes goes to `handler`.
final class FakeAnthropic: URLProtocol {
    struct Response {
        var status = 200
        var body: String
        var headers: [String: String] = [:]
    }

    nonisolated(unsafe) static var handler: ((URLRequest, [String: Any]) -> Response)?
    nonisolated(unsafe) static var requests: [[String: Any]] = []
    private static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "api.anthropic.com" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                guard read > 0 else { break }
                body.append(buffer, count: read)
            }
            stream.close()
        }
        let json = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
        Self.lock.lock()
        Self.requests.append(json)
        let handler = Self.handler
        Self.lock.unlock()
        let response = handler?(request, json) ?? Response(status: 500, body: "{}")
        let http = HTTPURLResponse(url: request.url!, statusCode: response.status, httpVersion: "HTTP/1.1",
                                   headerFields: response.headers)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    /// A streamed reply holding `text`.
    static func stream(_ text: String, stop: String = "end_turn", fallback: Bool = false) -> Response {
        let quoted = String(data: try! JSONSerialization.data(withJSONObject: text, options: .fragmentsAllowed),
                            encoding: .utf8)!
        var events = [
            #"{"type":"message_start","message":{"usage":{"input_tokens":100,"cache_creation_input_tokens":1000,"cache_read_input_tokens":0,"output_tokens":1}}}"#,
        ]
        if fallback {
            events.append(#"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#)
            events.append(#"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"discarded "}}"#)
            events.append(#"{"type":"content_block_start","index":1,"content_block":{"type":"fallback"}}"#)
        }
        let index = fallback ? 2 : 0
        events += [
            #"{"type":"content_block_start","index":\#(index),"content_block":{"type":"text","text":""}}"#,
            #"{"type":"content_block_delta","index":\#(index),"delta":{"type":"thinking_delta","thinking":"hmm"}}"#,
            #"{"type":"content_block_delta","index":\#(index),"delta":{"type":"text_delta","text":\#(quoted)}}"#,
            #"{"type":"content_block_stop","index":\#(index)}"#,
            #"{"type":"message_delta","delta":{"stop_reason":"\#(stop)"},"usage":{"output_tokens":200}}"#,
            #"{"type":"message_stop"}"#,
        ]
        return Response(body: events.map { "event: x\ndata: \($0)\n\n" }.joined())
    }

    static func userText(_ json: [String: Any]) -> String {
        ((json["messages"] as? [[String: Any]])?.first?["content"] as? String) ?? ""
    }
}

final class TranslationTests: XCTestCase {
    private var work: URL!

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appending(path: "nightstand-translation-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        URLProtocol.registerClass(FakeAnthropic.self)
        FakeAnthropic.requests = []
    }

    override func tearDown() {
        URLProtocol.unregisterClass(FakeAnthropic.self)
        FakeAnthropic.handler = nil
        try? FileManager.default.removeItem(at: work)
    }

    private func chapter(_ body: String) -> Data {
        Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>T</title><style>p { x: y; }</style></head>
        <body>\(body)</body></html>
        """.utf8)
    }

    // MARK: Segments

    func testSegmentsKeepFormattingAsNumberedTags() {
        let data = chapter("""
        <h1 id="c1">Chapter&nbsp;One</h1>
        <p>She said <em>never</em> to   <a href="n.xhtml#1">him</a>.<br/>Then &amp; there.</p>
        <p class="break">* * *</p>
        <div>Loose text <p>Inside.</p></div>
        <pre>code stays</pre>
        """)
        let segments = TranslationText.segments(in: data, prefix: "d0")
        XCTAssertEqual(segments.map(\.id), ["d0-0", "d0-1", "d0-2", "d0-3"])
        XCTAssertEqual(segments[0].source, "Chapter\u{00A0}One")
        XCTAssertEqual(segments[1].source, "She said <t1>never</t1> to <t2>him</t2>.<t3/>Then &amp; there.")
        XCTAssertEqual(segments[1].tags, 3)
        XCTAssertEqual(segments[1].plain, "She said never to him.Then & there.")
        // Text with no letters is left alone; loose text in a container is its own segment.
        XCTAssertEqual(segments[2].source, "Loose text")
        XCTAssertEqual(segments[3].source, "Inside.")
    }

    func testKoboSpansDoNotChangeTheSegments() throws {
        let plain = chapter("<p>One sentence. Two <em>words</em>.</p>")
        let kepub = try XCTUnwrap(KepubConverter.convert(plain))
        XCTAssertEqual(TranslationText.segments(in: kepub, prefix: "d0").map(\.source),
                       TranslationText.segments(in: plain, prefix: "d0").map(\.source))
        let applied = try XCTUnwrap(TranslationText.apply(["d0-0": "Bir cümle. İki <t1>kelime</t1>."], to: kepub,
                                                          prefix: "d0", language: .turkish, sideBySide: false))
        let html = String(decoding: applied, as: UTF8.self)
        XCTAssertFalse(html.contains("koboSpan"))
        XCTAssertFalse(html.contains("book-columns"))
    }

    func testValidTranslationsUseEveryTagOnce() {
        XCTAssertTrue(TranslationText.isValid("<t2>O</t2> dedi <t1>asla</t1>.", tags: 2))
        XCTAssertTrue(TranslationText.isValid("Düz metin & daha fazla", tags: 0))
        XCTAssertFalse(TranslationText.isValid("<t1>asla</t1>", tags: 2), "a tag is missing")
        XCTAssertFalse(TranslationText.isValid("<t1>a</t1><t1>b</t1>", tags: 1), "a tag is used twice")
        XCTAssertFalse(TranslationText.isValid("<t1>a</t1><t3/>", tags: 1), "a tag is made up")
        XCTAssertFalse(TranslationText.isValid("<t1>a", tags: 1), "not well formed")
    }

    func testApplyMovesFormattingWithTheWordsAndCanKeepTheOriginal() throws {
        let data = chapter(#"<p id="p1" class="x">She said <em>never</em>.<br/></p><p>Second <a id="note"/>one.</p>"#)
        let translations = [
            "d0-0": "<t1>Asla</t1> dedi.<t2/>",
            // The empty anchor was dropped: it is put back rather than lost.
            "d0-1": "İkinci",
        ]
        let applied = try XCTUnwrap(TranslationText.apply(translations, to: data, prefix: "d0", language: .turkish,
                                                          sideBySide: true))
        let html = String(decoding: applied, as: UTF8.self)
        XCTAssertTrue(html.contains(#"<p id="p1" class="x"><em>Asla</em> dedi.<br"#), html)
        XCTAssertTrue(html.contains(#"<a id="note"/>İkinci"#) || html.contains(#"<a id="note"></a>İkinci"#), html)
        // The original follows its translation, without the ids that would clash.
        XCTAssertTrue(html.contains(#"class="x nightstand-original""#), html)
        XCTAssertEqual(html.components(separatedBy: #"id="p1""#).count, 2)
        XCTAssertTrue(html.contains("She said <em>never</em>"))
        XCTAssertTrue(html.contains(#"lang="tr""#))
        XCTAssertTrue(html.contains("p { x: y; }"), "styles are left alone")
    }

    func testRepliesAreParsedBySegment() {
        let reply = """
        <segment id="d0-0">Bir</segment>

        <segment id="d0-1">
        İki <t1>üç</t1>
        </segment>
        """
        XCTAssertEqual(BookTranslator.parse(reply), ["d0-0": "Bir", "d0-1": "İki <t1>üç</t1>"])
        XCTAssertEqual(BookTranslator.parse("<unchanged/>"), [:])
    }

    func testChunksStayUnderTheLimit() {
        let segments = (0..<10).map { TranslationSegment(id: "d0-\($0)", source: String(repeating: "a", count: 400), tags: 0, plain: "") }
        let source = TranslationSource(segments: segments, text: "", offsets: [:])
        let chunks = source.chunks(limit: 1000)
        XCTAssertEqual(chunks.map(\.count), [2, 2, 2, 2, 2])
        XCTAssertEqual(chunks.flatMap { $0 }.map(\.id), segments.map(\.id))
    }

    func testEstimateForANovelFollowsTheChoices() {
        // About 100,000 words.
        func estimate(_ change: (inout TranslationOptions) -> Void = { _ in }) -> Double {
            var options = TranslationOptions()
            change(&options)
            return TranslationSource.estimate(characters: 600_000, options: options).upperBound
        }
        let opus = estimate()
        XCTAssertGreaterThan(opus, 8)
        XCTAssertLessThan(opus, 40)
        XCTAssertEqual(estimate { $0.model = .sonnet }, opus / 2, accuracy: 0.01)
        XCTAssertLessThan(estimate { $0.model = .haiku }, opus / 6)
        XCTAssertLessThan(estimate { $0.edit = false }, opus * 0.75)
        XCTAssertLessThan(estimate { $0.effort = .low }, opus * 0.9)
        // A short story on Haiku stays on its cheaper price.
        XCTAssertLessThan(TranslationSource.estimate(characters: 40_000, options: TranslationOptions(model: .haiku)).upperBound, 0.2)
    }

    func testHaikuCostsMoreForLongRequestsAndOldModelsReadAsOpus() throws {
        let short = TokenUsage(input: 50_000, output: 10_000)
        let long = TokenUsage(input: 50_000, cacheRead: 100_000, output: 10_000)
        // Dollars: 50,000 input and 10,000 output tokens under 100,000 in all at $0.10 and $0.50 a million.
        XCTAssertEqual(ClaudeModel.haiku.cost(of: short), 0.010, accuracy: 1e-9)
        // Over 100,000: $0.50 and $2.50 a million, and cache reads a tenth of the input price.
        XCTAssertEqual(ClaudeModel.haiku.cost(of: long), 0.025 + 0.005 + 0.025, accuracy: 1e-9)
        // Opus: $4 and $20 a million, cache reads $0.20.
        XCTAssertEqual(ClaudeModel.opus.cost(of: long), 0.2 + 0.02 + 0.2, accuracy: 1e-9)
        XCTAssertEqual(try JSONDecoder().decode([ClaudeModel].self, from: Data(#"["claude-fable-5-2","claude-sonnet-5-5"]"#.utf8)),
                       [.opus, .sonnet])
    }

    func testBriefDecodesFromClaudesJSON() throws {
        let json = #"{"title":"Kitap","style":"Sade.","terms":[{"original":"Ada","translation":"Ada","note":""}],"address":[{"between":"Ada → Bo","form":"sen","note":"siz at first"}]}"#
        let brief = try JSONDecoder().decode(TranslationBrief.self, from: Data(json.utf8))
        XCTAssertEqual(brief.terms.first?.translation, "Ada")
        let rendered = brief.rendered(language: .turkish)
        XCTAssertTrue(rendered.contains("- Ada → Bo: sen (siz at first)"))
        XCTAssertTrue(rendered.contains("Title in Turkish: Kitap"))
    }

    // MARK: Client

    func testClientReadsTheStreamAndKeepsOnlyTheFallbacksText() async throws {
        FakeAnthropic.handler = { request, json in
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "test-key")
            XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2026-10-21")
            XCTAssertEqual(json["model"] as? String, "claude-opus-5-5")
            XCTAssertEqual(json["fallbacks"] as? String, "default")
            XCTAssertNil(json["thinking"], "Opus 5.5 always thinks: the setting would be rejected")
            let system = json["system"] as? [[String: Any]]
            XCTAssertNotNil(system?.last?["cache_control"])
            return FakeAnthropic.stream("Merhaba", fallback: true)
        }
        let client = ClaudeClient(key: "test-key", model: .opus)
        let reply = try await client.send(system: [.init(text: "book", cached: true)], user: "Hi")
        XCTAssertEqual(reply.text, "Merhaba")
        XCTAssertEqual(reply.usage.output, 200)
        XCTAssertEqual(reply.usage.cacheWrite, 1000)
        XCTAssertEqual(reply.usage.dollars, ClaudeModel.opus.cost(of: reply.usage), accuracy: 1e-12)
        XCTAssertGreaterThan(reply.usage.dollars, 0)

        // Haiku has no fallback, and asking for one would be rejected.
        FakeAnthropic.handler = { request, json in
            XCTAssertNil(json["fallbacks"])
            XCTAssertNil(request.value(forHTTPHeaderField: "anthropic-beta"))
            XCTAssertEqual((json["output_config"] as? [String: Any])?["effort"] as? String, "low")
            return FakeAnthropic.stream("Selam")
        }
        let haiku = try await ClaudeClient(key: "test-key", model: .haiku).send(system: [], user: "Hi", effort: "low")
        XCTAssertEqual(haiku.text, "Selam")
    }

    func testClientReportsRefusalsBadKeysAndRetriesBusyServers() async throws {
        let client = ClaudeClient(key: "k", model: .sonnet)
        FakeAnthropic.handler = { _, _ in FakeAnthropic.stream("", stop: "refusal") }
        do { _ = try await client.send(system: [], user: "x"); XCTFail("expected a refusal") } catch {
            XCTAssertEqual(error as? ClaudeClient.Failure, .refused)
        }
        FakeAnthropic.handler = { _, _ in .init(status: 401, body: #"{"error":{"type":"authentication_error","message":"bad"}}"#) }
        do { _ = try await client.send(system: [], user: "x"); XCTFail("expected a bad key") } catch {
            XCTAssertEqual(error as? ClaudeClient.Failure, .invalidKey)
        }
        var calls = 0
        FakeAnthropic.handler = { _, _ in
            calls += 1
            return calls == 1 ? .init(status: 529, body: #"{"error":{"message":"Overloaded"}}"#, headers: ["retry-after": "0"])
                : FakeAnthropic.stream("ok")
        }
        let reply = try await client.send(system: [], user: "x")
        XCTAssertEqual(reply.text, "ok")
        XCTAssertEqual(calls, 2)
    }

    // MARK: The whole translation

    private func makeEPUB() throws -> URL {
        let root = work.appending(path: "src")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appending(path: "META-INF"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appending(path: "OEBPS"), withIntermediateDirectories: true)
        try Data("application/epub+zip".utf8).write(to: root.appending(path: "mimetype"))
        try Data("""
        <?xml version="1.0"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """.utf8).write(to: root.appending(path: "META-INF/container.xml"))
        try Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>The Book</dc:title><dc:creator>Ada Writer</dc:creator><dc:language>en</dc:language>
            <dc:identifier id="id">x</dc:identifier>
          </metadata>
          <manifest>
            <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
            <item id="b" href="two.xhtml" media-type="application/xhtml+xml"/>
            <item id="a" href="one.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine toc="ncx"><itemref idref="a"/><itemref idref="b"/></spine>
        </package>
        """.utf8).write(to: root.appending(path: "OEBPS/content.opf"))
        try Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <docTitle><text>The Book</text></docTitle>
          <navMap>
            <navPoint id="n1" playOrder="1"><navLabel><text>Chapter One</text></navLabel><content src="one.xhtml"/></navPoint>
            <navPoint id="n2" playOrder="2"><navLabel><text>Chapter Two</text></navLabel><content src="two.xhtml"/></navPoint>
          </navMap>
        </ncx>
        """.utf8).write(to: root.appending(path: "OEBPS/toc.ncx"))
        try chapter("<h1>Chapter One</h1><p>It was <em>late</em>.</p><p>* * *</p><p>A forbidden line.</p>")
            .write(to: root.appending(path: "OEBPS/one.xhtml"))
        try chapter("<h1>Chapter Two</h1><p>The end.</p>").write(to: root.appending(path: "OEBPS/two.xhtml"))
        let epub = work.appending(path: "book.epub")
        try Shell.run("/usr/bin/zip", ["-X0", epub.path, "mimetype"], cwd: root)
        try Shell.run("/usr/bin/zip", ["-Xr9Dq", epub.path, ".", "-x", "mimetype"], cwd: root)
        return epub
    }

    /// Answers like Claude: a brief, translations (dropping tags on a first try, declining one line) and edits.
    private static func fakeClaude(_ request: URLRequest, _ json: [String: Any]) -> FakeAnthropic.Response {
        if json["output_config"].flatMap({ ($0 as? [String: Any])?["format"] }) != nil {
            return FakeAnthropic.stream(#"{"title":"Kitap","style":"Sade ve sıcak.","terms":[{"original":"Ada","translation":"Ada","note":""}],"address":[]}"#)
        }
        let user = FakeAnthropic.userText(json)
        let pattern = user.contains("Edit the drafts") ? #"<draft id="([^"]+)">(.*?)</draft>"# : #"<segment id="([^"]+)">(.*?)</segment>"#
        let regex = try! NSRegularExpression(pattern: pattern, options: .dotMatchesLineSeparators)
        let text = user as NSString
        let found = regex.matches(in: user, range: NSRange(location: 0, length: text.length))
            .map { (text.substring(with: $0.range(at: 1)), text.substring(with: $0.range(at: 2))) }
        if user.contains("Edit the drafts") {
            let edited = found.map { #"<segment id="\#($0.0)">\#($0.1.replacingOccurrences(of: "TR ", with: "TRE "))</segment>"# }
            return FakeAnthropic.stream(edited.joined(separator: "\n"))
        }
        if found.contains(where: { $0.1.contains("forbidden") }) {
            return FakeAnthropic.stream("", stop: "refusal")
        }
        let strict = user.contains("Keep every numbered tag exactly once")
        let reply = found.map { id, source -> String in
            let body = strict ? source : source.replacingOccurrences(of: "</?t[0-9]+/?>", with: "", options: .regularExpression)
            return #"<segment id="\#(id)">TR \#(body)</segment>"#
        }
        return FakeAnthropic.stream(reply.joined(separator: "\n\n"))
    }

    @MainActor
    func testTranslatesABookIntoANewLibraryBook() async throws {
        FakeAnthropic.handler = Self.fakeClaude
        let activity = ActivityCenter()
        let store = LibraryStore(root: work.appending(path: "Library"), activity: activity)
        await store.importFiles([try makeEPUB()])
        let original = try XCTUnwrap(store.books.first)

        let center = TranslationCenter(store: store, activity: activity)
        center.apiKey = { "test-key" }
        center.begin(book: original, language: .turkish, options: TranslationOptions())
        try await wait { center.phase == .reviewingBrief }
        XCTAssertEqual(center.job?.brief?.title, "Kitap")
        center.job?.brief?.title = "Kitap Adı"
        center.approve(book: original)
        try await wait { if case .finished = center.phase { true } else { false } }

        let job = try XCTUnwrap(center.job)
        XCTAssertEqual(job.declined.count, 1, "only the line Claude declined is left in English")
        XCTAssertGreaterThan(job.cost, 0)
        XCTAssertNotNil(center.saved(for: original.id, language: "tr")?.result, "the job is saved with its result")

        let translated = try XCTUnwrap(store.books.first { $0.id == job.result })
        XCTAssertEqual(translated.title, "Kitap Adı")
        XCTAssertEqual(translated.authors, ["Ada Writer"])
        XCTAssertEqual(translated.language, "tr")
        XCTAssertTrue(translated.tags.contains("Türkçe"))
        XCTAssertEqual(store.books.count, 2, "the original stays")

        let file = store.fileURL(for: translated)
        let one = String(decoding: try EPUBReader.entry("OEBPS/one.xhtml", in: file), as: UTF8.self)
        XCTAssertTrue(one.contains("TRE Chapter One"), one)
        XCTAssertTrue(one.contains("TRE It was <em>late</em>."), "the retry kept the italics: \(one)")
        XCTAssertTrue(one.contains("* * *"))
        XCTAssertTrue(one.contains("A forbidden line."))
        XCTAssertTrue(String(decoding: try EPUBReader.entry("OEBPS/two.xhtml", in: file), as: UTF8.self)
            .contains("TRE The end."))
        let ncx = String(decoding: try EPUBReader.entry("OEBPS/toc.ncx", in: file), as: UTF8.self)
        XCTAssertTrue(ncx.contains("TRE Chapter Two"))
        XCTAssertTrue(ncx.contains("<text>Kitap Adı</text>"))

        // The book is cached once and read back by every later request.
        let systems = FakeAnthropic.requests.compactMap { $0["system"] as? [[String: Any]] }
        XCTAssertTrue(systems.allSatisfy { $0[1]["cache_control"] != nil && ($0[1]["text"] as? String)?.contains("It was late.") == true })
    }

    @MainActor
    func testSkipsTheBriefCheckAndEditingAndPassesOnInstructions() async throws {
        FakeAnthropic.handler = Self.fakeClaude
        let activity = ActivityCenter()
        let store = LibraryStore(root: work.appending(path: "Library"), activity: activity)
        await store.importFiles([try makeEPUB()])
        let original = try XCTUnwrap(store.books.first)

        let center = TranslationCenter(store: store, activity: activity)
        center.apiKey = { "test-key" }
        var options = TranslationOptions(model: .sonnet, effort: .medium)
        options.edit = false
        options.checkBrief = false
        options.instructions = "Use British spelling."
        center.begin(book: original, language: .turkish, options: options)
        try await wait { if case .finished = center.phase { true } else { false } }

        let requests = FakeAnthropic.requests
        XCTAssertFalse(requests.contains { FakeAnthropic.userText($0).contains("Edit the drafts") }, "no editing pass")
        XCTAssertTrue(requests.allSatisfy { $0["model"] as? String == "claude-sonnet-5-5" })
        XCTAssertTrue(requests.allSatisfy { ($0["output_config"] as? [String: Any])?["effort"] as? String == "medium" })
        // The instructions shape the brief and go with every passage.
        XCTAssertTrue(FakeAnthropic.userText(requests[0]).contains("Use British spelling."))
        let passages = requests.dropFirst().compactMap { $0["system"] as? [[String: Any]] }
        XCTAssertFalse(passages.isEmpty)
        XCTAssertTrue(passages.allSatisfy { ($0.last?["text"] as? String)?.contains("Use British spelling.") == true })

        let translated = try XCTUnwrap(store.books.first { $0.id == center.job?.result })
        let one = String(decoding: try EPUBReader.entry("OEBPS/one.xhtml", in: store.fileURL(for: translated)), as: UTF8.self)
        XCTAssertTrue(one.contains("TR It was <em>late</em>."), one)
    }

    @MainActor
    private func wait(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("timed out", file: file, line: line)
    }
}
