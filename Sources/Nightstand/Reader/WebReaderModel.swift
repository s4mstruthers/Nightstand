import Foundation
import Observation
import WebKit

/// Shows EPUBs and everything else made of text and pictures, one chapter at a time, in a web view.
///
/// Books are other people's files, so they are kept in: scripts in them don't run, their pages can load nothing
/// from the internet, and a link out of the book opens in the browser only when it is clicked.
@MainActor @Observable
final class WebReaderModel: ReaderModel {
    let publication: ReaderPublication
    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored let fonts: [ReaderFont]
    /// Opens a web address outside the app.
    @ObservationIgnored var openOutside: (URL) -> Void = { _ in }

    private(set) var isLoading = true
    @ObservationIgnored private var chapter = 0
    @ObservationIgnored private var target = ReaderPlace.Target.start
    /// Whether going to `target` was the reader's doing, as opposed to opening the book where it was left.
    @ObservationIgnored private var movedByReader = false
    @ObservationIgnored private var isOpen = false
    @ObservationIgnored private var settings = ReaderSettings()
    @ObservationIgnored private var systemDark = false
    @ObservationIgnored private var hasFocused = false
    @ObservationIgnored private let bridge = Bridge()

    init(book: Book, publication: ReaderPublication, store: LibraryStore, settings: ReaderSettings, systemDark: Bool) {
        self.publication = publication
        self.settings = settings
        self.systemDark = systemDark
        fonts = ReaderFont.builtIn + ReaderFont.mine(in: store.root)

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.setURLSchemeHandler(ReaderSchemeHandler(publication: publication, fonts: FontLibrary.folder(in: store.root)),
                                          forURLScheme: ReaderPublication.scheme)
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 900), configuration: configuration)
        super.init(book: book, store: store)

        bridge.model = self
        configuration.userContentController.add(bridge, contentWorld: .defaultClient, name: "nightstand")
        webView.navigationDelegate = bridge
        contents = publication.contents.enumerated().map { index, entry in
            ContentsItem(id: index, title: entry.title, depth: entry.depth,
                         place: ReaderPlace(chapter: entry.chapter, target: entry.fragment.map { .fragment($0) } ?? .start))
        }
        applyLook()

        if let place = book.reader?.place, publication.chapters.indices.contains(place.chapter) {
            load(ReaderPlace(chapter: place.chapter, target: .offset(place.offset)))
        } else if let progress = book.progress, progress > 0, progress < 1, book.status == .reading {
            // Started on an e-reader: about the same place here.
            load(self.place(at: progress))
        } else {
            load(ReaderPlace(chapter: 0))
        }
    }

    // MARK: Looks

    func apply(_ settings: ReaderSettings, systemDark: Bool) {
        guard settings != self.settings || systemDark != self.systemDark else { return }
        self.settings = settings
        self.systemDark = systemDark
        applyLook()
        if isOpen { call("setSettings", scriptSettings) }
    }

    private var scriptSettings: [String: Any] {
        settings.script(systemDark: systemDark, publication: publication, fonts: fonts)
    }

    private func applyLook() {
        let colors = settings.theme.colors(systemDark: systemDark)
        // Pictures and fixed pages fill the window, so there is no text to enlarge.
        webView.pageZoom = publication.isComic || publication.fixedLayout ? 1 : settings.zoom
        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()
        // The background goes in before the chapter is drawn, and the text shows once it has been laid out.
        let first = """
            (() => { const s = document.createElementNS('http://www.w3.org/1999/xhtml', 'style');
            s.textContent = 'html { background: \(ReaderSettings.Colors.css(colors.background)) !important; } body { opacity: 0 !important; }';
            document.documentElement.appendChild(s); })();
            """
        controller.addUserScript(WKUserScript(source: first, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        controller.addUserScript(WKUserScript(source: ReaderScript.source, injectionTime: .atDocumentEnd, forMainFrameOnly: true,
                                              in: .defaultClient))
    }

    // MARK: Moving

    private func load(_ place: ReaderPlace) {
        guard publication.chapters.indices.contains(place.chapter), let url = publication.url(forChapter: place.chapter) else { return }
        chapter = place.chapter
        target = place.target
        isOpen = false
        isLoading = true
        selection = nil
        tapped = nil
        webView.load(URLRequest(url: url))
    }

    override func show(_ place: ReaderPlace) {
        if place.chapter == chapter, isOpen {
            target = place.target
            call("goTo", Self.script(place.target))
        } else {
            movedByReader = true
            load(place)
        }
    }

    override func turn(_ direction: Int) {
        if isOpen { call("turn", direction) }
    }

    override func place(at progress: Double) -> ReaderPlace {
        let place = publication.place(at: progress)
        return ReaderPlace(chapter: place.chapter, target: .offset(place.offset))
    }

    override func title(ofChapter chapter: Int) -> String? { publication.title(ofChapter: chapter) }

    override func find(_ query: String) async -> [ReaderPublication.Hit] {
        let publication = publication
        let work = Task.detached(priority: .userInitiated) { publication.search(query) }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }

    override func excerpt() -> String {
        let text = publication.chapters[shownChapter].text as NSString
        let start = min(shownRange.lowerBound, text.length)
        let range = NSRange(location: start, length: min(120, text.length - start))
        guard range.length > 0 else { return "" }
        return ReaderText.flat(text.substring(with: text.rangeOfComposedCharacterSequences(for: range)))
    }

    override func clearSelection() { if isOpen { call("clearSelection") } }

    override func highlightsChanged() { if isOpen { call("setHighlights", scriptHighlights) } }

    override func focus() {
        #if os(macOS)
        webView.window?.makeFirstResponder(webView)
        #else
        webView.becomeFirstResponder()
        #endif
    }

    // MARK: Talking to the page

    private var scriptHighlights: [[String: Any]] {
        highlights.filter { $0.chapter == chapter }.map { highlight in
            ["id": highlight.id, "start": highlight.start ?? 0, "end": highlight.end ?? 0, "text": highlight.text ?? "",
             "color": highlight.highlightColor.rawValue, "noted": highlight.note != nil]
        }
    }

    private static func script(_ target: ReaderPlace.Target) -> [String: Any] {
        switch target {
        case .start: ["kind": "start"]
        case .end: ["kind": "end"]
        case .offset(let offset): ["kind": "offset", "value": offset]
        case .fragment(let id): ["kind": "fragment", "value": id]
        case .passage(let text, let start, let end, let flash):
            ["kind": "text", "text": text, "start": start, "end": end, "flash": flash]
        }
    }

    private func call(_ function: String, _ argument: Any? = nil) {
        var json = ""
        if let argument, let data = try? JSONSerialization.data(withJSONObject: argument, options: .fragmentsAllowed) {
            json = String(decoding: data, as: UTF8.self)
        }
        webView.evaluateJavaScript("window.nightstand && window.nightstand.\(function)(\(json)); null", in: nil, in: .defaultClient)
    }

    fileprivate func received(_ message: [String: Any]) {
        guard let type = message["type"] as? String,
              let address = (message["url"] as? String).flatMap(URL.init(string:)),
              // A chapter that is on its way out has nothing more to say.
              publication.chapter(at: ReaderPublication.path(of: address)) == chapter else { return }
        switch type {
        case "ready":
            let marks = publication.contents.filter { $0.chapter == chapter }.compactMap(\.fragment)
            call("open", ["settings": scriptSettings, "highlights": scriptHighlights, "marks": marks, "target": Self.script(target)])
        case "opened":
            isOpen = true
            isLoading = false
            movedByReader = false
            if !hasFocused {
                hasFocused = true
                focus()
            }
        case "unreadable":
            isLoading = false
            problem = "This chapter couldn't be shown."
        case "moved": moved(message)
        case "edge":
            guard let direction = message["direction"] as? Int else { return }
            let next = chapter + direction
            if publication.chapters.indices.contains(next) {
                movedByReader = true
                load(ReaderPlace(chapter: next, target: direction > 0 ? .start : .end))
            } else if direction > 0 {
                reachedEnd = true
            }
        case "selection":
            guard let found = message["selection"] as? [String: Any], let start = found["start"] as? Int,
                  let end = found["end"] as? Int, let text = found["text"] as? String, let rect = rect(found["rect"]) else {
                if selection != nil { selection = nil }
                return
            }
            tapped = nil
            selection = ReaderSelection(passages: [.init(chapter: chapter, start: start, end: end, text: text)], rect: rect)
        case "highlight":
            guard let id = message["id"] as? String, let rect = rect(message["rect"]) else { return }
            selection = nil
            tapped = TappedHighlight(id: id, rect: rect)
        case "tap":
            let closing = tapped != nil || selection != nil
            tapped = nil
            if !closing, message["edge"] as? Bool != true { pageTapped() }
        case "link":
            if let url = (message["href"] as? String).flatMap(URL.init(string:)) { follow(url) }
        default: break
        }
    }

    /// The page measures in its own units; the zoom turns them into points.
    private func rect(_ value: Any?) -> CGRect? {
        guard let rect = value as? [String: Any], let x = rect["x"] as? Double, let y = rect["y"] as? Double,
              let width = rect["width"] as? Double, let height = rect["height"] as? Double else { return nil }
        let zoom = webView.pageZoom
        return CGRect(x: x * zoom, y: y * zoom, width: width * zoom, height: height * zoom)
    }

    private func moved(_ message: [String: Any]) {
        guard let page = message["page"] as? Int, let pages = message["pages"] as? Int, let offset = message["offset"] as? Int,
              let end = message["end"] as? Int, let total = message["total"] as? Int else { return }
        let atEnd = message["atEnd"] as? Bool ?? false
        let byReader = (message["byReader"] as? Bool ?? false) || movedByReader
        let isLast = chapter == publication.chapters.count - 1

        // Finds the last entry of the contents that is on or before this page.
        let mark = message["mark"] as? String
        var current: Int?
        for (index, entry) in publication.contents.enumerated() where entry.chapter <= chapter {
            if entry.chapter < chapter || entry.fragment == nil || entry.fragment == mark { current = index }
        }
        if currentContents != current { currentContents = current }
        let title = current.map { publication.contents[$0].title }
        if chapterTitle != title { chapterTitle = title }

        let text: String
        if publication.isComic || publication.fixedLayout {
            text = "Page \(chapter + 1) of \(publication.chapters.count)"
        } else {
            text = "Page \(page + 1) of \(pages) in this chapter"
        }
        if pageText != text { pageText = text }
        // A chapter without text (a map, a cover) is as far along as its pages.
        let reached = total > 0 ? offset : pages > 1 ? page * publication.chapters[chapter].weight / pages : 0
        arrived(chapter: chapter, range: offset..<max(offset, end),
                progress: isLast && atEnd ? 1 : publication.progress(chapter: chapter, offset: reached),
                atEnd: isLast && atEnd, byReader: byReader)
    }

    /// Follows a link: inside the book, remembering the way back, or out to the browser.
    func follow(_ url: URL) {
        if url.scheme == ReaderPublication.scheme {
            guard let chapter = publication.chapter(at: ReaderPublication.path(of: url)) else { return }
            let fragment = url.fragment(percentEncoded: false)
            jump(to: ReaderPlace(chapter: chapter, target: fragment.map { .fragment($0) } ?? .start))
        } else if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
            openOutside(url)
        }
    }

    override func close() {
        super.close()
        webView.stopLoading()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "nightstand", contentWorld: .defaultClient)
    }

    fileprivate func webProcessStopped() {
        load(ReaderPlace(chapter: chapter, target: .offset(shownRange.lowerBound)))
    }

    /// Receives the web view's callbacks. The web view keeps its handlers alive, so this holds the model weakly.
    private final class Bridge: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        weak var model: WebReaderModel?

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any] else { return }
            model?.received(body)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            let url = navigationAction.request.url
            // Only the reader itself changes the page; clicked links arrive as messages. Anything else is a menu
            // item such as Open Link.
            if navigationAction.navigationType == .other || navigationAction.navigationType == .reload,
               url?.scheme == ReaderPublication.scheme { return .allow }
            if navigationAction.navigationType == .linkActivated, let url { model?.follow(url) }
            return .cancel
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            guard (error as NSError).code != NSURLErrorCancelled else { return }
            model?.problem = "This chapter couldn't be shown. \(error.localizedDescription)"
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { model?.webProcessStopped() }
    }
}

