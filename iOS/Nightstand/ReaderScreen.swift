import PDFKit
import SwiftUI
import WebKit

/// The reader, over the whole screen: opens the book, or says why it can't. The pages, places, bookmarks and
/// highlights are the Mac app's reader; the controls here are made for touch.
struct ReaderScreen: View {
    @Environment(MobileModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var phase
    let open: OpenBook
    @State private var reader: ReaderModel?
    @State private var failure: String?

    var body: some View {
        Group {
            if let reader {
                ReaderPages(reader: reader)
            } else {
                VStack {
                    if let failure {
                        ContentUnavailableView("Can't Open This Book", systemImage: "book.closed", description: Text(failure))
                        Button("Close") { dismiss() }.buttonStyle(.borderedProminent).padding()
                    } else {
                        ProgressView("Opening…")
                    }
                }
            }
        }
        .task { await load() }
        .onDisappear { reader?.close() }
        .onChange(of: phase) { _, phase in
            guard phase != .active, let reader else { return }
            reader.save()
            app.store.saveNow()
        }
    }

    private func load() async {
        guard reader == nil else { return }
        guard let book = app.store.book(open.id), book.hasFile else {
            failure = "This book isn't in your library any more, or has no file."
            return
        }
        let url = app.store.fileURL(for: book)
        do {
            let new: ReaderModel
            if book.format == .pdf {
                new = try PDFReaderModel(book: book, url: url, store: app.store)
            } else {
                let publication = try await Task.detached(priority: .userInitiated) {
                    try ReaderPublication.open(url, format: book.format)
                }.value
                guard !Task.isCancelled else { return }
                let web = WebReaderModel(book: book, publication: publication, store: app.store,
                                         settings: ReaderPreferences.shared.settings, systemDark: colorScheme == .dark)
                web.openOutside = { UIApplication.shared.open($0) }
                new = web
            }
            reader = new
            if let highlight = open.highlight { new.jump(to: highlight) }
        } catch {
            failure = error.localizedDescription
        }
    }
}

/// An open book, with controls that come and go with a tap in the middle of the page.
private struct ReaderPages: View {
    private enum Sheet: Identifiable {
        case navigator, appearance
        case note(String)
        var id: String {
            switch self {
            case .navigator: "navigator"
            case .appearance: "appearance"
            case .note(let id): id
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    let reader: ReaderModel
    @State private var preferences = ReaderPreferences.shared
    @State private var showControls = true
    @State private var sheet: Sheet?
    /// Opening the page is taking long enough to say so.
    @State private var isSlow = false
    /// Where the slider is being dragged to, before it's let go.
    @State private var dragging: Double?

    private var colors: ReaderSettings.Colors { preferences.settings.theme.colors(systemDark: colorScheme == .dark) }

    var body: some View {
        ZStack {
            Color(rgb: colors.background).ignoresSafeArea()
            pages
            if isSlow { ProgressView().controlSize(.large) }
            // Kept in view while reading, in the space the controls leave.
            if !showControls {
                Text(reader.pageText)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(Color(rgb: colors.foreground).opacity(0.55))
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 2)
                    .allowsHitTesting(false)
            }
            VStack(spacing: 0) {
                if showControls { topBar.transition(.move(edge: .top).combined(with: .opacity)) }
                Spacer(minLength: 0)
                notices.padding(.bottom, 12)
                if highlightBarShown { highlightBar } else if showControls {
                    bottomBar.transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .animation(.snappy(duration: 0.22), value: showControls)
        .animation(.snappy(duration: 0.22), value: highlightBarShown)
        .statusBarHidden(!showControls)
        .persistentSystemOverlays(showControls ? .automatic : .hidden)
        .preferredColorScheme(preferences.settings.theme == .automatic ? nil : (colors.isDark ? .dark : .light))
        .onAppear {
            reader.pageTapped = { showControls.toggle() }
            apply()
            #if DEBUG
            // For screenshots: -readerSheet appearance, or navigator.
            switch UserDefaults.standard.string(forKey: "readerSheet") {
            case "appearance": sheet = .appearance
            case "navigator": sheet = .navigator
            default: break
            }
            #endif
        }
        .task(id: isLoading) {
            isSlow = false
            guard isLoading else { return }
            try? await Task.sleep(for: .seconds(0.4))
            if !Task.isCancelled { isSlow = true }
        }
        .onChange(of: preferences.settings) { apply() }
        .onChange(of: colorScheme) { apply() }
        // A page turn means reading has begun, so the controls get out of the way.
        .onChange(of: reader.progress) { if dragging == nil, sheet == nil, !reader.canGoBack { showControls = false } }
        .onChange(of: reader.tapped) { _, tapped in
            // A note on a new highlight was asked for with the highlight itself.
            if let tapped, tapped.editing { sheet = .note(tapped.id) }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .navigator: ReaderNavigator(reader: reader)
            case .appearance: ReaderAppearance(reader: reader, preferences: preferences)
            case .note(let id): NoteSheet(reader: reader, id: id)
            }
        }
    }

    private var isLoading: Bool { (reader as? WebReaderModel)?.isLoading == true && reader.problem == nil }

    private func apply() {
        (reader as? WebReaderModel)?.apply(preferences.settings, systemDark: colorScheme == .dark)
        (reader as? PDFReaderModel)?.apply(preferences.settings, systemDark: colorScheme == .dark)
    }

    @ViewBuilder
    private var pages: some View {
        if let problem = reader.problem {
            ContentUnavailableView("Something Went Wrong", systemImage: "exclamationmark.triangle", description: Text(problem))
        } else if let web = reader as? WebReaderModel {
            // Pages turn by themselves; only a chapter that scrolls may be dragged.
            WebPages(view: web.webView, scrolls: !preferences.settings.paged && !web.publication.fixedLayout)
                .accessibilityAction(named: "Next Page") { reader.turn(1) }
                .accessibilityAction(named: "Previous Page") { reader.turn(-1) }
        } else if let pdf = reader as? PDFReaderModel {
            PDFPages(reader: pdf)
        }
    }

    // MARK: Bars

    private var topBar: some View {
        HStack(spacing: 18) {
            Button("Close Book", systemImage: "chevron.down") { dismiss() }
            Text(reader.chapterTitle ?? reader.book?.title ?? "")
                .font(.subheadline.weight(.medium)).lineLimit(1)
                .frame(maxWidth: .infinity)
            Button("Appearance", systemImage: "textformat.size") { sheet = .appearance }
            Button("Contents and Search", systemImage: "list.bullet") { sheet = .navigator }
            Button(reader.bookmarkHere == nil ? "Add Bookmark" : "Remove Bookmark",
                   systemImage: reader.bookmarkHere == nil ? "bookmark" : "bookmark.fill") { reader.toggleBookmark() }
        }
        .labelStyle(.iconOnly)
        .font(.title3)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private var bottomBar: some View {
        VStack(spacing: 6) {
            Slider(value: Binding { dragging ?? reader.progress } set: { dragging = $0 }, in: 0...1) { editing in
                if !editing, let to = dragging {
                    reader.jump(to: reader.place(at: to))
                    dragging = nil
                }
            }
            .accessibilityLabel("Place in the book")
            HStack {
                if reader.canGoBack {
                    Button("Back", systemImage: "arrow.uturn.backward") { reader.goBack() }
                }
                Text(reader.pageText).frame(maxWidth: .infinity, alignment: reader.canGoBack ? .center : .leading)
                Text("\(Int(((dragging ?? reader.progress) * 100).rounded(.down)))%")
            }
            .font(.footnote.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.bar)
    }

    @ViewBuilder
    private var notices: some View {
        if reader.reachedEnd, let book = reader.book {
            notice {
                if book.status == .finished {
                    Text("Finished").fontWeight(.medium)
                    StarRating(rating: Binding { reader.book?.rating ?? 0 } set: { stars in
                        reader.store.modify([reader.bookID]) { $0.rating = stars }
                    }, size: 24)
                } else {
                    Text("You've reached the end.")
                    Button("Mark as Finished") { withAnimation(.snappy) { reader.finish() } }.buttonStyle(.borderedProminent)
                }
            }
        } else if let elsewhere = reader.elsewhere {
            notice {
                Text("Your e-reader is at \(Int(elsewhere * 100))%.")
                Button("Go There") {
                    reader.jump(to: reader.place(at: elsewhere))
                    reader.elsewhere = nil
                }
                .buttonStyle(.borderedProminent)
                Button("Dismiss", systemImage: "xmark") { reader.elsewhere = nil }.labelStyle(.iconOnly)
            }
        }
    }

    private func notice(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 14) { content() }
            .font(.callout)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
    }

    // MARK: Highlighting

    /// The highlight that was tapped, if it still exists.
    private var tapped: Highlight? { reader.tapped.flatMap { reader.highlight($0.id) } }
    private var highlightBarShown: Bool { reader.selection != nil || tapped != nil }

    /// Along the bottom, clear of the menu iOS shows beside selected words.
    private var highlightBar: some View {
        HStack(spacing: 16) {
            ForEach(HighlightColor.allCases) { color in
                Button {
                    if let tapped { reader.setColor(color, of: tapped.id) } else { reader.highlightSelection(color) }
                } label: {
                    Circle().fill(color.swatch).frame(width: 30, height: 30)
                        .overlay {
                            Circle().strokeBorder(.primary.opacity(tapped?.highlightColor == color ? 0.8 : 0.15),
                                                  lineWidth: tapped?.highlightColor == color ? 2.5 : 1)
                        }
                }
                .accessibilityLabel("Highlight in \(color.label)")
            }
            Divider().frame(height: 26)
            Button("Note", systemImage: tapped?.note == nil ? "square.and.pencil" : "text.bubble.fill") {
                if let tapped { sheet = .note(tapped.id) } else { reader.highlightSelection(.yellow, addingNote: true) }
            }
            if let tapped {
                Button("Delete Highlight", systemImage: "trash", role: .destructive) { reader.removeHighlight(tapped.id) }
            }
        }
        .labelStyle(.iconOnly)
        .font(.title3)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.2), radius: 12, y: 4)
        .padding(.bottom, 14)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

// MARK: - Page views

private struct WebPages: UIViewRepresentable {
    let view: WKWebView
    let scrolls: Bool

    func makeUIView(context: Context) -> WKWebView {
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.contentInsetAdjustmentBehavior = .never
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) { view.scrollView.isScrollEnabled = scrolls }
}

private struct PDFPages: UIViewRepresentable {
    let reader: PDFReaderModel

    func makeUIView(context: Context) -> PDFView {
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped))
        tap.delegate = context.coordinator
        reader.view.addGestureRecognizer(tap)
        return reader.view
    }

    func updateUIView(_ view: PDFView, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(reader: reader) }

    /// Turns pages at the edges and shows the controls in the middle, as the pages of other books do.
    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private let reader: PDFReaderModel
        init(reader: PDFReaderModel) { self.reader = reader }

        @objc func tapped(_ tap: UITapGestureRecognizer) {
            guard let view = tap.view else { return }
            // A tap that opens or closes the highlight bar does only that.
            if reader.tapped != nil || reader.selection != nil {
                reader.tapped = nil
                return
            }
            let x = tap.location(in: view).x, edge = min(view.bounds.width * 0.2, 160)
            if x < edge { reader.turn(-1) } else if x > view.bounds.width - edge { reader.turn(1) } else { reader.pageTapped() }
        }

        nonisolated func gestureRecognizer(_ gesture: UIGestureRecognizer,
                                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

// MARK: - Sheets

/// The table of contents, bookmarks, highlights and search.
private struct ReaderNavigator: View {
    private enum Tab: String, CaseIterable, Identifiable {
        case contents = "Contents", bookmarks = "Bookmarks", highlights = "Highlights"
        var id: Self { self }
    }

    @Environment(\.dismiss) private var dismiss
    let reader: ReaderModel
    @State private var tab = Tab.contents
    @State private var query = ""

    var body: some View {
        NavigationStack {
            Group {
                if query.isEmpty { list } else { results }
            }
            .navigationTitle(tab.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Show", selection: $tab) { ForEach(Tab.allCases) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented)
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search in this book")
            .onChange(of: query) { reader.search(query) }
        }
    }

    private func go(_ jump: () -> Void) {
        jump()
        dismiss()
    }

    @ViewBuilder
    private var list: some View {
        switch tab {
        case .contents:
            if reader.contents.isEmpty {
                ContentUnavailableView("No Contents", systemImage: "list.bullet",
                                       description: Text("This book has no table of contents."))
            } else {
                ScrollViewReader { proxy in
                    List(reader.contents) { item in
                        let current = item.id == reader.currentContents
                        Button { go { reader.jump(to: item.place) } } label: {
                            Text(item.title)
                                .fontWeight(current ? .semibold : .regular)
                                .foregroundStyle(current ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary))
                                .padding(.leading, CGFloat(min(item.depth, 4)) * 16)
                        }
                    }
                    .onAppear { if let current = reader.currentContents { proxy.scrollTo(current, anchor: .center) } }
                }
            }
        case .bookmarks:
            if reader.bookmarks.isEmpty {
                ContentUnavailableView("No Bookmarks", systemImage: "bookmark",
                                       description: Text("Tap the bookmark at the top of a page to keep it here."))
            } else {
                List {
                    ForEach(reader.bookmarks) { bookmark in
                        Button { go { reader.jump(to: bookmark) } } label: {
                            entry(bookmark.title.isEmpty ? "Bookmark" : bookmark.title, bookmark.excerpt,
                                  trailing: "\(Int(bookmark.progress * 100))%")
                        }
                        .swipeActions {
                            Button("Delete", systemImage: "trash", role: .destructive) { reader.remove(bookmark) }
                        }
                    }
                }
            }
        case .highlights:
            if reader.highlights.isEmpty {
                ContentUnavailableView("No Highlights", systemImage: "highlighter",
                                       description: Text("Press and hold on the text to select some, then choose a colour."))
            } else {
                List {
                    ForEach(reader.highlights) { highlight in
                        Button { go { reader.jump(to: highlight) } } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Capsule().fill(highlight.highlightColor.swatch).frame(width: 4)
                                entry(highlight.text ?? "", highlight.note ?? "")
                            }
                        }
                        .swipeActions {
                            Button("Delete", systemImage: "trash", role: .destructive) { reader.removeHighlight(highlight.id) }
                        }
                    }
                }
            }
        }
    }

    private func entry(_ title: String, _ detail: String, trailing: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).foregroundStyle(Color.primary).lineLimit(4)
                Spacer(minLength: 0)
                if let trailing { Text(trailing).font(.footnote).foregroundStyle(.secondary) }
            }
            if !detail.isEmpty { Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(3) }
        }
        .foregroundStyle(Color.primary)
    }

