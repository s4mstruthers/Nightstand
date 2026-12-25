import Observation
import PDFKit

#if os(macOS)
typealias PlatformColor = NSColor
#else
typealias PlatformColor = UIColor
#endif

/// Shows a PDF. Its pages are the chapters, and a place on one is a character of the page's text.
/// Highlights are drawn over the pages while reading; the file itself is never changed.
@MainActor @Observable
final class PDFReaderModel: ReaderModel {
    let document: PDFDocument
    @ObservationIgnored let view = PDFView()
    @ObservationIgnored private let url: URL
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var drawn: [(page: PDFPage, annotation: PDFAnnotation)] = []
    @ObservationIgnored private var settings: ReaderSettings?
    @ObservationIgnored private var selecting: Task<Void, Never>?
    /// Set while the reader's own code moves or selects, so it isn't taken for the reader doing so.
    @ObservationIgnored private var quiet = true

    init(book: Book, url: URL, store: LibraryStore) throws {
        guard let document = PDFDocument(url: url) else { throw ReaderArchive.Failure.notAnArchive }
        guard !document.isLocked else { throw Locked() }
        guard document.pageCount > 0 else { throw ReaderPublication.Failure.empty }
        self.document = document
        self.url = url
        super.init(book: book, store: store)

        view.document = document
        view.autoScales = true
        view.displaysPageBreaks = true
        readOutline()
        highlightsChanged()
        observe()
        let start: Int
        if let place = book.reader?.place, place.chapter < document.pageCount {
            start = place.chapter
        } else if let progress = book.progress, progress > 0, progress < 1, book.status == .reading {
            start = self.place(at: progress).chapter
        } else {
            start = 0
        }
        // Once the view has a size; before that PDFKit forgets where it was sent.
        Task {
            try? await Task.sleep(for: .milliseconds(120))
            if let page = document.page(at: start) { view.go(to: page) }
            pageChanged()
            quiet = false
            focus()
        }
    }

    struct Locked: LocalizedError {
        var errorDescription: String? { "This PDF is protected with a password. Open it in another app to read it." }
    }

    private func readOutline() {
        guard let root = document.outlineRoot else { return }
        var items: [ContentsItem] = []
        func walk(_ outline: PDFOutline, depth: Int) {
            for index in 0..<outline.numberOfChildren {
                guard let child = outline.child(at: index) else { continue }
                if let page = child.destination?.page, let label = child.label, !label.isEmpty {
                    items.append(ContentsItem(id: items.count, title: label, depth: depth,
                                              place: ReaderPlace(chapter: document.index(for: page))))
                }
                if depth < 6 { walk(child, depth: depth + 1) }
            }
        }
        walk(root, depth: 0)
        contents = items
    }