/// Hands the web view the book's files, and the fonts in My Fonts.
final class ReaderSchemeHandler: NSObject, WKURLSchemeHandler {
    private let publication: ReaderPublication
    private let fonts: URL
    @MainActor private var running: Set<ObjectIdentifier> = []

    /// Nothing from outside the book, and no scripts.
    private static let policy: String = {
        let own = "\(ReaderPublication.scheme):"
        return "default-src 'none'; img-src \(own) data:; style-src \(own) data: 'unsafe-inline'; font-src \(own) data:; "
            + "media-src \(own) data:; script-src 'none'; object-src 'none'; frame-src 'none'; form-action 'none'"
    }()

    init(publication: ReaderPublication, fonts: URL) {
        self.publication = publication
        self.fonts = fonts
    }

    @MainActor
    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let id = ObjectIdentifier(task)
        running.insert(id)
        let publication = publication, fonts = fonts
        Task { @MainActor in
            let resource = await Task.detached(priority: .userInitiated) {
                Self.resource(for: ReaderPublication.path(of: url), in: publication, fonts: fonts)
            }.value
            // The web view may have given up on it, and answering then is an error.
            guard running.remove(id) != nil else { return }
            guard let resource else {
                task.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            let isText = resource.mime.hasPrefix("text/") || resource.mime.contains("xhtml")
            var headers = ["Content-Type": isText && !resource.mime.hasSuffix("css") ? "\(resource.mime); charset=utf-8" : resource.mime,
                           "Content-Length": String(resource.data.count), "Content-Security-Policy": Self.policy]
            headers["Cache-Control"] = "no-store"
            if let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) {
                task.didReceive(response)
                task.didReceive(resource.data)
                task.didFinish()
            }
        }
    }

    @MainActor
    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) { running.remove(ObjectIdentifier(task)) }

    private static func resource(for path: String, in publication: ReaderPublication, fonts: URL) -> ReaderPublication.Resource? {
        guard path.hasPrefix(ReaderFont.path) else { return publication.resource(at: path) }
        // Only a file straight inside the Fonts folder, whatever the address says.
        let name = String(path.dropFirst(ReaderFont.path.count))
        guard !name.contains("/"), !name.hasPrefix("."), let data = try? Data(contentsOf: fonts.appending(path: name)) else { return nil }
        return ReaderPublication.Resource(data: data, mime: ReaderPublication.mime(forPath: name))
    }
}