    @ViewBuilder
    private var results: some View {
        if reader.isSearching {
            ProgressView("Searching…").frame(maxHeight: .infinity)
        } else if reader.hits.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            List(reader.hits) { hit in
                Button { go { reader.jump(to: hit) } } label: {
                    (Text(hit.before) + Text(hit.text).bold().foregroundColor(.accentColor) + Text(hit.after))
                        .font(.callout)
                        .foregroundStyle(Color.primary)
                        .lineLimit(3)
                }
            }
        }
    }
}

/// Theme, text and layout, for every book.
private struct ReaderAppearance: View {
    @Environment(\.dismiss) private var dismiss
    let reader: ReaderModel
    @Bindable var preferences: ReaderPreferences

    /// Whether the text can be laid out again: not in a PDF, a comic or a book with fixed pages.
    private var hasText: Bool {
        (reader as? WebReaderModel).map { !$0.publication.isComic && !$0.publication.fixedLayout } ?? false
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 10) {
                        ForEach(ReaderSettings.Theme.allCases) { swatch($0) }
                    }
                    if hasText {
                        Stepper("Text Size: \(preferences.settings.textSize)%") { preferences.changeSize(by: 1) }
                            onDecrement: { preferences.changeSize(by: -1) }
                    }
                }
                if hasText { textOptions }
                Section {
                    Picker("Layout", selection: $preferences.settings.paged) {
                        Text("Pages").tag(true)
                        Text("Scroll").tag(false)
                    }
                    .pickerStyle(.segmented)
                    if hasText { Toggle("Animate Page Turns", isOn: $preferences.settings.animate) }
                }
            }
            .navigationTitle("Appearance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        // The page stays in view above, so each change can be seen as it's made.
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        // The text of the book showing through would make the settings hard to read.
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
    }

    private var textOptions: some View {
        Section {
            Picker("Font", selection: $preferences.settings.font) {
                Text("Book's Own").tag(String?.none)
                ForEach((reader as? WebReaderModel)?.fonts ?? []) { Text($0.name).tag(String?.some($0.name)) }
            }
            Picker("Line Spacing", selection: $preferences.settings.spacing) {
                ForEach(ReaderSettings.Spacing.allCases) { Text($0.label).tag($0) }
            }
            Picker("Margins", selection: $preferences.settings.margins) {
                ForEach(ReaderSettings.Margins.allCases) { Text($0.label).tag($0) }
            }
            Picker("Alignment", selection: $preferences.settings.alignment) {
                ForEach(ReaderSettings.Alignment.allCases) { Text($0.label).tag($0) }
            }
            Toggle("Hyphenate", isOn: $preferences.settings.hyphenate)
        }
    }

    private func swatch(_ theme: ReaderSettings.Theme) -> some View {
        let selected = preferences.settings.theme == theme
        let light = theme.colors(systemDark: false), dark = theme.colors(systemDark: true)
        return Button { preferences.settings.theme = theme } label: {
            VStack(spacing: 5) {
                Text("Aa")
                    .font(.system(.title3, design: .serif))
                    .foregroundStyle(theme == .automatic ? .gray : Color(rgb: light.foreground))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background {
                        // Matching the system shows both halves it switches between.
                        HStack(spacing: 0) { Color(rgb: light.background); Color(rgb: dark.background) }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(selected ? Color.accentColor : .primary.opacity(0.15), lineWidth: selected ? 2.5 : 1)
                    }
                Text(theme == .automatic ? "Auto" : theme.label).font(.caption2)
                    .foregroundStyle(selected ? .primary : .secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A note on a highlight.
private struct NoteSheet: View {
    @Environment(\.dismiss) private var dismiss
    let reader: ReaderModel
    let id: String
    @State private var note = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                if let text = reader.highlight(id)?.text {
                    Text(text).font(.system(.callout, design: .serif)).italic().foregroundStyle(.secondary).lineLimit(4)
                }
                TextField("Your note", text: $note, axis: .vertical).lineLimit(4...12).focused($focused)
            }
            .navigationTitle("Note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium])
        .onAppear {
            note = reader.highlight(id)?.note ?? ""
            focused = true
        }
        // However the sheet is closed, what was written is kept.
        .onDisappear {
            if reader.highlight(id) != nil { reader.setNote(note, of: id) }
            reader.tapped = nil
        }
    }
}

extension HighlightColor {
    var swatch: Color { Color(red: Double(rgb.0) / 255, green: Double(rgb.1) / 255, blue: Double(rgb.2) / 255) }
}

extension Color {
    /// From a number such as 0xF6EDDC.
    init(rgb: Int) { self.init(uiColor: UIColor(hex: rgb)) }
}