    private func observe() {
        func on(_ name: Notification.Name, _ act: @escaping @MainActor (PDFReaderModel, Notification) -> Void) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: view, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    if let self { act(self, note) }
                }
            })
        }
        on(.PDFViewPageChanged) { model, _ in model.pageChanged() }
        on(.PDFViewSelectionChanged) { model, _ in model.selectionChanged() }
        on(.PDFViewAnnotationHit) { model, note in
            guard let annotation = note.userInfo?["PDFAnnotationHit"] as? PDFAnnotation, let id = annotation.userName,
                  model.highlight(id) != nil, let page = annotation.page else { return }
            model.selection = nil
            model.tapped = TappedHighlight(id: id, rect: model.rect(annotation.bounds, on: page))
        }
    }

    // MARK: Looks

    func apply(_ settings: ReaderSettings, systemDark: Bool) {
        let colors = settings.theme.colors(systemDark: systemDark)
        // The pages keep the colours they were made with; only what is around them follows the theme.
        #if os(macOS)
        view.backgroundColor = NSColor(hex: colors.background).blended(withFraction: 0.08, of: .gray) ?? .windowBackgroundColor
        #else
        view.backgroundColor = UIColor(hex: colors.background)
        #endif
        guard settings.paged != self.settings?.paged || settings.columns != self.settings?.columns else { return }
        self.settings = settings
        let page = view.currentPage, wasQuiet = quiet
        quiet = true
        let two = settings.columns == .two
        #if os(iOS)
        // This is what lets a swipe turn the page.
        view.usePageViewController(settings.paged && !two)
        #endif
        view.displayMode = settings.paged ? (two ? .twoUp : .singlePage) : (two ? .twoUpContinuous : .singlePageContinuous)
        view.autoScales = true
        if let page { view.go(to: page) }
        quiet = wasQuiet
    }

    func zoom(by factor: CGFloat) {
        view.autoScales = false
        view.scaleFactor = min(max(view.scaleFactor * factor, view.minScaleFactor), view.maxScaleFactor)
    }

    func zoomToFit() { view.autoScales = true }

    // MARK: Moving

    private func pageChanged() {
        guard let page = view.currentPage else { return }
        let index = document.index(for: page), count = document.pageCount
        let text = "Page \(index + 1) of \(count)"
        if pageText != text { pageText = text }
        let current = contents.last { $0.place.chapter <= index }
        if currentContents != current?.id { currentContents = current?.id }
        if chapterTitle != current?.title { chapterTitle = current?.title }
        tapped = nil
        let atEnd = !view.canGoToNextPage || index == count - 1
        arrived(chapter: index, range: 0..<max(1, page.numberOfCharacters), progress: atEnd ? 1 : Double(index) / Double(count),
                atEnd: atEnd, byReader: !quiet)
    }

    override func show(_ place: ReaderPlace) {
        guard let page = document.page(at: place.chapter) else { return }
        if case .passage(_, let start, let end, let flash) = place.target, end > start,
           let found = page.selection(for: NSRange(location: start, length: end - start)) {
            view.go(to: found)
            if flash {
                quiet = true
                found.color = .systemOrange
                view.setCurrentSelection(found, animate: true)
                quiet = false
            }
        } else {
            view.go(to: page)
        }
        pageChanged()
    }

    override func turn(_ direction: Int) {
        if direction > 0 {
            if view.canGoToNextPage { view.goToNextPage(nil) } else { reachedEnd = true }
        } else if view.canGoToPreviousPage {
            view.goToPreviousPage(nil)
        }
    }

    override func place(at progress: Double) -> ReaderPlace {
        ReaderPlace(chapter: min(document.pageCount - 1, max(0, Int(progress * Double(document.pageCount)))))
    }

    override func title(ofChapter chapter: Int) -> String? { contents.last { $0.place.chapter <= chapter }?.title }

    override func excerpt() -> String { String(ReaderText.flat(document.page(at: shownChapter)?.string ?? "").prefix(120)) }

    override func focus() {
        #if os(macOS)
        view.window?.makeFirstResponder(view)
        #endif
    }

    override func find(_ query: String) async -> [ReaderPublication.Hit] {
        // A copy of its own, because a PDF document can't be used from two places at once.
        let url = url
        let work = Task.detached(priority: .userInitiated) { () -> [ReaderPublication.Hit] in
            guard let regex = ReaderPublication.pattern(for: query), let document = PDFDocument(url: url) else { return [] }
            var hits: [ReaderPublication.Hit] = []
            for index in 0..<document.pageCount {
                if Task.isCancelled || hits.count >= 500 { break }
                autoreleasepool {
                    hits += ReaderPublication.hits(of: regex, in: document.page(at: index)?.string ?? "", chapter: index)
                }
            }
            return hits
        }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }

    // MARK: Selection and highlights

    private func selectionChanged() {
        selecting?.cancel()
        if selection != nil { selection = nil }
        guard !quiet else { return }
        // The selection changes with every movement of the pointer; wait until it has been made.
        selecting = Task {
            #if os(macOS)
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(150))
                if NSEvent.pressedMouseButtons == 0 { break }
            }
            #else
            try? await Task.sleep(for: .milliseconds(350))
            #endif
            if !Task.isCancelled { readSelection() }
        }
    }

    private func readSelection() {
        guard let chosen = view.currentSelection, chosen.string?.contains(where: { !$0.isWhitespace }) == true else { return }
        var passages: [ReaderSelection.Passage] = [], box = CGRect.null
        for page in chosen.pages {
            for index in 0..<chosen.numberOfTextRanges(on: page) {
                let range = chosen.range(at: index, on: page)
                guard range.length > 0, let text = page.selection(for: range)?.string else { continue }
                passages.append(.init(chapter: document.index(for: page), start: range.location, end: NSMaxRange(range),
                                      text: ReaderText.flat(text)))
            }
            box = box.union(rect(chosen.bounds(for: page), on: page))
        }
        guard !passages.isEmpty, !box.isNull else { return }
        tapped = nil
        selection = ReaderSelection(passages: passages, rect: box.intersection(view.bounds).isNull ? box : box.intersection(view.bounds))
    }

    /// A rectangle on a page, in the view's points from its top left.
    private func rect(_ bounds: CGRect, on page: PDFPage) -> CGRect {
        #if os(macOS)
        var rect = view.convert(bounds, from: page)
        if !view.isFlipped { rect.origin.y = view.bounds.height - rect.maxY }
        return rect
        #else
        return view.convert(bounds, from: page)
        #endif
    }

    override func clearSelection() {
        let wasQuiet = quiet
        quiet = true
        view.clearSelection()
        quiet = wasQuiet
    }

    override func highlightsChanged() {
        for (page, annotation) in drawn { page.removeAnnotation(annotation) }
        drawn = []
        for highlight in highlights {
            guard let chapter = highlight.chapter, let page = document.page(at: chapter), let start = highlight.start,
                  let end = highlight.end, end > start,
                  let passage = page.selection(for: NSRange(location: start, length: end - start)) else { continue }
            let (red, green, blue) = highlight.highlightColor.rgb
            for line in passage.selectionsByLine() {
                let annotation = PDFAnnotation(bounds: line.bounds(for: page), forType: .highlight, withProperties: nil)
                annotation.color = PlatformColor(hex: red << 16 | green << 8 | blue).withAlphaComponent(0.5)
                annotation.userName = highlight.id
                page.addAnnotation(annotation)
                drawn.append((page, annotation))
            }
        }
    }

    override func close() {
        super.close()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        selecting?.cancel()
    }
}

extension PlatformColor {
    convenience init(hex: Int) {
        let red = CGFloat(hex >> 16 & 0xFF) / 255, green = CGFloat(hex >> 8 & 0xFF) / 255, blue = CGFloat(hex & 0xFF) / 255
        #if os(macOS)
        self.init(srgbRed: red, green: green, blue: blue, alpha: 1)
        #else
        self.init(red: red, green: green, blue: blue, alpha: 1)
        #endif
    }
}
